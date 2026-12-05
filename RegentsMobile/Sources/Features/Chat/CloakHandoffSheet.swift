import RegentsCore
import SwiftUI

struct CloakHandoffSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var review: Review?
    @State private var error: String?
    @State private var working = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Review: Identifiable {
        let snapshot: CloakTranscript
        let peer: UUID
        let name: String
        let source: UUID?
        var id: UUID { snapshot.id }
    }

    var body: some View {
        NavigationStack {
            List {
                if let peer = model.cloakPeer.connection {
                    RegentSection("Your desktop") {
                        LabeledContent(peer.name, value: peer.confirmed ? "Paired" : "Awaiting approval")
                        Text(verbatim: peer.origin.host ?? "").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                        if !peer.confirmed { Text("Approve this iPhone in Cloak on your desktop.") }
                        Button("Refresh") { Task { await model.syncCloak() } }
                        Button("Disconnect", role: .destructive) {
                            run { try await model.cloakPeer.disconnect() }
                        }
                        .disabled(model.exchangingCloak)
                        if !peer.confirmed {
                            Button("Discard invitation", role: .destructive) { model.cloakPeer.clear() }
                        }
                    }
                    if peer.confirmed {
                        if let thread = model.activeThread, !thread.messages.isEmpty {
                            RegentSection("Send to " + peer.name) {
                                if thread.pendingCloakTransfer == nil {
                                    Button("Review conversation") { prepare(thread, peer: peer, compare: false) }
                                    if thread.messages.contains(where: { $0.role == .user }) {
                                        Button("Compare answers to latest question") { prepare(thread, peer: peer, compare: true) }
                                    }
                                }
                            }
                        }
                        if !model.cloakPeer.incoming.isEmpty {
                            RegentSection("From " + peer.name) {
                                ForEach(model.cloakPeer.incoming) { transfer in
                                    Button(transfer.title) {
                                        review = Review(snapshot: transfer, peer: peer.id, name: peer.name, source: nil)
                                    }
                                    .accessibilityIdentifier("cloak-delivery-" + transfer.id.uuidString)
                                }
                            }
                        }
                    }
                } else {
                    RegentSection("Pair your desktop") {
                        Text("Connect both devices to your Tailscale network. Open iPhone handoff in Cloak and copy its pairing invitation.")
                        PasteButton(payloadType: String.self) { strings in
                            guard let value = strings.first, let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                                error = "Paste a pairing invitation from Cloak."; return
                            }
                            do { try model.cloakPeer.review(url) } catch { self.error = error.localizedDescription }
                        }
                        if let invite = model.cloakPeer.invitation {
                            Text(invite.origin.absoluteString).textSelection(.enabled)
                            Button("Pair with this desktop") { run { try await model.cloakPeer.pair(invite) } }
                        }
                    }
                }
                let queued = model.threads.filter { $0.pendingCloakTransfer != nil }
                if !queued.isEmpty {
                    RegentSection("Waiting to send") {
                        ForEach(queued) { thread in
                            VStack(alignment: .leading) {
                                Text(thread.pendingCloakTransfer?.title ?? thread.title)
                                Button("Cancel queued send", role: .destructive) {
                                    do { try model.removeQueuedCloak(thread.id) } catch { self.error = error.localizedDescription }
                                }.disabled(model.exchangingCloak)
                            }
                        }
                    }
                }
                if let current = model.activeThread { comparison(current) }
                if model.lastCloakDelivery != nil || model.cloakPeer.notice != nil {
                    RegentSection {
                        if let delivered = model.lastCloakDelivery { Text(delivered).foregroundStyle(Color.regentTextMuted) }
                        if let notice = model.cloakPeer.notice { Text(notice).foregroundStyle(Color.regentTextMuted) }
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Cloak handoff")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $review) { item in
                NavigationStack {
                    List {
                        RegentSection {
                            Text(item.source == nil ? "Save a separate copy on this iPhone." : "Only the text below will be sent to the paired desktop. Attachments, drafts and private instructions stay here.")
                        }
                        RegentSection(item.snapshot.title) {
                            ForEach(item.snapshot.messages) { message in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(message.role == .user ? "You" : message.model ?? "Assistant")
                                        .font(.regentSemiBold(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                                    Text(verbatim: message.text).textSelection(.enabled)
                                }
                            }
                        }
                        RegentSection {
                            if let error { Text(error).foregroundStyle(Color.regentError) }
                            Button(item.source == nil ? "Continue on iPhone" : "Send to " + item.name) {
                                run {
                                    if let id = item.source {
                                        try model.queueCloak(item.snapshot, from: id, to: item.peer)
                                        review = nil
                                        await model.syncCloak()
                                    } else {
                                        try await model.openCloak(item.snapshot, from: item.peer)
                                        review = nil
                                        dismiss()
                                    }
                                }
                            }.disabled(working)
                        }
                    }
                    .regentGroupedList(.plain)
                    .navigationTitle(item.source == nil ? "From " + item.name : "Review handoff")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { review = nil } } }
                }
                .presentationBackground(Color.regentBg)
            }
            .alert("Cloak handoff", isPresented: Binding(get: { error != nil && review == nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    if !working { await model.syncCloak() }
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
        }
        .presentationBackground(Color.regentBg)
    }

    private func prepare(_ thread: ChatThread, peer: CloakPeer.Connection, compare: Bool) {
        let snapshot = CloakTranscript(reviewing: thread, excluding: model.streamingMessageID, throughLastQuestion: compare)
        do {
            try snapshot.validate()
            guard !compare || snapshot.messages.last?.role == .user else { throw CloakPeerError("Choose a question with visible text.") }
            error = nil
            review = Review(snapshot: snapshot, peer: peer.id, name: peer.name, source: thread.id)
        } catch { self.error = "This chat needs visible text and must fit in a 1 MB handoff of up to 512 messages." }
    }

    @ViewBuilder private func comparison(_ current: ChatThread) -> some View {
        let family = current.cloakThreadID ?? current.id
        let transcript = CloakTranscript(reviewing: current, excluding: model.streamingMessageID, throughLastQuestion: true)
        if let question = transcript.messages.last, question.role == .user {
            let answers = model.threads.compactMap { thread -> (UUID, CloakTranscript.Message)? in
                guard (thread.cloakThreadID ?? thread.id) == family else { return nil }
                let messages = CloakTranscript(reviewing: thread, excluding: model.streamingMessageID, throughLastQuestion: false).messages
                let count = transcript.messages.count
                guard messages.count > count, messages.prefix(count).elementsEqual(transcript.messages),
                      messages[count].role == .assistant else { return nil }
                return (thread.id, messages[count])
            }
            let unique = answers.enumerated().filter { index, answer in !answers.prefix(index).contains { $0.1.id == answer.1.id } }.map(\.element)
            if unique.count > 1 {
                RegentSection("Compare replies") {
                    Text(verbatim: question.text).font(.regentDisplay(17, relativeTo: .headline))
                    let columns = width == .regular && !typeSize.isAccessibilitySize ? 2 : 1
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: columns), alignment: .leading, spacing: 16) {
                        ForEach(unique, id: \.0) { answer in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(answer.1.model ?? "Assistant").font(.regentSemiBold(14, relativeTo: .subheadline))
                                Text(verbatim: answer.1.text).textSelection(.enabled)
                                Button("Continue this conversation") { model.selectedThreadID = answer.0; dismiss() }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}
