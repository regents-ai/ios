import RegentsCore
import SwiftUI

struct RequestsTabView: View {
    var body: some View {
        NavigationStack {
            AgentRequestsContentView()
                .navigationTitle("Inbox").navigationBarTitleDisplayMode(.inline)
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
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(\.regentChapter) private var chapter
    @State private var busyInboxIDs: Set<String> = []

    private var waitingRequests: [MobilePaymentRequest] { wallet.paymentRequests.filter { $0.status == .waiting } }
    private var resolvedRequests: [MobilePaymentRequest] { wallet.paymentRequests.filter { $0.status != .waiting } }

    private var liveCloakApprovals: [CloakRemoteApprovalRequest] {
        cloak.pendingApprovals.filter { $0.status == .pending && !$0.isExpired() }
    }

    private var serverCloakApprovals: [UnifiedInboxItem] {
        let liveIDs = Set(liveCloakApprovals.map { $0.id.uuidString.lowercased() })
        return wallet.unifiedInboxItems.filter { item in
            guard item.isCloakApproval && item.isPending() else { return false }
            let ext = item.externalId?.lowercased() ?? ""
            return !liveIDs.contains(ext) && !liveIDs.contains(item.id.lowercased())
        }
    }

    private var routineInboxItems: [UnifiedInboxItem] {
        wallet.unifiedInboxItems.filter { $0.isRoutine && $0.isPending() }
    }

    private var resolvedInboxItems: [UnifiedInboxItem] {
        wallet.unifiedInboxItems.filter { !$0.isSiwaPaymentRequest && !$0.isPending() }
    }

    private var isDesktopActiveAtKeyboard: Bool {
        wallet.desktopActiveAtKeyboard || cloak.controlStatus?.activeAtKeyboard == true
    }

    private var hasAnyInboxContent: Bool {
        !wallet.paymentRequests.isEmpty ||
            !liveCloakApprovals.isEmpty ||
            !serverCloakApprovals.isEmpty ||
            !routineInboxItems.isEmpty ||
            !resolvedInboxItems.isEmpty
    }

    private var waitingTotalUSDC: String {
        let amounts = waitingRequests.compactMap { BaseUSDC.parse($0.amount, allowZero: true) }
        return BaseUSDC.sum(amounts).formattedUSD
    }

    var body: some View {
        Group {
            if !wallet.isSignedIn && liveCloakApprovals.isEmpty {
                emptyScrollState(title: "Unified Inbox", detail: "Sign in to review SIWA payment requests, Cloak biometric approvals, and Keyfleet / Techtree routines.", actionTitle: "Sign In") { router.present(.signIn) }
            } else if !hasAnyInboxContent && !wallet.isExternalNetworkAllowed {
                emptyScrollState(title: "Local-Only mode", detail: "Allow connections in Settings to check for Base USDC payment requests, Cloak approvals, and routine updates.", actionTitle: "Open Settings") { router.present(.settings) }
            } else if !hasAnyInboxContent && !model.networkMonitor.posture.isOnline {
                emptyScrollState(title: "You’re offline", detail: "Reconnect to check for new Base USDC payment requests, Cloak approvals, and routine updates.", actionTitle: "Open Chat") { router.selectedTab = .chat }
            } else if !hasAnyInboxContent && wallet.requestsLoadState == .loaded {
                emptyScrollState(title: "You’re all caught up", detail: "SIWA payment requests, Cloak biometric approvals, and Keyfleet / Techtree routines will appear here.", actionTitle: "View Agents") { router.selectedAgentsSection = .agents }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RegentSpacing.md) {
                        if isDesktopActiveAtKeyboard {
                            desktopKeyboardPresenceChip
                        }
                        if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                            RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: wallet.lastSyncedAt)
                        }
                        if case .failed(let message) = wallet.requestsLoadState {
                            RegentEmptyState(title: "Couldn’t load inbox", detail: message, actionTitle: "Retry") { Task { await refreshRequests() } }
                        } else if !hasAnyInboxContent {
                            ProgressView("Loading inbox…").frame(maxWidth: .infinity).padding(.vertical, RegentSpacing.lg)
                        }
                        if !waitingRequests.isEmpty {
                            pendingSummaryHero
                        }
                        cloakApprovalsSection
                        requestSection("SIWA Payment Requests", items: waitingRequests)
                        routinesSection
                        requestSection("Payment History", items: resolvedRequests)
                        resolvedInboxSection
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
            } else if wallet.isSignedIn, router.allowsLiveActions, wallet.unifiedInboxItems.isEmpty, wallet.isExternalNetworkAllowed, model.networkMonitor.posture.isOnline {
                await wallet.refreshUnifiedInbox()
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
        if cloak.isPairedAndConfirmed {
            await cloak.refreshCompanionState(force: true)
        }
        guard wallet.isExternalNetworkAllowed else {
            router.showToast("Local-Only mode is active. Allow connections in Settings to check inbox.")
            return
        }
        guard model.networkMonitor.posture.isOnline else {
            router.showToast("You’re offline. Showing saved inbox.")
            return
        }
        if wallet.needsLiveSessionRestore {
            await wallet.restoreSessionIfConfigured()
        } else {
            await wallet.refreshPaymentRequests()
            await wallet.refreshUnifiedInbox()
        }
    }

    private var desktopKeyboardPresenceChip: some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: "keyboard")
                .font(.regentIconSmallMedium)
                .foregroundStyle(Color.regentSuccess)
            Text("Active on Cloak Desktop · phone alerts paused")
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RegentSpacing.cardInset)
        .padding(.vertical, RegentSpacing.xs)
        .background(Color.regentTintFill(.regentSuccess), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var cloakApprovalsSection: some View {
        if !liveCloakApprovals.isEmpty || !serverCloakApprovals.isEmpty {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text("Cloak Biometric Approvals")
                    .regentEyebrowStyle(12)
                    .padding(.horizontal, RegentSpacing.xxs)
                    .padding(.top, RegentSpacing.xs)

                ForEach(liveCloakApprovals) { approval in
                    Button { router.present(.cloakRemoteApproval(approval)) } label: {
                        LiveCloakApprovalRow(approval: approval)
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityHint("Review and sign with \(RegentBiometricGate.hardwareLabel).")
                }

                ForEach(serverCloakApprovals) { item in
                    UnifiedInboxItemRow(
                        item: item,
                        isBusy: busyInboxIDs.contains(item.id),
                        onAck: { status in acknowledgeItem(item, status: status) }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var routinesSection: some View {
        if !routineInboxItems.isEmpty {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text("Keyfleet & Techtree Routines")
                    .regentEyebrowStyle(12)
                    .padding(.horizontal, RegentSpacing.xxs)
                    .padding(.top, RegentSpacing.xs)

                ForEach(routineInboxItems) { item in
                    UnifiedInboxItemRow(
                        item: item,
                        isBusy: busyInboxIDs.contains(item.id),
                        onAck: { status in acknowledgeItem(item, status: status) }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var resolvedInboxSection: some View {
        if !resolvedInboxItems.isEmpty {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text("Recent Cloak & Routine Updates")
                    .regentEyebrowStyle(12)
                    .padding(.horizontal, RegentSpacing.xxs)
                    .padding(.top, RegentSpacing.xs)

                ForEach(resolvedInboxItems.prefix(10)) { item in
                    UnifiedInboxItemRow(item: item, isBusy: false, onAck: nil)
                }
            }
        }
    }

    private func acknowledgeItem(_ item: UnifiedInboxItem, status: UnifiedInboxAckStatus) {
        guard !busyInboxIDs.contains(item.id) else { return }
        busyInboxIDs.insert(item.id)
        Task {
            defer { busyInboxIDs.remove(item.id) }
            do {
                if status == .approved && item.isCloakApproval {
                    let verified = try await RegentBiometricGate.authorize(
                        reason: "Approve \(item.title)",
                        required: true
                    )
                    guard verified else { return }
                }
                try await wallet.acknowledgeInboxItem(id: item.id, status: status)
                RegentHapticEngine.shared.playTransactionConfirmed()
                router.showToast("\(item.title): \(status.rawValue).")
            } catch {
                router.showToast(error.localizedDescription, isError: true)
            }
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
                if wallet.isSignedIn || cloak.isPairedAndConfirmed { await refreshRequests() }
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

private struct LiveCloakApprovalRow: View {
    let approval: CloakRemoteApprovalRequest
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.md, verticalSpacing: RegentSpacing.sm) {
            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                Image(systemName: approval.kind.systemSymbol)
                    .font(.regentIconMedium)
                    .foregroundStyle(approval.kind == .secretTripwire ? Color.regentError : chapter.key)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    Text(approval.title)
                        .font(.regentSemiBold(15, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(2)
                    Text(approval.summary)
                        .font(.regentBody(13, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(approval.kind.label) · \(approval.deviceName)")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }
        } trailing: {
            VStack(alignment: .trailing, spacing: RegentSpacing.xs) {
                if !approval.formattedAmount.isEmpty && approval.amountMicroUSD > 0 {
                    Text(approval.formattedAmount)
                        .font(.regentNumeral(16, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                        .monospacedDigit()
                }
                Text("Review")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(chapter.key)
            }
        }
        .regentCard(padding: RegentSpacing.content)
        .accessibilityElement(children: .combine)
    }
}

private struct UnifiedInboxItemRow: View {
    let item: UnifiedInboxItem
    let isBusy: Bool
    let onAck: ((UnifiedInboxAckStatus) -> Void)?
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                Image(systemName: item.systemSymbol)
                    .font(.regentIconMedium)
                    .foregroundStyle(item.resolvedApprovalKind == .secretTripwire ? Color.regentError : chapter.key)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(item.title)
                            .font(.regentSemiBold(15, relativeTo: .headline))
                            .foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: RegentSpacing.xs)
                        Text(item.status.label)
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(item.isPending() ? Color.regentWarning : Color.regentTextMuted)
                    }
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.regentBody(13, relativeTo: .subheadline))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text([item.kindLabel, item.machineName].compactMap { $0 }.joined(separator: " · "))
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }

            if item.isPending(), let onAck {
                HStack(spacing: RegentSpacing.sm) {
                    if item.isCloakApproval {
                        Button { onAck(.approved) } label: {
                            Label("Approve", systemImage: "checkmark.shield.fill")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentSuccess)
                                .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
                                .background(Color.regentTintFill(.regentSuccess), in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy)

                        Button { onAck(.rejected) } label: {
                            Label("Reject", systemImage: "xmark.circle")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentError)
                                .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
                                .background(Color.regentTintFill(.regentError), in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy)
                    } else {
                        Button { onAck(.acknowledged) } label: {
                            Label("Acknowledge", systemImage: "checkmark.circle")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                                .foregroundStyle(chapter.key)
                                .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
                                .background(Color.regentTintFill(chapter.key), in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy)
                    }
                    if isBusy { ProgressView().controlSize(.small) }
                }
            }
        }
        .regentCard(padding: RegentSpacing.content)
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
