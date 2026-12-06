import PhotosUI
import RegentsCore
import RegentsInkling
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class ChatDraft {
    var text: String {
        didSet {
            guard oldValue != text else { return }
            updateHasContent()
            onTextChange()
        }
    }
    private let onTextChange: () -> Void

    init(text: String, onTextChange: @escaping () -> Void) {
        self.text = text
        self.onTextChange = onTextChange
        self.hasContent = !text.isEmpty
    }

    var attachments: [LocalAttachment] = [] {
        didSet { updateHasContent() }
    }
    var isImporting = false {
        didSet { updateHasContent() }
    }
    /// Only flips when transitioning empty <-> non-empty so typing never invalidates the message transcript.
    private(set) var hasContent: Bool

    private func updateHasContent() {
        let next = !text.isEmpty || !attachments.isEmpty || isImporting
        if hasContent != next {
            hasContent = next
        }
    }
}

struct ChatDetailView: View {
    @Bindable var model: AppModel
    let thread: ChatThread
    let modelTitle: String
    let openControlDeck: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.regentChapter) private var chapter
    @State private var sentCount = 0
    @State private var followsLatest = true
    @State private var awayFromLatest = false
    @State private var hasUnreadReply = false
    let draft: ChatDraft
    @State private var showingFileImporter = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RegentSpacing.sm) {
                    boundaryStatus
                    Spacer(minLength: 0)
                    if isLocalRoute { memoryReading }
                    toolsSwitch
                }
                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    boundaryStatus
                    HStack {
                        if isLocalRoute { memoryReading }
                        Spacer()
                        toolsSwitch
                    }
                }
            }
            .padding(.horizontal, RegentSpacing.md)
            .padding(.vertical, RegentSpacing.xxs)

            if !model.networkMonitor.posture.isOnline {
                RegentOfflineStatusPill(
                    showSwitchToLocalAction: !isLocalRoute,
                    onSwitchToLocal: {
                        model.requestRouteChange(.onDeviceInkling(effort: .medium), for: thread.id)
                    }
                )
                .padding(.horizontal, RegentSpacing.content)
                .padding(.top, RegentSpacing.xxs)
                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }

            if needsModelDownload {
                OnDeviceDownloadBanner(
                    model: model,
                    openControlDeck: openControlDeck
                )
                .padding(.horizontal, RegentSpacing.content)
                .padding(.top, RegentSpacing.sm)
                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }

            // Message transcript
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RegentSpacing.md) {
                        if thread.messages.isEmpty {
                            EmptyChatWelcomeView(
                                thread: thread,
                                hasLocalMemory: !model.localMemory.isEmpty,
                                showSuggestions: !draft.hasContent,
                                onSelectPrompt: { prompt in
                                    draft.text = prompt
                                    composerFocused = true
                                }
                            )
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
                            if thread.cloakReceivedTransferID != nil, thread.messages.last?.role == .user,
                               case .onDeviceInkling = thread.route {
                                Button("Answer on this iPhone") { model.answerCloakQuestion(thread) }
                                    .disabled(model.isStreaming)
                            }
                        }
                    }
                    .padding(.horizontal, RegentSpacing.content)
                    .padding(.vertical, RegentSpacing.md)
                }
                .defaultScrollAnchor(thread.messages.isEmpty ? .top : .bottom, for: .initialOffset)
                .defaultScrollAnchor(thread.messages.isEmpty ? .center : .top, for: .alignment)
                .scrollDismissesKeyboard(.immediately)
                .onScrollPhaseChange { _, phase, context in
                    if phase == .interacting {
                        followsLatest = false
                    } else if phase == .idle {
                        let geometry = context.geometry
                        followsLatest = geometry.contentSize.height - geometry.visibleRect.maxY < 48
                        if followsLatest { hasUnreadReply = false }
                    }
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height - geometry.visibleRect.maxY >= 48
                } action: { _, away in
                    awayFromLatest = away
                    if !away { hasUnreadReply = false }
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                    guard new > old, followsLatest, model.isStreaming, let lastID = thread.messages.last?.id else { return }
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
                .onChange(of: thread.messages.count) { _, _ in
                    if followsLatest, let lastID = thread.messages.last?.id {
                        withAnimation(reduceMotion ? nil : RegentMotion.standard) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: thread.messages.last?.text.utf8.count) {
                    if awayFromLatest, !followsLatest, thread.messages.last?.role == .assistant {
                        hasUnreadReply = true
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if awayFromLatest && !followsLatest {
                        Button {
                            RegentHapticEngine.shared.playPrivacyToggle()
                            followsLatest = true
                            hasUnreadReply = false
                            if let lastID = thread.messages.last?.id {
                                withAnimation(reduceMotion ? nil : RegentMotion.standard) {
                                    proxy.scrollTo(lastID, anchor: .bottom)
                                }
                            }
                        } label: {
                            HStack(spacing: RegentSpacing.xs) {
                                if model.isStreaming {
                                    Circle()
                                        .fill(chapter.key)
                                        .frame(width: 6, height: 6)
                                }
                                Image(systemName: "arrow.down")
                                if model.isStreaming {
                                    Text("Streaming")
                                } else if hasUnreadReply {
                                    Text("New reply")
                                }
                            }
                            .font(.regentSemiBold(14))
                            .foregroundStyle(Color.regentChrome)
                            .padding(.horizontal, RegentSpacing.content)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(Color.regentScrim, in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .accessibilityLabel("Jump to latest")
                        .accessibilityValue(model.isStreaming ? "Streaming" : (hasUnreadReply ? "New reply" : ""))
                        .padding(.trailing, RegentSpacing.md)
                        .padding(.bottom, RegentSpacing.xs)
                        .transition(.opacity)
                    }
                }
                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: awayFromLatest && !followsLatest)
                .onChange(of: thread.id) {
                    followsLatest = true
                    hasUnreadReply = false
                }
            }
        }
        .regentBackdrop(thread.messages.isEmpty ? .field : .plain)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ChatComposerBar(
                model: model,
                thread: thread,
                modelTitle: modelTitle,
                isLocalRoute: isLocalRoute,
                draft: draft,
                composerFocused: $composerFocused,
                onAttachFile: { showingFileImporter = true },
                onAttachPhoto: { showingPhotoPicker = true },
                onSend: sendDraft
            )
        }
        .toolbar {
            if composerFocused {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") {
                        composerFocused = false
                    }
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sentCount)
        .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: needsModelDownload)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.pdf, .plainText, .sourceCode, .json, .image],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): importAttachment { await ingestFiles(urls) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    model.errorMessage = error.localizedDescription
                }
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            importAttachment { await ingestPhotoItem(newItem) }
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

    private var boundaryStatus: some View {
        HStack(spacing: RegentSpacing.xs) {
            PrivacyBoundaryPill(route: thread.route)
            if model.streamingThreadID == thread.id {
                Image(systemName: "waveform")
                    .font(.regentIconSmall)
                    .foregroundStyle(.regentAccent)
                    .symbolEffect(.variableColor, isActive: !reduceMotion)
                    .accessibilityLabel("Generating response")
            }
        }
    }

    private var memoryReading: some View {
        HStack(spacing: RegentSpacing.tight) {
            Circle()
                .fill(model.engineSnapshot.phase.hasLoadedWeights
                      ? Color.regentSuccess : Color.regentTextMuted)
                .frame(width: 5, height: 5)
            Text(String(format: "%.1f GB", model.engineSnapshot.footprintCurrentGB))
                .font(.regentMono(11, relativeTo: .caption))
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
        }
        .foregroundStyle(Color.regentTextMuted)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("App memory")
        .accessibilityValue(String(format: "%.1f gigabytes", model.engineSnapshot.footprintCurrentGB))
    }

    private var toolsSwitch: some View {
        Toggle(isOn: Binding(
            get: { thread.toolsEnabled },
            set: { model.setToolsEnabled($0, for: thread.id) }
        )) {
            Label("Tools", systemImage: "wrench.and.screwdriver")
                .font(.regentMedium(12, relativeTo: .caption))
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .tint(thread.toolsEnabled ? chapter.key : Color.regentTextMuted)
        .sensoryFeedback(.selection, trigger: thread.toolsEnabled)
        .accessibilityLabel("Assistant tools")
        .accessibilityHint("Allows this chat to check balances, list agents, and draft payments for review.")
    }

    private func sendDraft() {
        followsLatest = true
        model.sendUserMessage(draft.text, attachments: draft.attachments, in: thread.id)
        if model.errorMessage == nil { sentCount += 1 }
    }

    private func importAttachment(_ read: @escaping @MainActor () async -> Void) {
        draft.isImporting = true
        Task {
            defer { draft.isImporting = false }
            await read()
        }
    }

    private func ingestFiles(_ urls: [URL]) async {
        for url in urls {
            do {
                let extracted = try await LocalDocumentExtractor.extractFromFile(at: url)
                draft.attachments.append(extracted)
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    private func ingestPhotoItem(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw LocalAttachmentError.unreadableFile }
            let extracted = try await LocalDocumentExtractor.extractFromImageData(data, suggestedName: "Photo OCR")
            draft.attachments.append(extracted)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

/// Isolated composer view so typing in `draft.text` never invalidates the message transcript ScrollView.
private struct ChatComposerBar: View {
    @Bindable var model: AppModel
    let thread: ChatThread
    let modelTitle: String
    let isLocalRoute: Bool
    @Bindable var draft: ChatDraft
    var composerFocused: FocusState<Bool>.Binding
    let onAttachFile: () -> Void
    let onAttachPhoto: () -> Void
    let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    private var canSend: Bool {
        !model.isStreaming && !draft.isImporting &&
            (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            if let activeID = model.streamingThreadID, activeID != thread.id {
                Button {
                    model.selectedThreadID = activeID
                } label: {
                    Label("View reply in progress", systemImage: "bubble.left.and.bubble.right")
                        .font(.regentSemiBold(14, relativeTo: .callout))
                        .frame(minHeight: 44)
                }
                .accessibilityHint("Opens the chat generating a reply. Your draft stays here.")
            }

            CoverageNotices(attachments: draft.attachments)
            if !draft.attachments.isEmpty || draft.isImporting {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RegentSpacing.compact) {
                        if draft.isImporting {
                            HStack(spacing: RegentSpacing.xs) {
                                ProgressView().controlSize(.small)
                                Text("Extracting locally…")
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                            .padding(.horizontal, RegentSpacing.sm)
                            .padding(.vertical, RegentSpacing.xs)
                            .background(Color.regentSurface, in: Capsule())
                        }
                        ForEach(draft.attachments) { item in
                            HStack(spacing: RegentSpacing.xs) {
                                Image(systemName: item.kind.symbol)
                                    .font(.regentIconSmall)
                                    .foregroundStyle(.regentAccent)
                                Text(item.name)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    draft.attachments.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.regentIconSmall)
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(item.name)")
                            }
                            .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                            .padding(.horizontal, RegentSpacing.sm)
                            .padding(.vertical, RegentSpacing.xs)
                            .background(Color.regentSurface, in: Capsule())
                        }
                    }
                    .padding(.horizontal, RegentSpacing.cardInset)
                }
            }

            HStack(alignment: .bottom, spacing: RegentSpacing.compact) {
                if isLocalRoute {
                    Menu {
                        Button("Attach File", systemImage: "doc.badge.plus", action: onAttachFile)
                        Button("Read Text from Photo", systemImage: "text.viewfinder", action: onAttachPhoto)
                    } label: {
                        Image(systemName: "plus")
                            .regentDisc(40)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(draft.isImporting)
                    .accessibilityLabel("Attach local file or scan photo with on-device OCR")
                }

                HStack(alignment: .bottom, spacing: RegentSpacing.xxxs) {
                    TextField(
                        thread.toolsEnabled ? "Ask your assistant" : "Message \(modelTitle)",
                        text: $draft.text,
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .lineLimit(1...((verticalSizeClass == .compact || typeSize.isAccessibilitySize) ? 3 : 6))
                    .font(.regentBody(16))
                    .foregroundStyle(Color.regentProse)
                    .focused(composerFocused)
                    .onSubmit {
                        // Command-Return also ends native editing. Restore it after submission.
                        Task { @MainActor in
                            if model.pendingCloudReview == nil { composerFocused.wrappedValue = true }
                        }
                    }
                    .accessibilityLabel("Message")
                    .padding(.vertical, RegentSpacing.sm)
                    .frame(minHeight: 44)
                    .padding(.leading, RegentSpacing.md)

                    if model.streamingThreadID == thread.id {
                        Button(action: model.stopStreaming) {
                            Label("Stop", systemImage: "stop.fill")
                                .font(.regentSemiBold(13, relativeTo: .callout))
                                .foregroundStyle(Color.regentOnAccent)
                                .padding(.horizontal, RegentSpacing.sm)
                                .frame(minHeight: 32)
                                .background(Color.regentError, in: Capsule())
                                .padding(.trailing, RegentSpacing.xs)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .accessibilityLabel("Stop generating")
                    } else {
                        Button(action: onSend) {
                            Image(systemName: "arrow.up")
                                .font(.regentIconAction)
                                .foregroundStyle(canSend ? Color.regentOnChrome : Color.regentChrome)
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                                .frame(width: 32, height: 32)
                                .background(canSend ? Color.regentChrome : Color.regentTrack, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSend)
                        .accessibilityLabel("Send message")
                    }
                }
                .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
            }
        }
        .padding(.horizontal, RegentSpacing.cardInset)
        .padding(.vertical, RegentSpacing.xs)
        .background(thread.messages.isEmpty ? Color.clear : Color.regentBg)
        .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: draft.attachments.count)
    }
}

struct ReasoningEffortPicker: View {
    @Binding var selection: ReasoningEffort
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            Picker("Reasoning effort", selection: $selection) {
                ForEach(ReasoningEffort.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
        } else {
            HStack(spacing: 0) {
                ForEach(ReasoningEffort.allCases) { effort in
                    Button {
                        selection = effort
                    } label: {
                        Text(effort.label)
                            .font(.regentMedium(12, relativeTo: .caption))
                            .foregroundStyle(selection == effort ? Color.regentOnChrome : Color.regentTextMuted)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background {
                                if selection == effort {
                                    if reduceMotion {
                                        Capsule().fill(Color.regentChrome)
                                    } else {
                                        Capsule().fill(Color.regentChrome)
                                            .matchedGeometryEffect(id: "effort", in: indicator)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(effort.label) reasoning")
                    .accessibilityAddTraits(selection == effort ? .isSelected : [])
                }
            }
            .padding(RegentSpacing.pillInset)
            .background(Color.regentScrim, in: Capsule())
            .animation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion), value: selection)
            .sensoryFeedback(.selection, trigger: selection)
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.regentChapter) private var chapter
    @State private var showThinking = false
    @State private var showRawToolOutput = false
    @State private var copyCount = 0

    private var priorUserPrompt: String? {
        guard let idx = thread.messages.firstIndex(where: { $0.id == message.id }) else { return nil }
        return thread.messages[..<idx].last(where: { $0.role == .user })?.text
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: RegentSpacing.xs) {
                CoverageNotices(attachments: message.attachments)
                if !message.attachments.isEmpty {
                    HStack(spacing: RegentSpacing.xs) {
                        ForEach(message.attachments) { item in
                            Label(item.name, systemImage: item.kind.symbol)
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(.regentAccent)
                                .padding(.horizontal, RegentSpacing.compact)
                                .padding(.vertical, RegentSpacing.xxs)
                                .background(Color.regentSurface, in: Capsule())
                        }
                    }
                }

                HStack {
                    Spacer(minLength: 44)
                    Text(message.text.isEmpty ? "(Attachment only)" : message.text)
                        .font(.regentBody(16))
                        .lineSpacing(1.2)
                        .foregroundStyle(Color.regentProse)
                        .padding(.horizontal, RegentSpacing.content)
                        .padding(.vertical, RegentSpacing.sm)
                        .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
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
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                if let thinking = message.thinking, !thinking.isEmpty {
                    DisclosureGroup(isExpanded: $showThinking) {
                        Text(thinking)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, RegentSpacing.xs)
                            .textSelection(.enabled)
                    } label: {
                        Label("Reasoning", systemImage: "brain")
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .regentCard(padding: RegentSpacing.sm)
                }

                if !message.text.isEmpty {
                    AnswerTextView(text: message.text)
                        .equatable()
                        .accessibilityActions { replyActions }
                }

                if model.streamingMessageID == message.id {
                    let liveRate: Double? = (model.engineSnapshot.generationID == message.id
                        && model.engineSnapshot.phase == .generating)
                        ? model.engineSnapshot.lastTokensPerSecond
                        : nil
                    LiveTokenPulseView(label: activeStatus, tokPerSec: liveRate)
                } else if message.wasStopped || (message.text.isEmpty && message.toolCalls.isEmpty) {
                    HStack(spacing: RegentSpacing.compact) {
                        Text(interruptionText)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentTextMuted)
                        if message.text.isEmpty || message.interruption == .memoryPressure, !model.isStreaming {
                            Button(action: retryReply) {
                                Label("Retry", systemImage: "arrow.clockwise")
                                    .font(.regentSemiBold(14, relativeTo: .callout))
                                    .padding(.horizontal, RegentSpacing.xs)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.regentAccent)
                        }
                    }
                }

                if !message.text.isEmpty {
                    assistantFooterRow
                } else {
                    receiptAction
                }

                if let metrics = message.metrics {
                    MetricsCaptionView(metrics: metrics)
                }
            }
            .padding(.trailing, RegentSpacing.compact)
            .background {
                // Leave presses on selectable words to the system edit menu.
                if !message.text.isEmpty {
                    Color.clear
                        .contentShape(Rectangle())
                        .contextMenu { replyActions }
                }
            }

        case .tool:
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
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
                            .padding(.top, RegentSpacing.xxs)
                            .textSelection(.enabled)
                    } label: {
                        Label("Tool · \(message.toolName ?? "regents")", systemImage: "terminal")
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(.regentAccent)
                    }
                    .regentCard(padding: RegentSpacing.sm)
                }
            }

        case .system:
            EmptyView()
        }
    }

    private var interruptionText: String {
        switch message.interruption {
        case .memoryPressure: "Inkling stopped because your iPhone was low on memory."
        case .background: "The reply stopped when Regents went into the background."
        case nil: message.wasStopped ? "Response stopped." : "No answer was generated."
        }
    }

    private var activeStatus: String {
        if !message.text.isEmpty { return "Answering…" }
        let runtime = model.engineSnapshot
        if runtime.generationID == message.id {
            switch runtime.phase {
            case .loading: return runtime.loadProgress ?? "Loading model…"
            case .preparingPrompt: return "Reading prompt…"
            case .generating: return "Thinking…"
            default: break
            }
        }
        return "Preparing response…"
    }

    private var assistantFooterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.xs) {
                if !model.isStreaming && message.interruption != .memoryPressure {
                    actionPill("Retry", symbol: "arrow.clockwise", tint: .regentTextMuted, action: retryReply)
                }

                Menu {
                    replyActions
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Color.regentTextMuted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More reply actions")
                .contextMenu { replyActions }

                receiptAction

                // Cloak "Try a cloud model…" linked continuation on local replies
                if !thread.route.privacyBoundary.leavesDevice,
                   model.allowedConnections.allowsRemoteAI,
                   let prompt = priorUserPrompt, !prompt.isEmpty,
                   let firstVenice = model.veniceModels.first
                {
                    actionPill("Cloud", symbol: "cloud", tint: chapter.key) {
                        model.tryMessageInCloud(
                            promptText: prompt,
                            route: .venice(modelID: firstVenice.id, modelName: firstVenice.name, tier: firstVenice.tier)
                        )
                    }
                    .accessibilityLabel("Try this prompt in Private Cloud")
                }
            }
        }
        .sensoryFeedback(.success, trigger: copyCount)
    }

    @ViewBuilder private var replyActions: some View {
        Button("Copy All", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = message.text
            model.statusMessage = "Answer copied."
            copyCount += 1
        }
        let isSpeaking = model.speechPlayer.speakingMessageID == message.id
        Button(isSpeaking ? "Stop speaking" : "Speak", systemImage: isSpeaking ? "speaker.slash" : "speaker.wave.2") {
            model.speechPlayer.toggle(messageID: message.id, text: message.text)
        }
        Button("Fork Chat Here", systemImage: "arrow.triangle.branch") {
            model.forkThread(atMessageID: message.id, in: thread.id)
        }
    }

    private func retryReply() {
        model.regenerateAssistantMessage(messageID: message.id, in: thread.id)
    }

    @ViewBuilder private var receiptAction: some View {
        if let receipt = message.cloudReceipt {
            actionPill(receipt.pillLabel, symbol: "eye", tint: chapter.key) {
                onInspectReceipt(receipt)
            }
        }
    }

    private func actionPill(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: RegentSpacing.xxs) {
                Image(systemName: symbol)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .font(.regentIconMicroMedium)
                Text(title)
                    .font(.regentMono(10, relativeTo: .caption2))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, RegentSpacing.compact)
            .padding(.vertical, RegentSpacing.tight)
            .background(Color.regentSurface, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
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
            VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
                Text("Editing re-runs the conversation from this turn onward.")
                    .font(.regentBody(13))
                    .foregroundStyle(Color.regentTextMuted)
                TextEditor(text: $text)
                    .font(.regentBody(16))
                    .foregroundStyle(Color.regentProse)
                    .scrollContentBackground(.hidden)
                    .padding(RegentSpacing.sm)
                    .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                Spacer()
            }
            .padding(RegentSpacing.md)
            .regentBackdrop(.plain)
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
        .regentSheet(detents: [.medium, .large])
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
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                Label("Base USDC Payment Draft", systemImage: "signature")
                    .font(.regentDisplay(17, relativeTo: .headline))
                    .foregroundStyle(.regentText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(statusLabel)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, RegentSpacing.compact)
                    .padding(.vertical, RegentSpacing.xxs)
                    .background(Color.regentTintFill(statusColor), in: Capsule())
            }

            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                HStack {
                    Text("To")
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Text(approval.recipientName)
                        .font(.regentDisplay(17, relativeTo: .headline))
                        .foregroundStyle(.regentText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text(approval.recipientAddress)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                RegentDivider(tone: .rule)

                HStack {
                    Text("Amount")
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Text("$\(approval.amountUSDC) USDC")
                        .monospacedDigit()
                        .font(.regentDisplay(17, relativeTo: .headline))
                        .foregroundStyle(.regentText)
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
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if approval.state == .awaitingUser {
                HStack(spacing: RegentSpacing.sm) {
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
        .regentCard()
        .staggeredEntrance(0)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.sm) {
                if let tps = metrics.tokensPerSecond, tps > 0 {
                    Text(String(format: "%.1f tok/s", tps))
                }
                if let seconds = metrics.timeToFirstVisibleAnswerSeconds {
                    Text(String(format: "First answer %.1f s", seconds))
                } else if let ttft = metrics.timeToFirstTokenSeconds, ttft > 0 {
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
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .foregroundStyle(Color.regentTextMuted)
        }
    }
}

private struct CoverageNotices: View {
    let attachments: [LocalAttachment]

    var body: some View {
        ForEach(attachments) { item in
            if let notice = item.coverageNotice {
                Text("\(item.name): \(notice)")
                    .font(.regentBody(12))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, RegentSpacing.cardInset)
            }
        }
    }
}

private struct OnDeviceDownloadBanner: View {
    @Bindable var model: AppModel
    let openControlDeck: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            HStack {
                Label("Download Inkling for offline chat", systemImage: "arrow.down.circle")
                    .font(.regentDisplay(14, relativeTo: .subheadline))
                    .foregroundStyle(.regentText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Control Deck", action: openControlDeck)
                    .font(.regentSemiBold(13))
            }
            switch model.modelInstallState {
            case .downloading(let progress):
                ProgressView(value: progress.fractionCompleted)
                    .regentAccentTint()
                Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) · \(progress.currentFile)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                HStack(spacing: RegentSpacing.sm) {
                    Text("9.45 GB download. A first install needs 13 GB free.")
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Button("Download") {
                        Task { await model.modelManager.startDownload() }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                }
            }
        }
        .regentCard(padding: RegentSpacing.cardInset)
        .disabled(!model.allowsLiveActions)
    }
}

private struct EmptyChatWelcomeView: View {
    let thread: ChatThread
    let hasLocalMemory: Bool
    let showSuggestions: Bool
    let onSelectPrompt: (String) -> Void

    private var suggestions: [(symbol: String, prompt: String)] {
        if thread.toolsEnabled {
            return [
                ("creditcard", "Check my Base wallet balance"),
                ("cpu", "List my paired agents"),
                ("bell", "Show waiting payment requests")
            ]
        }
        return [
            ("lock.shield", "Compare local AI and private cloud"),
            ("chevron.left.forwardslash.chevron.right", "Write a rate limiter in Swift"),
            ("text.alignleft", "Explain how USDC approvals work")
        ]
    }

    var body: some View {
        VStack(spacing: RegentSpacing.lg) {
            VStack(spacing: RegentSpacing.sm) {
                RegentEmblem()
                    .foregroundStyle(.regentAccent)
                    .frame(width: 40, height: 24)
                    .padding(.bottom, RegentSpacing.xs)
                    .accessibilityHidden(true)
                Text("Regents Chat")
                    .font(.regentDisplay(24))
                    .foregroundStyle(.regentText)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(thread.toolsEnabled
                     ? "Explore your wallet, manage agents, and review payment drafts in one conversation."
                     : "Think through a question on your iPhone, or choose a private cloud model.")
                    .font(.regentBody(16))
                    .lineSpacing(1.2)
                    .foregroundStyle(.regentKeyMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                    .fixedSize(horizontal: false, vertical: true)
                if hasLocalMemory && !thread.route.privacyBoundary.leavesDevice {
                    Label("Local memory active", systemImage: "memorychip")
                        .font(.regentMedium(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentSuccess)
                        .padding(.horizontal, RegentSpacing.sm)
                        .padding(.vertical, RegentSpacing.xxs)
                        .background(Color.regentTintFill(Color.regentSuccess), in: Capsule())
                }
            }
            .staggeredEntrance(0)

            if showSuggestions {
                suggestionButtons
                    .staggeredEntrance(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var suggestionButtons: some View {
        RegentHairlines {
            ForEach(suggestions, id: \.prompt) { item in
                Button {
                    onSelectPrompt(item.prompt)
                } label: {
                    HStack(spacing: RegentSpacing.sm) {
                        Image(systemName: item.symbol)
                            .font(.regentIconMedium)
                            .foregroundStyle(.regentAccent)
                            .frame(width: 24)
                        Text(item.prompt)
                            .font(.regentMedium(16, relativeTo: .callout))
                            .foregroundStyle(.regentText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(Color.regentChrome)
                    }
                    .padding(.vertical, RegentSpacing.content)
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .accessibilityHint("Puts this question in your message to edit or send.")
            }
        }
    }
}
