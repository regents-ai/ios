import PhotosUI
import RegentsCore
import RegentsInkling
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor @Observable
final class ChatDraft {
    var text: String { didSet { guard oldValue != text else { return }; updateHasContent(); onTextChange() } }
    private let onTextChange: () -> Void
    var attachments: [LocalAttachment] = [] { didSet { updateHasContent() } }
    private var importingCount = 0 { didSet { updateHasContent() } }
    var isImporting: Bool { importingCount > 0 }
    private(set) var hasContent: Bool

    init(text: String, onTextChange: @escaping () -> Void) { self.text = text; self.onTextChange = onTextChange; self.hasContent = !text.isEmpty }
    func beginImport() { importingCount += 1 }
    func endImport() { importingCount = max(0, importingCount - 1) }
    private func updateHasContent() { let next = !text.isEmpty || !attachments.isEmpty || importingCount > 0; if hasContent != next { hasContent = next } }
}

struct ChatDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(WalletStore.self) private var wallet
    @Environment(RegentPreferences.self) private var preferences
    let thread: ChatThread, modelTitle: String, openControlDeck: () -> Void, draft: ChatDraft

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.regentChapter) private var chapter
    @State private var sentCount = 0
    @State private var followsLatest = true
    @State private var awayFromLatest = false
    @State private var hasUnreadReply = false
    @State private var showingFileImporter = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    private enum ActiveDetailSheet: Identifiable {
        case receipt(SentCloudReceipt)
        case editMessage(ChatMessage)
        var id: String {
            switch self {
            case .receipt(let r): "receipt-\(r.id.uuidString)"
            case .editMessage(let m): "edit-\(m.id.uuidString)"
            }
        }
    }

    @State private var activeDetailSheet: ActiveDetailSheet?
    @State private var editDraftText = ""
    @State private var pendingEditResend: (messageID: UUID, text: String)?
    @FocusState private var composerFocused: Bool

    private var isStreamingThisThread: Bool { chat.streamingThreadID == thread.id }
    private var displayedRoute: InferenceRoute { isStreamingThisThread ? (chat.activeStreamingRoute ?? thread.route) : thread.route }
    private var isLocalRoute: Bool { !displayedRoute.privacyBoundary.leavesDevice }
    private var needsModelDownload: Bool {
        guard let modelID = thread.route.onDeviceModelID else { return false }
        return chat.hardwareStatus.canRunOnDevice && !chat.installState(for: modelID).isInstalled
    }

    var body: some View {
        VStack(spacing: 0) {
            RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) { boundaryStatus } trailing: {
                if isLocalRoute {
                    RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        memoryReading
                    } trailing: { toolsSwitch }
                } else {
                    toolsSwitch
                }
            }.padding(.horizontal, RegentSpacing.md).padding(.vertical, RegentSpacing.xxs)

            if !model.networkMonitor.posture.isOnline {
                RegentOfflineStatusPill(showSwitchToLocalAction: !isLocalRoute) { chat.requestRouteChange(chat.preferredOnDeviceRoute(effort: .medium), for: thread.id) }
                    .padding(.horizontal, RegentSpacing.content).padding(.top, RegentSpacing.xxs).transition(RegentMotion.transition(reduceMotion: reduceMotion))
            } else if model.networkMonitor.posture.isConstrained && !isLocalRoute {
                RegentOfflineStatusPill(
                    showSwitchToLocalAction: true,
                    customTitle: model.networkMonitor.posture.constrainedBannerLabel,
                    symbol: "antenna.radiowaves.left.and.right.slash",
                    accent: .regentTextMuted
                ) { chat.requestRouteChange(chat.preferredOnDeviceRoute(effort: .medium), for: thread.id) }
                    .padding(.horizontal, RegentSpacing.content).padding(.top, RegentSpacing.xxs).transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
            if needsModelDownload {
                OnDeviceDownloadBanner(openControlDeck: openControlDeck)
                    .padding(.horizontal, RegentSpacing.content).padding(.top, RegentSpacing.sm).transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RegentSpacing.md) {
                        if thread.messages.isEmpty {
                            EmptyChatWelcomeView(thread: thread, hasLocalMemory: !chat.localMemory.isEmpty, showSuggestions: !draft.hasContent) {
                                draft.text = $0; composerFocused = true
                            }
                        } else {
                            let priorPrompts = Self.buildPriorPrompts(for: thread.messages)
                            ForEach(thread.messages) { msg in
                                ChatMessageRow(
                                    message: msg, thread: thread, isStreamingThisMessage: chat.streamingMessageID == msg.id,
                                    streamingStatus: streamingStatus(for: msg), liveRate: liveRate(for: msg),
                                    isStreaming: chat.isStreaming, isSpeaking: chat.speechPlayer.speakingMessageID == msg.id,
                                    isSignedIn: wallet.isSignedIn,
                                    isSigningApproval: msg.walletApproval.map { chat.signingApprovalIDs.contains($0.id) } ?? false,
                                    firstVeniceRoute: firstVeniceRoute(for: msg), priorUserPrompt: priorPrompts[msg.id],
                                    onInspectReceipt: { activeDetailSheet = .receipt($0) }, onEditUserMessage: { editDraftText = $0.text; activeDetailSheet = .editMessage($0) }
                                ).equatable().id(msg.id)
                            }
                            if thread.cloakReceivedTransferID != nil, thread.messages.last?.role == .user, thread.route.isOnDevice {
                                Button("Answer on this iPhone") { chat.answerCloakQuestion(thread) }.disabled(chat.isStreaming)
                            }
                        }
                    }.padding(.horizontal, RegentSpacing.content).padding(.vertical, RegentSpacing.md)
                }
                .defaultScrollAnchor(thread.messages.isEmpty ? .top : .bottom, for: .initialOffset)
                .defaultScrollAnchor(thread.messages.isEmpty ? .center : .top, for: .alignment)
                .scrollDismissesKeyboard(.immediately)
                .onScrollPhaseChange { _, phase, ctx in
                    if phase == .interacting { followsLatest = false }
                    else if phase == .idle { followsLatest = ctx.geometry.contentSize.height - ctx.geometry.visibleRect.maxY < 48; if followsLatest { hasUnreadReply = false } }
                }
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY >= 48 } action: { _, away in
                    awayFromLatest = away; if !away { hasUnreadReply = false }
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                    if new > old, followsLatest, isStreamingThisThread, let lastID = thread.messages.last?.id { proxy.scrollTo(lastID, anchor: .bottom) }
                }
                .onChange(of: thread.messages.count) { _, _ in
                    if followsLatest, let lastID = thread.messages.last?.id { withAnimation(reduceMotion ? nil : RegentMotion.standard) { proxy.scrollTo(lastID, anchor: .bottom) } }
                }
                .onChange(of: thread.messages.last?.text.utf8.count) {
                    if awayFromLatest, !followsLatest, thread.messages.last?.role == .assistant { hasUnreadReply = true }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !thread.messages.isEmpty && awayFromLatest && !followsLatest { jumpToLatestButton(proxy: proxy).padding(.trailing, RegentSpacing.md).padding(.bottom, RegentSpacing.xs).transition(.opacity) }
                }
                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: !thread.messages.isEmpty && awayFromLatest && !followsLatest)
                .onChange(of: thread.id) { followsLatest = true; hasUnreadReply = false }
            }
        }
        .regentBackdrop(thread.messages.isEmpty ? .field : .plain)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ChatComposerBar(thread: thread, modelTitle: modelTitle, isLocalRoute: isLocalRoute, draft: draft, composerFocused: $composerFocused,
                            onAttachFile: { showingFileImporter = true }, onAttachPhoto: { showingPhotoPicker = true }, onSend: sendDraft)
        }
        .toolbar {
            if composerFocused { ToolbarItem(placement: .topBarTrailing) { Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { composerFocused = false } } }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sentCount)
        .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: needsModelDownload)
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.pdf, .plainText, .sourceCode, .json, .image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importAttachment { for u in urls { do { draft.attachments.append(try await LocalDocumentExtractor.extractFromFile(at: u)) } catch { router.errorMessage = error.localizedDescription } } }
            case .failure(let error): if (error as? CocoaError)?.code != .userCancelled { router.errorMessage = error.localizedDescription }
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }; selectedPhotoItem = nil
            importAttachment {
                do {
                    guard let data = try await newItem.loadTransferable(type: Data.self) else { throw LocalAttachmentError.unreadableFile }
                    draft.attachments.append(try await LocalDocumentExtractor.extractFromImageData(data, suggestedName: "Photo OCR"))
                } catch { router.errorMessage = error.localizedDescription }
            }
        }
        .regentFastSheet(item: $activeDetailSheet, onDismiss: {
            if let pending = pendingEditResend {
                pendingEditResend = nil
                chat.editAndResendUserMessage(messageID: pending.messageID, newText: pending.text, in: thread.id)
            }
        }) { sheet in
            switch sheet {
            case .receipt(let r):
                SentCloudReceiptSheet(receipt: r)
            case .editMessage(let msg):
                EditUserMessageSheet(
                    initialText: editDraftText,
                    onSave: { newText in
                        pendingEditResend = (msg.id, newText)
                        activeDetailSheet = nil
                    },
                    onCancel: {
                        pendingEditResend = nil
                        activeDetailSheet = nil
                    }
                )
            }
        }
    }

    private func streamingStatus(for msg: ChatMessage) -> String? {
        guard chat.streamingMessageID == msg.id else { return nil }
        if !msg.text.isEmpty { return "Answering…" }
        let route = chat.activeStreamingRoute ?? thread.route
        if route.isPairedMac || (route.isHybridAuto && cloak.isPairedAndConfirmed && cloak.activeRoute != .offline) {
            return "Streaming from \(cloak.pairedDeviceName)…"
        }
        if route.privacyBoundary.leavesDevice {
            return "Waiting for \(route.shortProviderName)…"
        }
        guard chat.engineSnapshot.generationID == msg.id else { return "Preparing response…" }
        switch chat.engineSnapshot.phase {
        case .loading: return chat.engineSnapshot.loadProgress ?? "Loading model…"; case .preparingPrompt: return "Reading prompt…"
        case .generating: return "Thinking…"; default: return "Preparing response…"
        }
    }
    private func liveRate(for msg: ChatMessage) -> Double? {
        (chat.streamingMessageID == msg.id && chat.engineSnapshot.generationID == msg.id && chat.engineSnapshot.phase == .generating) ? chat.engineSnapshot.lastTokensPerSecond : nil
    }
    private func firstVeniceRoute(for msg: ChatMessage) -> InferenceRoute? {
        guard !thread.route.privacyBoundary.leavesDevice, preferences.allowedConnections.allowsRemoteAI, msg.role == .assistant, !msg.text.isEmpty else { return nil }
        return chat.veniceModels.first.map { .venice(modelID: $0.id, modelName: $0.name, tier: $0.tier) }
    }
    private static func buildPriorPrompts(for messages: [ChatMessage]) -> [UUID: String] {
        var map: [UUID: String] = [:]
        map.reserveCapacity(messages.count / 2)
        var lastUserText: String?
        for msg in messages {
            if msg.role == .user {
                lastUserText = msg.text
            } else if msg.role == .assistant, let lastUserText {
                map[msg.id] = lastUserText
            }
        }
        return map
    }

    private func jumpToLatestButton(proxy: ScrollViewProxy) -> some View {
        Button {
            RegentHapticEngine.shared.playPrivacyToggle(); followsLatest = true; hasUnreadReply = false
            if let lastID = thread.messages.last?.id { withAnimation(reduceMotion ? nil : RegentMotion.standard) { proxy.scrollTo(lastID, anchor: .bottom) } }
        } label: {
            HStack(spacing: RegentSpacing.xs) {
                if isStreamingThisThread { Circle().fill(chapter.key).frame(width: 6, height: 6) }
                Image(systemName: "arrow.down")
                if isStreamingThisThread { Text("Streaming") } else if hasUnreadReply { Text("New reply") }
            }.font(.regentSemiBold(14)).foregroundStyle(Color.regentChrome).padding(.horizontal, RegentSpacing.content).frame(minWidth: 44, minHeight: 44).background(Color.regentScrim, in: Capsule())
        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityLabel("Jump to latest").accessibilityValue(isStreamingThisThread ? "Streaming" : (hasUnreadReply ? "New reply" : ""))
    }

    private var boundaryStatus: some View {
        HStack(spacing: RegentSpacing.xs) {
            PrivacyBoundaryPill(route: displayedRoute)
            if isStreamingThisThread {
                Image(systemName: "waveform").font(.regentIconSmall).foregroundStyle(.regentAccent).symbolEffect(.variableColor, isActive: !reduceMotion).accessibilityLabel("Generating response")
            }
        }
    }

    private var memoryReading: some View {
        HStack(spacing: RegentSpacing.tight) {
            Circle().fill(chat.engineSnapshot.phase.hasLoadedWeights ? Color.regentSuccess : Color.regentTextMuted).frame(width: 5, height: 5)
            Text(String(format: "%.1f GB", chat.engineSnapshot.footprintCurrentGB)).font(.regentMono(11, relativeTo: .caption)).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
        }.foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine).accessibilityLabel("App memory").accessibilityValue(String(format: "%.1f gigabytes", chat.engineSnapshot.footprintCurrentGB))
    }

    private var toolsSwitch: some View {
        Toggle(isOn: Binding(get: { thread.toolsEnabled }, set: { chat.setToolsEnabled($0, for: thread.id) })) {
            Label("Tools", systemImage: "wrench.and.screwdriver").font(.regentMedium(12, relativeTo: .caption))
        }.toggleStyle(.button).controlSize(.small).fixedSize(horizontal: true, vertical: false).tint(thread.toolsEnabled ? chapter.key : Color.regentTextMuted)
            .disabled(isStreamingThisThread)
            .sensoryFeedback(.selection, trigger: thread.toolsEnabled).accessibilityLabel("Assistant tools")
            .accessibilityHint(isStreamingThisThread ? "Stop generating to change tools." : "Allows this chat to check balances, list agents, and draft payments for review.")
    }

    private func sendDraft() { followsLatest = true; chat.sendUserMessage(draft.text, attachments: draft.attachments, in: thread.id); if router.errorMessage == nil { sentCount += 1 } }
    private func importAttachment(_ read: @escaping @MainActor () async -> Void) { draft.beginImport(); Task { defer { draft.endImport() }; await read() } }
}

