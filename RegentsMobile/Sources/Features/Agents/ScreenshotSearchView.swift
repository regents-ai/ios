import ImageIO
import RegentsCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ScreenshotSearchView: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(CloakCompanionStore.self) private var cloak

    var body: some View {
        Group {
            if let mac = cloak.pairedEndpoint, mac.confirmed {
                PairedScreenshotSearch(transport: cloak.transport, mac: mac).id(mac.id)
            } else {
                List {
                    RegentSection("Paired Desktop") {
                        if let mac = cloak.pairedEndpoint {
                            Label(mac.deviceName, systemImage: (mac.platform ?? .unknown).systemSymbol)
                            Text("Approve this iPhone in Cloak on your desktop.")
                        } else {
                            Text("Pair with Cloak Desktop to search a screenshot folder on your computer.")
                        }
                        Button(cloak.pairedEndpoint == nil ? "Pair Cloak Desktop" : "Check pairing") { router.present(.controlDeck) }
                            .accessibilityIdentifier("screenshot-search-pair")
                    }
                }.regentGroupedList(.plain)
            }
        }.regentFastNavigation().navigationTitle("Find screenshots").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(false)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .screenshots) }
        }
    }
}

private struct PairedScreenshotSearch: View {
    private enum SearchPhase {
        case idle, searching(CloakScreenshotSearch), ready(CloakScreenshotSearch, [CloakScreenshotResult]), failed(String)
        var pending: CloakScreenshotSearch? { if case let .searching(s) = self { return s }; return nil }
    }

    let transport: CloakCompanionTransport; let mac: CloakPairedMacEndpoint
    @FocusState private var editingQuery: Bool
    @State private var folders: [CloakScreenshotFolder]?
    @State private var folderID = ""
    @State private var lastSelectedFolderID = ""
    @State private var folderError: String?
    @State private var reload = UUID()
    @State private var query = ""
    @State private var phase: SearchPhase = .idle
    @Namespace private var screenshotZoom

    private var terms: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSearch: Bool { !folderID.isEmpty && !terms.isEmpty && terms.utf8.count <= 256 && phase.pending == nil }

    var body: some View {
        List {
            RegentSection {
                LabeledContent((mac.platform ?? .unknown).label, value: mac.deviceName).accessibilityIdentifier("screenshot-search-device")
                if let folderError { Text(folderError); Button("Try again") { reload = UUID() } }
                else if let folders {
                    if folders.isEmpty { Text("Choose a screenshot folder in Cloak on your desktop, then refresh.").accessibilityIdentifier("screenshot-search-no-folders") }
                    else { Picker("Folder", selection: $folderID) { ForEach(folders) { Text(verbatim: $0.name).tag($0.id) } }.pickerStyle(.menu).accessibilityIdentifier("screenshot-search-folder") }
                } else { ProgressView("Loading approved folders…") }
            }
            if !folderID.isEmpty {
                RegentSection {
                    TextField("Describe a screenshot", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($editingQuery).submitLabel(.search).onSubmit(startSearch).accessibilityIdentifier("screenshot-search-query")
                    if terms.utf8.count > 256 { Text("Use a shorter search.").foregroundStyle(Color.regentTextMuted) }
                    if phase.pending == nil {
                        Button("Search", systemImage: "magnifyingglass", action: startSearch).disabled(!canSearch).accessibilityIdentifier("screenshot-search-submit")
                    } else {
                        HStack { ProgressView(); Text("Searching on \(mac.deviceName)…") }
                        Button("Stop search") { phase = .idle }.accessibilityIdentifier("screenshot-search-cancel")
                    }
                }
                switch phase {
                case let .ready(search, results):
                    RegentSection("Results") {
                        if results.isEmpty {
                            Text("No matching screenshots.").foregroundStyle(Color.regentTextMuted).accessibilityIdentifier("screenshot-search-empty")
                        } else {
                            ForEach(results) { result in
                                NavigationLink {
                                    ScreenshotPreview(transport: transport, device: mac.id, searchID: search.id, result: result)
                                        .navigationTransition(.zoom(sourceID: result.id, in: screenshotZoom))
                                } label: { Label { Text(verbatim: result.name) } icon: { Image(systemName: "photo") } }
                                    .matchedTransitionSource(id: result.id, in: screenshotZoom)
                                    .accessibilityIdentifier("screenshot-search-result-" + result.id)
                            }
                        }
                    }
                case let .failed(message): RegentSection { Text(message) }
                default: EmptyView()
                }
            }
        }
        .regentGroupedList(.plain).scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Refresh approved folders", systemImage: "arrow.clockwise") { reload = UUID() }.accessibilityIdentifier("screenshot-search-refresh") }
        }
        .task(id: reload) { await loadFolders() }
        .task(id: phase.pending?.id) {
            guard let search = phase.pending else { return }
            do {
                let results = try await transport.searchScreenshots(search, on: mac.id)
                if !Task.isCancelled && phase.pending == search && folderID == search.folderID && terms == search.query { phase = .ready(search, results) }
            } catch {
                if !Task.isCancelled && phase.pending == search && folderID == search.folderID && terms == search.query { phase = .failed(error.localizedDescription) }
            }
        }
        .onChange(of: query) { phase = .idle }
        .onChange(of: folderID) { _, next in
            if !next.isEmpty { lastSelectedFolderID = next }
            phase = .idle
        }
    }

