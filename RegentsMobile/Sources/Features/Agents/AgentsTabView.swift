import RegentsCore
import StoreKit
import SwiftUI
import UIKit

struct AgentsTabView: View {
    private enum ActiveSheet: Identifiable {
        case pair, addAddress, verifyReceipt
        case capturePack(CloakAgentHomePackSummary, initialTitle: String = "", initialContent: String = "")
        var id: String {
            switch self {
            case .pair: "pair"
            case .addAddress: "addAddress"
            case .verifyReceipt: "verifyReceipt"
            case .capturePack(let p, _, _): "capture-\(p.id)"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(AgentsStore.self) private var agentsStore
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var activeSheet: ActiveSheet?
    @State private var showingScreenshotSearch = false
    @State private var agentToRename: MobileAgent?
    @State private var renameDraft = ""
    @State private var agentToRemove: MobileAgent?

    static let maxAgentNameLength = 60

    private var totalAgentsUSDCDisplay: String {
        if preferences.hideBalances { return "••••" }
        let amounts = agentsStore.agents.compactMap { $0.usdcBalance.flatMap { BaseUSDC.parse($0, allowZero: true) } }
        return BaseUSDC.sum(amounts).formattedUSD
    }

    private func sectionLabel(for section: AgentsSection) -> String {
        switch section {
        case .agents:
            return "Agents"
        case .requests:
            let waiting = wallet.waitingPaymentRequestCount
            guard waiting > 0 else { return "Requests" }
            return waiting > 99 ? "Requests (99+)" : "Requests (\(waiting))"
        }
    }

    var body: some View {
        @Bindable var routerBindable = router
        NavigationStack {
            VStack(spacing: 0) {
                RegentPillPicker(
                    AgentsSection.allCases,
                    selection: $routerBindable.selectedAgentsSection,
                    equalWidth: true,
                    symbol: { $0.symbol }
                ) { sectionLabel(for: $0) }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.top, RegentSpacing.xxs)
                .padding(.bottom, RegentSpacing.xs)
                .background(Color.regentBg)

                if router.selectedAgentsSection == .requests {
                    AgentRequestsContentView()
                } else {
                    agentsListView
                }
            }
            .regentFastNavigation()
            .navigationTitle("Agents").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    RegentHelpButton(topic: router.selectedAgentsSection == .requests ? .requests : .agents)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if wallet.isSignedIn {
                            Button("Pair Agent", systemImage: "qrcode.viewfinder") { activeSheet = .pair }
                            Button("Add Address Only", systemImage: "plus.circle") { activeSheet = .addAddress }
                        }
                        Button("Verify Offline Receipt", systemImage: "checkmark.seal") { activeSheet = .verifyReceipt }
                    } label: { Image(systemName: wallet.isSignedIn ? "plus" : "checkmark.seal") }.accessibilityLabel("Agent actions and offline receipt verifier")
                }
            }
            .regentFastSheet(item: $activeSheet) { sheet in
                switch sheet {
                case .pair: PairAgentSheet()
                case .addAddress: AddAgentAddressSheet()
                case .verifyReceipt: CloakReceiptVerifierSheet()
                case .capturePack(let pack, let title, let content):
                    AgentHomePocketCaptureSheet(pack: pack, initialTitle: title, initialContent: content)
                }
            }
            .onChange(of: router.pendingContextPackDraft, initial: true) { _, draft in
                guard let draft else { return }
                router.pendingContextPackDraft = nil
                guard cloak.isPairedAndConfirmed, let firstPack = cloak.agentHomeSnapshot?.packs.first else {
                    router.showToast("Pair Cloak Desktop with a Project Context Pack to save shared captures.")
                    return
                }
                activeSheet = .capturePack(firstPack, initialTitle: draft.title, initialContent: draft.content)
            }
            .navigationDestination(isPresented: $showingScreenshotSearch) { ScreenshotSearchView().regentFastNavigation() }
            .onChange(of: router.shouldOpenScreenshotSearch, initial: true) { _, open in guard open else { return }; router.shouldOpenScreenshotSearch = false; showingScreenshotSearch = true }
            .task(id: router.deepLinkedPaymentRequestID) {
                guard let newID = router.deepLinkedPaymentRequestID else { return }
                router.selectedAgentsSection = .requests
                await FirstFrameCommitGate.waitForNextFrame()
                if let found = wallet.paymentRequests.first(where: { $0.id == newID }) { router.present(.paymentRequest(found)); router.deepLinkedPaymentRequestID = nil }
            }
            .alert("Rename Agent", isPresented: Binding(get: { agentToRename != nil }, set: { if !$0 { agentToRename = nil } })) {
                TextField("Agent name (max 60 chars)", text: Binding(
                    get: { renameDraft },
                    set: { renameDraft = String($0.prefix(Self.maxAgentNameLength)) }
                ))
                Button("Cancel", role: .cancel) { agentToRename = nil }
                Button("Save") {
                    guard let target = agentToRename else { return }
                    let trimmed = String(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxAgentNameLength))
                    agentToRename = nil
                    guard !trimmed.isEmpty else { return }
                    Task {
                        do {
                            try await agentsStore.renameAgent(id: target.id, name: trimmed)
                            router.showToast("Renamed agent to \(trimmed).")
                        } catch {
                            router.errorMessage = error.localizedDescription
                        }
                    }
                }
            }
            .confirmationDialog(
                "Remove \(agentToRemove?.name ?? "Agent")?",
                isPresented: Binding(get: { agentToRemove != nil }, set: { if !$0 { agentToRemove = nil } }),
                titleVisibility: .visible
            ) {
                Button("Remove Agent", role: .destructive) {
                    guard let target = agentToRemove else { return }
                    agentToRemove = nil
                    Task {
                        do {
                            try await agentsStore.removeAgent(id: target.id)
                            router.showToast("Removed \(target.name).")
                        } catch {
                            router.errorMessage = error.localizedDescription
                        }
                    }
                }
                Button("Cancel", role: .cancel) { agentToRemove = nil }
            } message: {
                Text("This disconnects \(agentToRemove?.name ?? "this agent") from your iPhone. Its on-chain Base wallet and funds are untouched.")
            }
        }
    }

    private var agentsListView: some View {
        List {
                if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                    RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: wallet.lastSyncedAt)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }

                // Yukon 2-column mineral bento for Cloak Desktop & Approved Folders
                Section {
                    desktopAndFoldersBento
                        .listRowInsets(RegentListInsets.padded)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if cloak.isPairedAndConfirmed && (cloak.supportsAgentHome || cloak.agentHomeSnapshot != nil) {
                    personalAgentHomeSection
                }

                if !wallet.isSignedIn {
                    emptyRow(title: "Agent wallets", detail: "Sign in to pair a Regent agent, track its Base balance, and receive its payment requests.", actionTitle: "Sign In") { router.present(.signIn) }
                } else if agentsStore.agents.isEmpty && !agentsStore.isRefreshingAgents {
                    emptyRow(title: "Pair your first agent", detail: "Connect an agent with a one-time SIWA code. You can also watch a Base address from the Add menu.", actionTitle: "Pair an Agent") { activeSheet = .pair }
                } else {
                    if !agentsStore.agentBalancesAvailable {
                        Section {
                            Label("Base USDC balances are temporarily unavailable; showing cached agent list.", systemImage: "exclamationmark.triangle")
                                .font(.regentBody(12)).foregroundStyle(Color.regentWarning)
                                .regentCard(padding: RegentSpacing.cardInset)
                                .listRowInsets(RegentListInsets.compact)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                    }

                    Section {
                        agentsSwarmSummaryTile
                            .listRowInsets(RegentListInsets.padded)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)

                        ForEach(Array(agentsStore.agents.enumerated()), id: \.element.id) { index, agent in
                            AgentRowView(
                                agent: agent, rank: index + 1, hideBalances: preferences.hideBalances,
                                spendPolicy: wallet.spendPolicies.first(where: { $0.subjectId == agent.id }),
                                onSendUSDC: { router.present(.sendUSDC(initialRecipient: agent)) },
                                onSpendGuardrails: { router.present(.spendPolicy(wallet.spendPolicy(for: agent))) },
                                onRename: { renameDraft = agent.name; agentToRename = agent },
                                allowsChanges: router.allowsLiveActions,
                                onRemove: { agentToRemove = agent }
                            )
                            .equatable()
                            .listRowInsets(RegentListInsets.padded)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } header: {
                        Text("Base agent wallets").regentEyebrowStyle(12)
                    }
                    .listSectionSeparator(.hidden)
                }

                if writingPreviewCheckout != nil {
                    RegentSection("Techtree") {
                        NavigationLink { writingTrainingDestination } label: { Label("Tweet Writer", systemImage: "pencil.and.list.clipboard") }.accessibilityIdentifier("writing-training-open")
                    }
                } else {
                    Section {
                        tweetWriterComingSoonRow
                            .listRowInsets(RegentListInsets.sectionEnd)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } header: {
                        Text("Techtree").regentEyebrowStyle(12)
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .listStyle(.plain).regentGroupedList(.glows)
            .refreshable {
                guard wallet.isSignedIn, router.allowsLiveActions else { return }
                guard wallet.isExternalNetworkAllowed else {
                    router.showToast("Local-Only mode is active. Allow connections in Settings to refresh agents.")
                    return
                }
                guard model.networkMonitor.posture.isOnline else {
                    router.showToast("You’re offline. Showing saved agents.")
                    return
                }
                if wallet.needsLiveSessionRestore {
                    await wallet.restoreSessionIfConfigured()
                } else {
                    await agentsStore.refreshAgents(); await wallet.refreshSpendPolicies()
                }
                if cloak.isPairedAndConfirmed && cloak.supportsAgentHome {
                    _ = try? await cloak.fetchAgentHomeStatus()
                }
            }
            .task(id: cloak.isPairedAndConfirmed) {
                guard cloak.isPairedAndConfirmed, cloak.supportsAgentHome, cloak.agentHomeSnapshot == nil, router.allowsLiveActions else { return }
                _ = try? await cloak.fetchAgentHomeStatus()
            }
    }

    @ViewBuilder
    private var personalAgentHomeSection: some View {
        let snap = cloak.agentHomeSnapshot
        Section {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                HStack(spacing: RegentSpacing.xs) {
                    Label("Personal Agent Home", systemImage: "folder.badge.person.crop")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                    Spacer(minLength: 0)
                    if let epoch = snap?.policyEpoch ?? cloak.controlStatus?.policyEpoch {
                        Text("Epoch #\(epoch)")
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(Color.regentSuccess)
                            .padding(.horizontal, RegentSpacing.xs)
                            .padding(.vertical, RegentSpacing.xxxs)
                            .background(Color.regentTintFill(.regentSuccess), in: Capsule())
                    }
                    Button {
                        Task { _ = try? await cloak.fetchAgentHomeStatus() }
                    } label: {
                        if cloak.isLoadingAgentHome {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(cloak.isLoadingAgentHome || !router.allowsLiveActions)
                    .accessibilityLabel("Refresh Personal Agent Home")
                }

                if let snap {
                    if !snap.pendingProposals.isEmpty {
                        RegentDivider(tone: .rule)
                        Text("Pending SHA-256 Proposals (\(snap.pendingProposals.count))")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentWarning)
                        ForEach(Array(snap.pendingProposals.prefix(4))) { prop in
                            Button {
                                openProposalApproval(prop)
                            } label: {
                                HStack(alignment: .top, spacing: RegentSpacing.sm) {
                                    Image(systemName: "doc.badge.gearshape.fill")
                                        .font(.regentIconMedium)
                                        .foregroundStyle(Color.regentWarning)
                                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                        Text(prop.summary)
                                            .font(.regentSemiBold(13, relativeTo: .footnote))
                                            .foregroundStyle(Color.regentChrome)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        Text("\(prop.destinationLabel) · \(prop.proposalHash.prefix(16))…")
                                            .font(.regentMono(10, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentTextMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.regentIconSmallBold)
                                        .foregroundStyle(Color.regentWarning)
                                }
                                .padding(RegentSpacing.compact)
                                .background(Color.regentTintFill(.regentWarning), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                        }
                    }

                    if !snap.packs.isEmpty {
                        RegentDivider(tone: .rule)
                        Text("Project Context Packs")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                        ForEach(Array(snap.packs.prefix(5))) { pack in
                            HStack(spacing: RegentSpacing.sm) {
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(pack.name)
                                        .font(.regentMedium(14, relativeTo: .subheadline))
                                        .foregroundStyle(Color.regentChrome)
                                        .lineLimit(1)
                                    Text("v\(pack.packVersion) · \(pack.handoffCount) \(pack.handoffCount == 1 ? "handoff" : "handoffs")\(pack.hasLocalNotes ? " · Notes" : "")")
                                        .font(.regentMono(10, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                                Spacer(minLength: RegentSpacing.xs)
                                Button {
                                    activeSheet = .capturePack(pack)
                                } label: {
                                    Label("Capture", systemImage: "square.and.pencil")
                                        .font(.regentSemiBold(12, relativeTo: .caption))
                                        .foregroundStyle(.regentAccent)
                                        .padding(.horizontal, RegentSpacing.sm)
                                        .frame(minHeight: 32)
                                        .background(Color.regentTintFill(chapter.key), in: Capsule())
                                }
                                .buttonStyle(RegentPressScaleButtonStyle())
                                .disabled(!router.allowsLiveActions)
                            }
                        }
                    }

                    if !snap.recentReceipts.isEmpty {
                        RegentDivider(tone: .rule)
                        Text("Verified Ed25519 Receipts")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                        ForEach(Array(snap.recentReceipts.prefix(3))) { rec in
                            HStack(spacing: RegentSpacing.xs) {
                                Image(systemName: rec.verified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                    .font(.regentIconSmallBold)
                                    .foregroundStyle(rec.verified ? Color.regentSuccess : Color.regentWarning)
                                Text(rec.opId)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentChrome)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text(rec.verified ? "Verified" : rec.outcome)
                                    .font(.regentMono(10, relativeTo: .caption2))
                                    .foregroundStyle(rec.verified ? Color.regentSuccess : Color.regentTextMuted)
                            }
                        }
                    }

                    RegentDivider(tone: .rule)
                    Button {
                        activeSheet = .verifyReceipt
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: "checkmark.seal")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(chapter.key)
                            Text("Verify Ed25519 / TEE Receipt Offline")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                                .foregroundStyle(chapter.key)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.regentIconMicroBold)
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("Syncing Personal Agent Home packs, proposals & receipts from \(cloak.pairedDeviceName)…")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }
            .regentCard(padding: RegentSpacing.content)
            .listRowInsets(RegentListInsets.padded)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } header: {
            Text("Personal Agent Home").regentEyebrowStyle(12)
        }
        .listSectionSeparator(.hidden)
    }

    private func openProposalApproval(_ prop: CloakAgentHomePendingProposal) {
        if let uuid = UUID(uuidString: prop.id),
           let existing = cloak.pendingApprovals.first(where: { $0.id == uuid }) {
            router.present(.cloakRemoteApproval(existing))
            return
        }
        Task {
            if let uuid = UUID(uuidString: prop.id),
               let fetched = try? await cloak.fetchApproval(id: uuid) {
                router.present(.cloakRemoteApproval(fetched))
                return
            }
            let approvals = (try? await cloak.fetchPendingApprovals()) ?? cloak.pendingApprovals
            if let match = approvals.first(where: { $0.id.uuidString.lowercased() == prop.id.lowercased() || $0.artifactOrArgsSha256 == prop.proposalHash }) {
                router.present(.cloakRemoteApproval(match))
            } else {
                router.showToast("Open Cloak Desktop to review proposal \(prop.opId).")
            }
        }
    }

    private var desktopAndFoldersBento: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: RegentSpacing.sm))
            : AnyLayout(HStackLayout(spacing: RegentSpacing.sm))

        return layout {
            Button {
                router.present(cloak.isPairedAndConfirmed ? .controlDeck : .trioSetup)
            } label: {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    HStack(alignment: .top) {
                        Text("Cloak Desktop")
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineralMuted)
                        Spacer(minLength: RegentSpacing.xxs)
                        YukonTelemetryGraphic(motif: .radarRing, size: CGSize(width: 26, height: 26))
                    }
                    Text(cloak.isPairedAndConfirmed ? cloak.pairedDeviceName : "Pair Cloak & Web")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.yukonOnMineral)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    Spacer(minLength: RegentSpacing.xxs)
                    HStack {
                        Text(cloak.isPairedAndConfirmed ? cloak.activeRoute.shortLabel : "3-step guide")
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineralSubtle)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right")
                            .font(.regentIconMicroBold)
                            .foregroundStyle(Color.yukonOnMineralMuted)
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                .yukonMineralCard(.cerulean, padding: RegentSpacing.cardInset)
            }
            .buttonStyle(RegentPressScaleButtonStyle())

            Button {
                showingScreenshotSearch = true
            } label: {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    HStack(alignment: .top) {
                        Text("Approved folders")
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineralMuted)
                        Spacer(minLength: RegentSpacing.xxs)
                        YukonTelemetryGraphic(motif: .matrixGrid(active: 6, spark: 2), size: CGSize(width: 26, height: 26))
                    }
                    Text("Find Screenshots")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.yukonOnMineral)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    Spacer(minLength: RegentSpacing.xxs)
                    HStack {
                        Text("local · ocr")
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineralSubtle)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right")
                            .font(.regentIconMicroBold)
                            .foregroundStyle(Color.yukonOnMineralMuted)
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                .yukonMineralCard(.steel, padding: RegentSpacing.cardInset)
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .accessibilityIdentifier("screenshot-search-open")
        }
    }

    private var agentsSwarmSummaryTile: some View {
        let count = agentsStore.agents.count
        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .center) {
                Text("SIWA Agent Fleet")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                Spacer(minLength: RegentSpacing.xs)
                YukonTelemetryGraphic(motif: .matrixGrid(active: min(9, max(3, count * 2 + 1)), spark: min(3, max(1, count))), size: CGSize(width: 30, height: 24))
            }
            let countView = HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.sm) {
                Text("\(count)")
                    .font(.regentNumeral(34, relativeTo: .largeTitle))
                    .tracking(-0.8)
                    .monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral)
                    .fixedSize()
                Text(count == 1 ? "active agent" : "active agents")
                    .font(.regentMedium(15, relativeTo: .callout))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .lineLimit(1)
                    .fixedSize()
            }
            let totalTrailing = VStack(alignment: .trailing, spacing: RegentSpacing.hairline) {
                Text(totalAgentsUSDCDisplay)
                    .font(.regentNumeral(18, relativeTo: .headline))
                    .monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("total USDC")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralSubtle)
                    .fixedSize()
            }
            let totalLeading = HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                Text(totalAgentsUSDCDisplay)
                    .font(.regentNumeral(20, relativeTo: .headline))
                    .monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                Text("total USDC")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralSubtle)
                    .fixedSize()
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.sm) {
                    countView
                    Spacer(minLength: RegentSpacing.xs)
                    totalTrailing.fixedSize()
                }
                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    countView
                    totalLeading
                }
            }
            Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)
            RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                Text("Owner-guarded Base spend limits")
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                Text("siwa.regents.sh")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralSubtle)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.terracotta, padding: RegentSpacing.md)
    }

    private var tweetWriterComingSoonRow: some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "pencil.and.list.clipboard")
                    .font(.regentIconMedium)
                    .foregroundStyle(Color.regentTextMuted)
                Text("Tweet Writer")
                    .font(.regentSemiBold(15, relativeTo: .callout))
                    .foregroundStyle(Color.regentTextMuted)
                Spacer(minLength: RegentSpacing.xs)
                Text("Coming Soon")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .padding(.horizontal, RegentSpacing.compact)
                    .padding(.vertical, RegentSpacing.xxs)
                    .background(Color.regentTrack, in: Capsule())
            }
            Text("Trains a personal writing model on Techtree from your best posts, then downloads to your on-device model & Cloak so your local AI drafts tweets and replies in your exact voice — privately on-device. Payments aren’t live yet.")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(RegentSpacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.regentSurfaceMuted, in: shape)
        .overlay(shape.strokeBorder(style: StrokeStyle(lineWidth: RegentSpacing.hairline, dash: [5, 4])).foregroundStyle(Color.regentBorder))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tweet Writer, coming soon. Trains a personal writing model from your best posts so your local AI writes in your exact voice on-device. Payments are not live yet.")
    }

    private func emptyRow(title: String, detail: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        RegentEmptyState(title: title, detail: detail, actionTitle: actionTitle, action: action).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    private var writingPreviewCheckout: Bool? {
        #if DEBUG
        if router.previewMode == .writingTraining { return true }
        if router.previewMode == .writingTrainingOutsideUS { return false }
        #endif
        return nil
    }

    @ViewBuilder private var writingTrainingDestination: some View {
        #if DEBUG
        if let writingPreviewCheckout { WritingModelTrainingPreview(canOpenCheckout: writingPreviewCheckout) } else { LiveWritingModelTrainingView() }
        #else
        LiveWritingModelTrainingView()
        #endif
    }
}