private struct ChatComposerBar: View {
    @Environment(ChatStore.self) private var chat
    let thread: ChatThread, modelTitle: String, isLocalRoute: Bool
    @Bindable var draft: ChatDraft
    var composerFocused: FocusState<Bool>.Binding
    let onAttachFile: () -> Void, onAttachPhoto: () -> Void, onSend: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    private var canSend: Bool { !chat.isStreaming && !draft.isImporting && (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            if let activeID = chat.streamingThreadID, activeID != thread.id {
                Button { chat.selectedThreadID = activeID } label: {
                    Label("View reply in progress", systemImage: "bubble.left.and.bubble.right").font(.regentSemiBold(14, relativeTo: .callout)).frame(minHeight: 44)
                }.accessibilityHint("Opens the chat generating a reply. Your draft stays here.")
            }
            CoverageNotices(attachments: draft.attachments)
            if !draft.attachments.isEmpty || draft.isImporting { attachmentStrip }
            HStack(alignment: .bottom, spacing: RegentSpacing.compact) {
                if isLocalRoute {
                    Menu {
                        Button("Attach File", systemImage: "doc.badge.plus", action: onAttachFile)
                        Button("Read Text from Photo", systemImage: "text.viewfinder", action: onAttachPhoto)
                    } label: { Image(systemName: "plus").regentDisc(40).frame(width: 44, height: 44) }
                    .disabled(draft.isImporting).accessibilityLabel("Attach local file or scan photo with on-device OCR")
                }
                HStack(alignment: .bottom, spacing: RegentSpacing.xxxs) {
                    TextField(thread.toolsEnabled ? "Ask your assistant" : "Message \(modelTitle)", text: $draft.text, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...((verticalSizeClass == .compact || typeSize.isAccessibilitySize) ? 3 : 6))
                        .font(.regentBody(16)).foregroundStyle(Color.regentProse).focused(composerFocused)
                        .onSubmit { Task { @MainActor in if chat.pendingCloudReview == nil { composerFocused.wrappedValue = true } } }
                        .accessibilityLabel("Message").padding(.vertical, RegentSpacing.sm).frame(minHeight: 44).padding(.leading, RegentSpacing.md)
                    if chat.streamingThreadID == thread.id {
                        Button(action: chat.stopStreaming) {
                            Label("Stop", systemImage: "stop.fill").font(.regentSemiBold(13, relativeTo: .callout)).foregroundStyle(Color.regentOnAccent)
                                .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 32).background(Color.regentError, in: Capsule()).padding(.trailing, RegentSpacing.xs).frame(minHeight: 44)
                        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityLabel("Stop generating")
                    } else {
                        Button(action: onSend) {
                            Image(systemName: "arrow.up").font(.regentIconAction).foregroundStyle(canSend ? Color.regentOnChrome : Color.regentChrome)
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)).frame(width: 32, height: 32)
                                .background(canSend ? Color.regentChrome : Color.regentTrack, in: Circle()).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(RegentPressScaleButtonStyle()).keyboardShortcut(.return, modifiers: .command).disabled(!canSend).accessibilityLabel("Send message")
                    }
                }.background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.mineral, style: .continuous))
                 .overlay(RoundedRectangle(cornerRadius: RegentRadius.mineral, style: .continuous).strokeBorder(Color.regentBorder, lineWidth: 1))
                 .shadow(color: Color.black.opacity(0.05), radius: 6, x: 0, y: 2)
            }
        }
        .padding(.horizontal, RegentSpacing.cardInset).padding(.vertical, RegentSpacing.xs)
        .background(thread.messages.isEmpty ? Color.clear : Color.regentBg)
        .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: draft.attachments.count)
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.compact) {
                if draft.isImporting {
                    HStack(spacing: RegentSpacing.xs) { ProgressView().controlSize(.small); Text("Extracting locally…").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted) }
                        .padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xs).background(Color.regentSurface, in: Capsule())
                }
                ForEach(draft.attachments) { item in
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: item.kind.symbol).font(.regentIconSmall).foregroundStyle(.regentAccent)
                        Text(item.name).font(.regentMono(11, relativeTo: .caption2)).fixedSize(horizontal: false, vertical: true)
                        Button { draft.attachments.removeAll { $0.id == item.id } } label: { Image(systemName: "xmark.circle.fill").font(.regentIconSmall).foregroundStyle(Color.regentTextMuted) }
                            .buttonStyle(.plain).accessibilityLabel("Remove \(item.name)")
                    }.transition(RegentMotion.transition(reduceMotion: reduceMotion)).padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xs).background(Color.regentSurface, in: Capsule())
                }
            }.padding(.horizontal, RegentSpacing.cardInset)
        }
    }
}

