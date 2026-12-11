import RegentsCore
import SwiftUI

struct RequestsTabView: View {
    var body: some View {
        NavigationStack {
            AgentRequestsContentView()
                .navigationTitle("Requests").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        RegentHelpButton(topic: .requests)
                    }
                }
        }
    }
}

struct AgentRequestsContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet

    private var waitingRequests: [MobilePaymentRequest] { wallet.paymentRequests.filter { $0.status == .waiting } }
    private var resolvedRequests: [MobilePaymentRequest] { wallet.paymentRequests.filter { $0.status != .waiting } }

    private var waitingTotalUSDC: String {
        let amounts = waitingRequests.compactMap { BaseUSDC.parse($0.amount, allowZero: true) }
        return BaseUSDC.sum(amounts).formattedUSD
    }

    var body: some View {
        Group {
            if !wallet.isSignedIn {
                emptyScrollState(title: "Payment requests", detail: "Sign in to review Base USDC requests. Each payment needs your signature.", actionTitle: "Sign In") { router.present(.signIn) }
            } else if wallet.paymentRequests.isEmpty && !wallet.isExternalNetworkAllowed {
                emptyScrollState(title: "Local-Only mode", detail: "Allow connections in Settings to check for Base USDC payment requests from your paired agents.", actionTitle: "Open Settings") { router.present(.settings) }
            } else if wallet.paymentRequests.isEmpty && !model.networkMonitor.posture.isOnline {
                emptyScrollState(title: "You’re offline", detail: "Reconnect to check for new Base USDC payment requests from your paired agents.", actionTitle: "Open Chat") { router.selectedTab = .chat }
            } else if wallet.paymentRequests.isEmpty && wallet.requestsLoadState == .loaded {
                emptyScrollState(title: "You’re all caught up", detail: "When a paired agent requests USDC, you’ll see the amount and recipient here.", actionTitle: "View Agents") { router.selectedAgentsSection = .agents }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RegentSpacing.md) {
                        if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                            RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: wallet.lastSyncedAt)
                        }
                        if case .failed(let message) = wallet.requestsLoadState {
                            RegentEmptyState(title: "Couldn’t load requests", detail: message, actionTitle: "Retry") { Task { await refreshRequests() } }
                        } else if wallet.paymentRequests.isEmpty {
                            ProgressView("Loading requests…").frame(maxWidth: .infinity).padding(.vertical, RegentSpacing.lg)
                        }
                        if !waitingRequests.isEmpty {
                            pendingSummaryHero
                        }
                        requestSection("Waiting for your signature", items: waitingRequests)
                        requestSection("History", items: resolvedRequests)
                    }
                    .padding(.horizontal, RegentSpacing.md)
                    .padding(.top, RegentSpacing.xs)
                    .padding(.bottom, RegentSpacing.bottomClearance)
                }
                .regentBackdrop(.glows)
                .refreshable { await refreshRequests() }
            }
        }
        .task {
            if wallet.isSignedIn, router.allowsLiveActions, wallet.requestsLoadState == .idle, wallet.isExternalNetworkAllowed, model.networkMonitor.posture.isOnline {
                await refreshRequests()
            }
        }
        .task(id: router.deepLinkedPaymentRequestID) {
            guard let newID = router.deepLinkedPaymentRequestID else { return }
            await FirstFrameCommitGate.waitForNextFrame()
            if let found = wallet.paymentRequests.first(where: { $0.id == newID }) {
                router.present(.paymentRequest(found))
                router.deepLinkedPaymentRequestID = nil
            } else if wallet.requestsLoadState == .loaded {
                router.deepLinkedPaymentRequestID = nil
            }
        }
        .onChange(of: wallet.paymentRequests) { _, updated in
            guard let targetID = router.deepLinkedPaymentRequestID else { return }
            if let found = updated.first(where: { $0.id == targetID }) {
                router.present(.paymentRequest(found))
                router.deepLinkedPaymentRequestID = nil
            } else if wallet.requestsLoadState == .loaded {
                router.deepLinkedPaymentRequestID = nil
            }
        }
        .onChange(of: wallet.requestsLoadState) { _, state in
            if state == .loaded, let targetID = router.deepLinkedPaymentRequestID,
               !wallet.paymentRequests.contains(where: { $0.id == targetID }) {
                router.deepLinkedPaymentRequestID = nil
            }
        }
    }

    private func refreshRequests() async {
        guard router.allowsLiveActions else { return }
        guard wallet.isExternalNetworkAllowed else {
            router.showToast("Local-Only mode is active. Allow connections in Settings to check requests.")
            return
        }
        guard model.networkMonitor.posture.isOnline else {
            router.showToast("You’re offline. Showing saved requests.")
            return
        }
        if wallet.needsLiveSessionRestore {
            await wallet.restoreSessionIfConfigured()
        } else {
            await wallet.refreshPaymentRequests()
        }
    }

    private var pendingSummaryHero: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .center) {
                Text("Approval Queue")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                Spacer(minLength: RegentSpacing.xs)
                YukonTelemetryGraphic(motif: .signalBars([0.96, 0.72, 0.46]), size: CGSize(width: 30, height: 22))
            }
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                Text(waitingTotalUSDC)
                    .font(.regentNumeral(36, relativeTo: .largeTitle))
                    .tracking(-0.8)
                    .monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                Text("USDC")
                    .font(.regentMono(13, relativeTo: .subheadline))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .fixedSize()
            }
            Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)
            RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                Text(waitingRequests.count == 1 ? "1 request awaiting \(RegentBiometricGate.hardwareLabel)" : "\(waitingRequests.count) requests awaiting \(RegentBiometricGate.hardwareLabel)")
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                Text("slide-to-sign")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralSubtle)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.ochre, padding: RegentSpacing.md)
    }

    private func emptyScrollState(title: String, detail: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        ScrollView { RegentEmptyState(title: title, detail: detail, actionTitle: actionTitle, action: action).padding(RegentSpacing.md) }
            .defaultScrollAnchor(.center, for: .alignment)
            .regentBackdrop(.field)
            .refreshable {
                if wallet.isSignedIn { await refreshRequests() }
            }
    }

    @ViewBuilder
    private func requestSection(_ title: String, items: [MobilePaymentRequest]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text(title)
                    .regentEyebrowStyle(12)
                    .padding(.horizontal, RegentSpacing.xxs)
                    .padding(.top, RegentSpacing.xs)
                ForEach(items) { request in
                    Button { router.present(.paymentRequest(request)) } label: {
                        PaymentRequestRow(request: request, isConfirmingOnChain: wallet.isPaymentRequestPendingOnChain(id: request.id)).equatable()
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityHint("Opens the amount, recipient, and payment details.")
                }
            }
        }
    }
}

