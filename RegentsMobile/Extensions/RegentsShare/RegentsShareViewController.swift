import RegentsCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Share Extension Root View Controller

@MainActor
final class RegentsShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0xF3 / 255.0, green: 0xF0 / 255.0, blue: 0xED / 255.0, alpha: 1)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let host = UIHostingController(
            rootView: RegentsShareSheetView(
                inputItems: items,
                onCancel: { [weak self] in
                    self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
                },
                onComplete: { [weak self] inboxID in
                    self?.openHostApp(inboxID: inboxID)
                }
            )
        )
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    private func openHostApp(inboxID: UUID) {
        guard let url = URL(string: "regentsmobile://share-inbox/\(inboxID.uuidString)") else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        // Walk responder chain to UIApplication.open(_:options:completionHandler:) cleanly on iOS 18+.
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication {
                app.open(url, options: [:]) { [weak self] _ in
                    self?.extensionContext?.completeRequest(returningItems: nil)
                }
                return
            }
            responder = current.next
        }
        extensionContext?.open(url) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        }
    }
}

// MARK: - Share Composer SwiftUI View

private struct ExtractedSharePayload: Sendable {
    var sharedText: String?
    var sharedURL: String?
    var attachmentData: Data?
    var attachmentDisplayName: String?
    var attachmentExtension: String?
    var attachmentKind: RegentsSharedInboxItem.AttachmentKind?
    var rejectionMessage: String?

