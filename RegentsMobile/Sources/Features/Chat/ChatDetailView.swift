import PhotosUI
import RegentsCore
import RegentsInkling
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatDetailView: View {
    @Bindable var model: AppModel
    let thread: ChatThread
    let openModelPicker: () -> Void
    let openControlDeck: () -> Void
    let openInspector: () -> Void

    @State private var draftText = ""
    @State private var draftAttachments: [LocalAttachment] = []
    @State private var showingFileImporter = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isExtractingAttachment = false
    @State private var inspectedReceipt: SentCloudReceipt?
    @State private var editingMessage: ChatMessage?
    @State private var editDraftText = ""
    @FocusState private var composerFocused: Bool

    private var isLocalRoute: Bool {
        !thread.route.privacyBoundary.leavesDevice
    }

    private var needsModelDownload: Bool {
        guard case .onDeviceInkling = thread.route else { return false }
        return model.hardwareStatus.canRunOnDevice && !model.modelInstallState.isInstalled
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: Honest Cloak Privacy Boundary + live engine chip + Regents Tools toggle
            HStack(spacing: 8) {
                PrivacyBoundaryPill(boundary: thread.route.privacyBoundary)

                if isLocalRoute {
                    Button(action: openControlDeck) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(model.engineSnapshot.phase == .ready || model.engineSnapshot.phase == .generating
                                      ? Color.regentSuccess
                                      : Color.regentTextMuted)
                                .frame(width: 6, height: 6)
                            Text(String(format: "%.1f GB", model.engineSnapshot.footprintCurrentGB))
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.regentSurface)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.regentBorder.opacity(0.6), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Control Deck for RAM and engine status")
                }

                Spacer(minLength: 4)

                Toggle(isOn: Binding(
                    get: { thread.toolsEnabled },
                    set: { model.setToolsEnabled($0, for: thread.id) }
                )) {
                    Label("Tools", systemImage: "wrench.and.screwdriver")
                        .font(.regentMono(11, relativeTo: .caption2))
                }
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(thread.toolsEnabled ? Color.regentAccent : Color.regentTextMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.regentBg)
            .overlay(alignment: .bottom) {
                Divider().overlay(Color.regentBorder.opacity(0.45))
            }

            if needsModelDownload {
                OnDeviceDownloadBanner(
                    model: model,
                    openControlDeck: openControlDeck
                )
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }

            // Message transcript
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if thread.messages.isEmpty {
                            EmptyChatWelcomeView(
                                thread: thread,
                                hardwareStatus: model.hardwareStatus,
                                engineSnapshot: model.engineSnapshot,
                                hasLocalMemory: !model.localMemory.isEmpty,
                                onSelectPrompt: { prompt in
                                    draftText = prompt
                                    sendDraft()
                                },
                                openControlDeck: openControlDeck,
                                openInspector: openInspector
                            )
                            .padding(.top, 18)
                        } else {
                            ForEach(thread.messages) { message in
                                ChatMessageRow(
                                    message: message,
                                    thread: thread,
                                    model: model,
                                    onInspectReceipt: { receipt in inspectedReceipt = receipt },
                                    onEditUserMessage: { msg in
                                        editingMessage = msg
                                        editDraftText = msg.text
                                    }
                                )
                                .id(message.id)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: thread.messages.count) { _, _ in
                    if let lastID = thread.messages.last?.id {
                        withAnimation(.snappy(duration: 0.2)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            // Composer & Local Attachments Strip
            composerArea
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.pdf, .plainText, .sourceCode, .json, .image],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await ingestFiles(urls) }
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            Task { await ingestPhotoItem(newItem) }
        }
        .sheet(item: $inspectedReceipt) { receipt in
            SentCloudReceiptSheet(receipt: receipt)
        }
        .sheet(item: $editingMessage) { msg in
            EditUserMessageSheet(
                initialText: editDraftText,
                onSave: { updated in
                    editingMessage = nil
                    model.editAndResendUserMessage(messageID: msg.id, newText: updated, in: thread.id)
                },
                onCancel: { editingMessage = nil }
            )
        }
    }

    private var composerArea: some View {
        VStack(spacing: 6) {
            Divider().overlay(Color.regentBorder.opacity(0.6))

            // Quick LM Studio effort bar for Inkling 2 Mini + attachment chips
            if isLocalRoute {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if case .onDeviceInkling(let activeEffort) = thread.route {
                            ForEach(ReasoningEffort.allCases) { effort in
                                Button {
                                    model.updateRoute(.onDeviceInkling(effort: effort), for: thread.id)
                                } label: {
                                    Text(effort.label)
                                        .font(.regentMono(11, relativeTo: .caption2))
                                        .foregroundStyle(activeEffort == effort ? Color.regentOnAccent : Color.regentTextMuted)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(activeEffort == effort ? Color.regentAccent : Color.regentSurface)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !thread.parameters.usesGreedyFastPath {
                            Button(action: openInspector) {
                                Text(String(format: "T=%.2f", thread.parameters.temperature))
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentAccent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.regentAccent.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if !thread.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(action: openInspector) {
                                Label("System Prompt", systemImage: "text.quote")
                                    .font(.regentMono(10, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentAccent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.regentAccent.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.top, 2)
            }

            if !draftAttachments.isEmpty || isExtractingAttachment {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if isExtractingAttachment {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Extracting locally…")
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.regentSurface)
                            .clipShape(Capsule())
                        }
                        ForEach(draftAttachments) { item in
                            HStack(spacing: 6) {
                                Image(systemName: item.kind.symbol)
                                    .font(.caption)
                                    .foregroundStyle(Color.regentAccent)
                                Text(item.name)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .lineLimit(1)
                                Button {
                                    draftAttachments.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.regentSurface)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(Color.regentBorder.opacity(0.7), lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                if isLocalRoute {
                    Menu {
                        Button {
                            showingFileImporter = true
                        } label: {
                            Label("Attach PDF / Code / Text (Local)", systemImage: "doc.badge.plus")
                        }
                        Button {
                            showingPhotoPicker = true
                        } label: {
                            Label("Scan Photo / Screenshot (On-Device OCR)", systemImage: "text.viewfinder")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Color.regentText)
                            .frame(width: 40, height: 40)
                            .background(Color.regentSurface)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(Color.regentBorder, lineWidth: 1))
                    }
                    .accessibilityLabel("Attach local file or scan photo with on-device OCR")
                }

                TextField(
                    thread.toolsEnabled
                        ? "Ask about your Base wallet, agents, or anything…"
                        : "Message \(thread.route.shortProviderName)…",
                    text: $draftText,
                    axis: .vertical
                )
                .lineLimit(1...6)
                .font(.regentBody(16))
                .foregroundStyle(Color.regentText)
                .focused($composerFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.regentSurface)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.regentBorder, lineWidth: 1)
                )

                if model.isStreaming {
                    Button {
                        model.stopStreaming()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.regentOnAccent)
                            .frame(width: 42, height: 42)
                            .background(Color.regentError)
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Stop generating")
                } else {
                    let isEmpty = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draftAttachments.isEmpty
                    Button(action: sendDraft) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.regentOnAccent)
                            .frame(width: 42, height: 42)
                            .background(Color.regentAccent.opacity(isEmpty ? 0.35 : 1))
                            .clipShape(Circle())
                    }
                    .disabled(isEmpty)
                    .accessibilityLabel("Send message")
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .background(Color.regentBg)
    }

    private func sendDraft() {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !draftAttachments.isEmpty else { return }
        let attachments = draftAttachments
        draftText = ""
        draftAttachments = []
        composerFocused = false
        model.sendUserMessage(text, attachments: attachments, in: thread.id)
    }

    private func ingestFiles(_ urls: [URL]) async {
        isExtractingAttachment = true
        defer { isExtractingAttachment = false }
        for url in urls {
            do {
                let extracted = try await LocalDocumentExtractor.extractFromFile(at: url)
                draftAttachments.append(extracted)
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    private func ingestPhotoItem(_ item: PhotosPickerItem) async {
        isExtractingAttachment = true
        defer { isExtractingAttachment = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let extracted = try await LocalDocumentExtractor.extractFromImageData(data, suggestedName: "Photo OCR")
            draftAttachments.append(extracted)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Message Row (Cloak AnswerTextView + LM Studio Per-Message Actions)

private struct ChatMessageRow: View {
    let message: ChatMessage
    let thread: ChatThread
    @Bindable var model: AppModel
    let onInspectReceipt: (SentCloudReceipt) -> Void
    let onEditUserMessage: (ChatMessage) -> Void

    @State private var showThinking = false
    @State private var showRawToolOutput = false
    @State private var copied = false

    private var priorUserPrompt: String? {
        guard let idx = thread.messages.firstIndex(where: { $0.id == message.id }) else { return nil }
        return thread.messages[..<idx].last(where: { $0.role == .user })?.text
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { item in
                            Label(item.name, systemImage: item.kind.symbol)
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentAccent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.regentSurface)
                                .clipShape(Capsule())
                        }
                    }
                }

                HStack {
                    Spacer(minLength: 44)
                    Text(message.text.isEmpty ? "(Attachment only)" : message.text)
                        .font(.regentBody(15))
                        .foregroundStyle(Color.regentOnAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.regentAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .textSelection(.enabled)
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = message.text
                            }
                            Button("Edit & Re-run", systemImage: "pencil") {
                                onEditUserMessage(message)
                            }
                            Button("Fork Chat Here", systemImage: "arrow.triangle.branch") {
                                model.forkThread(atMessageID: message.id, in: thread.id)
                            }
                        }
                }
            }

        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if let thinking = message.thinking, !thinking.isEmpty {
                    DisclosureGroup(isExpanded: $showThinking) {
                        Text(thinking)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                            .textSelection(.enabled)
                    } label: {
                        Label("Reasoning", systemImage: "brain")
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(10)
                    .background(Color.regentSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.regentBorder.opacity(0.6), lineWidth: 1)
                    )
                }

                if !message.text.isEmpty {
                    AnswerTextView(text: message.text)
                } else if message.toolCalls.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…")
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }

                if !message.text.isEmpty {
                    assistantFooterRow
                }

                if let metrics = message.metrics {
                    MetricsCaptionView(metrics: metrics)
                }
            }
            .padding(.trailing, 8)

        case .tool:
            VStack(alignment: .leading, spacing: 8) {
                if let approval = message.walletApproval {
                    ToolApprovalCard(
                        approval: approval,
                        isSignedIn: model.isSignedIn,
                        onApprove: {
                            Task { await model.approveWalletDraft(threadID: thread.id, messageID: message.id) }
                        },
                        onDismiss: {
                            model.dismissWalletDraft(threadID: thread.id, messageID: message.id)
                        },
                        onRequireSignIn: {
                            model.showingSignInSheet = true
                        }
                    )
                } else {
                    DisclosureGroup(isExpanded: $showRawToolOutput) {
                        Text(message.text)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .textSelection(.enabled)
                    } label: {
                        Label("Tool · \(message.toolName ?? "regents")", systemImage: "terminal")
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentAccent)
                    }
                    .padding(10)
                    .background(Color.regentSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.regentBorder.opacity(0.6), lineWidth: 1)
                    )
                }
            }

        case .system:
            EmptyView()
        }
    }

    private var assistantFooterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Copy
                actionPill(
                    copied ? "Copied" : "Copy",
                    symbol: copied ? "checkmark" : "doc.on.doc",
                    tint: copied ? .regentSuccess : .regentTextMuted
                ) {
                    UIPasteboard.general.string = message.text
                    copied = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1500))
                        copied = false
                    }
                }

                // Regenerate (LM Studio)
                if !model.isStreaming {
                    actionPill("Retry", symbol: "arrow.clockwise", tint: .regentTextMuted) {
                        model.regenerateAssistantMessage(messageID: message.id, in: thread.id)
                    }
                }

                // Offline Read-Aloud (Cloak LocalVoice)
                let isSpeaking = model.speechPlayer.speakingMessageID == message.id
                actionPill(
                    isSpeaking ? "Stop" : "Speak",
                    symbol: isSpeaking ? "speaker.slash.fill" : "speaker.wave.2",
                    tint: isSpeaking ? .regentAccent : .regentTextMuted
                ) {
                    model.speechPlayer.toggle(messageID: message.id, text: message.text)
                }

                // Fork Thread (LM Studio)
                actionPill("Fork", symbol: "arrow.triangle.branch", tint: .regentTextMuted) {
                    model.forkThread(atMessageID: message.id, in: thread.id)
                }

                // Cloak Immutable Cloud Receipt ("What Regents Sent")
                if let receipt = message.cloudReceipt {
                    actionPill(receipt.pillLabel, symbol: "eye", tint: .regentAccent) {
                        onInspectReceipt(receipt)
                    }
                }

                // Cloak "Try a cloud model…" linked continuation on local replies
                if !thread.route.privacyBoundary.leavesDevice,
                   model.allowedConnections.allowsRemoteAI,
                   let prompt = priorUserPrompt, !prompt.isEmpty,
                   let firstVenice = model.veniceModels.first
                {
                    actionPill("Try in Cloud…", symbol: "cloud", tint: .regentAccent) {
                        model.tryMessageInCloud(
                            promptText: prompt,
                            route: .venice(modelID: firstVenice.id, modelName: firstVenice.name, tier: firstVenice.tier)
                        )
                    }
                }
            }
        }
    }

    private func actionPill(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.caption2.weight(.medium))
                Text(title)
                    .font(.regentMono(10, relativeTo: .caption2))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.regentSurface)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.regentBorder.opacity(0.6), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct EditUserMessageSheet: View {
    @State var text: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(initialText: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: initialText)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Editing re-runs the conversation from this turn onward.")
                    .font(.regentBody(13))
                    .foregroundStyle(Color.regentTextMuted)
                TextEditor(text: $text)
                    .font(.regentBody(15))
                    .padding(10)
                    .background(Color.regentSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.regentBorder, lineWidth: 1))
                Spacer()
            }
            .padding(16)
            .background(Color.regentBg)
            .navigationTitle("Edit Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Re-run") { onSave(text) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct ToolApprovalCard: View {
    let approval: PendingWalletApproval
    let isSignedIn: Bool
    let onApprove: () -> Void
    let onDismiss: () -> Void
    let onRequireSignIn: () -> Void

    @State private var isSigning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Base USDC Payment Draft", systemImage: "signature")
                    .font(.regentSemiBold(14))
                    .foregroundStyle(Color.regentText)
                Spacer()
                Text(statusLabel)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.14))
                    .clipShape(Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("To")
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Text(approval.recipientName)
                        .font(.regentMedium(14))
                        .foregroundStyle(Color.regentText)
                }
                Text(approval.recipientAddress)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Divider().overlay(Color.regentBorder.opacity(0.5))

                HStack {
                    Text("Amount")
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Text("$\(approval.amountUSDC) USDC")
                        .font(.regentSemiBold(16))
                        .foregroundStyle(Color.regentText)
                }

                if !approval.note.isEmpty {
                    Text(approval.note)
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }

            if let txHash = approval.txHash {
                Text("Tx: \(txHash)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentSuccess)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if approval.state == .awaitingUser {
                HStack(spacing: 10) {
                    Button("Dismiss", action: onDismiss)
                        .buttonStyle(RegentSecondaryButtonStyle())
                        .disabled(isSigning)

                    Button {
                        if !isSignedIn {
                            onRequireSignIn()
                            return
                        }
                        isSigning = true
                        onApprove()
                    } label: {
                        if isSigning {
                            ProgressView().tint(Color.regentOnAccent)
                        } else {
                            Text(isSignedIn ? "Sign & Send" : "Sign In to Send")
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(isSigning)
                }
            }
        }
        .regentCard(elevated: true)
    }

    private var statusLabel: String {
        switch approval.state {
        case .awaitingUser: "Human signature required"
        case .signed: "Sent on Base"
        case .dismissed: "Dismissed"
        }
    }

    private var statusColor: Color {
        switch approval.state {
        case .awaitingUser: .regentWarning
        case .signed: .regentSuccess
        case .dismissed: .regentTextMuted
        }
    }
}

