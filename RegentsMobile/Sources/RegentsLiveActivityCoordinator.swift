import ActivityKit
import Foundation
import RegentsCore
import RegentsInkling
import WidgetKit

/// Bridges live `AppModel` state to WidgetKit timelines and Dynamic Island / Lock Screen Live Activities.
/// Designed for zero main-thread I/O stalls and conservative ActivityKit update throttling.
@MainActor
final class RegentsLiveActivityCoordinator {
    private var lastDownloadUpdateAt: Date = .distantPast
    private var lastDownloadPercent: Int = -1
    private var lastSnapshot: RegentsWidgetSnapshot?

    // MARK: - WidgetKit Snapshot Sync

    func syncWidgetSnapshot(from model: AppModel) {
        guard model.allowsLiveActions else { return }

        let smartUSDC: String? = model.primaryHoldings.flatMap { holdings in
            if let parsed = BaseUSDC.parse(holdings.usdcBalance, allowZero: true) {
                return parsed.decimalValue.formatted(.number.precision(.fractionLength(2...2)))
            }
            return holdings.usdcBalance
        }
        let totalUSDC: String? = model.totalEcosystemUSDC.map {
            $0.decimalValue.formatted(.currency(code: "USD"))
        }

        let latestWaiting = model.paymentRequests.first { $0.status == .waiting }
        let latestSummary: String? = latestWaiting.map { req in
            let amt = BaseUSDC.parse(req.amount, allowZero: true)?.decimalValue.formatted(.currency(code: "USD"))
                ?? "$\(req.amount)"
            return "\(req.agentName) · \(amt)"
        }

        let inklingLabel: String = switch model.modelInstallState {
        case .installed: "On-Device Ready"
        case .downloading(let progress): "Downloading \(Int((progress.fractionCompleted * 100).rounded()))%"
        case .verifying(_, let done, let total): "Verifying \(done)/\(total)"
        case .paused: "Download Paused"
        case .checkingManifest: "Checking Weights"
        case .failed: "Download Attention"
        case .notInstalled: "Weights Required"
        }

        let snapshot = RegentsWidgetSnapshot(
            updatedAt: Date(),
            isSignedIn: model.isSignedIn,
            hideBalances: model.hideBalances || model.universalPrivacy.maskWidgets,
            smartAccountUSDC: smartUSDC,
            totalEcosystemUSDC: totalUSDC,
            waitingPaymentRequestCount: model.waitingPaymentRequestCount,
            latestRequestSummary: latestSummary,
            inklingInstalled: model.modelInstallState.isInstalled,
            inklingStatusLabel: inklingLabel
        )

        // Compare ignoring timestamp so redundant refreshes don't burn WidgetKit reload budget.
        var comparable = snapshot
        if let prev = lastSnapshot {
            comparable.updatedAt = prev.updatedAt
            if comparable == prev { return }
        }
        lastSnapshot = snapshot

        Task.detached(priority: .utility) {
            RegentsWidgetSnapshot.save(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: - Inkling 2 Mini Download Live Activity

    func syncModelDownloadActivity(state: InklingModelInstallState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        switch state {
        case .downloading(let progress):
            let pct = Int((min(max(progress.fractionCompleted, 0), 1) * 100).rounded())
            let now = Date()
            let existing = activeActivity(for: .modelDownload)
            if existing != nil,
               abs(pct - lastDownloadPercent) < 2,
               now.timeIntervalSince(lastDownloadUpdateAt) < 1.5
            {
                return
            }
            lastDownloadPercent = pct
            lastDownloadUpdateAt = now

            let downloaded = ByteFormatters.formatBytes(progress.downloadedBytes)
            let total = ByteFormatters.formatBytes(progress.totalBytes)
            let contentState = RegentsLiveActivityAttributes.ContentState(
                subtitle: "Downloading weights privately",
                progress: min(max(progress.fractionCompleted, 0.02), 0.99),
                metricText: "\(downloaded) / \(total)",
                badgeText: "\(pct)%",
                isComplete: false,
                isFailed: false
            )
            upsert(
                kind: .modelDownload,
                title: "Inkling 2 Mini",
                deepLinkURL: "regentsmobile://chat",
                state: contentState
            )

        case .verifying(_, let done, let total):
            let frac = total > 0 ? Double(done) / Double(total) : 0.95
            let contentState = RegentsLiveActivityAttributes.ContentState(
                subtitle: "Verifying SHA-256 checksums",
                progress: min(max(frac, 0.05), 0.99),
                metricText: "\(done) / \(total) files",
                badgeText: "Verify",
                isComplete: false,
                isFailed: false
            )
            upsert(
                kind: .modelDownload,
                title: "Inkling 2 Mini",
                deepLinkURL: "regentsmobile://chat",
                state: contentState
            )

        case .installed(let totalBytes, _):
            guard let activityID = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            let finalState = RegentsLiveActivityAttributes.ContentState(
                subtitle: "Ready for offline chat",
                progress: 1.0,
                metricText: ByteFormatters.formatBytes(totalBytes),
                badgeText: "Ready",
                isComplete: true,
                isFailed: false
            )
            endActivity(id: activityID, state: finalState, dismissAfterSeconds: 20)

        case .paused(let bytes, let total):
            guard let activityID = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            let frac = total > 0 ? Double(bytes) / Double(total) : 0
            let pausedState = RegentsLiveActivityAttributes.ContentState(
                subtitle: "Download paused",
                progress: min(max(frac, 0), 1),
                metricText: "\(ByteFormatters.formatBytes(bytes)) saved",
                badgeText: "Paused",
                isComplete: false,
                isFailed: false
            )
            endActivity(id: activityID, state: pausedState, dismissAfterSeconds: 12)

        case .failed:
            guard let activityID = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            let failedState = RegentsLiveActivityAttributes.ContentState(
                subtitle: "Download interrupted",
                progress: 0,
                metricText: "Open Control Deck to retry",
                badgeText: "Retry",
                isComplete: false,
                isFailed: true
            )
            endActivity(id: activityID, state: failedState, dismissAfterSeconds: 15)

        case .checkingManifest, .notInstalled:
            break
        }
    }

    // MARK: - Coinbase Ramp Settlement Live Activity

    func syncRampSettlementActivity(transactions: [RampTransaction]) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if let active = transactions.first(where: {
            $0.status == .pending || $0.status == .transferRequired || $0.status == .submitted
        }) {
            let progress: Double = switch active.status {
            case .pending: 0.35
            case .transferRequired: 0.55
            case .submitted: 0.78
            default: 0.25
            }
            let badge: String = switch active.status {
            case .pending: "Pending"
            case .transferRequired: "Sign"
            case .submitted: "Settling"
            default: "Active"
            }
            let subtitle = active.direction == .buy
                ? "Coinbase purchase in progress"
                : (active.status == .transferRequired ? "Transfer USDC to finish payout" : "Coinbase cash-out settling")
            let amountText = "\(active.amount) \(active.amountSide == .crypto ? "USDC" : active.currency)"
            let contentState = RegentsLiveActivityAttributes.ContentState(
                subtitle: subtitle,
                progress: progress,
                metricText: amountText,
                badgeText: badge,
                isComplete: false,
                isFailed: false
            )
            upsert(
                kind: .rampSettlement,
                title: active.direction == .buy ? "Add Money · Base" : "Cash Out · Base",
                deepLinkURL: "regentsmobile://wallet?rampId=\(active.id.uuidString)",
                state: contentState
            )
            return
        }

        // If an active ramp Live Activity exists and the latest transaction completed or failed, conclude gracefully.
        guard let existingID = activeActivity(for: .rampSettlement)?.id else { return }
        let newest = transactions.first
        let isFailed = newest?.status == .failed || newest?.status == .expired
        let amountText = newest.map { "\($0.amount) \($0.amountSide == .crypto ? "USDC" : $0.currency)" } ?? "Base USDC"
        let finalState = RegentsLiveActivityAttributes.ContentState(
            subtitle: isFailed ? "Transfer did not finish" : "Settled on Base Mainnet",
            progress: isFailed ? 0 : 1.0,
            metricText: amountText,
            badgeText: isFailed ? "Ended" : "Done",
            isComplete: !isFailed,
            isFailed: isFailed
        )
        endActivity(id: existingID, state: finalState, dismissAfterSeconds: 25)
    }

    // MARK: - Helpers

    private func activeActivity(for kind: RegentsLiveActivityAttributes.Kind) -> Activity<RegentsLiveActivityAttributes>? {
        Activity<RegentsLiveActivityAttributes>.activities.first { $0.attributes.kind == kind }
    }

    private func endActivity(
        id: String,
        state: RegentsLiveActivityAttributes.ContentState,
        dismissAfterSeconds: TimeInterval
    ) {
        let content = ActivityContent(state: state, staleDate: nil)
        let policy = ActivityUIDismissalPolicy.after(Date().addingTimeInterval(dismissAfterSeconds))
        Task.detached(priority: .utility) {
            await Self.performEnd(id: id, content: content, policy: policy)
        }
    }

    private func upsert(
        kind: RegentsLiveActivityAttributes.Kind,
        title: String,
        deepLinkURL: String,
        state: RegentsLiveActivityAttributes.ContentState
    ) {
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
        if let existingID = activeActivity(for: kind)?.id {
            Task.detached(priority: .utility) {
                await Self.performUpdate(id: existingID, content: content)
            }
        } else {
            let attributes = RegentsLiveActivityAttributes(
                kind: kind,
                title: title,
                deepLinkURL: deepLinkURL
            )
            _ = try? Activity.request(attributes: attributes, content: content, pushType: nil)
        }
    }

    nonisolated private static func performUpdate(
        id: String,
        content: ActivityContent<RegentsLiveActivityAttributes.ContentState>
    ) async {
        if let current = Activity<RegentsLiveActivityAttributes>.activities.first(where: { $0.id == id }) {
            await current.update(content)
        }
    }

    nonisolated private static func performEnd(
        id: String,
        content: ActivityContent<RegentsLiveActivityAttributes.ContentState>,
        policy: ActivityUIDismissalPolicy
    ) async {
        if let current = Activity<RegentsLiveActivityAttributes>.activities.first(where: { $0.id == id }) {
            await current.end(content, dismissalPolicy: policy)
        }
    }
}