    private func startSearch() { guard canSearch else { return }; editingQuery = false; phase = .searching(CloakScreenshotSearch(id: UUID(), folderID: folderID, query: terms)) }

    private func loadFolders() async {
        let previous = folderID.isEmpty ? lastSelectedFolderID : folderID
        phase = .idle; folderID = ""; folders = nil; folderError = nil
        do {
            let approved = try await transport.screenshotFolders(on: mac.id); try Task.checkCancellation()
            folders = approved
            let resolved = approved.contains { $0.id == previous } ? previous : approved.first?.id ?? ""
            folderID = resolved
            if !resolved.isEmpty { lastSelectedFolderID = resolved }
        } catch { if !Task.isCancelled { folderError = error.localizedDescription } }
    }
}

private struct ScreenshotPreview: View {
    let transport: CloakCompanionTransport; let device: UUID; let searchID: UUID; let result: CloakScreenshotResult
    @Environment(\.dismiss) private var dismiss; @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?; @State private var error: String?
    @State private var committedScale: CGFloat = 1.0; @State private var pinchScale: CGFloat = 1.0; @State private var dismissDragY: CGFloat = 0

    private var activeScale: CGFloat {
        let raw = committedScale * pinchScale
        return raw < 1.0 ? 1.0 - (1.0 - raw) * 0.25 : (raw > 4.0 ? 4.0 + (raw - 4.0) * 0.2 : raw)
    }

    var body: some View {
        Group {
            if let image {
                let progress = min(max(Double(abs(dismissDragY)) / 240.0, 0), 1)
                Image(uiImage: image).resizable().scaledToFit().scaleEffect(activeScale)
                    .offset(y: (committedScale <= 1.01 && !reduceMotion) ? dismissDragY : 0).opacity(1.0 - progress * RegentOpacity.disabledControl)
                    .gesture(MagnifyGesture().onChanged {
                        if dismissDragY != 0 { dismissDragY = 0 }
                        pinchScale = $0.magnification
                    }.onEnded { v in
                        withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { committedScale = min(max(committedScale * v.magnification, 1.0), 4.0); pinchScale = 1.0 }
                    })
                    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { v in
                        guard committedScale <= 1.01, abs(v.translation.height) > abs(v.translation.width) else { return }
                        let raw = v.translation.height, limit: CGFloat = 160
                        dismissDragY = abs(raw) > limit ? (raw >= 0 ? 1 : -1) * (limit + (abs(raw) - limit) * 0.35) : raw
                    }.onEnded { v in
                        guard committedScale <= 1.01 else { return }
                        if abs(dismissDragY) > 110 || abs(v.predictedEndTranslation.height) > 260 { RegentHapticEngine.shared.playPrivacyToggle(); dismiss() }
                        else { withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) { dismissDragY = 0 } }
                    })
                    .onTapGesture(count: 2) {
                        RegentHapticEngine.shared.playPrivacyToggle()
                        withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { committedScale = committedScale > 1.05 ? 1.0 : 2.5; pinchScale = 1.0; dismissDragY = 0 }
                    }
                    .accessibilityLabel(Text(verbatim: result.name)).accessibilityHint("Double-tap or pinch to zoom. Swipe down to close.").accessibilityIdentifier("screenshot-search-image")
            } else if let error { Text(error).padding() } else { ProgressView("Opening screenshot…") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).regentBackdrop(.plain).navigationTitle(Text(verbatim: result.name)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .screenshots) }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("screenshot-search-close") }
        }
        .task {
            do {
                let data = try await transport.screenshotImage(result, searchID: searchID, on: device); try Task.checkCancellation()
                let decoded = try await Self.decodeScreenshotOffMain(data); try Task.checkCancellation(); image = decoded
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    @concurrent
    private static func decodeScreenshotOffMain(_ data: Data) async throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, [UTType.jpeg.identifier, UTType.png.identifier].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...1600).contains(w), (1...1600).contains(h), let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CloakCompanionTransportError.serverError(0, "Cloak couldn’t open this image. Search again.")
        }
        let img = UIImage(cgImage: cgImage)
        return img.preparingForDisplay() ?? img
    }
}
