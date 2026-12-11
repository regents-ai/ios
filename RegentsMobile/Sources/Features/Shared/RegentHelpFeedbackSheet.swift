import PhotosUI
import RegentsCore
import SwiftUI
import UIKit

struct CapturedScreenAttachment: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
    let thumbnail: UIImage
    let isCurrentScreen: Bool
}

@MainActor
enum RegentScreenSnapshot {
    static func captureActiveWindow() -> (image: UIImage, pngData: Data)? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first,
              window.bounds.width > 1, window.bounds.height > 1 else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(window.screen.scale, 2.0)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let pngData = image.pngData() else { return nil }
        return (image, pngData)
    }
}

/// Compact circular `?` button placed near the top-left of every screen.
/// Captures an optional snapshot of the current view before opening the contextual
/// Help & Direct Feedback sheet (nothing is attached or transmitted without explicit user action).
struct RegentHelpButton: View {
    let topic: RegentHelpTopic
    @Environment(\.regentChapter) private var chapter
    @State private var showingHelp = false
    @State private var capturedScreen: (image: UIImage, pngData: Data)?

    var body: some View {
        Button {
            RegentHapticEngine.shared.playPrivacyToggle()
            capturedScreen = RegentScreenSnapshot.captureActiveWindow()
            showingHelp = true
        } label: {
            Image(systemName: "questionmark")
                .font(.regentIconMicroBold)
                .foregroundStyle(Color.regentChrome)
                .frame(width: 24, height: 24)
                .background(Color.regentSurface, in: Circle())
                .overlay(Circle().stroke(Color.regentBorder, lineWidth: RegentSpacing.hairline))
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityLabel("\(topic.shortTitle) help and feedback")
        .accessibilityHint("Opens help for this screen and lets you send direct feedback with an optional screenshot.")
        .regentFastSheet(isPresented: $showingHelp, onDismiss: { capturedScreen = nil }) {
            RegentHelpFeedbackSheet(topic: topic, initialScreenCapture: capturedScreen)
                .environment(\.regentChapter, chapter)
        }
    }
}

struct RegentHelpFeedbackSheet: View {
    let topic: RegentHelpTopic
    let initialScreenCapture: (image: UIImage, pngData: Data)?

    @Environment(AppModel.self) private var model
    @Environment(RegentPreferences.self) private var preferences
    @Environment(NavigationRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.regentChapter) private var chapter

    @State private var feedbackText = ""
    @State private var attachments: [CapturedScreenAttachment] = []
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isImportingPhoto = false
    @State private var isSending = false
    @State private var sendError: String?
    @State private var detectedSecretKinds: [String] = []
    @State private var sentReceipt: RegentFeedbackReceipt?
    @State private var copiedFeedback = false

    private static var appVersionString: String {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
        let build = (info?["CFBundleVersion"] as? String) ?? "29"
        return "\(short) (\(build))"
    }

    private var trimmedMessage: String {
        feedbackText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasCurrentScreenAttached: Bool {
        attachments.contains(where: \.isCurrentScreen)
    }

    private var totalAttachmentBytes: Int {
        attachments.reduce(0) { $0 + $1.data.count }
    }

    private var canSend: Bool {
        !isSending && !isImportingPhoto && (!trimmedMessage.isEmpty || !attachments.isEmpty)
    }

    private var showsBalanceScreenshotHint: Bool {
        !preferences.hideBalances && [.wallet, .agents, .requests, .work, .connectedVaults, .activity].contains(topic)
    }

    var body: some View {
        NavigationStack {
            List {
                helpOverviewSection
                feedbackComposerSection
                linksSection
            }
            .listStyle(.plain)
            .regentGroupedList(.plain)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(topic.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(isSending)
                }
            }
        }
        .interactiveDismissDisabled(isSending)
        .onChange(of: feedbackText) { _, _ in
            copiedFeedback = false
            detectedSecretKinds = []
            sendError = nil
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            Task { await importPhoto(newItem) }
        }
        .regentSheet(detents: [.large])
    }

    // MARK: - Section 1: Contextual Screen Help

