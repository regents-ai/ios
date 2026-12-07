import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ScreenshotSearchView: View {
    let model: AppModel
    @State private var showingPairing = false

    var body: some View {
        Group {
            if let connection = model.cloakPeer.connection, connection.confirmed {
                PairedScreenshotSearch(peer: model.cloakPeer, connection: connection)
                    .id(connection.id)
            } else {
                List {
                    RegentSection("Your Mac") {
                        if let connection = model.cloakPeer.connection {
                            Label(connection.name, systemImage: "laptopcomputer")
                            Text("Approve this iPhone in Cloak on your Mac.")
                        } else {
                            Text("Pair with Cloak to search a screenshot folder on your Mac.")
                        }
                        Button(model.cloakPeer.connection == nil ? "Pair your Mac" : "Check pairing") {
                            showingPairing = true
                        }
                        .accessibilityIdentifier("screenshot-search-pair")
                    }
                }
                .regentGroupedList(.plain)
            }
        }
        .navigationTitle("Find screenshots")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingPairing) { CloakHandoffSheet(model: model) }
    }
}

private struct PairedScreenshotSearch: View {
    let peer: CloakPeer
    let connection: CloakPeer.Connection
    @FocusState private var editingQuery: Bool
    @State private var folders: [CloakScreenshotFolder]?
    @State private var folderID = ""
    @State private var folderError: String?
    @State private var reload = UUID()
    @State private var query = ""
    @State private var phase: SearchPhase = .idle
    @State private var preview: CloakScreenshotResult?

    private enum SearchPhase {
        case idle
        case searching(CloakScreenshotSearch)
        case ready(CloakScreenshotSearch, [CloakScreenshotResult])
        case failed(String)

        var pending: CloakScreenshotSearch? {
            if case let .searching(search) = self { return search }
            return nil
        }
    }

    private var terms: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSearch: Bool {
        !folderID.isEmpty && !terms.isEmpty && terms.utf8.count <= 256 && phase.pending == nil
    }

    var body: some View {
        List {
            RegentSection {
                LabeledContent("Mac", value: connection.name)
                    .accessibilityIdentifier("screenshot-search-device")
                if let folderError {
                    Text(folderError)
                    Button("Try again") { reload = UUID() }
                } else if let folders {
                    if folders.isEmpty {
                        Text("Choose a screenshot folder in Cloak on your Mac, then refresh.")
                            .accessibilityIdentifier("screenshot-search-no-folders")
                    } else {
                        Picker("Folder", selection: $folderID) {
                            ForEach(folders) { folder in Text(verbatim: folder.name).tag(folder.id) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("screenshot-search-folder")
                    }
                } else {
                    ProgressView("Loading approved folders…")
                }
            }

            if !folderID.isEmpty {
                RegentSection {
                    TextField("Describe a screenshot", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingQuery)
                        .submitLabel(.search)
                        .onSubmit(startSearch)
                        .accessibilityIdentifier("screenshot-search-query")
                    if terms.utf8.count > 256 {
                        Text("Use a shorter search.").foregroundStyle(Color.regentTextMuted)
                    }
                    if phase.pending == nil {
                        Button("Search", systemImage: "magnifyingglass", action: startSearch)
                            .disabled(!canSearch)
                            .accessibilityIdentifier("screenshot-search-submit")
                    } else {
                        HStack {
                            ProgressView()
                            Text("Searching on your Mac…")
                        }
                        Button("Stop search") { phase = .idle }
                            .accessibilityIdentifier("screenshot-search-cancel")
                    }
                }

                switch phase {
                case let .ready(_, results):
                    RegentSection("Results") {
                        if results.isEmpty {
                            Text("No matching screenshots.")
                                .foregroundStyle(Color.regentTextMuted)
                                .accessibilityIdentifier("screenshot-search-empty")
                        } else {
                            ForEach(results) { result in
                                Button {
                                    preview = result
                                } label: {
                                    Label {
                                        Text(verbatim: result.name)
                                    } icon: {
                                        Image(systemName: "photo")
                                    }
                                }
                                .accessibilityIdentifier("screenshot-search-result-" + result.id)
                            }
                        }
                    }
                case let .failed(message):
                    RegentSection { Text(message) }
                default:
                    EmptyView()
                }
            }
        }
        .regentGroupedList(.plain)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh approved folders", systemImage: "arrow.clockwise") { reload = UUID() }
                    .accessibilityIdentifier("screenshot-search-refresh")
            }
        }
        .task(id: reload) { await loadFolders() }
        .task(id: phase.pending?.id) {
            guard let search = phase.pending else { return }
            do {
                let results = try await peer.searchScreenshots(search, on: connection.id)
                if stillSearching(search) { phase = .ready(search, results) }
            } catch {
                if stillSearching(search) { phase = .failed(error.localizedDescription) }
            }
        }
        .onChange(of: query) { phase = .idle }
        .onChange(of: folderID) { phase = .idle }
        .sheet(item: $preview) { result in
            if case let .ready(search, _) = phase {
                ScreenshotPreview(peer: peer, device: connection.id, searchID: search.id, result: result)
            }
        }
    }

