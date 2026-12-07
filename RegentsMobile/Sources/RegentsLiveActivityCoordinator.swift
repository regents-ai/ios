import ActivityKit
import Foundation
import RegentsCore
import RegentsInkling
import WidgetKit

@MainActor
final class RegentsLiveActivityCoordinator {
    private var lastDownloadUpdateAt: Date = .distantPast
    private var lastDownloadPercent = -1
    private var lastSnapshot: RegentsWidgetSnapshot?

    func syncWidgetSnapshot(from model: AppModel) {
        syncWidgetSnapshot(wallet: model.wallet, chat: model.chat, agents: model.agentsStore, preferences: model.preferences,
                           universalPrivacy: model.universalPrivacy, allowsLiveActions: model.allowsLiveActions)
    }

    func syncWidgetSnapshot(wallet: WalletStore, chat: ChatStore, agents: AgentsStore, preferences: RegentPreferences,
                            universalPrivacy: RegentUniversalPrivacyController, allowsLiveActions: Bool) {
        guard allowsLiveActions else { return }
        let hide = preferences.hideBalances || universalPrivacy.maskWidgets
        let smartUSDC = hide ? nil : wallet.primaryHoldings.map { BaseUSDC.parse($0.usdcBalance, allowZero: true)?.decimalValue.formatted(.number.precision(.fractionLength(2...2))) ?? $0.usdcBalance }
        let totalUSDC = hide ? nil : wallet.totalEcosystemUSDC(agents: agents.agents).map { $0.decimalValue.formatted(.currency(code: "USD")) }
        let latestSummary = hide ? nil : wallet.paymentRequests.first { $0.status == .waiting }.map { req in
            "\(req.agentName) · \(BaseUSDC.parse(req.amount, allowZero: true)?.decimalValue.formatted(.currency(code: "USD")) ?? "$\(req.amount)")"
        }
        let inklingLabel: String = switch chat.modelInstallState {
        case .installed: "On-Device Ready"; case .downloading(let p): "Downloading \(Int((p.fractionCompleted * 100).rounded()))%"
        case .verifying(_, let done, let total): "Verifying \(done)/\(total)"; case .paused: "Download Paused"
        case .checkingManifest: "Checking Weights"; case .failed: "Download Attention"; case .notInstalled: "Weights Required"
        }
        let snapshot = RegentsWidgetSnapshot(
            updatedAt: Date(), isSignedIn: wallet.isSignedIn, hideBalances: hide,
            smartAccountUSDC: smartUSDC, totalEcosystemUSDC: totalUSDC, waitingPaymentRequestCount: wallet.waitingPaymentRequestCount,
            latestRequestSummary: latestSummary, inklingInstalled: chat.modelInstallState.isInstalled, inklingStatusLabel: inklingLabel
        )
        var comparable = snapshot
        if let prev = lastSnapshot { comparable.updatedAt = prev.updatedAt; if comparable == prev { return } }
        lastSnapshot = snapshot
        Task.detached(priority: .utility) { RegentsWidgetSnapshot.save(snapshot); WidgetCenter.shared.reloadAllTimelines() }
    }

    func syncModelDownloadActivity(state: InklingModelInstallState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        switch state {
        case .downloading(let progress):
            let pct = Int((min(max(progress.fractionCompleted, 0), 1) * 100).rounded()), now = Date()
            if activeActivity(for: .modelDownload) != nil, abs(pct - lastDownloadPercent) < 2, now.timeIntervalSince(lastDownloadUpdateAt) < 1.5 { return }
            lastDownloadPercent = pct; lastDownloadUpdateAt = now
            upsert(kind: .modelDownload, title: "Inkling 2 Mini", deepLinkURL: "regentsmobile://chat",
                   state: .init(subtitle: "Downloading weights privately", progress: min(max(progress.fractionCompleted, 0.02), 0.99),
                                metricText: "\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes))",
                                badgeText: "\(pct)%", isComplete: false, isFailed: false))
        case .verifying(_, let done, let total):
            let frac = total > 0 ? Double(done) / Double(total) : 0.95
            upsert(kind: .modelDownload, title: "Inkling 2 Mini", deepLinkURL: "regentsmobile://chat",
                   state: .init(subtitle: "Verifying SHA-256 checksums", progress: min(max(frac, 0.05), 0.99),
                                metricText: "\(done) / \(total) files", badgeText: "Verify", isComplete: false, isFailed: false))
        case .installed(let totalBytes, _):
            guard let id = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            endActivity(id: id, state: .init(subtitle: "Ready for offline chat", progress: 1.0,
                                             metricText: ByteFormatters.formatBytes(totalBytes), badgeText: "Ready", isComplete: true, isFailed: false), dismissAfterSeconds: 20)
        case .paused(let bytes, let total):
            guard let id = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            let frac = total > 0 ? Double(bytes) / Double(total) : 0
            endActivity(id: id, state: .init(subtitle: "Download paused", progress: min(max(frac, 0), 1),
                                             metricText: "\(ByteFormatters.formatBytes(bytes)) saved", badgeText: "Paused", isComplete: false, isFailed: false), dismissAfterSeconds: 12)
        case .failed:
            guard let id = activeActivity(for: .modelDownload)?.id else { return }
            lastDownloadPercent = -1
            endActivity(id: id, state: .init(subtitle: "Download interrupted", progress: 0,
                                             metricText: "Open Control Deck to retry", badgeText: "Retry", isComplete: false, isFailed: true), dismissAfterSeconds: 15)
        case .checkingManifest, .notInstalled: break
        }
    }