private struct LiveWritingModelTrainingView: View {
    @Environment(NavigationRouter.self) private var router; @Environment(WalletStore.self) private var wallet; @Environment(AgentsStore.self) private var agentsStore
    @Environment(\.openURL) private var openURL; @State private var canOpenCheckout = false

    private var service: WritingModelOrders { agentsStore.writingModelOrders(session: wallet.session, walletController: wallet.walletController, allowsLiveActions: router.allowsLiveActions) }
    var body: some View {
        WritingModelTrainingView(service: service, showSignIn: { router.present(.signIn) }, isSignedIn: wallet.isSignedIn, canOpenCheckout: canOpenCheckout, openOrder: open)
            .id(wallet.session?.privyUserID)
            .task { canOpenCheckout = await Storefront.current?.countryCode == "USA"; for await s in Storefront.updates { canOpenCheckout = s.countryCode == "USA" } }
    }
    private func open(_ order: WritingModelOrder) {
        let account = wallet.session?.privyUserID
        Task {
            if [.needsExamples, .choosePayment, .awaitingPayment].contains(order.stage) { canOpenCheckout = await Storefront.current?.countryCode == "USA"; if !canOpenCheckout { return } }
            if order.stage == .awaitingPayment, (order.quote?.expiresAt ?? .distantPast) <= .now { return }
            if let account, wallet.session?.privyUserID == account, let url = service.verifiedWebsiteURL(for: order) { openURL(url) }
        }
    }
}

