import RegentsCore
import StoreKit
import SwiftUI
import UIKit

struct AgentsTabView: View {
    @Bindable var model: AppModel
    @Namespace private var agentsZoom
    @State private var showingPairSheet = false
    @State private var showingAddAddressSheet = false
    @State private var showingScreenshotSearch = false
    @State private var agentToFund: MobileAgent?
    @State private var agentForSpendPolicy: MobileAgent?
    @State private var agentToRename: MobileAgent?
    @State private var renameDraft = ""

    var body: some View {
        NavigationStack {
            List {
                if model.allowsLiveActions || writingPreviewCheckout != nil {
                    RegentSection("Techtree") {
                        NavigationLink {
                            writingTrainingDestination
                                .navigationTransition(.zoom(sourceID: "tweet-writer", in: agentsZoom))
                        } label: {
                            Label("Tweet Writer", systemImage: "pencil.and.list.clipboard")
                        }
                        .matchedTransitionSource(id: "tweet-writer", in: agentsZoom)
                        .accessibilityIdentifier("writing-training-open")
                    }
                    .unboxed()
                }

                RegentSection("On your Mac") {
                    NavigationLink {
                        ScreenshotSearchView(model: model)
                            .navigationTransition(.zoom(sourceID: "screenshot-search", in: agentsZoom))
                    } label: {
                        Label("Find screenshots", systemImage: "photo.on.rectangle.angled")
                    }
                    .matchedTransitionSource(id: "screenshot-search", in: agentsZoom)
                    .accessibilityIdentifier("screenshot-search-open")
                }
                .unboxed()

                if !model.isSignedIn {
                    signedOutState
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if model.agents.isEmpty && !model.isRefreshingAgents {
                    emptyAgentsState
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    if !model.agentBalancesAvailable {
                        RegentSection {
                            Label("Base USDC balances are temporarily unavailable; showing cached agent list.", systemImage: "exclamationmark.triangle")
                                .font(.regentBody(12))
                                .foregroundStyle(Color.regentWarning)
                        }
                        .unboxed()
                    }

                    RegentSection("Base wallets") {
                        ForEach(Array(model.agents.enumerated()), id: \.element.id) { index, agent in
                            AgentRowView(
                                agent: agent,
                                rank: index + 1,
                                hideBalances: model.hideBalances,
                                spendPolicy: model.spendPolicies.first(where: { $0.subjectId == agent.id }),
                                onSendUSDC: { agentToFund = agent },
                                onSpendGuardrails: { agentForSpendPolicy = agent },
                                onRename: {
                                    renameDraft = agent.name
                                    agentToRename = agent
                                },
                                allowsChanges: model.allowsLiveActions,
                                onRemove: {
                                    Task { try? await model.removeAgent(id: agent.id) }
                                }
                            )
                            .listRowInsets(RegentListInsets.trailingAction)
                        }
                    }
                    .unboxed()
                }
            }
            .listStyle(.plain)
            .regentGroupedList(.glows)
            .refreshable {
                guard model.isSignedIn, model.allowsLiveActions else { return }
                await model.refreshAgents()
                await model.refreshSpendPolicies()
            }
            .navigationTitle("Agents")
            .navigationBarTitleDisplayMode(.inline)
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
            .sheet(item: $agentForSpendPolicy) { agent in
                AgentSpendPolicySheet(
                    policy: model.spendPolicy(for: agent),
                    hideBalances: model.hideBalances
                ) { updated in
                    try await model.saveSpendPolicy(updated)
                }
            }
            .navigationDestination(isPresented: $showingScreenshotSearch) {
                ScreenshotSearchView(model: model)
            }
            .onChange(of: model.shouldOpenScreenshotSearch, initial: true) { _, shouldOpen in
                guard shouldOpen else { return }
                model.shouldOpenScreenshotSearch = false
                showingScreenshotSearch = true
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

    private var writingPreviewCheckout: Bool? {
        #if DEBUG
        if model.previewMode == .writingTraining { return true }
        if model.previewMode == .writingTrainingOutsideUS { return false }
        #endif
        return nil
    }

    @ViewBuilder
    private var writingTrainingDestination: some View {
        #if DEBUG
        if let writingPreviewCheckout {
            WritingModelTrainingPreview(canOpenCheckout: writingPreviewCheckout)
        } else {
            LiveWritingModelTrainingView(model: model)
        }
        #else
        LiveWritingModelTrainingView(model: model)
        #endif
    }

    private var signedOutState: some View {
        RegentEmptyState(
            title: "Agent wallets",
            detail: "Sign in to pair a Regent agent, track its Base balance, and receive its payment requests.",
            actionTitle: "Sign In"
        ) { model.showingSignInSheet = true }
    }

    private var emptyAgentsState: some View {
        RegentEmptyState(
            title: "Pair your first agent",
            detail: "Connect an agent with a one-time SIWA code. You can also watch a Base address from the Add menu.",
            actionTitle: "Pair an Agent"
        ) { showingPairSheet = true }
    }
}

private struct LiveWritingModelTrainingView: View {
    let model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var canOpenCheckout = false

    var body: some View {
        WritingModelTrainingView(
            service: model.writingModelOrders,
            showSignIn: { model.showingSignInSheet = true },
            isSignedIn: model.isSignedIn,
            canOpenCheckout: canOpenCheckout,
            openOrder: open
        )
        .id(model.session?.privyUserID)
        .task {
            canOpenCheckout = await Storefront.current?.countryCode == "USA"
            for await storefront in Storefront.updates {
                canOpenCheckout = storefront.countryCode == "USA"
            }
        }
    }

    private func open(_ order: WritingModelOrder) {
        let account = model.session?.privyUserID
        Task {
            if [.needsExamples, .choosePayment, .awaitingPayment].contains(order.stage) {
                canOpenCheckout = await Storefront.current?.countryCode == "USA"
                if !canOpenCheckout { return }
            }
            if order.stage == .awaitingPayment,
               (order.quote?.expiresAt ?? .distantPast) <= .now { return }
            if let account, model.session?.privyUserID == account,
               let url = model.writingModelOrders.verifiedWebsiteURL(for: order) {
                openURL(url)
            }
        }
    }
}

private struct AgentRowView: View {
    let agent: MobileAgent
    let rank: Int
    let hideBalances: Bool
    let spendPolicy: RegentSpendPolicy?
    let onSendUSDC: () -> Void
    let onSpendGuardrails: () -> Void
    let onRename: () -> Void
    let allowsChanges: Bool
    let onRemove: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.regentChapter) private var chapter
    @State private var copies = 0

    var body: some View {
        // At accessibility sizes the rank sits above the name so a long word keeps the full width.
        let stacked = typeSize.isAccessibilitySize
        HStack(spacing: RegentSpacing.content) {
            HStack(spacing: RegentSpacing.content) {
                if !stacked { rankLabel }
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    if stacked { rankLabel }
                    Text(agent.name)
                        .font(.regentDisplay(17, relativeTo: .headline))
                        .foregroundStyle(.regentText)
                        .lineLimit(2)
                    HStack(spacing: RegentSpacing.xs) {
                        Text(agent.trust.label)
                            .font(.regentMedium(13, relativeTo: .footnote))
                            .foregroundStyle(statusColor)
                        Text(EVMAddress(agent.walletAddress)?.shortDisplay ?? agent.walletAddress)
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .lineLimit(1)
                    }
                    if let policy = spendPolicy {
                        Text(policy.isPaused ? "Guardrail · Paused" : "Guardrail · \(policy.dailyAutoApproveLimitUSDC.formattedUSD)/day")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(policy.isPaused ? Color.regentWarning : Color.regentTextMuted)
                    }
                    if stacked { balance(alignment: .leading) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !stacked { balance(alignment: .trailing) }
            }
            .accessibilityElement(children: .combine)
            Menu { actions } label: {
                Image(systemName: "ellipsis")
                    .font(.regentIconAction)
                    .foregroundStyle(Color.regentChrome)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Actions for \(agent.name)")
        }
        .padding(.vertical, RegentSpacing.sm)
        .frame(minHeight: 79)
        .contentShape(Rectangle())
        .contextMenu { actions }
        .swipeActions(edge: .trailing) {
            if allowsChanges { Button("Remove", role: .destructive, action: onRemove) }
            Button("Send", action: onSendUSDC).tint(chapter.key)
        }
        .sensoryFeedback(.success, trigger: copies)
    }

    private var rankLabel: some View {
        Text(rank, format: .number.precision(.integerLength(2)))
            .font(.regentEyebrow(15, relativeTo: .subheadline))
            .foregroundStyle(.regentKeyMuted)
            .monospacedDigit()
            .accessibilityHidden(true)
    }

    private func balance(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(hideBalances ? "••••" : (agent.usdcBalance.map { "$\($0)" } ?? "—"))
                .font(.regentNumeral(17, relativeTo: .headline))
                .foregroundStyle(.regentText)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: agent.usdcBalance)
            Text("USDC")
                .font(.regentMono(10, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            hideBalances
                ? "Balance hidden"
                : (agent.usdcBalance.map { "\($0) USDC" } ?? "Balance unavailable")
        )
    }

    private var statusColor: Color { agent.trust == .paired ? .regentSuccess : .regentTextMuted }

    @ViewBuilder private var actions: some View {
        Button("Send Base USDC", systemImage: "arrow.up.right", action: onSendUSDC)
        Button("Spend Guardrails", systemImage: "gauge.with.dots.needle.67percent", action: onSpendGuardrails)
        Button("Copy Base Address", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = agent.walletAddress
            copies += 1
        }
        Button("Rename", systemImage: "pencil", action: onRename).disabled(!allowsChanges)
        Button("Remove Agent", systemImage: "trash", role: .destructive, action: onRemove)
            .disabled(!allowsChanges)
    }
}

// MARK: - SIWA Agent Pairing Sheet (10-Min Code + Live Poll + Confirm)

private struct PairAgentSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    @State private var name = ""
    @State private var kind: AgentKind = .muse
    @State private var paired = false
    @State private var issued: PairingCodeIssued?
    @State private var expired = false
    @State private var status: PairingCodeStatus?
    @State private var isWorking = false
    @State private var localError: String?
    @State private var copies = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var step: Int {
        if paired { return 3 }
        return issued == nil ? 1 : 2
    }

    private func expiry(_ issued: PairingCodeIssued) -> Date? {
        let timestamp = status?.expiresAt ?? issued.expiresAt
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
            ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
    }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection {
                    HStack(alignment: .top, spacing: RegentSpacing.sm) {
                        ForEach(Array(["Code", "Agent Auth", "Live"].enumerated()), id: \.offset) { index, title in
                            let position = index + 1
                            VStack(spacing: RegentSpacing.tight) {
                                Image(systemName: position < step ? "checkmark.circle.fill" : "\(position).circle")
                                Text(title)
                                    .font(.regentMedium(13, relativeTo: .footnote))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity)
                            .foregroundStyle(position <= step ? chapter.key : Color.regentTextMuted)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Step \(position), \(title)")
                            .accessibilityValue(position == step ? "Current" : position < step ? "Complete" : "Upcoming")
                        }
                    }
                    .padding(.vertical, RegentSpacing.tight)
                }
                if paired {
                    RegentSection {
                        Label("Agent paired", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(Color.regentSuccess)
                    }
                } else if let issued {
                    RegentSection("Run on your agent") {
                        Text(issued.code)
                            .font(.regentMono(24, relativeTo: .title2))
                            .textSelection(.enabled)
                            .foregroundStyle(.regentAccent)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, RegentSpacing.xs)

                        if let deadline = expiry(issued), status?.status != .gone {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let seconds = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                                LabeledContent("Code expires") {
                                    Text(seconds > 0 ? String(format: "%d:%02d", seconds / 60, seconds % 60) : "Expired")
                                        .font(.regentMono(13))
                                        .monospacedDigit()
                                        .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                                }
                            }
                        }

                        Text("Run the command in a terminal with uv and your agent’s signing key. Enter the code above when prompted, then check the wallet address here before confirming.")
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentTextMuted)

                        Button {
                            copyPairingCommand()
                        } label: {
                            Label(copies > 0 ? "Copied Command" : "Copy Pair Command", systemImage: copies > 0 ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(expired || status?.status == .gone || status?.status == .awaitingConfirmation)
                        Link("Set up an agent signing key", destination: URL(string: "https://siwa.regents.sh/skill.md")!)
                    }

                    RegentSection("Verification") {
                        switch expired ? .gone : status?.status {
                        case .awaitingConfirmation:
                            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                                Label("Agent signature verified", systemImage: "checkmark.seal.fill")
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
                            HStack(spacing: RegentSpacing.sm) {
                                ProgressView().controlSize(.small)
                                Text("Waiting for the agent to sign…")
                                    .font(.regentBody(13))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                        }
                    }
                } else {
                    RegentSection("Agent Identity") {
                        TextField("Agent Name (e.g. Muse Alpha)", text: $name)
                        Picker("Kind", selection: $kind) {
                            ForEach(AgentKind.allCases) { item in
                                Label(item.displayName, systemImage: item.systemSymbol).tag(item)
                            }
                        }
                    }

                    RegentSection {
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
                        .disabled(!model.allowsLiveActions || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                    }
                }

                if let localError {
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Pair Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(paired ? "Done" : "Cancel") {
                        if !paired, let code = issued?.code {
                            Task { await model.discardAgentPairing(code: code) }
                        }
                        dismiss()
                    }
                    .disabled(isWorking)
                }
            }
            .task(id: issued.flatMap(expiry)) {
                guard let issued, let deadline = expiry(issued) else { return }
                expired = false
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
                expired = true
            }
            .task(id: issued?.code) {
                guard let issued else { return }
                while !Task.isCancelled {
                    if let deadline = expiry(issued), deadline <= .now { break }
                    if let next = try? await model.pollAgentPairing(code: issued.code) {
                        status = next
                        if next.status == .awaitingConfirmation || next.status == .gone {
                            break
                        }
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        .sensoryFeedback(.success, trigger: paired)
        .sensoryFeedback(.success, trigger: copies)
        .regentSheet()
    }

    private func copyPairingCommand() {
        guard let url = Bundle.main.url(forResource: "pair-agent", withExtension: "txt"),
              let template = try? String(contentsOf: url, encoding: .utf8) else {
            localError = "The pairing command is missing from this installation."
            return
        }
        let base = model.apiBaseURL.absoluteString.replacingOccurrences(of: "'", with: "%27")
        UIPasteboard.general.string = template.replacingOccurrences(of: "{MOBILE_API_URL}", with: base)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        copies += 1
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
        if let issued, let deadline = expiry(issued), deadline <= .now {
            expired = true
            return
        }
        localError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await model.confirmAgentPairing(code: code)
            paired = true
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
                RegentSection("Address-Only Agent") {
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
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                RegentSection {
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
                        !model.allowsLiveActions || isSubmitting
                            || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || EVMAddress(addressText) == nil
                    )
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Add Base Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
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