private struct MetricsCaptionView: View {
    let metrics: GenerationMetrics

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if let tps = metrics.tokensPerSecond, tps > 0 {
                    Text(String(format: "%.1f tok/s", tps))
                }
                if let ttft = metrics.timeToFirstTokenSeconds, ttft > 0 {
                    Text(String(format: "TTFT %.2fs", ttft))
                }
                if let reused = metrics.cachedPrefixTokens, reused > 0 {
                    Text("KV reused \(reused) tok")
                        .foregroundStyle(Color.regentSuccess)
                }
                if let gen = metrics.generatedTokens, gen > 0 {
                    Text("\(gen) tok")
                }
                if let peak = metrics.peakMemoryGB, peak > 0 {
                    Text(String(format: "Peak %.2f GB", peak))
                }
                if let cost = metrics.costUSD, cost > 0 {
                    Text(cost.formatted(.currency(code: "USD")))
                }
            }
            .font(.regentMono(11, relativeTo: .caption2))
            .foregroundStyle(Color.regentTextMuted)
        }
    }
}

private struct OnDeviceDownloadBanner: View {
    @Bindable var model: AppModel
    let openControlDeck: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Inkling 2 Mini Weights Required (9.45 GB)", systemImage: "arrow.down.circle")
                    .font(.regentSemiBold(13))
                    .foregroundStyle(Color.regentText)
                Spacer()
                Button("Control Deck", action: openControlDeck)
                    .font(.regentMedium(12))
            }
            switch model.modelInstallState {
            case .downloading(let progress):
                ProgressView(value: progress.fractionCompleted)
                    .tint(Color.regentAccent)
                Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) · \(progress.currentFile)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
            default:
                HStack(spacing: 10) {
                    Text("Download from Hugging Face or import an existing folder via Control Deck.")
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Button("Download") {
                        Task { await model.modelManager.startDownload() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .regentCard(elevated: true, padding: 12)
    }
}

private struct EmptyChatWelcomeView: View {
    let thread: ChatThread
    let hardwareStatus: InklingHardwareStatus
    let engineSnapshot: InklingRuntimeSnapshot
    let hasLocalMemory: Bool
    let onSelectPrompt: (String) -> Void
    let openControlDeck: () -> Void
    let openInspector: () -> Void

    private var suggestions: [String] {
        if thread.toolsEnabled {
            return [
                "Check my Base USDC wallet balance",
                "List my paired Regents agents",
                "Show any waiting payment requests",
            ]
        }
        return [
            "Explain how zero-retention TEE inference differs from local MLX",
            "Write a Swift 6 actor that rate-limits concurrent API calls",
            "Summarize EIP-3009 USDC authorization with math notation",
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Regents Chat")
                    .font(.regentDisplay(28, relativeTo: .largeTitle))
                    .foregroundStyle(Color.regentText)
                Text(thread.toolsEnabled
                     ? "Regents Assistant tools are ON. Inspect balances, list paired agents, and draft human-signed Base USDC sends."
                     : "Private AI workspace powered by Inkling 2 Mini on-device MLX, Cloak Privacy Shield, and Venice / Boundless private cloud.")
                    .font(.regentBody(14))
                    .foregroundStyle(Color.regentTextMuted)
                Text(hardwareStatus.summaryText)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
            }

            // Quick Cloak + LM Studio Control Strip
            HStack(spacing: 8) {
                Button(action: openControlDeck) {
                    Label(
                        engineSnapshot.phase == .ready ? "Engine Warm" : "Control Deck",
                        systemImage: engineSnapshot.phase == .ready ? "bolt.circle.fill" : "cpu"
                    )
                    .font(.regentMedium(12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(engineSnapshot.phase == .ready ? Color.regentSuccess : Color.regentAccent)

                Button(action: openInspector) {
                    Label("Sampling & Prompt", systemImage: "slider.horizontal.3")
                        .font(.regentMedium(12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if hasLocalMemory && !thread.route.privacyBoundary.leavesDevice {
                    Label("Memory", systemImage: "memorychip")
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.regentSuccess)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.regentSuccess.opacity(0.12))
                        .clipShape(Capsule())
                }
            }

            VStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { prompt in
                    Button {
                        onSelectPrompt(prompt)
                    } label: {
                        HStack {
                            Text(prompt)
                                .font(.regentBody(14))
                                .foregroundStyle(Color.regentText)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(Color.regentAccent)
                        }
                        .padding(12)
                        .background(Color.regentSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.regentBorder.opacity(0.6), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