    private var helpOverviewSection: some View {
        RegentSection("About \(topic.shortTitle)") {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text(topic.subtitle)
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentProse)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(topic.tips) { tip in
                    HStack(alignment: .top, spacing: RegentSpacing.sm) {
                        Image(systemName: tip.symbol)
                            .font(.regentIconSmallMedium)
                            .foregroundStyle(chapter.key)
                            .frame(width: 28, height: 28)
                            .background(Color.regentTintFill(chapter.key), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text(tip.title)
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(tip.detail)
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentTextMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, RegentSpacing.xxxs)
                }

                HStack(alignment: .top, spacing: RegentSpacing.xs) {
                    Image(systemName: "airplane")
                        .font(.regentIconSmallBold)
                        .foregroundStyle(Color.regentSuccess)
                        .padding(.top, RegentSpacing.xxxs)
                    Text(topic.offlineNote)
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(RegentSpacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
            }
            .padding(.vertical, RegentSpacing.xs)
        }
        .unboxed()
    }

    // MARK: - Section 2: Direct Feedback + Optional Screenshot

    private var feedbackComposerSection: some View {
        RegentSection("Send Feedback to Regents") {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text("Message the Regents team directly about \(topic.shortTitle). Nothing leaves your iPhone until you tap Send — EXIF metadata and detected secrets are stripped.")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)

                if !model.networkMonitor.posture.isOnline {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "wifi.slash").font(.regentIconSmallBold).foregroundStyle(Color.regentWarning)
                        Text("You’re offline. Copy your message or reconnect to send directly.")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentWarning)
                    }
                } else if preferences.allowedConnections == .localOnly {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "lock.shield").font(.regentIconSmallBold).foregroundStyle(Color.regentWarning)
                        Text("Direct send is paused in Local-Only mode. Copy your message or allow connections in Settings.")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentWarning)
                    }
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $feedbackText)
                        .disabled(isSending)
                        .font(.regentBody(15, relativeTo: .body))
                        .foregroundStyle(Color.regentProse)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 96, maxHeight: 150)
                        .padding(RegentSpacing.xs)
                        .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
                                .stroke(Color.regentBorder, lineWidth: RegentSpacing.hairline)
                        )
                        .accessibilityLabel("Feedback message")

                    if feedbackText.isEmpty {
                        Text("Share feedback, report a bug, or suggest an improvement…")
                            .font(.regentBody(15, relativeTo: .body))
                            .foregroundStyle(Color.regentTextMuted)
                            .padding(.horizontal, RegentSpacing.sm)
                            .padding(.vertical, RegentSpacing.sm)
                            .allowsHitTesting(false)
                    }
                }

                screenshotControlsRow

                if !attachments.isEmpty {
                    attachmentThumbnailStrip
                }

                if showsBalanceScreenshotHint && hasCurrentScreenAttached {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "eye").font(.regentIconSmall).foregroundStyle(Color.regentWarning)
                        Text("Your current screen capture includes visible balances. Remove it if you prefer not to share them.")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let sendError {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        HStack(alignment: .top, spacing: RegentSpacing.xs) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.regentIconSmall)
                                .foregroundStyle(Color.regentWarning)
                            Text(sendError)
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentWarning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !detectedSecretKinds.isEmpty {
                            Button("Scrub Detected Secrets") { scrubSecrets() }
                                .buttonStyle(RegentSecondaryButtonStyle())
                        }
                    }
                }

                if let receipt = sentReceipt {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.regentIconMedium)
                            .foregroundStyle(Color.regentSuccess)
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text("Feedback sent (\(receipt.id))")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentSuccess)
                            Text(receipt.attachmentCount > 0
                                 ? "Received with \(receipt.attachmentCount) sanitized image\(receipt.attachmentCount == 1 ? "" : "s")."
                                 : "Received by the Regents team.")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    }
                    .padding(RegentSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.regentTintFill(Color.regentSuccess), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }

                HStack(spacing: RegentSpacing.sm) {
                    Button {
                        UIPasteboard.general.string = trimmedMessage
                        copiedFeedback = true
                        router.showToast("Copied feedback message.")
                    } label: {
                        Label(copiedFeedback ? "Copied" : "Copy", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                    .disabled(trimmedMessage.isEmpty)

                    Button {
                        guard !isSending else { return }
                        Task { await submitFeedback() }
                    } label: {
                        if isSending {
                            HStack(spacing: RegentSpacing.xs) {
                                ProgressView().tint(Color.regentOnAccent)
                                Text("Sending…")
                            }
                        } else {
                            Label("Send", systemImage: "paperplane.fill")
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(!canSend || !model.networkMonitor.posture.isOnline || preferences.allowedConnections == .localOnly)
                }
            }
            .padding(.vertical, RegentSpacing.xs)
        }
        .unboxed()
    }

    private var screenshotControlsRow: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xs) {
                if initialScreenCapture != nil {
                    Button {
                        toggleCurrentScreenAttachment()
                    } label: {
                        Label(
                            hasCurrentScreenAttached ? "Screen Attached" : "Attach Screen",
                            systemImage: hasCurrentScreenAttached ? "checkmark.circle.fill" : "iphone.gen3"
                        )
                        .font(.regentMedium(12, relativeTo: .caption))
                        .foregroundStyle(hasCurrentScreenAttached ? Color.regentSuccess : Color.regentChrome)
                        .padding(.horizontal, RegentSpacing.sm)
                        .padding(.vertical, RegentSpacing.xs)
                        .background(
                            hasCurrentScreenAttached ? Color.regentTintFill(Color.regentSuccess) : Color.regentSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(isSending || isImportingPhoto || (!hasCurrentScreenAttached && attachments.count >= RegentFeedbackSubmitter.maxDirectImages))
                }

                let photoTitle = isImportingPhoto ? "Adding…" : "Add Photo"
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label(photoTitle, systemImage: "photo.badge.plus")
                        .font(.regentMedium(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentChrome)
                        .padding(.horizontal, RegentSpacing.sm)
                        .padding(.vertical, RegentSpacing.xs)
                        .background(Color.regentSurface, in: Capsule())
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .disabled(isSending || isImportingPhoto || attachments.count >= RegentFeedbackSubmitter.maxDirectImages)

                Spacer(minLength: 0)

                if !attachments.isEmpty {
                    Text("\(ByteFormatters.formatBytes(Int64(totalAttachmentBytes))) / 10 MB")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .monospacedDigit()
                        .foregroundStyle(totalAttachmentBytes > RegentFeedbackSubmitter.maxTotalImageBytes ? Color.regentError : Color.regentTextMuted)
                }
            }
        }
    }

    private var attachmentThumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.sm) {
                ForEach(attachments) { item in
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: RegentSpacing.xxxs) {
                            Image(uiImage: item.thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 72, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                                        .stroke(Color.regentBorder, lineWidth: RegentSpacing.hairline)
                                )
                            Text(item.isCurrentScreen ? "This screen" : item.name)
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                                .lineLimit(1)
                                .frame(maxWidth: 72)
                        }

                        Button {
                            guard !isSending else { return }
                            attachments.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(Color.regentChrome)
                                .background(Color.regentBg, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSending)
                        .padding(RegentSpacing.xxxs)
                        .accessibilityLabel("Remove \(item.isCurrentScreen ? "current screen screenshot" : item.name)")
                    }
                }
            }
            .padding(.vertical, RegentSpacing.xxxs)
        }
    }

    // MARK: - Section 3: Reference Links

    private var linksSection: some View {
        RegentSection("Resources") {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                if topic != .trioSetup && router.activeModal == nil {
                    Button {
                        dismiss()
                        router.present(.trioSetup)
                    } label: {
                        RegentAdaptiveRow {
                            Label("Connect Phone, Desktop & Web", systemImage: "laptopcomputer.and.iphone")
                                .font(.regentMedium(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                        } trailing: {
                            Text("3-Step Guide")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(chapter.key)
                        }
                        .padding(.vertical, RegentSpacing.xs)
                    }
                    .buttonStyle(.plain)

                    RegentDivider(tone: .rule)
                }

                Button {
                    openURL(RegentFeedbackSubmitter.docsURL)
                } label: {
                    RegentAdaptiveRow {
                        Label("iPhone Beta Guide", systemImage: "book")
                            .font(.regentMedium(14, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                    } trailing: {
                        Text("regents.sh/docs/iphone")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(.vertical, RegentSpacing.xs)
                }
                .buttonStyle(.plain)

                RegentDivider(tone: .rule)

                Button {
                    openEmailFallback()
                } label: {
                    RegentAdaptiveRow {
                        Label("Email Support", systemImage: "envelope")
                            .font(.regentMedium(14, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                    } trailing: {
                        Text(RegentFeedbackSubmitter.supportEmail)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(.vertical, RegentSpacing.xs)
                }
                .buttonStyle(.plain)

                RegentDivider(tone: .rule)

                Button {
                    openURL(RegentFeedbackSubmitter.xURL)
                } label: {
                    RegentAdaptiveRow {
                        Label("Updates on X", systemImage: "at")
                            .font(.regentMedium(14, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                    } trailing: {
                        Text("@regents_sh")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(.vertical, RegentSpacing.xs)
                }
                .buttonStyle(.plain)

                Text("Regents Mobile \(Self.appVersionString) · \(topic.activeViewTag)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .padding(.top, RegentSpacing.xs)
            }
        }
        .unboxed()
    }

    // MARK: - Actions

    private func toggleCurrentScreenAttachment() {
        sendError = nil
        if hasCurrentScreenAttached {
            attachments.removeAll(where: \.isCurrentScreen)
            return
        }
        guard let capture = initialScreenCapture,
              attachments.count < RegentFeedbackSubmitter.maxDirectImages else { return }
        let name = "regents-\(topic.rawValue)-screen.png"
        attachments.insert(
            CapturedScreenAttachment(name: name, data: capture.pngData, thumbnail: capture.image, isCurrentScreen: true),
            at: 0
        )
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        guard !isSending, !isImportingPhoto else { return }
        guard attachments.count < RegentFeedbackSubmitter.maxDirectImages else {
            sendError = RegentFeedbackError.tooManyImages(max: RegentFeedbackSubmitter.maxDirectImages).localizedDescription
            return
        }
        isImportingPhoto = true
        defer { isImportingPhoto = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                sendError = "Could not load the selected photo."
                return
            }
            guard attachments.count < RegentFeedbackSubmitter.maxDirectImages else {
                sendError = RegentFeedbackError.tooManyImages(max: RegentFeedbackSubmitter.maxDirectImages).localizedDescription
                return
            }
            let filename = "photo-\(attachments.count + 1).jpg"
            attachments.append(
                CapturedScreenAttachment(name: filename, data: data, thumbnail: image, isCurrentScreen: false)
            )
            sendError = nil
        } catch {
            sendError = "Could not read selected photo: \(error.localizedDescription)"
        }
    }

    private func scrubSecrets() {
        let (scrubbed, count) = SecretTripwire.scrub(feedbackText)
        feedbackText = scrubbed
        detectedSecretKinds = []
        sendError = nil
        if count > 0 {
            router.showToast("Scrubbed \(count) secret\(count == 1 ? "" : "s"). Review and tap Send.")
        }
    }

    private func submitFeedback() async {
        guard !isSending else { return }
        sendError = nil
        detectedSecretKinds = []
        sentReceipt = nil
        isSending = true
        defer { isSending = false }

        let kind: RegentFeedbackKind = if trimmedMessage.isEmpty && !attachments.isEmpty {
            .screenshot
        } else if hasCurrentScreenAttached {
            .bugReport
        } else {
            .feedback
        }

        let payloads = attachments.map {
            RegentFeedbackAttachment(filename: $0.name, data: $0.data, isCurrentScreen: $0.isCurrentScreen)
        }
        let submission = RegentFeedbackSubmission(
            kind: kind,
            message: feedbackText,
            appVersion: Self.appVersionString,
            activeView: topic.activeViewTag,
            attachments: payloads
        )
        let allowed = preferences.allowedConnections
        let posture = model.networkMonitor.posture

        do {
            let receipt = try await Self.submitOffMain(submission, allowedConnections: allowed, posture: posture)
            sentReceipt = receipt
            feedbackText = ""
            attachments = []
            RegentHapticEngine.shared.playTransactionConfirmed()
            router.showToast("Feedback sent (\(receipt.id)).")
        } catch let err {
            if case .secretsDetected(let kinds) = err {
                detectedSecretKinds = kinds
            }
            sendError = err.localizedDescription
        }
    }

    @concurrent private static func submitOffMain(
        _ submission: RegentFeedbackSubmission,
        allowedConnections: AllowedConnectionsPolicy,
        posture: RegentNetworkPosture
    ) async throws(RegentFeedbackError) -> RegentFeedbackReceipt {
        try await RegentFeedbackSubmitter.submit(
            submission,
            allowedConnections: allowedConnections,
            networkPosture: posture
        )
    }

    private func openEmailFallback() {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = RegentFeedbackSubmitter.supportEmail
        var items = [URLQueryItem(name: "subject", value: "Regents Mobile \(Self.appVersionString) — \(topic.shortTitle)")]
        if !trimmedMessage.isEmpty {
            items.append(URLQueryItem(name: "body", value: trimmedMessage))
        }
        comps.queryItems = items
        if let url = comps.url {
            openURL(url)
        }
    }
}