struct ReasoningEffortPicker: View {
    @Binding var selection: ReasoningEffort
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        if typeSize.isAccessibilitySize {
            Picker("Reasoning effort", selection: $selection) { ForEach(ReasoningEffort.allCases) { Text($0.label).tag($0) } }.pickerStyle(.menu)
        } else {
            RegentPillPicker(ReasoningEffort.allCases, selection: $selection) { $0.label }
        }
    }
}

private struct ChatMessageRow: View, Equatable {
    let message: ChatMessage, thread: ChatThread
    @Environment(NavigationRouter.self) private var router
    @Environment(ChatStore.self) private var chat
    let isStreamingThisMessage: Bool, streamingStatus: String?, liveRate: Double?, isStreaming, isSpeaking, isSignedIn, isSigningApproval: Bool
    let firstVeniceRoute: InferenceRoute?, priorUserPrompt: String?
    let onInspectReceipt: (SentCloudReceipt) -> Void, onEditUserMessage: (ChatMessage) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.regentChapter) private var chapter
    @State private var showThinking = false
    @State private var showRawToolOutput = false
    @State private var copyCount = 0

    nonisolated static func == (lhs: ChatMessageRow, rhs: ChatMessageRow) -> Bool {
        lhs.message == rhs.message && lhs.thread.id == rhs.thread.id && lhs.thread.route == rhs.thread.route
            && lhs.isStreamingThisMessage == rhs.isStreamingThisMessage && lhs.streamingStatus == rhs.streamingStatus
            && lhs.liveRate == rhs.liveRate && lhs.isStreaming == rhs.isStreaming && lhs.isSpeaking == rhs.isSpeaking
            && lhs.isSignedIn == rhs.isSignedIn && lhs.isSigningApproval == rhs.isSigningApproval
            && lhs.firstVeniceRoute == rhs.firstVeniceRoute && lhs.priorUserPrompt == rhs.priorUserPrompt
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: RegentSpacing.xs) {
                CoverageNotices(attachments: message.attachments)
                if !message.attachments.isEmpty {
                    HStack(spacing: RegentSpacing.xs) {
                        ForEach(message.attachments) { item in
                            Label(item.name, systemImage: item.kind.symbol).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(.regentAccent)
                                .padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.xxs).background(Color.regentSurface, in: Capsule())
                        }
                    }
                }
                HStack {
                    Spacer(minLength: 44)
                    Text(message.text.isEmpty ? "(Attachment only)" : message.text)
                        .font(.regentBody(15))
                        .lineSpacing(2)
                        .foregroundStyle(Color.yukonOnMineral)
                        .padding(.horizontal, RegentSpacing.content)
                        .padding(.vertical, RegentSpacing.sm)
                        .background(YukonTileTone.carbon.gradient, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                        .textSelection(.enabled)
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                            Button("Edit & Re-run", systemImage: "pencil") { onEditUserMessage(message) }
                            Button("Fork Chat Here", systemImage: "arrow.triangle.branch") { chat.forkThread(atMessageID: message.id, in: thread.id) }
                        }
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                if message.darkbloomYielded || (thread.route.isHybridAuto && message.answerModel != nil) {
                    HStack(spacing: RegentSpacing.xs) {
                        if thread.route.isHybridAuto, let resolvedModel = message.answerModel?.trimmingCharacters(in: .whitespacesAndNewlines), !resolvedModel.isEmpty {
                            Label(resolvedModel, systemImage: "cpu")
                                .font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                                .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
                                .background(Color.regentSurface, in: Capsule())
                        }
                        if message.darkbloomYielded {
                            Label("Darkbloom yielded", systemImage: "bolt.shield")
                                .font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess)
                                .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
                                .background(Color.regentTintFill(Color.regentSuccess), in: Capsule())
                                .accessibilityLabel("Darkbloom idle earn paused for your turn")
                        }
                    }
                }
                if let thinking = message.thinking, !thinking.isEmpty {
                    disclosureCard(isExpanded: $showThinking, title: "Reasoning", symbol: "brain", tone: Color.regentTextMuted, text: thinking, font: .regentBody(13, relativeTo: .footnote))
                }
                if !message.text.isEmpty { AnswerTextView(text: message.text, isStreaming: isStreamingThisMessage).equatable().accessibilityActions { replyActions } }
                if isStreamingThisMessage { LiveTokenPulseView(label: streamingStatus ?? "Preparing response…", tokPerSec: liveRate) }
                else if message.wasStopped || (message.text.isEmpty && message.toolCalls.isEmpty) {
                    HStack(spacing: RegentSpacing.compact) {
                        Text(interruptionText).font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                        if message.text.isEmpty || message.interruption == .memoryPressure, !isStreaming {
                            Button(action: retryReply) {
                                Label("Retry", systemImage: "arrow.clockwise").font(.regentSemiBold(14, relativeTo: .callout)).padding(.horizontal, RegentSpacing.xs).frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.regentAccent)
                        }
                    }
                }
                if !message.text.isEmpty { assistantFooterRow } else { receiptAction }
                if let metrics = message.metrics { MetricsCaptionView(metrics: metrics) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, RegentSpacing.compact).background { if !message.text.isEmpty { Color.clear.contentShape(Rectangle()).contextMenu { replyActions } } }
        case .tool:
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                if let approval = message.walletApproval {
                    ToolApprovalCard(approval: approval, isSignedIn: isSignedIn, isSigning: isSigningApproval,
                                     onApprove: { Task { await chat.approveWalletDraft(threadID: thread.id, messageID: message.id) } },
                                     onDismiss: { chat.dismissWalletDraft(threadID: thread.id, messageID: message.id) },
                                     onRequireSignIn: { router.present(.signIn) })
                } else {
                    disclosureCard(isExpanded: $showRawToolOutput, title: "Tool · \(message.toolName ?? "regents")", symbol: "terminal", tone: chapter.key, text: message.text, font: .regentMono(11, relativeTo: .caption2))
                }
            }
        case .system: EmptyView()
        }
    }

    private func disclosureCard(isExpanded: Binding<Bool>, title: String, symbol: String, tone: Color, text: String, font: Font) -> some View {
        DisclosureGroup(isExpanded: isExpanded) {
            Text(text).font(font).foregroundStyle(Color.regentTextMuted).frame(maxWidth: .infinity, alignment: .leading).padding(.top, RegentSpacing.xs).textSelection(.enabled)
        } label: { Label(title, systemImage: symbol).font(.regentMono(12, relativeTo: .caption)).foregroundStyle(tone) }.regentCard(padding: RegentSpacing.sm)
    }

    private var interruptionText: String {
        switch message.interruption {
        case .memoryPressure: "Inkling stopped because your iPhone was low on memory."
        case .background: "The reply stopped when Regents went into the background."
        case nil: message.wasStopped ? "Response stopped." : "No answer was generated."
        }
    }

    private var assistantFooterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.xs) {
                if !isStreaming && message.interruption != .memoryPressure { actionPill("Retry", symbol: "arrow.clockwise", tint: .regentTextMuted, action: retryReply) }
                Menu { replyActions } label: { Image(systemName: "ellipsis").foregroundStyle(Color.regentTextMuted).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("More reply actions").contextMenu { replyActions }
                receiptAction
                if !isStreaming, let firstVeniceRoute, let prompt = priorUserPrompt, !prompt.isEmpty {
                    actionPill("Cloud", symbol: "cloud", tint: chapter.key) { chat.tryMessageInCloud(promptText: prompt, route: firstVeniceRoute) }.accessibilityLabel("Try this prompt in Private Cloud")
                }
            }
        }.sensoryFeedback(.success, trigger: copyCount)
    }

    @ViewBuilder private var replyActions: some View {
        Button("Copy All", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text; router.showToast("Answer copied."); copyCount += 1 }
        Button(isSpeaking ? "Stop speaking" : "Speak", systemImage: isSpeaking ? "speaker.slash" : "speaker.wave.2") { chat.speechPlayer.toggle(messageID: message.id, text: message.text) }
        Button("Fork Chat Here", systemImage: "arrow.triangle.branch") { chat.forkThread(atMessageID: message.id, in: thread.id) }
    }
    private func retryReply() { chat.regenerateAssistantMessage(messageID: message.id, in: thread.id) }
    @ViewBuilder private var receiptAction: some View { if let receipt = message.cloudReceipt { actionPill(receipt.pillLabel, symbol: "eye", tint: chapter.key) { onInspectReceipt(receipt) } } }

    private func actionPill(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: RegentSpacing.xxs) {
                Image(systemName: symbol).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)).font(.regentIconMicroMedium)
                Text(title).font(.regentMono(10, relativeTo: .caption2))
            }.foregroundStyle(tint).padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.tight).background(Color.regentSurface, in: Capsule()).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct EditUserMessageSheet: View {
    @State var text: String
    let onSave: (String) -> Void, onCancel: () -> Void
    init(initialText: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) { _text = State(initialValue: initialText); self.onSave = onSave; self.onCancel = onCancel }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
                Text("Editing re-runs the conversation from this turn onward.").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                TextEditor(text: $text).font(.regentBody(16)).foregroundStyle(Color.regentProse).scrollContentBackground(.hidden)
                    .padding(RegentSpacing.sm).background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                Spacer()
            }
            .padding(RegentSpacing.md).regentBackdrop(.plain).navigationTitle("Edit Message").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel)
                    RegentHelpButton(topic: .chat)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Re-run") { onSave(text) }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }.regentSheet(detents: [.medium, .large])
    }
}

