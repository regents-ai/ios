import RegentsCore
import RegentsInkling
import SwiftUI

struct ChatTabView: View {
    @Bindable var model: AppModel
    @State private var showingThreadsDrawer = false
    @State private var showingModelPicker = false
    @State private var showingInspector = false

    var body: some View {
        NavigationStack {
            Group {
                if let thread = model.activeThread {
                    ChatDetailView(
                        model: model,
                        thread: thread,
                        openModelPicker: { showingModelPicker = true },
                        openControlDeck: { model.showingControlDeckSheet = true },
                        openInspector: { showingInspector = true }
                    )
                } else {
                    ContentUnavailableView(
                        "Start a Private Chat",
                        systemImage: "bubble.left.and.text.bubble.right",
                        description: Text("Run Inkling 2 Mini locally on your iPhone, or switch to Venice Private/TEE and Boundless MPP.")
                    )
                }
            }
            .background(Color.regentBg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        showingThreadsDrawer = true
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .accessibilityLabel("Chat threads")

                    Button {
                        model.showingControlDeckSheet = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: model.allowedConnections == .localOnly ? "lock.iphone" : "cpu")
                            if model.engineSnapshot.phase == .ready || model.engineSnapshot.phase == .generating {
                                Circle()
                                    .fill(Color.regentSuccess)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                    .accessibilityLabel("Cloak Control Deck")
                }

                ToolbarItem(placement: .principal) {
                    Button {
                        showingModelPicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Text(model.activeThread?.route.displayTitle ?? "Inkling 2 Mini")
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentText)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.regentSurface)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.regentBorder.opacity(0.7), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showingInspector = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Model parameters and system prompt")

                    Button {
                        _ = model.createNewThread()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New chat")
                }
            }
            .sheet(isPresented: $showingThreadsDrawer) {
                ThreadListSheet(model: model)
            }
            .sheet(isPresented: $showingModelPicker) {
                if let thread = model.activeThread {
                    ModelPickerSheet(model: model, threadID: thread.id, currentRoute: thread.route)
                }
            }
            .sheet(isPresented: $showingInspector) {
                if let thread = model.activeThread {
                    InferenceInspectorSheet(model: model, thread: thread)
                }
            }
            .sheet(isPresented: $model.showingControlDeckSheet) {
                CloakControlDeckSheet(model: model)
            }
            .sheet(item: $model.pendingCloudReview) { prepared in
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
            ) { _ in
                Button("Start New Thread") {
                    model.confirmProviderSwitchNewThread()
                }
                Button("Send All Thread Context") {
                    model.confirmProviderSwitchSendContext()
                }
                Button("Cancel", role: .cancel) {
                    model.cancelProviderSwitch()
                }
            } message: { pending in
                Text("This thread has \(pending.priorMessageCount) earlier message(s) from \(pending.from.shortProviderName). Start a fresh thread on \(pending.to.shortProviderName), or send the existing context (shielded by Privacy Shield)?")
            }
        }
    }
}

private struct ThreadListSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchQuery = ""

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
                ForEach(filteredThreads) { thread in
                    Button {
                        model.selectedThreadID = thread.id
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            if thread.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.regentAccent)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(thread.title)
                                    .font(.regentMedium(15))
                                    .foregroundStyle(Color.regentText)
                                    .lineLimit(1)
                                HStack(spacing: 8) {
                                    Text(thread.route.shortProviderName)
                                        .font(.regentMono(11, relativeTo: .caption2))
                                        .foregroundStyle(
                                            thread.route.privacyBoundary.leavesDevice
                                                ? Color.regentAccent
                                                : Color.regentSuccess
                                        )
                                    Text("\(thread.messages.filter { $0.role == .user || $0.role == .assistant }.count) msgs")
                                        .font(.regentMono(11, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentTextMuted)
                                    if thread.toolsEnabled {
                                        Text("Tools")
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentAccent)
                                    }
                                }
                            }
                            Spacer()
                            if thread.id == model.selectedThreadID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.regentAccent)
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
                        .tint(Color.regentAccent)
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
            .searchable(text: $searchQuery, prompt: "Search encrypted chats")
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
            .navigationTitle("Encrypted Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        dismiss()
                        model.showingSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    Button {
                        _ = model.createNewThread()
                        dismiss()
                    } label: {
                        Label("New Chat", systemImage: "plus")
                    }
                }
            }
        }
    }
}