private struct PaymentRequestRow: View, Equatable {
    let request: MobilePaymentRequest
    let isConfirmingOnChain: Bool
    nonisolated static func == (lhs: PaymentRequestRow, rhs: PaymentRequestRow) -> Bool {
        lhs.request == rhs.request && lhs.isConfirmingOnChain == rhs.isConfirmingOnChain
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.regentChapter) private var chapter
    private var statusColor: Color {
        if request.status == .waiting && isConfirmingOnChain { return chapter.key }
        switch request.status {
        case .waiting: return .yukonSpark
        case .paid: return .regentSuccess
        case .declined: return .regentTextMuted
        }
    }
    private var statusLabel: String {
        (request.status == .waiting && isConfirmingOnChain) ? "Confirming" : request.status.label
    }

    private var formattedAmount: String { "\(BaseUSDC.formatUSD(request.amount)) USDC" }

    var body: some View {
        let shouldStack = typeSize.isAccessibilitySize || formattedAmount.count > 15
        let statusView = HStack(spacing: RegentSpacing.xs) {
            Circle().fill(statusColor).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(statusLabel)
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(request.status == .waiting ? (isConfirmingOnChain ? chapter.key : Color.regentWarning) : Color.regentTextMuted)
        }
        let amountText = Text(formattedAmount)
            .font(.regentNumeral(request.status == .waiting ? 19 : 16, relativeTo: .headline))
            .foregroundStyle(Color.regentChrome)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .contentTransition(reduceMotion ? .identity : .numericText())
        let details = VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
            Text(request.agentName)
                .font(.regentSemiBold(16, relativeTo: .headline))
                .foregroundStyle(Color.regentChrome)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !request.note.isEmpty {
                Text(request.note)
                    .font(.regentBody(13, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        Group {
            if shouldStack {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    details.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.sm) {
                        amountText
                        Spacer(minLength: RegentSpacing.xs)
                        statusView.fixedSize()
                    }
                }
            } else {
                HStack(alignment: .top, spacing: RegentSpacing.md) {
                    details.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: RegentSpacing.xs) {
                        amountText.fixedSize()
                        statusView.fixedSize()
                    }
                }
            }
        }
        .regentCard(padding: RegentSpacing.content)
        .accessibilityElement(children: .combine)
    }
}