struct ToolApprovalCard: View {
    let approval: PendingWalletApproval, isSignedIn: Bool, isSigning: Bool, onApprove: () -> Void, onDismiss: () -> Void, onRequireSignIn: () -> Void
    private var statusColor: Color { switch approval.state { case .awaitingUser: .regentWarning; case .signed: .regentSuccess; case .dismissed: .regentTextMuted } }
    private var statusLabel: String { switch approval.state { case .awaitingUser: "Human signature required"; case .signed: "Sent on Base"; case .dismissed: "Dismissed" } }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                Label("Base USDC Payment Draft", systemImage: "signature").font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText).lineLimit(1).truncationMode(.tail)
                Text(statusLabel).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(statusColor)
                    .padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.xxs).background(Color.regentTintFill(statusColor), in: Capsule())
            }
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.sm) {
                        Text("To").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted).fixedSize()
                        Spacer(minLength: RegentSpacing.xs)
                        Text(approval.recipientName).font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText).lineLimit(1).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("To").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                        Text(approval.recipientName).font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(approval.recipientAddress).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                RegentDivider(tone: .rule)
                let formattedAmount = "\(BaseUSDC.formatUSD(approval.amountUSDC)) USDC"
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.sm) {
                        Text("Amount").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted).fixedSize()
                        Spacer(minLength: RegentSpacing.xs)
                        Text(formattedAmount).monospacedDigit().font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText).lineLimit(1).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Amount").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                        Text(formattedAmount).monospacedDigit().font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText).lineLimit(1).minimumScaleFactor(0.65)
                    }
                }
                if !approval.note.isEmpty { Text(approval.note).font(.regentBody(13)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true) }
            }
            if let txHash = approval.txHash { Text("Tx: \(txHash)").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if approval.state == .awaitingUser {
                HStack(spacing: RegentSpacing.sm) {
                    Button("Dismiss", action: onDismiss).buttonStyle(RegentSecondaryButtonStyle()).disabled(isSigning)
                    Button { guard isSignedIn else { onRequireSignIn(); return }; guard !isSigning else { return }; onApprove() } label: {
                        if isSigning { ProgressView().tint(Color.regentOnAccent) } else { Text(isSignedIn ? "Sign & Send" : "Sign In to Send") }
                    }.buttonStyle(RegentPrimaryButtonStyle()).disabled(isSigning)
                }
            }
        }.regentCard()
    }
}