    var hasContent: Bool {
        attachmentData != nil
            || !(sharedURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(sharedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

private enum ShareFileReadResult: Sendable {
    case loaded(Data)
    case tooLarge
    case unreadable
}

private struct RegentsShareSheetView: View {
    private nonisolated static let maxAttachmentBytes = 25_000_000

    let inputItems: [NSExtensionItem]
    let onCancel: () -> Void
    let onComplete: (UUID) -> Void

    @State private var promptText = ""
    @State private var destination: RegentsSharedInboxItem.Destination = .chat
    @State private var payload: ExtractedSharePayload?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var canSubmit: Bool {
        guard !isLoading, !isSaving, let payload else { return false }
        return payload.hasContent || !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private let bg = Color(red: 0xF3 / 255.0, green: 0xF0 / 255.0, blue: 0xED / 255.0)
    private let surface = Color.white
    private let ink = Color(red: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x13 / 255.0)
    private let muted = Color(red: 0x5E / 255.0, green: 0x5B / 255.0, blue: 0x57 / 255.0)
    private let teal = Color(red: 0x0A / 255.0, green: 0x5F / 255.0, blue: 0x55 / 255.0)
    private let cobalt = Color(red: 0x19 / 255.0, green: 0x52 / 255.0, blue: 0x7A / 255.0)
    private let border = Color.black.opacity(0.09)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 6) {
                    Image(systemName: destination == .cloakContextPack ? "folder.badge.person.crop" : "lock.shield.fill")
                        .font(.caption.weight(.semibold))
                    Text(destination == .cloakContextPack ? "Cloak Context Pack · Local Handoff" : "Private · On-Device AI")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(teal, in: Capsule())

                Picker("Destination", selection: $destination) {
                    Text("Private Chat").tag(RegentsSharedInboxItem.Destination.chat)
                    Text("Context Pack").tag(RegentsSharedInboxItem.Destination.cloakContextPack)
                }
                .pickerStyle(.segmented)

                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().tint(cobalt)
                        Text("Preparing shared item…")
                            .font(.subheadline)
                            .foregroundStyle(muted)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(border, lineWidth: 1))
                } else if let payload {
                    VStack(alignment: .leading, spacing: 8) {
                        if let name = payload.attachmentDisplayName {
                            Label(name, systemImage: payload.attachmentKind == .image ? "photo" : "doc.text")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ink)
                                .lineLimit(2)
                        }
                        if let url = payload.sharedURL {
                            Label(url, systemImage: "link")
                                .font(.caption.monospaced())
                                .foregroundStyle(cobalt)
                                .lineLimit(2)
                        }
                        if let text = payload.sharedText, !text.isEmpty {
                            Text(text)
                                .font(.footnote)
                                .foregroundStyle(muted)
                                .lineLimit(4)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(border, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Instruction (optional)")
                        .font(.caption.monospaced())
                        .foregroundStyle(muted)
                    TextField("Summarize privately, extract key facts…", text: $promptText, axis: .vertical)
                        .lineLimit(2...5)
                        .font(.body)
                        .foregroundStyle(ink)
                        .padding(12)
                        .background(surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(border, lineWidth: 1))
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color(red: 0xA6 / 255.0, green: 0x26 / 255.0, blue: 0x48 / 255.0))
                }

                Spacer()

                Button {
                    saveAndOpen()
                } label: {
                    HStack(spacing: 8) {
                        if isSaving {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "arrow.up.forward.app.fill")
                            Text("Open in Regents")
                                .font(.headline.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(canSubmit ? ink : ink.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .disabled(!canSubmit)
            }
            .padding(18)
            .background(bg.ignoresSafeArea())
            .navigationTitle("Send to Regents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .foregroundStyle(ink)
                }
            }
        }
        .preferredColorScheme(.light)
        .task {
            let extracted = await Self.extract(from: inputItems)
            payload = extracted
            if let rejection = extracted.rejectionMessage {
                errorMessage = rejection
            } else if !extracted.hasContent {
                errorMessage = "This shared item isn't supported yet. Share text, a link, a PDF, or an image under 25 MB, or type an instruction below."
            }
            isLoading = false
        }
    }

    private func saveAndOpen() {
        guard let payload, canSubmit, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let id = UUID()
        let prompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)

        var writtenAttachmentURL: URL?
        do {
            var storedFilename: String?
            if let data = payload.attachmentData {
                let ext = payload.attachmentExtension ?? "dat"
                let filename = "\(id.uuidString).\(ext)"
                guard let dest = RegentsSharedInboxItem.attachmentURL(filename: filename) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try data.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                writtenAttachmentURL = dest
                storedFilename = filename
            }
            let item = RegentsSharedInboxItem(
                id: id,
                createdAt: Date(),
                promptText: prompt,
                sharedText: payload.sharedText,
                sharedURL: payload.sharedURL,
                attachmentFilename: storedFilename,
                attachmentDisplayName: payload.attachmentDisplayName,
                attachmentKind: payload.attachmentKind,
                destination: destination
            )
            try RegentsSharedInboxItem.save(item)
            onComplete(id)
        } catch {
            if let writtenAttachmentURL {
                try? FileManager.default.removeItem(at: writtenAttachmentURL)
            }
            errorMessage = "Could not hand off to Regents: \(error.localizedDescription)"
            isSaving = false
        }
    }

    private nonisolated static func readBoundedFile(at url: URL) -> ShareFileReadResult {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxAttachmentBytes {
            return .tooLarge
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .unreadable
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxAttachmentBytes + 1) else {
            return .unreadable
        }
        if data.count > maxAttachmentBytes {
            return .tooLarge
        }
        return .loaded(data)
    }

    private static func extract(from items: [NSExtensionItem]) async -> ExtractedSharePayload {
        var result = ExtractedSharePayload()
        let providers = items.flatMap { $0.attachments ?? [] }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier),
               result.attachmentData == nil
            {
                switch await loadFileBytes(from: provider, typeIdentifier: UTType.pdf.identifier, fallbackExt: "pdf") {
                case .loaded(let data, let name, let ext):
                    result.attachmentData = data
                    result.attachmentDisplayName = name
                    result.attachmentExtension = ext
                    result.attachmentKind = .pdf
                    continue
                case .tooLarge:
                    result.rejectionMessage = "This PDF exceeds the 25 MB Share Extension limit."
                    continue
                case .unavailable:
                    break
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               result.attachmentData == nil
            {
                switch await loadImageBytes(from: provider) {
                case .loaded(let data, let name, let ext):
                    result.attachmentData = data
                    result.attachmentDisplayName = name
                    result.attachmentExtension = ext
                    result.attachmentKind = .image
                    continue
                case .tooLarge:
                    result.rejectionMessage = "This image exceeds the 25 MB Share Extension limit."
                    continue
                case .unavailable:
                    break
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               result.sharedURL == nil,
               let url = await loadURL(from: provider)
            {
                if url.isFileURL {
                    if result.attachmentData == nil {
                        let readResult = await Task.detached(priority: .userInitiated) {
                            Self.readBoundedFile(at: url)
                        }.value
                        switch readResult {
                        case .loaded(let data):
                            result.attachmentData = data
                            result.attachmentDisplayName = url.lastPathComponent
                            result.attachmentExtension = url.pathExtension.isEmpty ? "txt" : url.pathExtension
                            result.attachmentKind = url.pathExtension.lowercased() == "pdf" ? .pdf : .file
                        case .tooLarge:
                            result.rejectionMessage = "Files over 25 MB can't be shared directly into Regents."
                        case .unreadable:
                            result.rejectionMessage = "Could not read the shared file."
                        }
                    }
                } else {
                    result.sharedURL = url.absoluteString
                }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               result.sharedText == nil,
               let text = await loadText(from: provider)
            {
                result.sharedText = text
            }
        }

        if result.sharedText == nil,
           let fallback = items.compactMap({ $0.attributedContentText?.string }).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        {
            result.sharedText = fallback
        }
        return result
    }

    private enum LoadedAttachmentResult: Sendable {
        case loaded(data: Data, name: String, ext: String)
        case tooLarge
        case unavailable
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let text = item as? String {
                    continuation.resume(returning: text)
                } else if let attributed = item as? NSAttributedString {
                    continuation.resume(returning: attributed.string)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let string = item as? String, let url = URL(string: string) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadFileBytes(
        from provider: NSItemProvider,
        typeIdentifier: String,
        fallbackExt: String
    ) async -> LoadedAttachmentResult {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                switch Self.readBoundedFile(at: url) {
                case .loaded(let data):
                    let ext = url.pathExtension.isEmpty ? fallbackExt : url.pathExtension
                    continuation.resume(returning: .loaded(data: data, name: url.lastPathComponent, ext: ext))
                case .tooLarge:
                    continuation.resume(returning: .tooLarge)
                case .unreadable:
                    continuation.resume(returning: .unavailable)
                }
            }
        }
    }

    private static func loadImageBytes(from provider: NSItemProvider) async -> LoadedAttachmentResult {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    switch Self.readBoundedFile(at: url) {
                    case .loaded(let data):
                        let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                        continuation.resume(returning: .loaded(data: data, name: url.lastPathComponent, ext: ext))
                    case .tooLarge:
                        continuation.resume(returning: .tooLarge)
                    case .unreadable:
                        continuation.resume(returning: .unavailable)
                    }
                } else if let image = item as? UIImage, let data = image.jpegData(compressionQuality: 0.88) {
                    if data.count > maxAttachmentBytes {
                        continuation.resume(returning: .tooLarge)
                    } else {
                        continuation.resume(returning: .loaded(data: data, name: "Shared Image.jpg", ext: "jpg"))
                    }
                } else if let data = item as? Data {
                    if data.count > maxAttachmentBytes {
                        continuation.resume(returning: .tooLarge)
                    } else {
                        continuation.resume(returning: .loaded(data: data, name: "Shared Image.jpg", ext: "jpg"))
                    }
                } else {
                    continuation.resume(returning: .unavailable)
                }
            }
        }
    }
}