    private func startSearch() {
        guard canSearch else { return }
        editingQuery = false
        phase = .searching(CloakScreenshotSearch(id: UUID(), folderID: folderID, query: terms))
    }

    private func stillSearching(_ search: CloakScreenshotSearch) -> Bool {
        !Task.isCancelled && phase.pending == search && folderID == search.folderID && terms == search.query
    }

    private func loadFolders() async {
        let previous = folderID
        phase = .idle
        folderID = ""
        folders = nil
        folderError = nil
        do {
            let approved = try await peer.screenshotFolders(on: connection.id)
            try Task.checkCancellation()
            folders = approved
            folderID = approved.contains { $0.id == previous } ? previous : approved.first?.id ?? ""
        } catch {
            if !Task.isCancelled { folderError = error.localizedDescription }
        }
    }
}

private struct ScreenshotPreview: View {
    let peer: CloakPeer
    let device: UUID
    let searchID: UUID
    let result: CloakScreenshotResult
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var error: String?
    @State private var committedScale: CGFloat = 1.0
    @State private var pinchScale: CGFloat = 1.0
    @State private var dismissDragY: CGFloat = 0

    private var activeScale: CGFloat {
        let raw = committedScale * pinchScale
        if raw < 1.0 { return 1.0 - (1.0 - raw) * 0.25 }
        if raw > 4.0 { return 4.0 + (raw - 4.0) * 0.2 }
        return raw
    }

    private var dismissProgress: Double {
        min(max(Double(abs(dismissDragY)) / 240.0, 0), 1)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(activeScale)
                        .offset(y: (committedScale <= 1.01 && !reduceMotion) ? dismissDragY : 0)
                        .opacity(1.0 - dismissProgress * RegentOpacity.disabledControl)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    pinchScale = value.magnification
                                }
                                .onEnded { value in
                                    let clamped = min(max(committedScale * value.magnification, 1.0), 4.0)
                                    withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                                        committedScale = clamped
                                        pinchScale = 1.0
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { value in
                                    guard committedScale <= 1.01, abs(value.translation.height) > abs(value.translation.width) else { return }
                                    let raw = value.translation.height
                                    let limit: CGFloat = 160
                                    if abs(raw) > limit {
                                        let excess = abs(raw) - limit
                                        dismissDragY = (raw >= 0 ? 1 : -1) * (limit + excess * 0.35)
                                    } else {
                                        dismissDragY = raw
                                    }
                                }
                                .onEnded { value in
                                    guard committedScale <= 1.01 else { return }
                                    let shouldDismiss = abs(dismissDragY) > 110 || abs(value.predictedEndTranslation.height) > 260
                                    if shouldDismiss {
                                        RegentHapticEngine.shared.playPrivacyToggle()
                                        dismiss()
                                    } else {
                                        withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) {
                                            dismissDragY = 0
                                        }
                                    }
                                }
                        )
                        .onTapGesture(count: 2) {
                            RegentHapticEngine.shared.playPrivacyToggle()
                            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                                committedScale = committedScale > 1.05 ? 1.0 : 2.5
                                pinchScale = 1.0
                                dismissDragY = 0
                            }
                        }
                        .accessibilityLabel(Text(verbatim: result.name))
                        .accessibilityHint("Double-tap or pinch to zoom. Swipe down to close.")
                        .accessibilityIdentifier("screenshot-search-image")
                } else if let error {
                    Text(error).padding()
                } else {
                    ProgressView("Opening screenshot…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .regentBackdrop(.plain)
            .navigationTitle(Text(verbatim: result.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("screenshot-search-close")
                }
            }
        }
        .task {
            do {
                let data = try await peer.screenshotImage(result, searchID: searchID, on: device)
                try Task.checkCancellation()
                let decoded = try await Self.decodeScreenshotOffMain(data)
                try Task.checkCancellation()
                image = decoded
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .regentSheet()
    }

    @concurrent
    private static func decodeScreenshotOffMain(_ data: Data) async throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...1600).contains(width), (1...1600).contains(height),
              let screenshot = UIImage(data: data) else {
            throw CloakPeerError("Cloak couldn’t open this image. Search again.")
        }
        return screenshot.preparingForDisplay() ?? screenshot
    }
}