private struct AgentRowView: View, Equatable {
    let agent: MobileAgent, rank: Int, hideBalances: Bool, spendPolicy: RegentSpendPolicy?
    let onSendUSDC: () -> Void, onSpendGuardrails: () -> Void, onRename: () -> Void, allowsChanges: Bool, onRemove: () -> Void
    nonisolated static func == (lhs: AgentRowView, rhs: AgentRowView) -> Bool {
        lhs.agent == rhs.agent && lhs.rank == rhs.rank && lhs.hideBalances == rhs.hideBalances && lhs.spendPolicy == rhs.spendPolicy && lhs.allowsChanges == rhs.allowsChanges
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion; @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.regentChapter) private var chapter; @State private var copies = 0

    private var formattedBalance: String {
        hideBalances ? "••••" : (agent.usdcBalance.map { BaseUSDC.formatUSD($0) } ?? "—")
    }

    var body: some View {
        let stacked = typeSize.isAccessibilitySize || formattedBalance.count > 10
        HStack(alignment: .top, spacing: RegentSpacing.compact) {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                HStack(alignment: .top, spacing: RegentSpacing.content) {
                    if !typeSize.isAccessibilitySize { rankLabel.padding(.top, RegentSpacing.pillInset) }
                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        if typeSize.isAccessibilitySize { rankLabel }
                        Text(agent.name)
                            .font(.regentDisplay(17, relativeTo: .headline))
                            .foregroundStyle(.regentText)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: RegentSpacing.xs) {
                            Text(agent.trust.label)
                                .font(.regentMedium(13, relativeTo: .footnote))
                                .foregroundStyle(agent.trust == .paired ? Color.regentSuccess : Color.regentTextMuted)
                                .fixedSize()
                            Text(EVMAddress(agent.walletAddress)?.shortDisplay ?? agent.walletAddress)
                                .font(.regentMono(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if let policy = spendPolicy {
                            Text(policy.isPaused ? "Guardrail · Paused" : "Guardrail · \(policy.dailyAutoApproveLimitUSDC.formattedUSD)/day")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(policy.isPaused ? Color.regentWarning : Color.regentTextMuted)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if stacked {
                            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                                balanceNumeral
                                Text("USDC").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize()
                            }
                            .padding(.top, RegentSpacing.xxxs)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(hideBalances ? "Balance hidden" : (agent.usdcBalance.map { "\($0) USDC" } ?? "Balance unavailable"))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !stacked {
                        VStack(alignment: .trailing, spacing: 0) {
                            balanceNumeral
                            Text("USDC").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                        }
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(hideBalances ? "Balance hidden" : (agent.usdcBalance.map { "\($0) USDC" } ?? "Balance unavailable"))
                    }
                }
            }
            .accessibilityElement(children: .combine)
            Menu { actions } label: { Image(systemName: "ellipsis").font(.regentIconAction).foregroundStyle(Color.regentChrome).frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel("Actions for \(agent.name)")
        }.regentCard(padding: RegentSpacing.content).contentShape(Rectangle()).contextMenu { actions }
            .swipeActions(edge: .trailing) { if allowsChanges { Button("Remove", role: .destructive, action: onRemove) }; Button("Send", action: onSendUSDC).tint(chapter.key) }
            .sensoryFeedback(.success, trigger: copies)
    }

    private var balanceNumeral: some View {
        Text(formattedBalance)
            .font(.regentNumeral(17, relativeTo: .headline))
            .foregroundStyle(.regentText)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: agent.usdcBalance)
    }

    private var rankLabel: some View {
        Text(rank, format: .number.precision(.integerLength(2)))
            .font(.regentMono(12, relativeTo: .caption))
            .foregroundStyle(Color.regentTextMuted)
            .monospacedDigit()
            .frame(minWidth: 24, alignment: .leading)
            .fixedSize()
            .accessibilityHidden(true)
    }

    @ViewBuilder private var actions: some View {
        Button("Send Base USDC", systemImage: "arrow.up.right", action: onSendUSDC)
        Button("Spend Guardrails", systemImage: "gauge.with.dots.needle.67percent", action: onSpendGuardrails)
        Button("Copy Base Address", systemImage: "doc.on.doc") { UIPasteboard.general.string = agent.walletAddress; copies += 1 }
        Button("Rename", systemImage: "pencil", action: onRename).disabled(!allowsChanges)
        Button("Remove Agent", systemImage: "trash", role: .destructive, action: onRemove).disabled(!allowsChanges)
    }
}

private struct PairAgentSheet: View {
    @Environment(NavigationRouter.self) private var router; @Environment(WalletStore.self) private var wallet; @Environment(AgentsStore.self) private var agentsStore
    @Environment(\.dismiss) private var dismiss; @Environment(\.regentChapter) private var chapter; @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var name = ""; @State private var kind: AgentKind = .muse; @State private var paired = false; @State private var issued: PairingCodeIssued?
    @State private var expired = false; @State private var status: PairingCodeStatus?; @State private var isWorking = false; @State private var localError: String?
    @State private var discardedOnClose = false

    private var step: Int { paired ? 3 : (issued == nil ? 1 : 2) }
    private var pairingCommand: String? {
        guard let url = Bundle.main.url(forResource: "pair-agent", withExtension: "txt"), let template = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return template.replacingOccurrences(of: "{MOBILE_API_URL}", with: wallet.apiBaseURL.absoluteString.replacingOccurrences(of: "'", with: "%27")).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func expiry(_ issued: PairingCodeIssued) -> Date? { RegentsTimestamp.parse(status?.expiresAt ?? issued.expiresAt) }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection {
                    HStack(alignment: .top, spacing: RegentSpacing.sm) {
                        ForEach(Array(["Code", "Agent Auth", "Live"].enumerated()), id: \.offset) { index, title in
                            let pos = index + 1
                            VStack(spacing: RegentSpacing.tight) {
                                Image(systemName: pos < step ? "checkmark.circle.fill" : "\(pos).circle")
                                Text(title).font(.regentMedium(13, relativeTo: .footnote)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity).foregroundStyle(pos <= step ? chapter.key : Color.regentTextMuted)
                                .accessibilityElement(children: .ignore).accessibilityLabel("Step \(pos), \(title)")
                                .accessibilityValue(pos == step ? "Current" : pos < step ? "Complete" : "Upcoming")
                        }
                    }.padding(.vertical, RegentSpacing.tight)
                }
                if paired { RegentSection { Label("Agent paired", systemImage: "checkmark.seal.fill").foregroundStyle(Color.regentSuccess) } }
                else if let issued {
                    RegentSection("Run on your agent") {
                        Text(issued.code).font(.regentMono(24, relativeTo: .title2)).textSelection(.enabled).foregroundStyle(.regentAccent).frame(maxWidth: .infinity, alignment: .center).padding(.vertical, RegentSpacing.xs)
                        if let deadline = expiry(issued), status?.status != .gone {
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                let sec = max(0, Int(ceil(deadline.timeIntervalSince(ctx.date))))
                                LabeledContent("Code expires") { Text(sec > 0 ? String(format: "%d:%02d", sec / 60, sec % 60) : "Expired").font(.regentMono(13)).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText(countsDown: true)) }
                            }
                        }
                        Text("Run the command in a terminal with uv and your agent’s signing key. Enter the code above when prompted, then check the wallet address here before confirming.").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                        if let cmd = pairingCommand { RegentCopyButton(cmd, style: .labeled("Copy Pair Command")).disabled(expired || status?.status == .gone || status?.status == .awaitingConfirmation) }
                        else { Text("The pairing command is missing from this installation.").font(.regentBody(13)).foregroundStyle(Color.regentError) }
                        Link("Set up an agent signing key", destination: URL(string: "https://siwa.regents.sh/skill.md")!)
                    }
                    RegentSection("Verification") {
                        switch expired ? .gone : status?.status {
                        case .awaitingConfirmation:
                            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                                Label("Agent signature verified", systemImage: "checkmark.seal.fill").font(.regentSemiBold(14)).foregroundStyle(Color.regentSuccess)
                                if let w = status?.walletAddress { Text("Wallet: \(w)").font(.regentMono(12)).foregroundStyle(Color.regentTextMuted) }
                                Button("Confirm Pairing") { Task { await confirm(code: issued.code) } }.buttonStyle(RegentPrimaryButtonStyle()).disabled(isWorking)
                            }
                        case .gone: Text("This pairing code expired. Close and generate a new code.").font(.regentBody(13)).foregroundStyle(Color.regentError)
                        default: HStack(spacing: RegentSpacing.sm) { ProgressView().controlSize(.small); Text("Waiting for the agent to sign…").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted) }
                        }
                    }
                } else {
                    RegentSection("Agent Identity") {
                        TextField("Agent Name (e.g. Muse Alpha)", text: Binding(
                            get: { name },
                            set: { name = String($0.prefix(AgentsTabView.maxAgentNameLength)) }
                        ))
                        Picker("Kind", selection: $kind) { ForEach(AgentKind.allCases) { Label($0.displayName, systemImage: $0.systemSymbol).tag($0) } }
                    }
                    RegentSection {
                        Button { Task { await issueCode() } } label: { if isWorking { ProgressView() } else { Text("Generate 10-Minute Pairing Code").frame(maxWidth: .infinity) } }
                            .disabled(!router.allowsLiveActions || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                    }
                }
                if let localError { RegentSection { Text(localError).font(.regentBody(13)).foregroundStyle(Color.regentError) } }
            }.regentGroupedList(.plain).navigationTitle("Pair Agent").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button(paired ? "Done" : "Cancel") {
                        discardPendingCodeIfNeeded()
                        dismiss()
                    }
                    .disabled(isWorking)
                    RegentHelpButton(topic: .agents).disabled(isWorking)
                }
                if paired {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .interactiveDismissDisabled(isWorking)
            .onDisappear { discardPendingCodeIfNeeded() }
            .task(id: issued.flatMap(expiry)) {
                guard let issued, let deadline = expiry(issued) else { return }
                expired = false
                while !Task.isCancelled && !paired {
                    let remaining = deadline.timeIntervalSinceNow
                    if remaining <= 0 {
                        if !paired && !isWorking { expired = true }
                        return
                    }
                    do { try await Task.sleep(for: .seconds(min(remaining, 15))) } catch { return }
                }
            }
            .task(id: issued?.code) {
                guard let issued else { return }
                while !Task.isCancelled && !paired {
                    if let deadline = expiry(issued), deadline <= .now { break }
                    if let next = try? await agentsStore.pollAgentPairing(code: issued.code) { status = next; if next.status == .awaitingConfirmation || next.status == .gone { break } }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }.sensoryFeedback(.success, trigger: paired).regentSheet()
    }

    private func discardPendingCodeIfNeeded() {
        guard !paired, !discardedOnClose, let code = issued?.code else { return }
        discardedOnClose = true
        Task { await agentsStore.discardAgentPairing(code: code) }
    }

    private func issueCode() async {
        guard !isWorking else { return }
        localError = nil; isWorking = true; defer { isWorking = false }
        do {
            discardedOnClose = false
            issued = try await agentsStore.startAgentPairing(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind)
        } catch { localError = error.localizedDescription }
    }
    private func confirm(code: String) async {
        guard !isWorking else { return }
        if let issued, let deadline = expiry(issued), deadline <= .now { expired = true; return }
        localError = nil; isWorking = true; defer { isWorking = false }
        do { _ = try await agentsStore.confirmAgentPairing(code: code); paired = true } catch { localError = error.localizedDescription }
    }
}