private struct MetricsCaptionView: View {
    let metrics: GenerationMetrics
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.sm) {
                if let tps = metrics.tokensPerSecond, tps > 0 { Text(String(format: "%.1f tok/s", tps)) }
                if let s = metrics.timeToFirstVisibleAnswerSeconds { Text(String(format: "First answer %.1f s", s)) }
                else if let ttft = metrics.timeToFirstTokenSeconds, ttft > 0 { Text(String(format: "TTFT %.2fs", ttft)) }
                if let reused = metrics.cachedPrefixTokens, reused > 0 { Text("KV reused \(reused) tok").foregroundStyle(Color.regentSuccess) }
                if let gen = metrics.generatedTokens, gen > 0 { Text("\(gen) tok") }
                if let peak = metrics.peakMemoryGB, peak > 0 { Text(String(format: "Peak %.2f GB", peak)) }
                if let cost = metrics.costUSD, cost > 0 { Text(cost.formatted(.currency(code: "USD"))) }
            }.font(.regentMono(11, relativeTo: .caption2)).monospacedDigit().foregroundStyle(Color.regentTextMuted).padding(.trailing, RegentSpacing.lg)
        }
        .mask(
            LinearGradient(
                stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.90), .init(color: .clear, location: 1)],
                startPoint: .leading, endPoint: .trailing
            )
        )
    }
}

