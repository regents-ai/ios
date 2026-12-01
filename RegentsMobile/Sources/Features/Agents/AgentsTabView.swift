import RegentsCore
import SwiftUI
import UIKit

struct AgentsTabView: View {
    @Bindable var model: AppModel
    @State private var showingPairSheet = false
    @State private var showingAddAddressSheet = false
    @State private var agentToFund: MobileAgent?
    @State private var agentToRename: MobileAgent?
    @State private var renameDraft = ""

    var body: some View {
        NavigationStack {
            Group {
                if !model.isSignedIn {
                    signedOutState
                } else if model.agents.isEmpty && !model.isRefreshingAgents {
                    emptyAgentsState
                } else {
                    List {
                        if !model.agentBalancesAvailable {
                            Section {
                                Label("Base USDC balances are temporarily unavailable; showing cached agent list.", systemImage: "exclamationmark.triangle")
                                    .font(.regentBody(12))
                                    .foregroundStyle(Color.regentWarning)
                            }
                        }

                        Section {
                            ForEach(model.agents) { agent in
                                AgentRowView(
                                    agent: agent,
                                    onSendUSDC: { agentToFund = agent },
                                    onRename: {
                                        renameDraft = agent.name
                                        agentToRename = agent
                                    },
                                    onRemove: {
                                        Task { try? await model.removeAgent(id: agent.id) }
                                    }
                                )
                            }
                        } header: {
                            Text("My Regents Agents")
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Color.regentBg)
                    .refreshable {
                        await model.refreshAgents()
                    }
                }
            }
            .navigationTitle("Agents")
            .toolbar {
                if model.isSignedIn {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button {
                                showingPairSheet = true
                            } label: {
                                Label("Pair Agent (SIWA Code)", systemImage: "qrcode.viewfinder")
                            }
                            Button {
                                showingAddAddressSheet = true
                            } label: {
                                Label("Add Address Only", systemImage: "plus.circle")
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add or pair agent")
                    }
                }
            }
            .sheet(isPresented: $showingPairSheet) {
                PairAgentSheet(model: model)
            }
            .sheet(isPresented: $showingAddAddressSheet) {
                AddAgentAddressSheet(model: model)
            }
            .sheet(item: $agentToFund) { agent in
                SendUSDCSheet(model: model, initialRecipient: agent)
            }
            .alert("Rename Agent", isPresented: Binding(
                get: { agentToRename != nil },
                set: { if !$0 { agentToRename = nil } }
            )) {
                TextField("Agent name", text: $renameDraft)
                Button("Cancel", role: .cancel) { agentToRename = nil }
                Button("Save") {
                    guard let target = agentToRename else { return }
                    let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    agentToRename = nil
                    guard !trimmed.isEmpty else { return }
                    Task { try? await model.renameAgent(id: target.id, name: trimmed) }
                }
            }
        }
    }

    private var signedOutState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "Sign In to Manage Agents",
                systemImage: "cpu",
                description: Text("Pair autonomous Regents agents via SIWA to monitor their Base USDC balances and receive payment requests.")
            )
            Button("Sign In") {
                model.showingSignInSheet = true
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.regentBg)
    }

    private var emptyAgentsState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "No Agents Yet",
                systemImage: "sparkles",
                description: Text("Pair a Muse, Grok Bot, or Hermes agent with a 10-minute SIWA code, or watch any Base address.")
            )
            VStack(spacing: 10) {
                Button("Pair an Agent") { showingPairSheet = true }
                    .buttonStyle(RegentPrimaryButtonStyle())
                Button("Add by Base Address") { showingAddAddressSheet = true }
                    .buttonStyle(RegentSecondaryButtonStyle())
            }
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.regentBg)
    }
}

private struct AgentRowView: View {
    let agent: MobileAgent
    let onSendUSDC: () -> Void
    let onRename: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: agent.kind.systemSymbol)
                .font(.title3)
                .foregroundStyle(Color.regentAccent)
                .frame(width: 36, height: 36)
                .background(Color.regentAccent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(agent.name)
                        .font(.regentSemiBold(15))
                        .foregroundStyle(Color.regentText)
                    Text(agent.trust.label)
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(agent.trust == .paired ? Color.regentSuccess : Color.regentTextMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (agent.trust == .paired ? Color.regentSuccess : Color.regentTextMuted)
                                .opacity(0.14)
                        )
                        .clipShape(Capsule())
                }
                Text(EVMAddress(agent.walletAddress)?.shortDisplay ?? agent.walletAddress)
                    .font(.regentMono(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(agent.usdcBalance.map { "$\($0)" } ?? "—")
                    .font(.regentSemiBold(15))
                    .foregroundStyle(Color.regentText)
                Text("USDC")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Send Base USDC", systemImage: "arrow.up.right", action: onSendUSDC)
            Button("Copy Base Address", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = agent.walletAddress
            }
            Button("Rename", systemImage: "pencil", action: onRename)
            Button("Remove Agent", systemImage: "trash", role: .destructive, action: onRemove)
        }
        .swipeActions(edge: .trailing) {
            Button("Remove", role: .destructive, action: onRemove)
            Button("Send", action: onSendUSDC).tint(Color.regentAccent)
        }
    }
}

