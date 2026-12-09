import RegentsCore
import RegentsInkling
import SwiftUI

struct ChatTabView: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmingSeparateHistory = false

    private var modelTitle: String {
        guard let route = chat.activeThread?.route else { return "Inkling 2 Mini" }
        switch route {
        case .onDeviceInkling: return "Inkling 2 Mini"
        case .hybridAuto(_, let preferred):
            if let preferred, let match = cloak.remoteModels.first(where: { $0.id == preferred }) {
                return "Auto · \(match.name)"
            }
            return "Auto (Hybrid)"
        case .cloakMac(let modelID):
            if let match = cloak.remoteModels.first(where: { $0.id == modelID }) {
                return match.name
            }
            let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? cloak.pairedDeviceName : trimmed
        default:
            return route.displayTitle
        }
    }
    private var localEffort: ReasoningEffort? {
        switch chat.activeThread?.route {
        case .onDeviceInkling(let effort), .hybridAuto(let effort, _): return effort
        default: return nil
        }
    }

    var body: some View {
        if let explanation = chat.chatHistoryRecoveryMessage {
            NavigationStack {
                VStack(spacing: RegentSpacing.md) {
                    RegentEmptyState(title: "Saved chats unavailable", detail: explanation, actionTitle: "Retry", action: chat.openChatHistory)
                    Button("Start separate history…") { confirmingSeparateHistory = true }
                    if FileManager.default.isReadableFile(atPath: chat.chatHistoryURL.path) { ShareLink("Save an encrypted copy", item: chat.chatHistoryURL) }
                }
                .padding(RegentSpacing.md).frame(maxWidth: .infinity, maxHeight: .infinity)
                .regentBackdrop(.field).navigationTitle("Chats").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .chat) } }
                .alert("Start a separate chat history?", isPresented: $confirmingSeparateHistory) {
                    Button("Start separate history") { chat.startSeparateChatHistory() }; Button("Cancel", role: .cancel) {}
                } message: { Text("Your previous encrypted history stays on this iPhone. Open Chat threads to retry it or save a copy.") }
            }
        } else { chatView }
    }

    private var chatView: some View {
        NavigationStack {
            Group {
                if let thread = chat.activeThread {
                    VStack(spacing: 0) {
                        if cloak.isPairedAndConfirmed {
                            CloakChatContinuityBar(transport: cloak.transport).padding(.horizontal, RegentSpacing.md).padding(.top, RegentSpacing.xs)
                        }
                        ChatDetailView(thread: thread, modelTitle: modelTitle, openControlDeck: { router.present(.controlDeck) }, draft: chat.draft(for: thread.id))
                            .id(thread.id)
                    }
                } else if chat.isHydratingHistory { Color.clear } else {
                    RegentEmptyState(title: "Start a private chat", detail: "Ask Inkling a question on this iPhone.", actionTitle: "New Chat") { _ = chat.createNewThread() }
                        .padding(RegentSpacing.md)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .regentBackdrop(chat.activeThread == nil && !chat.isHydratingHistory ? .field : .plain).regentFastNavigation()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Chat threads", systemImage: "sidebar.left") { router.present(.threadList) }.accessibilityHint("Search or reopen an encrypted conversation.")
                    RegentHelpButton(topic: .chat)
                }
                ToolbarItem(placement: .principal) {
                    Button { router.present(.modelPicker) } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Circle()
                                .fill(chat.activeThread?.route.privacyBoundary.leavesDevice == true ? Color.yukonSpark : Color.regentSuccess)
                                .frame(width: 6, height: 6)
                            VStack(spacing: 0) {
                                Text(modelTitle).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                                if let localEffort, !typeSize.isAccessibilitySize {
                                    Text(localEffort.label).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                                }
                            }
                            Image(systemName: "chevron.down").font(.regentIconMicroBold).foregroundStyle(Color.regentTextMuted)
                        }
                        .font(.regentSemiBold(14, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                        .padding(.horizontal, RegentSpacing.content).padding(.vertical, RegentSpacing.xs)
                        .background(Color.regentSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.regentBorder, lineWidth: 1))
                    }
                    .buttonStyle(RegentPressScaleButtonStyle()).disabled(chat.activeThread == nil || chat.streamingThreadID == chat.activeThread?.id)
                    .accessibilityLabel("Choose model, \(modelTitle)").accessibilityValue(localEffort.map { "\($0.label) reasoning" } ?? "")
                    .accessibilityHint(chat.streamingThreadID == chat.activeThread?.id ? "Stop generating to switch models." : "Choose a model or change Inkling’s reasoning effort.")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Quick Actions (⌘K)", systemImage: "command") { router.present(.commandPalette) }
                        Button("New Chat", systemImage: "square.and.pencil") { _ = chat.createNewThread() }
                        Divider()
                        Button("Connect Phone, Desktop & Web", systemImage: "laptopcomputer.and.iphone") { router.present(.trioSetup) }
                        Button("Cloak handoff", systemImage: "arrow.left.arrow.right") { router.present(.controlDeck) }
                        Button("Control Deck", systemImage: "cpu") { router.present(.controlDeck) }
                        Button("Sampling & Prompt", systemImage: "slider.horizontal.3") { router.present(.inferenceInspector) }.disabled(chat.activeThread == nil)
                        Button("Settings", systemImage: "gearshape") { router.present(.settings) }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("Chat actions").accessibilityHint("Start a chat or open model controls and settings.")
                }
            }
            .alert("Switch provider to \(chat.pendingProviderSwitch?.to.shortProviderName ?? "")?",
                   isPresented: Binding(get: { chat.pendingProviderSwitch != nil }, set: { if !$0 { chat.cancelProviderSwitch() } }),
                   presenting: chat.pendingProviderSwitch) { pending in
                Button("Start New Thread") { chat.confirmProviderSwitchNewThread(pending) }
                Button("Send All Thread Context") { chat.confirmProviderSwitchSendContext(pending) }
                Button("Cancel", role: .cancel) { chat.cancelProviderSwitch() }
            } message: { pending in
                Text("Start a fresh thread on \(pending.to.shortProviderName), or include this thread’s instructions and \(pending.priorMessageCount) earlier messages in the cloud request?")
            }
        }
    }
}

