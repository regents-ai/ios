import RegentsCore
import RegentsInkling
import SwiftUI

struct ChatTabView: View {
    @Bindable var model: AppModel
    @State private var showingThreadsDrawer = false
    @State private var showingModelPicker = false
    @State private var showingInspector = false

    private var modelTitle: String {
        guard let route = model.activeThread?.route else { return "Inkling 2 Mini" }
        if case .onDeviceInkling = route { return "Inkling 2 Mini" }
        return route.displayTitle
    }

    var body: some View {
        NavigationStack {
            Group {
                if let thread = model.activeThread {
                    ChatDetailView(model: model, thread: thread, openControlDeck: {
                        model.showingControlDeckSheet = true
                    })
                } else {
                    RegentEmptyState(
                        symbol: "bubble.left.and.text.bubble.right",
                        title: "Start a private chat",
                        detail: "Ask Inkling a question on this iPhone.",
                        actionTitle: "New Chat",
                        action: { _ = model.createNewThread() }
                    )
                    .padding(RegentSpacing.md)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.regentBg)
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
                        showingModelPicker = true
                    } label: {
                        HStack(spacing: 6) {
                            ViewThatFits(in: .horizontal) {
                                Text(modelTitle).fixedSize(horizontal: true, vertical: false)
                                Text(model.activeThread?.route.shortProviderName ?? "Model")
                                Image(systemName: "cpu")
                            }
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.thinMaterial, in: Capsule())
                        .overlay { Capsule().strokeBorder(Color.regentBorder, lineWidth: 0.5) }
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(model.activeThread == nil)
                    .accessibilityLabel("Choose model, \(modelTitle)")
                    .accessibilityHint("Shows local and cloud models with their privacy details.")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("New Chat", systemImage: "square.and.pencil") { _ = model.createNewThread() }
                        Divider()
                        Button("Control Deck", systemImage: "cpu") { model.showingControlDeckSheet = true }
                        Button("Sampling & Prompt", systemImage: "slider.horizontal.3") { showingInspector = true }
                            .disabled(model.activeThread == nil)
                        Button("Settings", systemImage: "gearshape") { model.showingSettingsSheet = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Chat actions")
                    .accessibilityHint("Start a chat or open model controls and settings.")
                }
            }
            #if DEBUG
            .onAppear {
                if model.previewMode == .modelPicker { showingModelPicker = true }
                if model.previewMode == .inspector { showingInspector = true }
            }
            #endif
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
                                    .fixedSize(horizontal: false, vertical: true)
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