// MARK: - SIWA Agent Pairing Sheet (10-Min Code + Live Poll + Confirm)

private struct PairAgentSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var kind: AgentKind = .muse
    @State private var issued: PairingCodeIssued?
    @State private var status: PairingCodeStatus?
    @State private var isWorking = false
    @State private var localError: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                if let issued {
                    Section("1. Run on Your Agent") {
                        Text(issued.code)
                            .font(.regentMono(24, relativeTo: .title2))
                            .foregroundStyle(Color.regentAccent)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 6)

                        let command = "regents pair --code \(issued.code)"
                        Text(command)
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .textSelection(.enabled)

                        Button {
                            UIPasteboard.general.string = command
                            copied = true
                        } label: {
                            Label(copied ? "Copied Command" : "Copy Pair Command", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    }

                    Section("2. Verification Status") {
                        switch status?.status {
                        case .awaitingConfirmation:
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Agent signed in with SIWA!", systemImage: "checkmark.seal.fill")
                                    .font(.regentSemiBold(14))
                                    .foregroundStyle(Color.regentSuccess)
                                if let wallet = status?.walletAddress {
                                    Text("Wallet: \(wallet)")
                                        .font(.regentMono(12))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                                Button("Confirm Pairing") {
                                    Task { await confirm(code: issued.code) }
                                }
                                .buttonStyle(RegentPrimaryButtonStyle())
                                .disabled(isWorking)
                            }
                        case .gone:
                            Text("This pairing code expired. Close and generate a new code.")
                                .font(.regentBody(13))
                                .foregroundStyle(Color.regentError)
                        default:
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Waiting for agent signature (10-minute window)…")
                                    .font(.regentBody(13))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                        }
                    }
                } else {
                    Section("Agent Identity") {
                        TextField("Agent Name (e.g. Muse Alpha)", text: $name)
                        Picker("Kind", selection: $kind) {
                            ForEach(AgentKind.allCases) { item in
                                Label(item.displayName, systemImage: item.systemSymbol).tag(item)
                            }
                        }
                    }

                    Section {
                        Button {
                            Task { await issueCode() }
                        } label: {
                            if isWorking {
                                ProgressView()
                            } else {
                                Text("Generate 10-Minute Pairing Code")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                    }
                }

                if let localError {
                    Section {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
            .navigationTitle("Pair Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if let code = issued?.code {
                            Task { await model.discardAgentPairing(code: code) }
                        }
                        dismiss()
                    }
                }
            }
            .task(id: issued?.code) {
                guard let code = issued?.code else { return }
                while !Task.isCancelled {
                    if let next = try? await model.pollAgentPairing(code: code) {
                        status = next
                        if next.status == .awaitingConfirmation || next.status == .gone {
                            break
                        }
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    private func issueCode() async {
        localError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            issued = try await model.startAgentPairing(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                kind: kind
            )
        } catch {
            localError = error.localizedDescription
        }
    }

    private func confirm(code: String) async {
        localError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await model.confirmAgentPairing(code: code)
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}

// MARK: - Add Address-Only Agent Sheet

private struct AddAgentAddressSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var kind: AgentKind = .other
    @State private var addressText = ""
    @State private var isSubmitting = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Address-Only Agent") {
                    TextField("Name", text: $name)
                    Picker("Kind", selection: $kind) {
                        ForEach(AgentKind.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    TextField("0x… Base Wallet Address", text: $addressText)
                        .font(.regentMono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if let localError {
                    Section {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                Section {
                    Button {
                        Task { await addAgent() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("Add Agent")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(
                        isSubmitting
                            || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || EVMAddress(addressText) == nil
                    )
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
            .navigationTitle("Add Base Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func addAgent() async {
        guard let addr = EVMAddress(addressText) else { return }
        localError = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            _ = try await model.addAgent(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                kind: kind,
                address: addr
            )
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}