    func syncRampSettlementActivity(transactions: [RampTransaction], hideBalances: Bool = false) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let active = transactions.first(where: { [.pending, .transferRequired, .submitted].contains($0.status) }) {
            let (progress, badge): (Double, String) = switch active.status {
            case .pending: (0.35, "Pending"); case .transferRequired: (0.55, "Sign"); case .submitted: (0.78, "Settling"); default: (0.25, "Active")
            }
            let subtitle = active.direction == .buy ? "Coinbase purchase in progress" : (active.status == .transferRequired ? "Transfer USDC to finish payout" : "Coinbase cash-out settling")
            let metric = hideBalances ? "••••" : "\(active.amount) \(active.amountSide == .crypto ? "USDC" : active.currency)"
            upsert(kind: .rampSettlement, title: active.direction == .buy ? "Add Money · Base" : "Cash Out · Base",
                   deepLinkURL: "regentsmobile://wallet?rampId=\(active.id.uuidString)",
                   state: .init(subtitle: subtitle, progress: progress, metricText: metric,
                                badgeText: badge, isComplete: false, isFailed: false))
            return
        }
        guard let existingID = activeActivity(for: .rampSettlement)?.id else { return }
        let newest = transactions.first, isFailed = newest?.status == .failed || newest?.status == .expired
        let amountText = hideBalances ? "••••" : (newest.map { "\($0.amount) \($0.amountSide == .crypto ? "USDC" : $0.currency)" } ?? "Base USDC")
        endActivity(id: existingID, state: .init(subtitle: isFailed ? "Transfer did not finish" : "Settled on Base Mainnet", progress: isFailed ? 0 : 1.0,
                                                 metricText: amountText, badgeText: isFailed ? "Ended" : "Done", isComplete: !isFailed, isFailed: isFailed), dismissAfterSeconds: 25)
    }

    private func activeActivity(for kind: RegentsLiveActivityAttributes.Kind) -> Activity<RegentsLiveActivityAttributes>? {
        Activity<RegentsLiveActivityAttributes>.activities.first { $0.attributes.kind == kind }
    }
    private func endActivity(id: String, state: RegentsLiveActivityAttributes.ContentState, dismissAfterSeconds: TimeInterval) {
        let content = ActivityContent(state: state, staleDate: nil), policy = ActivityUIDismissalPolicy.after(Date().addingTimeInterval(dismissAfterSeconds))
        Task.detached(priority: .utility) { if let current = Activity<RegentsLiveActivityAttributes>.activities.first(where: { $0.id == id }) { await current.end(content, dismissalPolicy: policy) } }
    }
    private func upsert(kind: RegentsLiveActivityAttributes.Kind, title: String, deepLinkURL: String, state: RegentsLiveActivityAttributes.ContentState) {
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
        if let existingID = activeActivity(for: kind)?.id {
            Task.detached(priority: .utility) { if let current = Activity<RegentsLiveActivityAttributes>.activities.first(where: { $0.id == existingID }) { await current.update(content) } }
        } else {
            _ = try? Activity.request(attributes: RegentsLiveActivityAttributes(kind: kind, title: title, deepLinkURL: deepLinkURL), content: content, pushType: nil)
        }
    }
}
