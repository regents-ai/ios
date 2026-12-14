import ActivityKit
import Foundation
import RegentsCore
import RegentsInkling
import WidgetKit

private extension InklingDownloadProgress {
    var percent: Int { Int((fractionCompleted * 100).rounded()) }
}

private actor WidgetSnapshotWriter {
    static let shared = WidgetSnapshotWriter()
    private var latestSeq: UInt64 = 0

    func write(_ snapshot: RegentsWidgetSnapshot, seq: UInt64) {
        guard seq >= latestSeq else { return }
        latestSeq = seq
        RegentsWidgetSnapshot.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

private actor LiveActivityOpQueue {
    static let shared = LiveActivityOpQueue()

    func update(id: String, content: ActivityContent<RegentsLiveActivityAttributes.ContentState>) async {
        guard let current = Activity<RegentsLiveActivityAttributes>.activities.first(where: { $0.id == id && $0.activityState == .active }) else { return }
        await current.update(content)
    }

    func end(id: String, content: ActivityContent<RegentsLiveActivityAttributes.ContentState>?, policy: ActivityUIDismissalPolicy) async {
        guard let current = Activity<RegentsLiveActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await current.end(content, dismissalPolicy: policy)
    }

    func endAll(kind: RegentsLiveActivityAttributes.Kind) async {
        for current in Activity<RegentsLiveActivityAttributes>.activities where current.attributes.kind == kind {
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}

@MainActor
final class RegentsLiveActivityCoordinator {
    private var lastDownloadUpdateAt: Date = .distantPast
    private var lastDownloadPercent = -1
    private var lastSnapshot: RegentsWidgetSnapshot?
    private var widgetWriteSeq: UInt64 = 0
    private var activeRampID: UUID?

    func syncWidgetSnapshot(from model: AppModel) {
        syncWidgetSnapshot(wallet: model.wallet, chat: model.chat, agents: model.agentsStore, cloak: model.cloak, preferences: model.preferences,
                           universalPrivacy: model.universalPrivacy, allowsLiveActions: model.allowsLiveActions)
    }

    func syncWidgetSnapshot(wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore? = nil, preferences: RegentPreferences,
                            universalPrivacy: RegentUniversalPrivacyController, allowsLiveActions: Bool) {
        guard allowsLiveActions else { return }
        let hide = preferences.hideBalances || universalPrivacy.maskWidgets
        let smartUSDC = hide ? nil : wallet.primaryHoldings.map { BaseUSDC.parse($0.usdcBalance, allowZero: true)?.decimalValue.formatted(.number.precision(.fractionLength(2...2))) ?? $0.usdcBalance }
        let totalUSDC = hide ? nil : wallet.totalEcosystemUSDC(agents: agents.agents).map { $0.decimalValue.formatted(.currency(code: "USD")) }
        let latestSummary = hide ? nil : wallet.paymentRequests.first { $0.status == .waiting }.map { req in
            "\(req.agentName) · \(BaseUSDC.parse(req.amount, allowZero: true)?.decimalValue.formatted(.currency(code: "USD")) ?? "$\(req.amount)")"
        }
        let fallback = chat.nanbeigeInstallState.isInstalled || chat.modelInstallState == .notInstalled
            ? chat.nanbeigeInstallState : chat.modelInstallState
        let activeState = chat.pendingModelTransfer.map { chat.installState(for: $0) } ?? fallback
        let inklingLabel: String = switch activeState {
        case .installed: "On-Device Ready"
        case .downloading(let progress): "Downloading \(progress.percent)%"
        case .verifying(_, let done, let total): "Verifying \(done)/\(total)"; case .paused: "Download Paused"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .checkingManifest: "Checking Weights"; case .failed: "Model needs attention"; case .notInstalled: "Weights Required"
        }
        let cloakPaired = cloak?.isPairedAndConfirmed == true
        let cloakSpendSummary: String? = {
            guard cloakPaired, let sg = cloak?.controlStatus?.spendGuardrails, sg.enabled || sg.quarantined else { return nil }
            if sg.quarantined { return "Spend Quarantined" }
            return hide ? "•••• / ••••" : "\(sg.formattedDailySpent) / \(sg.formattedDailyLimit)"
        }()
        let snapshot = RegentsWidgetSnapshot(
            updatedAt: Date(), isSignedIn: wallet.isSignedIn, hideBalances: hide,
            smartAccountUSDC: smartUSDC, totalEcosystemUSDC: totalUSDC, waitingPaymentRequestCount: wallet.waitingPaymentRequestCount,
            latestRequestSummary: latestSummary, inklingInstalled: chat.hasAnyOnDeviceModelInstalled, inklingStatusLabel: inklingLabel,
            cloakPaired: cloakPaired,
            cloakDeviceName: cloakPaired ? cloak?.pairedDeviceName : nil,
            cloakPostureLabel: cloakPaired ? cloak?.controlStatus?.humanFirstPostureLabel : nil,
            cloakPolicyEpoch: cloakPaired ? cloak?.controlStatus?.policyEpoch : nil,
            cloakPendingApprovalCount: cloakPaired ? (cloak?.pendingApprovals.count ?? 0) : 0,
            cloakSpendSummary: cloakSpendSummary
        )
        var comparable = snapshot
        if let prev = lastSnapshot { comparable.updatedAt = prev.updatedAt; if comparable == prev { return } }
        lastSnapshot = snapshot
        widgetWriteSeq &+= 1
        let seq = widgetWriteSeq
        Task(priority: .utility) { await WidgetSnapshotWriter.shared.write(snapshot, seq: seq) }
    }

    func syncModelDownloadActivity(state: InklingModelInstallState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        func show(_ content: RegentsLiveActivityAttributes.ContentState) {
            upsert(kind: .modelDownload, title: "On-device model", deepLinkURL: "regentsmobile://chat", state: content)
        }

        func finish(_ content: RegentsLiveActivityAttributes.ContentState, after seconds: TimeInterval) {
            guard let id = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            endActivity(id: id, state: content, dismissAfterSeconds: seconds)
        }

        switch state {
        case .downloading(let progress):
            let pct = progress.percent, now = Date()
            if activeActivity(for: .modelDownload) != nil, abs(pct - lastDownloadPercent) < 2, now.timeIntervalSince(lastDownloadUpdateAt) < 1.5 { return }
            lastDownloadPercent = pct
            lastDownloadUpdateAt = now
            show(.init(subtitle: "Downloading weights privately", progress: min(max(progress.fractionCompleted, 0.02), 0.99),
                       metricText: "\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes))",
                       badgeText: "\(pct)%", isComplete: false, isFailed: false))
        case .verifying(_, let done, let total):
            let frac = total > 0 ? Double(done) / Double(total) : 0.95
            show(.init(subtitle: "Verifying SHA-256 checksums", progress: min(max(frac, 0.05), 0.99),
                       metricText: "\(done) / \(total) files", badgeText: "Verify", isComplete: false, isFailed: false))
        case .installed(let totalBytes, _):
            finish(.init(subtitle: "Ready for offline chat", progress: 1.0, metricText: ByteFormatters.formatBytes(totalBytes),
                         badgeText: "Ready", isComplete: true, isFailed: false), after: 20)
        case .paused(let bytes, let total):
            let frac = total > 0 ? Double(bytes) / Double(total) : 0
            finish(.init(subtitle: "Download paused", progress: min(max(frac, 0), 1), metricText: "\(ByteFormatters.formatBytes(bytes)) saved",
                         badgeText: "Paused", isComplete: false, isFailed: false), after: 12)
        case .waitingForWiFi:
            finish(.init(subtitle: "Waiting for Wi-Fi", progress: 0, metricText: "Paused on cellular",
                         badgeText: "Wi-Fi", isComplete: false, isFailed: false), after: 12)
        case .failed:
            finish(.init(subtitle: "Model needs attention", progress: 0, metricText: "Open Settings to retry",
                         badgeText: "Retry", isComplete: false, isFailed: true), after: 15)
        case .notInstalled:
            lastDownloadPercent = -1
            Task(priority: .utility) { await LiveActivityOpQueue.shared.endAll(kind: .modelDownload) }
        case .checkingManifest:
            lastDownloadPercent = -1
            if activeActivity(for: .modelDownload) != nil {
                show(.init(subtitle: "Checking model files", progress: 0, metricText: "", badgeText: "Check", isComplete: false, isFailed: false))
            }
        }
    }

    func endAllRampActivitiesImmediately() {
        activeRampID = nil
        Task(priority: .utility) { await LiveActivityOpQueue.shared.endAll(kind: .rampSettlement) }
    }

    var isDesktopWorkActivityActive: Bool {
        activeActivity(for: .desktopWork) != nil
    }

    func syncDesktopWorkActivity(deviceName: String, control: CloakRemoteControlStatus, hideBalances: Bool = false) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let serving = control.earn.providers.filter(\.isServing).count
        let activeJobs = control.taskmarket?.activeTaskCount ?? 0
        let earned = hideBalances ? "••••" : control.combinedEarnedUSDC.formattedUSD
        let subtitle: String = {
            if control.strictOfflineSession == true { return "Strict Offline Session" }
            if control.securityProfile == .localOnly { return "Locked · Local only" }
            if let db = control.darkbloom, let tps = db.tokensPerSecond, tps > 0 {
                return String(format: "Darkbloom · %.1f tok/s", tps)
            }
            if activeJobs > 0 { return activeJobs == 1 ? "1 active Taskmarket job" : "\(activeJobs) active Taskmarket jobs" }
            if serving > 0 { return "Serving idle compute" }
            return control.humanFirstPostureLabel
        }()
        let badge: String = {
            if control.strictOfflineSession == true || control.securityProfile == .localOnly { return "Locked" }
            if serving > 0 || activeJobs > 0 { return "Live" }
            return "Ready"
        }()
        let progress = control.memoryGovernor?.usageFraction ?? (serving > 0 ? 0.65 : (activeJobs > 0 ? 0.5 : 0.15))
        upsert(
            kind: .desktopWork,
            title: deviceName,
            deepLinkURL: "regentsmobile://work",
            state: .init(
                subtitle: subtitle,
                progress: min(max(progress, 0.05), 1.0),
                metricText: "\(earned) · \(control.connectedAppCount) apps",
                badgeText: badge,
                isComplete: false,
                isFailed: control.spendGuardrails?.quarantined == true
            )
        )
    }

    func endDesktopWorkActivity() {
        Task(priority: .utility) { await LiveActivityOpQueue.shared.endAll(kind: .desktopWork) }
    }

    func syncRampSettlementActivity(transactions: [RampTransaction], hideBalances: Bool = false) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let active = transactions.first(where: { [.pending, .transferRequired, .submitted].contains($0.status) }) {
            let (progress, badge): (Double, String) = switch active.status {
            case .pending: (0.35, "Pending"); case .transferRequired: (0.55, "Sign"); case .submitted: (0.78, "Settling"); default: (0.25, "Active")
            }
            let subtitle = active.direction == .buy ? "Coinbase purchase in progress" : (active.status == .transferRequired ? "Transfer USDC to finish payout" : "Coinbase cash-out settling")
            let metric = hideBalances ? "••••" : "\(active.amount) \(active.amountSide == .crypto ? "USDC" : active.currency)"
            let contentState = RegentsLiveActivityAttributes.ContentState(
                subtitle: subtitle, progress: progress, metricText: metric,
                badgeText: badge, isComplete: false, isFailed: false
            )
            let title = active.direction == .buy ? "Add Money · Base" : "Cash Out · Base"
            let deepLink = "regentsmobile://wallet?rampId=\(active.id.uuidString)"
            // If a different ramp became active, end the old activity so title/deepLink attributes stay accurate.
            if let prevRamp = activeRampID, prevRamp != active.id, let oldID = activeActivity(for: .rampSettlement)?.id {
                Task(priority: .utility) {
                    await LiveActivityOpQueue.shared.end(id: oldID, content: nil, policy: .immediate)
                }
                activeRampID = active.id
                let content = ActivityContent(state: contentState, staleDate: Date().addingTimeInterval(600))
                _ = try? Activity.request(attributes: RegentsLiveActivityAttributes(kind: .rampSettlement, title: title, deepLinkURL: deepLink), content: content, pushType: nil)
                return
            }
            activeRampID = active.id
            upsert(kind: .rampSettlement, title: title, deepLinkURL: deepLink, state: contentState)
            return
        }
        guard let existingID = activeActivity(for: .rampSettlement)?.id else { activeRampID = nil; return }
        let matched = activeRampID.flatMap { id in transactions.first(where: { $0.id == id }) }
        activeRampID = nil
        guard let finished = matched ?? transactions.first else {
            Task(priority: .utility) { await LiveActivityOpQueue.shared.endAll(kind: .rampSettlement) }
            return
        }
        let isFailed = finished.status == .failed || finished.status == .expired
        let amountText = hideBalances ? "••••" : "\(finished.amount) \(finished.amountSide == .crypto ? "USDC" : finished.currency)"
        endActivity(id: existingID, state: .init(subtitle: isFailed ? "Transfer did not finish" : "Settled on Base Mainnet", progress: isFailed ? 0 : 1.0,
                                                 metricText: amountText, badgeText: isFailed ? "Ended" : "Done", isComplete: !isFailed, isFailed: isFailed), dismissAfterSeconds: 25)
    }

    private func activeActivity(for kind: RegentsLiveActivityAttributes.Kind) -> Activity<RegentsLiveActivityAttributes>? {
        Activity<RegentsLiveActivityAttributes>.activities.first { $0.attributes.kind == kind && $0.activityState == .active }
    }
    private func endActivity(id: String, state: RegentsLiveActivityAttributes.ContentState, dismissAfterSeconds: TimeInterval) {
        let content = ActivityContent(state: state, staleDate: nil), policy = ActivityUIDismissalPolicy.after(Date().addingTimeInterval(dismissAfterSeconds))
        Task(priority: .utility) { await LiveActivityOpQueue.shared.end(id: id, content: content, policy: policy) }
    }
    private func upsert(kind: RegentsLiveActivityAttributes.Kind, title: String, deepLinkURL: String, state: RegentsLiveActivityAttributes.ContentState) {
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
        if let existingID = activeActivity(for: kind)?.id {
            Task(priority: .utility) { await LiveActivityOpQueue.shared.update(id: existingID, content: content) }
        } else {
            _ = try? Activity.request(attributes: RegentsLiveActivityAttributes(kind: kind, title: title, deepLinkURL: deepLinkURL), content: content, pushType: nil)
        }
    }
}
