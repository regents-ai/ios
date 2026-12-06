import RegentsCore
import RegentsInkling
import SwiftUI

struct ChatTabView: View {
    @Bindable var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingThreadsDrawer = false
    @State private var confirmingSeparateHistory = false

    private var modelTitle: String {
        guard let route = model.activeThread?.route else { return "Inkling 2 Mini" }
        if case .onDeviceInkling = route { return "Inkling 2 Mini" }
        return route.displayTitle
    }

    private var localEffort: ReasoningEffort? {
        if case .onDeviceInkling(let effort) = model.activeThread?.route { return effort }
        return nil
    }

    var body: some View {
        if let explanation = model.chatHistoryRecoveryMessage {
            NavigationStack {
                VStack(spacing: RegentSpacing.md) {
                    RegentEmptyState(
                        title: "Saved chats unavailable",
                        detail: explanation,
                        actionTitle: "Retry",
                        action: model.openChatHistory
                    )
                    Button("Start separate history…") { confirmingSeparateHistory = true }
                    if FileManager.default.isReadableFile(atPath: model.chatHistoryURL.path) {
                        ShareLink("Save an encrypted copy", item: model.chatHistoryURL)
                    }
                }
                .padding(RegentSpacing.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .regentBackdrop(.field)
                .navigationTitle("Chats")
                .navigationBarTitleDisplayMode(.inline)
                .alert("Start a separate chat history?", isPresented: $confirmingSeparateHistory) {
                    Button("Start separate history") { model.startSeparateChatHistory() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your previous encrypted history stays on this iPhone. Open Chat threads to retry it or save a copy.")
                }
            }
        } else {
            chat
        }
    }

    private var chat: some View {
        NavigationStack {
            Group {
                if let thread = model.activeThread {
                    VStack(spacing: 0) {
                        if model.cloakPeer.connection?.confirmed == true || model.cloakCompanion.isPairedAndConfirmed {
                            CloakChatContinuityBar(model: model, transport: model.cloakCompanion)
                                .padding(.horizontal, RegentSpacing.md)
                                .padding(.top, RegentSpacing.xs)
                        }
                        ChatDetailView(model: model, thread: thread, modelTitle: modelTitle, openControlDeck: {
                            model.showingControlDeckSheet = true
                        }, draft: model.draft(for: thread.id))
                        .id(thread.id)
                    }
                } else if model.isHydratingHistory {
                    Color.clear
                } else {
                    RegentEmptyState(
                        title: "Start a private chat",
                        detail: "Ask Inkling a question on this iPhone.",
                        actionTitle: "New Chat",
                        action: { _ = model.createNewThread() }
                    )
                    .padding(RegentSpacing.md)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .regentBackdrop(model.activeThread == nil && !model.isHydratingHistory ? .field : .plain)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Chat threads", systemImage: "sidebar.left") {
                        showingThreadsDrawer = true
                    }
                    .accessibilityHint("Search or reopen an encrypted conversation.")
                }

                ToolbarItem(placement: .principal) {
                    Button {
                        model.showingModelPicker = true
                    } label: {
                        HStack(spacing: RegentSpacing.tight) {
                            VStack(spacing: 0) {
                                Text(modelTitle)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                if let localEffort, !typeSize.isAccessibilitySize {
                                    Text(localEffort.label)
                                        .font(.regentMedium(11, relativeTo: .caption))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                            }
                            Image(systemName: "chevron.down")
                                .font(.regentIconMicroBold)
                        }
                        .font(.regentDisplay(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .padding(.horizontal, RegentSpacing.content)
                        .padding(.vertical, RegentSpacing.xs)
                        .background(Color.regentScrim, in: Capsule())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(model.activeThread == nil)
                    .accessibilityLabel("Choose model, \(modelTitle)")
                    .accessibilityValue(localEffort.map { "\($0.label) reasoning" } ?? "")
                    .accessibilityHint("Choose a model or change Inkling’s reasoning effort.")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Quick Actions (⌘K)", systemImage: "command") { model.showingCommandPalette = true }
                        Button("New Chat", systemImage: "square.and.pencil") { _ = model.createNewThread() }
                        Divider()
                        Button("Cloak handoff", systemImage: "laptopcomputer.and.iphone") { model.showingCloakHandoff = true }
                        Button("Control Deck", systemImage: "cpu") { model.showingControlDeckSheet = true }
                        Button("Sampling & Prompt", systemImage: "slider.horizontal.3") { model.showingInspector = true }
                            .disabled(model.activeThread == nil)
                        Button("Settings", systemImage: "gearshape") { model.showingSettingsSheet = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Chat actions")
                    .accessibilityHint("Start a chat or open model controls and settings.")
                }
            }
            .sheet(isPresented: $showingThreadsDrawer) {
                ThreadListSheet(model: model)
            }
            .sheet(isPresented: $model.showingModelPicker) {
                if let thread = model.activeThread {
                    ModelPickerSheet(model: model, threadID: thread.id, currentRoute: thread.route)
                }
            }
            .sheet(isPresented: $model.showingInspector) {
                if let thread = model.activeThread {
                    InferenceInspectorSheet(model: model, thread: thread)
                }
            }
            .sheet(isPresented: $model.showingCloakHandoff) { CloakHandoffSheet(model: model) }
            .sheet(isPresented: $model.showingControlDeckSheet) {
                CloakControlDeckSheet(model: model)
            }
            .sheet(item: $model.pendingCloudReview, onDismiss: model.cancelPendingCloudReview) { prepared in
                CloudRequestReviewSheet(
                    prepared: prepared,
                    onSend: { model.approvePendingCloudReview() },
                    onCancel: { model.cancelPendingCloudReview() }
                )
            }
            .alert(
                "Switch provider to \(model.pendingProviderSwitch?.to.shortProviderName ?? "")?",
                isPresented: Binding(
                    get: { model.pendingProviderSwitch != nil },
                    set: { if !$0 { model.cancelProviderSwitch() } }
                ),
                presenting: model.pendingProviderSwitch
            ) { pending in
                Button("Start New Thread") {
                    model.confirmProviderSwitchNewThread(pending)
                }
                Button("Send All Thread Context") {
                    model.confirmProviderSwitchSendContext(pending)
                }
                Button("Cancel", role: .cancel) {
                    model.cancelProviderSwitch()
                }
            } message: { pending in
                Text("Start a fresh thread on \(pending.to.shortProviderName), or include this thread’s instructions and \(pending.priorMessageCount) earlier messages in the cloud request?")
            }
        }
    }
}

private struct ThreadListSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @State private var searchQuery = ""
    @State private var otherHistories: [URL] = []
    @State private var historyError: String?

    private var filteredThreads: [ChatThread] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return model.sortedThreads }
        return model.sortedThreads.filter { thread in
            thread.title.lowercased().contains(query)
                || thread.messages.contains { $0.text.lowercased().contains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                RegentSection {
                    ForEach(filteredThreads) { thread in
                        Button {
                            model.selectedThreadID = thread.id
                            dismiss()
                        } label: {
                            HStack(spacing: RegentSpacing.sm) {
                                if thread.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.regentIconMicro)
                                        .foregroundStyle(.regentAccent)
                                }
                                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                                    Text(thread.title)
                                        .font(.regentDisplay(17, relativeTo: .headline))
                                        .foregroundStyle(thread.id == model.selectedThreadID ? Color.regentChrome : chapter.key)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    HStack(spacing: RegentSpacing.compact) {
                                        Text(thread.route.shortProviderName)
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(
                                                thread.route.privacyBoundary.leavesDevice
                                                    ? chapter.key
                                                    : Color.regentSuccess
                                            )
                                        Text("\(thread.messages.filter { $0.role == .user || $0.role == .assistant }.count) msgs")
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentTextMuted)
                                        if thread.toolsEnabled {
                                            Text("Tools")
                                                .font(.regentMono(11, relativeTo: .caption2))
                                                .foregroundStyle(.regentAccent)
                                        }
                                    }
                                }
                                Spacer()
                                if thread.id == model.selectedThreadID {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.regentAccent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading) {
                            Button {
                                model.togglePinThread(id: thread.id)
                            } label: {
                                Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin")
                            }
                            .tint(chapter.key)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                model.deleteThread(id: thread.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button(thread.isPinned ? "Unpin Thread" : "Pin Thread", systemImage: thread.isPinned ? "pin.slash" : "pin") {
                                model.togglePinThread(id: thread.id)
                            }
                            ShareLink(
                                item: thread.exportMarkdown(),
                                subject: Text(thread.title),
                                message: Text("Exported from Regents Mobile")
                            ) {
                                Label("Export Markdown", systemImage: "square.and.arrow.up")
                            }
                            Divider()
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                model.deleteThread(id: thread.id)
                            }
                        }
                    }
                }
                .unboxed()
                if !otherHistories.isEmpty {
                    RegentSection("Other encrypted histories") {
                        ForEach(otherHistories, id: \.self) { url in
                            let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                            let title = url.lastPathComponent == "threads.sealed" ? "Original history" : date?.formatted() ?? "Earlier history"
                            HStack {
                                Button(title) {
                                    historyError = model.reopenChatHistory(at: url)
                                    if historyError == nil { dismiss() }
                                }
                                .disabled(model.historySwitchUnavailableReason != nil)
                                .accessibilityIdentifier("open-saved-chat-history")
                                Spacer()
                                ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                                    .accessibilityLabel("Save an encrypted copy of \(title)")
                            }
                            .buttonStyle(.borderless)
                        }
                        if let reason = model.historySwitchUnavailableReason { Text(reason) }
                        if let historyError { Text(historyError) }
                    }
                    .unboxed()
                }
            }
            .onAppear { otherHistories = model.otherChatHistoryURLs() }
            .searchable(text: $searchQuery, prompt: "Search encrypted chats")
            .regentGroupedList(.plain)
            .navigationTitle("Encrypted Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        _ = model.createNewThread()
                        dismiss()
                    } label: {
                        Label("New Chat", systemImage: "plus")
                    }
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
    }
}
