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
}

private struct RegentsShareSheetView: View {
    let inputItems: [NSExtensionItem]
    let onCancel: () -> Void
    let onComplete: (UUID) -> Void

    @State private var promptText = ""
    @State private var payload: ExtractedSharePayload?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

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
                    Image(systemName: "lock.shield.fill")
                        .font(.caption.weight(.semibold))
                    Text("Private · On-Device Inkling")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(teal, in: Capsule())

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
                    .background(ink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .disabled(isLoading || isSaving || payload == nil)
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
            payload = await Self.extract(from: inputItems)
            isLoading = false
        }
    }

    private func saveAndOpen() {
        guard let payload, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let id = UUID()
        let prompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            var storedFilename: String?
            if let data = payload.attachmentData {
                let ext = payload.attachmentExtension ?? "dat"
                let filename = "\(id.uuidString).\(ext)"
                guard let dest = RegentsSharedInboxItem.attachmentURL(filename: filename) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try data.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
                attachmentKind: payload.attachmentKind
            )
            try RegentsSharedInboxItem.save(item)
            onComplete(id)
        } catch {
            errorMessage = "Could not hand off to Regents: \(error.localizedDescription)"
            isSaving = false
        }
    }

    private static func extract(from items: [NSExtensionItem]) async -> ExtractedSharePayload {
        var result = ExtractedSharePayload()
        let providers = items.flatMap { $0.attachments ?? [] }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier),
               result.attachmentData == nil,
               let loaded = await loadFileBytes(from: provider, typeIdentifier: UTType.pdf.identifier, fallbackExt: "pdf")
            {
                result.attachmentData = loaded.data
                result.attachmentDisplayName = loaded.name
                result.attachmentExtension = loaded.ext
                result.attachmentKind = .pdf
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               result.attachmentData == nil,
               let loaded = await loadImageBytes(from: provider)
            {
                result.attachmentData = loaded.data
                result.attachmentDisplayName = loaded.name
                result.attachmentExtension = loaded.ext
                result.attachmentKind = .image
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               result.sharedURL == nil,
               let url = await loadURL(from: provider)
            {
                if url.isFileURL {
                    if result.attachmentData == nil, let data = try? Data(contentsOf: url), data.count <= 25_000_000 {
                        result.attachmentData = data
                        result.attachmentDisplayName = url.lastPathComponent
                        result.attachmentExtension = url.pathExtension.isEmpty ? "txt" : url.pathExtension
                        result.attachmentKind = url.pathExtension.lowercased() == "pdf" ? .pdf : .file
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
    ) async -> (data: Data, name: String, ext: String)? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url, let data = try? Data(contentsOf: url), data.count <= 25_000_000 else {
                    continuation.resume(returning: nil)
                    return
                }
                let ext = url.pathExtension.isEmpty ? fallbackExt : url.pathExtension
                continuation.resume(returning: (data, url.lastPathComponent, ext))
            }
        }
    }

    private static func loadImageBytes(from provider: NSItemProvider) async -> (data: Data, name: String, ext: String)? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                if let url = item as? URL, let data = try? Data(contentsOf: url), data.count <= 25_000_000 {
                    let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                    continuation.resume(returning: (data, url.lastPathComponent, ext))
                } else if let image = item as? UIImage, let data = image.jpegData(compressionQuality: 0.88) {
                    continuation.resume(returning: (data, "Shared Image.jpg", "jpg"))
                } else if let data = item as? Data, data.count <= 25_000_000 {
                    continuation.resume(returning: (data, "Shared Image.jpg", "jpg"))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