private struct CoverageNotices: View {
    let attachments: [LocalAttachment]
    var body: some View {
        ForEach(attachments) { item in
            if let notice = item.coverageNotice {
                Text("\(item.name): \(notice)").font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, RegentSpacing.cardInset)
            }
        }
    }
}

private struct OnDeviceDownloadBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var chat
    @Environment(RegentPreferences.self) private var preferences
    let openControlDeck: () -> Void
    @State private var confirmCellularDownload = false

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            RegentAdaptiveRow {
                Label("Download Inkling for offline chat", systemImage: "arrow.down.circle").font(.regentDisplay(14, relativeTo: .subheadline)).foregroundStyle(.regentText).fixedSize(horizontal: false, vertical: true)
            } trailing: { Button("Control Deck", action: openControlDeck).font(.regentSemiBold(13)) }
            switch chat.modelInstallState {
            case .downloading(let p):
                ProgressView(value: p.fractionCompleted).regentAccentTint()
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm) {
                    Text("\(ByteFormatters.formatBytes(p.downloadedBytes)) / \(ByteFormatters.formatBytes(p.totalBytes)) · \(p.currentFile)")
                        .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                } trailing: {
                    Button("Pause") { Task { await chat.modelManager.pauseDownload() } }.font(.regentMedium(12))
                }
            case .checkingManifest:
                HStack(spacing: RegentSpacing.compact) {
                    ProgressView().controlSize(.small)
                    Text("Checking Hugging Face manifest…").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                }
            case .verifying(let file, let completed, let total):
                HStack(spacing: RegentSpacing.compact) {
                    ProgressView().controlSize(.small)
                    Text("Verifying SHA-256 (\(completed)/\(total)): \(file)").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                }
            case .waitingForWiFi:
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm) {
                    Text("Waiting for Wi-Fi (9.45 GB).").font(.regentBody(12)).foregroundStyle(Color.regentWarning)
                } trailing: {
                    Button("Download Anyway") { confirmCellularDownload = true }.buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                }
            case .paused(let downloaded, _):
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm) {
                    Text("Paused (\(ByteFormatters.formatBytes(downloaded)) saved).").font(.regentBody(12)).foregroundStyle(Color.regentWarning)
                } trailing: {
                    Button("Resume") { requestInklingDownload() }.buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    Text(message).font(.regentBody(12)).foregroundStyle(Color.regentError).fixedSize(horizontal: false, vertical: true)
                    Button("Retry Download") { requestInklingDownload() }.buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                }
            case .notInstalled, .installed:
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm) {
                    Text("9.45 GB download. A first install needs 13 GB free.").font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                } trailing: {
                    Button("Download") { requestInklingDownload() }.buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                }
            }
        }
        .regentCard(padding: RegentSpacing.cardInset)
        .disabled(!preferences.allowsLiveActions)
        .confirmationDialog("Download 9.45 GB on Cellular?", isPresented: $confirmCellularDownload, titleVisibility: .visible) {
            Button("Download Anyway") { Task { await chat.modelManager.startDownload(networkPolicy: .allowMetered) } }
            Button("Wait for Wi-Fi", role: .cancel) {}
        } message: {
            Text("Inkling 2 Mini is 9.45 GB. Downloading on cellular or Low Data Mode may incur carrier charges.")
        }
    }

    private func requestInklingDownload() {
        if model.networkMonitor.posture.shouldWarnBeforeLargeDownload {
            confirmCellularDownload = true
        } else {
            Task { await chat.modelManager.startDownload(networkPolicy: .wifiOnly) }
        }
    }
}