struct ThreadListSheet: View {
    private struct OtherHistoryItem: Identifiable, Hashable, Sendable { let url: URL; let title: String; var id: URL { url } }

    @Environment(ChatStore.self) private var chat
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @State private var searchQuery = ""
    @State private var otherHistories: [OtherHistoryItem] = []
    @State private var historyError: String?

    private var filteredThreads: [ChatThread] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return chat.sortedThreads }
        return chat.sortedThreads.filter { $0.title.lowercased().contains(q) || $0.messages.contains { $0.text.lowercased().contains(q) } }
    }

    var body: some View {
        NavigationStack {
            List {
                RegentSection { ForEach(filteredThreads) { threadRow($0) } }.unboxed()
                if !otherHistories.isEmpty {
                    RegentSection("Other encrypted histories") {
                        ForEach(otherHistories) { item in
                            HStack {
                                Button(item.title) { Task { historyError = await chat.reopenChatHistory(at: item.url); if historyError == nil { dismiss() } } }
                                    .disabled(chat.historySwitchUnavailableReason != nil).accessibilityIdentifier("open-saved-chat-history")
                                Spacer()
                                ShareLink(item: item.url) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Save an encrypted copy of \(item.title)")
                            }.buttonStyle(.borderless)
                        }
                        if let reason = chat.historySwitchUnavailableReason { Text(reason) }
                        if let historyError { Text(historyError) }
                    }.unboxed()
                }
            }
            .task { otherHistories = await Self.loadOtherHistories(directory: chat.chatHistoryURL.deletingLastPathComponent(), currentFilename: chat.chatHistoryURL.lastPathComponent, allowsLiveActions: chat.preferences.allowsLiveActions) }
            .searchable(text: $searchQuery, prompt: "Search encrypted chats")
            .regentGroupedList(.plain).navigationTitle("Encrypted Chats").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                    RegentHelpButton(topic: .chat)
                }
                ToolbarItem(placement: .primaryAction) { Button { _ = chat.createNewThread(); dismiss() } label: { Label("New Chat", systemImage: "plus") } }
            }
        }.regentSheet(detents: [.medium, .large])
    }

    @concurrent
    private static func loadOtherHistories(directory: URL, currentFilename: String, allowsLiveActions: Bool) async -> [OtherHistoryItem] {
        guard allowsLiveActions else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.lastPathComponent != currentFilename && $0.pathExtension == "sealed" && ($0.lastPathComponent == "threads.sealed" || UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return OtherHistoryItem(url: url, title: url.lastPathComponent == "threads.sealed" ? "Original history" : date?.formatted() ?? "Earlier history")
            }
    }

    private func threadRow(_ thread: ChatThread) -> some View {
        let msgCount = thread.messages.filter { $0.role == .user || $0.role == .assistant }.count
        return Button { chat.selectedThreadID = thread.id; dismiss() } label: {
            HStack(spacing: RegentSpacing.sm) {
                if thread.isPinned { Image(systemName: "pin.fill").font(.regentIconMicro).foregroundStyle(.regentAccent) }
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    Text(thread.title).font(.regentDisplay(17, relativeTo: .headline))
                        .foregroundStyle(thread.id == chat.selectedThreadID ? Color.regentChrome : chapter.key).lineLimit(1).truncationMode(.tail)
                    HStack(spacing: RegentSpacing.compact) {
                        Text(thread.route.shortProviderName).font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(thread.route.privacyBoundary.leavesDevice ? chapter.key : Color.regentSuccess)
                        Text(msgCount == 1 ? "1 msg" : "\(msgCount) msgs").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                        if thread.toolsEnabled { Text("Tools").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(.regentAccent) }
                    }
                }
                Spacer()
                if thread.id == chat.selectedThreadID { Image(systemName: "checkmark").foregroundStyle(.regentAccent) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) { Button { chat.togglePinThread(id: thread.id) } label: { Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin") }.tint(chapter.key) }
        .swipeActions(edge: .trailing) { Button(role: .destructive) { chat.deleteThread(id: thread.id) } label: { Label("Delete", systemImage: "trash") } }
        .contextMenu {
            Button(thread.isPinned ? "Unpin Thread" : "Pin Thread", systemImage: thread.isPinned ? "pin.slash" : "pin") { chat.togglePinThread(id: thread.id) }
            ShareLink(item: thread.exportMarkdown(), subject: Text(thread.title), message: Text("Exported from Regents Mobile")) { Label("Export Markdown", systemImage: "square.and.arrow.up") }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { chat.deleteThread(id: thread.id) }
        }
    }
}