private struct AddAgentAddressSheet: View {
    @Environment(NavigationRouter.self) private var router; @Environment(AgentsStore.self) private var agentsStore; @Environment(\.dismiss) private var dismiss
    @State private var name = ""; @State private var kind: AgentKind = .other; @State private var addressText = ""; @State private var isSubmitting = false; @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                RegentSection("Address-Only Agent") {
                    TextField("Name", text: Binding(
                        get: { name },
                        set: { name = String($0.prefix(AgentsTabView.maxAgentNameLength)) }
                    ))
                    Picker("Kind", selection: $kind) { ForEach(AgentKind.allCases) { Text($0.displayName).tag($0) } }
                    TextField("0x… Base Wallet Address", text: $addressText).font(.regentMono(13)).textInputAutocapitalization(.never).autocorrectionDisabled()
                }.disabled(isSubmitting)
                if let localError { RegentSection { Text(localError).font(.regentBody(13)).foregroundStyle(Color.regentError) } }
                RegentSection {
                    Button { Task { await addAgent() } } label: { if isSubmitting { ProgressView() } else { Text("Add Agent").frame(maxWidth: .infinity) } }
                        .disabled(!router.allowsLiveActions || isSubmitting || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || EVMAddress(addressText) == nil)
                }
            }.regentGroupedList(.plain).navigationTitle("Add Base Address").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(isSubmitting)
                    RegentHelpButton(topic: .agents).disabled(isSubmitting)
                }
            }
            .interactiveDismissDisabled(isSubmitting)
        }.regentSheet(detents: [.medium, .large])
    }
    private func addAgent() async {
        guard !isSubmitting, let addr = EVMAddress(addressText) else { return }
        if addr.isZeroAddress {
            localError = "The burn address (0x000…000) can't be added as an agent wallet."
            return
        }
        if addr.isUSDCContract {
            localError = "That is the Base USDC token contract, not an agent wallet."
            return
        }
        if !addr.hasValidEIP55Checksum {
            localError = "Mixed-case address checksum is invalid. Re-copy the address or paste it in lowercase."
            return
        }
        localError = nil; isSubmitting = true; defer { isSubmitting = false }
        do { _ = try await agentsStore.addAgent(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, address: addr); dismiss() } catch { localError = error.localizedDescription }
    }
}