private struct EmptyChatWelcomeView: View {
    let thread: ChatThread, hasLocalMemory: Bool, showSuggestions: Bool, onSelectPrompt: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct PromptTile: Identifiable {
        let id: String
        let eyebrow: String
        let title: String
        let footer: String
        let prompt: String
        let tone: YukonTileTone
        let motif: YukonTelemetryMotif
    }

    private var promptTiles: [PromptTile] {
        if thread.toolsEnabled {
            return [
                PromptTile(id: "balance", eyebrow: "Base Wallet", title: "Check my USDC balance", footer: "base · live", prompt: "Check my Base wallet balance", tone: .forest, motif: .steppedCurve([0.25, 0.42, 0.58, 0.72, 0.88])),
                PromptTile(id: "agents", eyebrow: "SIWA Agents", title: "List my paired agents", footer: "siwa · keys", prompt: "List my paired agents", tone: .terracotta, motif: .matrixGrid(active: 6, spark: 2)),
                PromptTile(id: "requests", eyebrow: "Approvals", title: "Show waiting requests", footer: "face id", prompt: "Show waiting payment requests", tone: .ochre, motif: .signalBars([0.92, 0.65, 0.40])),
                PromptTile(id: "privacy", eyebrow: "Privacy", title: "Local AI vs private cloud", footer: "mlx · tee", prompt: "Compare local AI and private cloud", tone: .teal, motif: .radarRing),
            ]
        }
        return [
            PromptTile(id: "privacy", eyebrow: "Local · TEE", title: "Compare local AI and private cloud", footer: "inkling · tee", prompt: "Compare local AI and private cloud", tone: .teal, motif: .radarRing),
            PromptTile(id: "swift", eyebrow: "Code · On-Device", title: "Write a rate limiter in Swift", footer: "0 bytes sent", prompt: "Write a rate limiter in Swift", tone: .cobalt, motif: .signalBars([0.90, 0.68, 0.46])),
            PromptTile(id: "usdc", eyebrow: "Base USDC", title: "Explain how USDC approvals work", footer: "slide-to-sign", prompt: "Explain how USDC approvals work", tone: .terracotta, motif: .matrixGrid(active: 5, spark: 2)),
            PromptTile(id: "summary", eyebrow: "Private Draft", title: "Summarize a dense technical paper", footer: "local · mlx", prompt: "Help me summarize key findings and open questions from a technical paper", tone: .steel, motif: .triangleNodes),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            // Pure white Yukon editorial statement block
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                HStack(alignment: .center) {
                    HStack(spacing: RegentSpacing.xs) {
                        RegentEmblem().fill(YukonTileTone.indigo.topColor).frame(width: 24, height: 14).accessibilityHidden(true)
                        Text("Regents")
                            .font(.regentSemiBold(14, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                    }
                    Spacer(minLength: RegentSpacing.xs)
                    HStack(spacing: RegentSpacing.xs) {
                        Circle().fill(Color.yukonSpark).frame(width: 6, height: 6)
                        Text(hasLocalMemory && !thread.route.privacyBoundary.leavesDevice ? "local memory" : "private ai")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }
                Text("Private AI on your iPhone, desktop, and cloud.")
                    .font(.regentDisplay(22, relativeTo: .title2))
                    .tracking(-0.5)
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(thread.toolsEnabled
                     ? "Inspect your Base wallet, manage paired agents, and draft approvals in one thread."
                     : "Think privately on-device with Inkling, stream from paired Cloak Desktop, or route through zero-retention cloud.")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .lineSpacing(1.8)
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .regentCard(padding: RegentSpacing.md)

            if showSuggestions {
                RegentTrioSetupCard(compact: true)

                let cols = typeSize.isAccessibilitySize
                    ? [GridItem(.flexible())]
                    : [GridItem(.flexible(), spacing: RegentSpacing.sm), GridItem(.flexible(), spacing: RegentSpacing.sm)]

                LazyVGrid(columns: cols, spacing: RegentSpacing.sm) {
                    ForEach(promptTiles) { tile in
                        Button { onSelectPrompt(tile.prompt) } label: {
                            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                                HStack(alignment: .top) {
                                    Text(tile.eyebrow)
                                        .font(.regentMono(10, relativeTo: .caption2))
                                        .foregroundStyle(Color.yukonOnMineralMuted)
                                        .lineLimit(1)
                                    Spacer(minLength: RegentSpacing.xxs)
                                    YukonTelemetryGraphic(motif: tile.motif, size: CGSize(width: 28, height: 22))
                                }
                                Text(tile.title)
                                    .font(.regentSemiBold(14, relativeTo: .callout))
                                    .tracking(-0.2)
                                    .foregroundStyle(Color.yukonOnMineral)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: RegentSpacing.xs)
                                HStack {
                                    Text(tile.footer)
                                        .font(.regentMono(10, relativeTo: .caption2))
                                        .foregroundStyle(Color.yukonOnMineralSubtle)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.right")
                                        .font(.regentIconMicroBold)
                                        .foregroundStyle(Color.yukonOnMineralMuted)
                                        .flipsForRightToLeftLayoutDirection(true)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 118, alignment: .leading)
                            .yukonMineralCard(tile.tone, padding: RegentSpacing.cardInset)
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .accessibilityHint("Puts this question in your message to edit or send.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