private struct AgentHomePocketCaptureSheet: View {
    let pack: CloakAgentHomePackSummary
    var initialTitle: String = ""
    var initialContent: String = ""
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(NavigationRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var content: String
    @State private var isSubmitting = false
    @State private var localError: String?

    init(pack: CloakAgentHomePackSummary, initialTitle: String = "", initialContent: String = "") {
        self.pack = pack
        self.initialTitle = initialTitle
        self.initialContent = initialContent
        _title = State(initialValue: String(initialTitle.prefix(120)))
        _content = State(initialValue: String(initialContent.prefix(4_000)))
    }

    private var detectedSecretKind: String? {
        SecretTripwire.scan(title).first?.kind ?? SecretTripwire.scan(content).first?.kind
    }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection("Context Pack") {
                    LabeledContent("Pack", value: pack.name)
                    LabeledContent("Version", value: "v\(pack.packVersion)")
                }
                RegentSection("Pocket Note") {
                    TextField("Short title", text: Binding(
                        get: { title },
                        set: { title = String($0.prefix(120)) }
                    ))
                    TextEditor(text: Binding(
                        get: { content },
                        set: { content = String($0.prefix(4_000)) }
                    ))
                    .frame(minHeight: 140)
                    Button {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                            content = String(clip.prefix(4_000))
                            if title.isEmpty { title = "Clipboard capture" }
                        }
                    } label: {
                        Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                    }
                    .disabled(isSubmitting)
                }
                if let leak = detectedSecretKind {
                    RegentSection {
                        Label("Blocked: detected sensitive \(leak). Remove secrets before sending to Cloak Desktop.", systemImage: "hand.raised.shield.fill")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                    }
                }
                if let localError {
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                    }
                }
                RegentSection {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("Append to Desktop Pack").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(
                        !router.allowsLiveActions
                            || isSubmitting
                            || detectedSecretKind != nil
                            || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Pocket Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(isSubmitting)
                }
            }
            .interactiveDismissDisabled(isSubmitting)
        }
        .regentSheet(detents: [.medium, .large])
    }

    private func submit() async {
        guard !isSubmitting, detectedSecretKind == nil else { return }
        localError = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let res = try await cloak.captureIntoContextPack(
                packID: pack.id,
                title: title,
                content: content,
                source: "iphone"
            )
            let ver = res.packVersion.map { " (v\($0))" } ?? ""
            router.showToast("Captured note to \(pack.name)\(ver).")
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}
