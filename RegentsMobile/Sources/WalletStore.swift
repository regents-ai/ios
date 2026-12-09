import AuthenticationServices
import Foundation
import Observation
import OSLog
import RegentsCore
import RegentsWallet
import SwiftUI
import UIKit

private actor WalletSnapshotQueue<Payload: Codable & Sendable> {
    private let store: RegentDiskSnapshotStore<Payload>
    private var latestSeq: UInt64 = 0

    init(store: RegentDiskSnapshotStore<Payload>) {
        self.store = store
    }

    func save(_ payload: Payload, ownerKey: String, savedAt: Date, seq: UInt64) {
        guard seq >= latestSeq else { return }
        latestSeq = seq
        _ = try? store.save(payload, ownerKey: ownerKey, savedAt: savedAt)
    }

    func clear(seq: UInt64) {
        guard seq >= latestSeq else { return }
        latestSeq = seq
        store.clear()
    }
}

enum RampCheckoutOutcome: Sendable, Equatable {
    case completed
    case cancelled
}

@MainActor
@Observable
final class WalletStore {
    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "WalletStore")
    private static let cleanSignOutDefaultsKey = "regents.wallet.requiresCleanSignOut"
    enum RequestsLoadState: Equatable { case idle, loading, loaded, failed(String) }

    private struct WalletOfflineSnapshot: Codable, Sendable {
        let session: SignedInWalletSession
        let portfolio: BasePortfolio?
        let agents: [MobileAgent]
        let paymentRequests: [MobilePaymentRequest]
        let accountSummary: RegentsAccountSummary?
        let spendPolicies: [RegentSpendPolicy]
        let unifiedActivity: [UnifiedActivityItem]
    }

    private struct InternalState {
        let snapshotStore = RegentDiskSnapshotStore<WalletOfflineSnapshot>(
            fileURL: RegentDiskSnapshotStore<WalletOfflineSnapshot>.defaultCacheURL(filename: "wallet-snapshot.v1.json")
        )
        lazy var snapshotQueue = WalletSnapshotQueue(store: snapshotStore)
        var snapshotWriteSeq: UInt64 = 0
        var sessionEpoch: UInt64 = 0
        var hasHydratedOfflineSnapshot = false
        var lastFullRefreshAt: Date = .distantPast
        var portfolioRefreshID: UUID?, accountRefreshID: UUID?, policiesRefreshID: UUID?, activityRefreshID: UUID?
        var rampRefreshID: UUID?, activeRampBrowser: RampBrowser?, transferCheckCache: [UUID: Bool] = [:]
        var latestRequestsRefresh: UUID?, pendingDeviceTokenHex: String?, isReconcilingPaymentRequests = false
        weak var router: NavigationRouter?, agentsStore: AgentsStore?, preferences: RegentPreferences?, networkMonitor: RegentNetworkMonitor?
        var onBeforeRampCheckout: (@MainActor () async -> Void)?, onSyncWidgets: (@MainActor () -> Void)?
        var onSyncRampLiveActivity: (@MainActor ([RampTransaction]) -> Void)?, onSignOutExtra: (@MainActor () -> Void)?
        var onSignOutEndLiveActivities: (@MainActor () -> Void)?
    }

    let walletConfig: RegentsWalletConfig?
    let apiBaseURL: URL
    let walletController: RegentsWalletController?

    private(set) var session: SignedInWalletSession?
    private(set) var hasVerifiedLiveSession = false
    private(set) var isRestoringSession = false
    private(set) var isUsingOfflineCache = false
    private(set) var lastSyncedAt: Date?
    private(set) var portfolio: BasePortfolio?
    private(set) var isRefreshingWallet = false
    private(set) var accountSummary: RegentsAccountSummary?
    private(set) var isRefreshingAccount = false
    private(set) var spendPolicies: [RegentSpendPolicy] = []
    private(set) var unifiedActivity: [UnifiedActivityItem] = []
    private(set) var unifiedActivityNextCursor: String?
    private(set) var isLoadingUnifiedActivity = false
    private(set) var paymentRequests: [MobilePaymentRequest] = []
    private(set) var requestsLoadState: RequestsLoadState = .idle
    private(set) var payingRequestIDs: Set<String> = []
    private(set) var pendingPaymentRequestSubmissions: [String: String] = [:]
    private(set) var rampActivity: [RampTransaction] = []
    private(set) var rampActivityError: String?
    private(set) var rampActivityLoading = false
    private(set) var rampSigningIDs: Set<UUID> = []
    var rampBuyDraft = RampDraft(direction: .buy)
    var rampSellDraft = RampDraft(direction: .sell)
    @ObservationIgnored private var state = InternalState()

    var router: NavigationRouter? { get { state.router } set { state.router = newValue } }
    var agentsStore: AgentsStore? { get { state.agentsStore } set { state.agentsStore = newValue } }
    var preferences: RegentPreferences? { get { state.preferences } set { state.preferences = newValue } }
    var networkMonitor: RegentNetworkMonitor? { get { state.networkMonitor } set { state.networkMonitor = newValue } }
    private var allowsExternalNetwork: Bool { (preferences?.allowedConnections ?? .cloudAllowed) != .localOnly }
    var isExternalNetworkAllowed: Bool { allowsExternalNetwork }
    private var currentPosture: RegentNetworkPosture { networkMonitor?.posture ?? .onlineWiFi }
    private var isOnline: Bool { currentPosture.isOnline }
    var hasLiveSession: Bool { hasVerifiedLiveSession }
    var needsLiveSessionRestore: Bool { !hasVerifiedLiveSession && walletController != nil && allowsExternalNetwork }
    var onBeforeRampCheckout: (@MainActor () async -> Void)? { get { state.onBeforeRampCheckout } set { state.onBeforeRampCheckout = newValue } }
    var onSyncWidgets: (@MainActor () -> Void)? { get { state.onSyncWidgets } set { state.onSyncWidgets = newValue } }
    var onSyncRampLiveActivity: (@MainActor ([RampTransaction]) -> Void)? { get { state.onSyncRampLiveActivity } set { state.onSyncRampLiveActivity = newValue } }
    var onSignOutExtra: (@MainActor () -> Void)? { get { state.onSignOutExtra } set { state.onSignOutExtra = newValue } }
    var onSignOutEndLiveActivities: (@MainActor () -> Void)? { get { state.onSignOutEndLiveActivities } set { state.onSignOutEndLiveActivities = newValue } }

    var isSignedIn: Bool { session != nil }
    var apiClient: RegentsAPIClient? { walletController?.makeAPIClient() }
    var allowsLiveActions: Bool { router?.allowsLiveActions ?? true }
    var waitingPaymentRequestCount: Int { paymentRequests.filter { $0.status == .waiting && pendingPaymentRequestSubmissions[$0.id] == nil }.count }
    func isPaymentRequestPendingOnChain(id: String) -> Bool { pendingPaymentRequestSubmissions[id] != nil }
    func pendingPaymentRequestHash(for id: String) -> String? { pendingPaymentRequestSubmissions[id] }
    var primaryHoldings: BaseWalletHoldings? {
        guard let a = session?.smartAccountAddress?.lowercased else { return portfolio?.wallets.first }
        return portfolio?.wallets.first { $0.walletAddress.lowercased() == a } ?? portfolio?.wallets.first
    }
    var ownerEOAHoldings: BaseWalletHoldings? { session?.ownerEOAAddress.flatMap { a in portfolio?.wallets.first { $0.walletAddress.lowercased() == a.lowercased } } }
    var needsFirstDollarFunding: Bool { isSignedIn && ((primaryHoldings.flatMap { BaseUSDC.parse($0.usdcBalance, allowZero: true) } ?? .zero) == .zero) }

    func totalEcosystemUSDC(agents: [MobileAgent]) -> BaseUSDC? {
        var seen = Set<String>(), amounts: [BaseUSDC] = []
        for w in portfolio?.wallets ?? [] where seen.insert(w.walletAddress.lowercased()).inserted { if let p = BaseUSDC.parse(w.usdcBalance, allowZero: true) { amounts.append(p) } }
        for a in agents where seen.insert(a.walletAddress.lowercased()).inserted { if let r = a.usdcBalance, let p = BaseUSDC.parse(r, allowZero: true) { amounts.append(p) } }
        return amounts.isEmpty ? nil : BaseUSDC.sum(amounts)
    }

    init(isPreview: Bool) {
        if isPreview {
            self.apiBaseURL = URL(string: "https://example.invalid")!; self.walletConfig = nil; self.walletController = nil
        } else {
            let info = Bundle.main.infoDictionary ?? [:], clean: (String) -> String = { (info[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            let bad: (String) -> Bool = { let l = $0.lowercased(); return l.isEmpty || l.hasPrefix("$(") || ["your_", "your-", "placeholder", "backend_url", "backend_ip"].contains(where: l.contains) }
            let raw = clean("RegentsAPIBaseURL")
            let base = (!bad(raw) ? URL(string: raw) : nil).flatMap { $0.scheme != nil && $0.host != nil ? $0 : nil } ?? URL(string: "https://regents-mobile-server.fly.dev")!
            self.apiBaseURL = base
            let pApp = clean("RegentsPrivyAppID"), pCli = clean("RegentsPrivyClientID"), cdp = clean("RegentsCDPProjectID")
            if !bad(pApp) && !bad(pCli) && !bad(cdp) {
                let cfg = RegentsWalletConfig(apiBaseURL: base, privyAppID: pApp, privyClientID: pCli, cdpProjectID: cdp)
                self.walletConfig = cfg; self.walletController = RegentsWalletController(config: cfg)
            } else { self.walletConfig = nil; self.walletController = nil }
        }
    }

    private func requireExternalNetwork() throws {
        guard allowsExternalNetwork else {
            throw RegentsAPIError.transport(AllowedConnectionsPolicy.localOnly.refusalMessage(for: "Regents Wallet"))
        }
        guard isOnline else {
            throw RegentsAPIError.offline
        }
    }
    private func requireController() throws -> RegentsWalletController {
        try requireExternalNetwork()
        guard let walletController else { throw RegentsWalletError.notConfigured }
        return walletController
    }
    private func requireAPI() throws -> RegentsAPIClient {
        try requireExternalNetwork()
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        return api
    }

    // MARK: - Offline Snapshot Cache (Non-Secret Stale-While-Revalidate)

    func hydrateOfflineSnapshotIfNeeded() async {
        guard allowsLiveActions, !state.hasHydratedOfflineSnapshot else { return }
        state.hasHydratedOfflineSnapshot = true
        guard !UserDefaults.standard.bool(forKey: Self.cleanSignOutDefaultsKey) else { return }
        let epoch = state.sessionEpoch
        let store = state.snapshotStore
        guard let cached = await Self.loadSnapshotOffMain(from: store) else { return }
        guard !hasVerifiedLiveSession, state.sessionEpoch == epoch else { return }
        let snap = cached.payload
        session = snap.session
        portfolio = snap.portfolio
        agentsStore?.hydrateCachedAgents(snap.agents)
        paymentRequests = snap.paymentRequests
        if !snap.paymentRequests.isEmpty { requestsLoadState = .loaded }
        accountSummary = snap.accountSummary
        spendPolicies = snap.spendPolicies
        unifiedActivity = snap.unifiedActivity
        lastSyncedAt = cached.savedAt
        isUsingOfflineCache = true
        if let smart = snap.session.smartAccountAddress {
            await hydratePendingPaymentRequestSubmissions(for: smart, epoch: epoch)
        }
        onSyncWidgets?()
        router?.refreshHomeScreenQuickActions(waitingPaymentRequestCount: waitingPaymentRequestCount)
    }

    func persistOfflineSnapshot() {
        guard allowsLiveActions, hasVerifiedLiveSession, let session else { return }
        let snapshot = WalletOfflineSnapshot(
            session: session,
            portfolio: portfolio,
            agents: agentsStore?.agents ?? [],
            paymentRequests: paymentRequests,
            accountSummary: accountSummary,
            spendPolicies: spendPolicies,
            unifiedActivity: unifiedActivity
        )
        let now = Date()
        lastSyncedAt = now
        state.snapshotWriteSeq &+= 1
        let seq = state.snapshotWriteSeq
        let queue = state.snapshotQueue
        let ownerKey = session.privyUserID
        Task(priority: .utility) { await queue.save(snapshot, ownerKey: ownerKey, savedAt: now, seq: seq) }
    }

    private func enqueueSnapshotClear() {
        state.snapshotWriteSeq &+= 1
        let seq = state.snapshotWriteSeq
        let queue = state.snapshotQueue
        Task(priority: .utility) { await queue.clear(seq: seq) }
    }

    @concurrent private static func loadSnapshotOffMain(
        from store: RegentDiskSnapshotStore<WalletOfflineSnapshot>
    ) async -> RegentCachedSnapshot<WalletOfflineSnapshot>? {
        store.load()
    }

    // MARK: - Auth & Refresh

    func restoreSessionIfConfigured() async {
        guard allowsExternalNetwork, isOnline, let wc = walletController, !isRestoringSession else { return }
        if UserDefaults.standard.bool(forKey: Self.cleanSignOutDefaultsKey) {
            isRestoringSession = true; defer { isRestoringSession = false }
            await wc.signOut()
            UserDefaults.standard.removeObject(forKey: Self.cleanSignOutDefaultsKey)
            enqueueSnapshotClear()
            return
        }
        let epoch = state.sessionEpoch
        isRestoringSession = true; defer { isRestoringSession = false }
        do {
            let restored = try await wc.restoreSession()
            guard state.sessionEpoch == epoch else { return }
            if let restored {
                session = restored
                hasVerifiedLiveSession = true
                isUsingOfflineCache = false
                if let smart = restored.smartAccountAddress {
                    await hydratePendingPaymentRequestSubmissions(for: smart, epoch: epoch)
                }
                await finishSignInRefresh()
            } else {
                // Privy explicitly reported unauthenticated — wipe any stale offline display cache.
                hasVerifiedLiveSession = false
                isUsingOfflineCache = false
                session = nil
                portfolio = nil
                agentsStore?.clearOnSignOut()
                paymentRequests = []
                pendingPaymentRequestSubmissions.removeAll()
                accountSummary = nil
                spendPolicies = []
                unifiedActivity = []
                lastSyncedAt = nil
                requestsLoadState = .idle
                enqueueSnapshotClear()
            }
        } catch {
            // Transient network error on slow/flaky link: keep cached read-only display state visible.
            Self.logger.error("Session restore failed: \(error.localizedDescription, privacy: .public)")
        }
    }
    func sendEmailOTP(to email: String) async throws { try await requireController().sendEmailCode(to: email) }
    func verifyEmailOTP(_ code: String, email: String) async throws { try await adoptSignedInSession(try await requireController().verifyEmailCode(code, email: email)) }
    func sendSMSOTP(to phone: String) async throws { try await requireController().sendSMSCode(to: phone) }
    func verifySMSOTP(_ code: String, phone: String) async throws { try await adoptSignedInSession(try await requireController().verifySMSCode(code, phoneE164: phone)) }
    func signInWithApple() async throws { try await adoptSignedInSession(try await requireController().signInWithApple()) }
    func signInWithPasskey(createIfNeeded: Bool = true) async throws { try await adoptSignedInSession(try await requireController().signInWithPasskey(createIfNeeded: createIfNeeded)) }

    private func adoptSignedInSession(_ newSession: SignedInWalletSession) async throws {
        state.sessionEpoch &+= 1
        let epoch = state.sessionEpoch
        UserDefaults.standard.removeObject(forKey: Self.cleanSignOutDefaultsKey)
        session = newSession
        hasVerifiedLiveSession = true
        isUsingOfflineCache = false
        pendingPaymentRequestSubmissions.removeAll()
        if let smart = newSession.smartAccountAddress {
            await hydratePendingPaymentRequestSubmissions(for: smart, epoch: epoch)
        }
        await finishSignInRefresh()
    }

    private func finishSignInRefresh() async { await refreshAllRegentsData(force: true); await flushPendingPushToken() }

    func signOut() async {
        state.sessionEpoch &+= 1
        let wasOnline = isOnline && allowsExternalNetwork
        if allowsLiveActions {
            UserDefaults.standard.set(true, forKey: Self.cleanSignOutDefaultsKey)
        }
        onSignOutExtra?()
        onSignOutEndLiveActivities?()
        hasVerifiedLiveSession = false; isUsingOfflineCache = false; lastSyncedAt = nil; state.lastFullRefreshAt = .distantPast
        state.portfolioRefreshID = nil; state.accountRefreshID = nil; state.policiesRefreshID = nil; state.activityRefreshID = nil
        isRefreshingWallet = false; isRefreshingAccount = false; isLoadingUnifiedActivity = false
        enqueueSnapshotClear()
        session = nil; portfolio = nil; router?.walletPath = []; rampActivity = []; rampActivityError = nil; rampActivityLoading = false
        rampBuyDraft = RampDraft(direction: .buy); rampSellDraft = RampDraft(direction: .sell); state.transferCheckCache.removeAll()
        payingRequestIDs.removeAll()
        pendingPaymentRequestSubmissions.removeAll()
        state.pendingDeviceTokenHex = nil
        state.isReconcilingPaymentRequests = false
        state.rampRefreshID = nil; state.activeRampBrowser?.cancel(); agentsStore?.clearOnSignOut(); paymentRequests = []
        accountSummary = nil; spendPolicies = []; unifiedActivity = []; unifiedActivityNextCursor = nil; router?.clearPendingRoutingState()
        requestsLoadState = .idle; state.latestRequestsRefresh = nil; onSyncWidgets?()
        if let walletController {
            await walletController.signOut()
            if wasOnline && allowsLiveActions {
                UserDefaults.standard.removeObject(forKey: Self.cleanSignOutDefaultsKey)
            }
        }
        router?.showToast("Signed out.")
    }

    func refreshAllRegentsData(force: Bool = false) async {
        guard isSignedIn, hasVerifiedLiveSession, allowsExternalNetwork, isOnline else { return }
        let now = Date()
        guard force || now.timeIntervalSince(state.lastFullRefreshAt) >= 8.0 else { return }
        state.lastFullRefreshAt = now

        // Tier 1 (above-the-fold priority): balances, paired agents, waiting payment requests.
        async let w: Void = refreshPortfolio(silentOnConnectivity: !force)
        async let a: Void = agentsStore?.refreshAgents(silentOnConnectivity: !force) ?? ()
        async let r: Void = refreshPaymentRequests(silentOnConnectivity: !force)
        _ = await (w, a, r)

        guard isSignedIn, hasVerifiedLiveSession, isOnline else { return }
        // Tier 2 (secondary background): account summary, spend policies, ramps, unified activity.
        // On Low Data Mode, skip automatic unified activity download until opened on demand.
        let fetchActivity = force || !currentPosture.isConstrained || unifiedActivity.isEmpty
        async let acct: Void = refreshAccountSummary()
        async let policies: Void = refreshSpendPolicies()
        async let ramps: Void = refreshRampActivity()
        async let activity: Void = {
            if fetchActivity { await self.refreshUnifiedActivity(reset: true) }
        }()
        _ = await (acct, policies, ramps, activity)
        persistOfflineSnapshot()
    }

    func refreshPortfolio(silentOnConnectivity: Bool = false) async {
        guard allowsExternalNetwork, isOnline, hasVerifiedLiveSession, let owner = session, let api = apiClient, let smart = owner.smartAccountAddress else { return }
        let epoch = state.sessionEpoch
        let refreshID = UUID(); state.portfolioRefreshID = refreshID
        isRefreshingWallet = true; defer { if state.portfolioRefreshID == refreshID { isRefreshingWallet = false } }
        do {
            var wallets = [smart]; if let eoa = owner.ownerEOAAddress, eoa.lowercased != smart.lowercased { wallets.append(eoa) }
            let fetched = try await api.fetchPortfolio(wallets: wallets)
            guard state.sessionEpoch == epoch, session == owner, state.portfolioRefreshID == refreshID else { return }
            portfolio = fetched
            isUsingOfflineCache = false
            persistOfflineSnapshot()
            onSyncWidgets?()
        } catch let apiError as RegentsAPIError where apiError.isConnectivityError && (silentOnConnectivity || portfolio != nil) {
            Self.logger.debug("Portfolio refresh deferred while offline/slow: \(apiError.localizedDescription, privacy: .public)")
        } catch {
            guard state.sessionEpoch == epoch, session == owner else { return }
            router?.errorMessage = error.localizedDescription
        }
    }
    func refreshAccountSummary() async {
        guard allowsLiveActions, allowsExternalNetwork, isOnline, hasVerifiedLiveSession, let owner = session, let api = apiClient else { return }
        let epoch = state.sessionEpoch
        let refreshID = UUID(); state.accountRefreshID = refreshID
        isRefreshingAccount = true; defer { if state.accountRefreshID == refreshID { isRefreshingAccount = false } }
        do {
            let fetched = try await api.fetchAccountSummary(walletAddress: owner.smartAccountAddress)
            guard state.sessionEpoch == epoch, session == owner, state.accountRefreshID == refreshID else { return }
            accountSummary = fetched; persistOfflineSnapshot()
        } catch { Self.logger.debug("Account summary unavailable: \(error.localizedDescription, privacy: .public)") }
    }
    func refreshSpendPolicies() async {
        guard allowsLiveActions, allowsExternalNetwork, isOnline, hasVerifiedLiveSession, let owner = session, let api = apiClient else { return }
        let epoch = state.sessionEpoch
        let refreshID = UUID(); state.policiesRefreshID = refreshID
        do {
            let fetched = try await api.listSpendPolicies()
            guard state.sessionEpoch == epoch, session == owner, state.policiesRefreshID == refreshID else { return }
            spendPolicies = fetched; persistOfflineSnapshot()
        } catch { Self.logger.debug("Spend policies unavailable: \(error.localizedDescription, privacy: .public)") }
    }
    func refreshUnifiedActivity(reset: Bool = true) async {
        guard allowsLiveActions else { return }
        guard allowsExternalNetwork, isOnline, hasVerifiedLiveSession, let owner = session, let api = apiClient else {
            if unifiedActivity.isEmpty { unifiedActivity = UnifiedActivityItem.mergeLocal(ramps: rampActivity, requests: paymentRequests) }
            unifiedActivityNextCursor = nil; return
        }
        let cursor = reset ? nil : unifiedActivityNextCursor; if !reset && cursor == nil { return }
        let epoch = state.sessionEpoch
        let refreshID = UUID(); state.activityRefreshID = refreshID
        isLoadingUnifiedActivity = true; defer { if state.activityRefreshID == refreshID { isLoadingUnifiedActivity = false } }
        do {
            let page = try await api.fetchUnifiedActivity(cursor: cursor, limit: currentPosture.isConstrained ? 25 : 50)
            guard state.sessionEpoch == epoch, session == owner, state.activityRefreshID == refreshID else { return }
            if reset { unifiedActivity = page.items } else { let ids = Set(unifiedActivity.map(\.id)); unifiedActivity.append(contentsOf: page.items.filter { !ids.contains($0.id) }) }
            unifiedActivityNextCursor = page.nextCursor
            if reset { persistOfflineSnapshot() }
        } catch {
            guard state.sessionEpoch == epoch, session == owner, state.activityRefreshID == refreshID else { return }
            if reset && unifiedActivity.isEmpty { unifiedActivity = UnifiedActivityItem.mergeLocal(ramps: rampActivity, requests: paymentRequests) }
            Self.logger.debug("Unified activity unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }
    func refreshPaymentRequests(silentOnConnectivity: Bool = false) async {
        guard allowsExternalNetwork, isOnline, hasVerifiedLiveSession, let userID = session?.privyUserID, let api = apiClient else { return }
        let epoch = state.sessionEpoch
        let refreshID = UUID(); state.latestRequestsRefresh = refreshID
        if paymentRequests.isEmpty { requestsLoadState = .loading }
        do {
            let result = try await api.listPaymentRequests()
            guard state.sessionEpoch == epoch, session?.privyUserID == userID, state.latestRequestsRefresh == refreshID else { return }
            paymentRequests = result; requestsLoadState = .loaded; persistOfflineSnapshot(); onSyncWidgets?()
            router?.refreshHomeScreenQuickActions(waitingPaymentRequestCount: waitingPaymentRequestCount)
            await reconcilePendingPaymentRequestSubmissions(serverRequests: result, epoch: epoch)
        } catch let apiError as RegentsAPIError where apiError.isConnectivityError && (silentOnConnectivity || !paymentRequests.isEmpty) {
            guard state.sessionEpoch == epoch, session?.privyUserID == userID, state.latestRequestsRefresh == refreshID else { return }
            if !paymentRequests.isEmpty {
                requestsLoadState = .loaded
            } else {
                // Never leave empty requests stuck in .loading (infinite spinner).
                requestsLoadState = .failed(apiError.localizedDescription)
            }
            Self.logger.debug("Payment requests refresh deferred while offline/slow: \(apiError.localizedDescription, privacy: .public)")
        } catch {
            guard state.sessionEpoch == epoch, session?.privyUserID == userID, state.latestRequestsRefresh == refreshID else { return }
            requestsLoadState = .failed(error.localizedDescription)
        }
    }

    // MARK: - Transfers, Requests, Spend Policies & QR Sign-In

    func sendBaseUSDC(to recipient: EVMAddress, amount: BaseUSDC, idempotencyKey: String? = nil) async throws -> TransferExecutionResult {
        let key = idempotencyKey ?? UUID().uuidString
        let result = try await requireController().sendBaseUSDC(to: recipient, amount: amount, idempotencyKey: key)
        if result.status.lowercased() == "complete" {
            router?.showToast("Sent \(amount.formattedUSD) USDC on Base.")
        } else {
            router?.showToast("Submitted \(amount.formattedUSD) USDC on Base — awaiting confirmation.")
        }
        await refreshPortfolio(); await agentsStore?.refreshAgents(); return result
    }
    func payPaymentRequest(
        _ request: MobilePaymentRequest,
        biometricAlreadyVerified: Bool = false,
        authorizeBiometric: (@MainActor (String) async throws -> Bool)? = nil
    ) async throws -> MobilePaymentRequest {
        try requireExternalNetwork()
        guard !isPaymentRequestPendingOnChain(id: request.id) else {
            throw RegentsWalletError.userOperationFailed("Payment was already submitted on Base and is awaiting confirmation. Pull to refresh instead of paying again.")
        }
        guard !payingRequestIDs.contains(request.id) else { throw RegentsWalletError.invalidPreparedAction }
        guard let api = apiClient, let walletController, let smart = session?.smartAccountAddress else { throw RegentsWalletError.walletNotReady }
        payingRequestIDs.insert(request.id); defer { payingRequestIDs.remove(request.id) }
        let preparedResponse = try await api.preparePaymentRequestWithPolicy(id: request.id, walletAddress: smart)
        // Verify server-prepared calldata matches the exact payment request displayed to the user (W20).
        let expectedRecipient = EVMAddress(request.to)
        let preparedRecipient = EVMAddress(preparedResponse.walletAction.recipient)
        let expectedAmountRaw = BaseUSDC.parse(request.amount)?.rawUnitsString
        let requestAmountRawMatches = request.amountRaw.isEmpty || request.amountRaw == expectedAmountRaw
        guard preparedResponse.walletAction.requestId == request.id,
              let expectedRecipient, let preparedRecipient,
              preparedRecipient.lowercased == expectedRecipient.lowercased,
              let expectedAmountRaw, requestAmountRawMatches,
              preparedResponse.walletAction.amountRaw == expectedAmountRaw,
              preparedResponse.walletAction.validate(forSignedInWallet: smart) else {
            throw RegentsWalletError.invalidPreparedAction
        }
        if let evaluation = preparedResponse.policyEvaluation {
            if evaluation.decision == .deny {
                let message = evaluation.reason == "policy_paused"
                    ? "Spending for \(request.agentName) is currently paused."
                    : "This payment request is blocked by your spend policy."
                throw RegentsWalletError.spendPolicyDenied(message)
            }
            if (evaluation.decision == .requireFaceID || evaluation.requiresFaceId) && !biometricAlreadyVerified {
                guard let authorizeBiometric else {
                    throw RegentsWalletError.spendPolicyDenied("Face ID or Touch ID verification is required by your spend policy.")
                }
                let verified = try await authorizeBiometric("Verify $\(request.amount) USDC payment to \(request.agentName)")
                guard verified else {
                    throw RegentsWalletError.spendPolicyDenied("Face ID or Touch ID verification is required by your spend policy.")
                }
            }
        }
        let exec = try await walletController.executePreparedPaymentRequest(preparedResponse.walletAction, idempotencyKey: request.id)
        // Persist submission locally immediately after broadcast so slow confirmations or server
        // reporting failures can never leave the pay slider live for a duplicate spend (W1).
        let submission = PaymentRequestLocalSubmission(
            requestId: request.id,
            smartAccount: smart.lowercased,
            userOperationHash: exec.userOperationHash,
            transactionHash: exec.transactionHash,
            submittedAt: Date()
        )
        let fileURL = paymentRequestSubmissionFile(requestID: request.id, wallet: smart)
        pendingPaymentRequestSubmissions[request.id] = exec.userOperationHash
        router?.refreshHomeScreenQuickActions(waitingPaymentRequestCount: waitingPaymentRequestCount)
        try? await Self.writePaymentRequestSubmissionOffMain(submission, to: fileURL)

        guard exec.status.lowercased() == "complete" else {
            router?.showToast("Submitted \(BaseUSDC.formatUSD(request.amount)) USDC on Base — awaiting confirmation.")
            return request
        }
        do {
            let updated = try await api.confirmPaymentRequestPaid(
                id: request.id,
                txHash: exec.transactionHash ?? exec.userOperationHash,
                walletAccessToken: try await walletController.cdpAccessToken()
            )
            pendingPaymentRequestSubmissions.removeValue(forKey: request.id)
            await Self.deleteFileOffMain(at: fileURL)
            router?.showToast("Paid \(request.amount) USDC to \(request.agentName).")
            await refreshPaymentRequests()
            await refreshPortfolio()
            return updated
        } catch {
            // Transfer already landed on Base; keep local submission persisted so reconciliation
            // retries confirmation on next refresh and prevents a duplicate spend.
            Self.logger.error("Payment landed on Base (\(exec.userOperationHash, privacy: .public)) but server confirmation failed: \(error.localizedDescription, privacy: .public)")
            router?.showToast("Paid on Base — syncing receipt with server shortly.")
            await refreshPortfolio(silentOnConnectivity: true)
            return request
        }
    }
    func declinePaymentRequest(id: String) async throws { _ = try await requireAPI().declinePaymentRequest(id: id); router?.showToast("Payment request declined."); await refreshPaymentRequests() }
    func spendPolicy(for agent: MobileAgent) -> RegentSpendPolicy { spendPolicies.first(where: { $0.subjectId == agent.id }) ?? RegentSpendPolicy(subjectId: agent.id, subjectName: agent.name, subjectKind: .agent, dailyAutoApproveLimitUSDC: .zero, faceIDThresholdUSDC: .zero, spentTodayUSDC: .zero, isPaused: false) }
    func saveSpendPolicy(_ policy: RegentSpendPolicy) async throws -> RegentSpendPolicy {
        let saved = allowsLiveActions ? try await requireAPI().upsertSpendPolicy(policy) : policy
        if let i = spendPolicies.firstIndex(where: { $0.subjectId == saved.subjectId }) { spendPolicies[i] = saved } else { spendPolicies.append(saved) }
        if allowsLiveActions { router?.showToast(saved.isPaused ? "Paused spending for \(saved.subjectName)." : "Updated spend guardrails for \(saved.subjectName).") }
        return saved
    }
    func loadQRAuthChallenge(_ auth: RegentsAuthQR, allowsLiveActions: Bool) async throws -> RegentQRSignInChallenge {
        if allowsLiveActions {
            return try await requireAPI().fetchQRAuthChallenge(challengeID: auth.challengeID)
        }
        return RegentQRSignInChallenge(challengeId: auth.challengeID, target: auth.target == .cloakMac ? .cloakMac : .regentsWeb,
            origin: auth.originHost, deviceName: auth.deviceName, locationHint: auth.locationHint,
            expiresAt: RegentsTimestamp.format(auth.expiresAt ?? Date().addingTimeInterval(300)), status: .pending)
    }
    func approveQRSignIn(challenge: RegentQRSignInChallenge, biometricVerified: Bool) async throws -> QRAuthApproveResponse? {
        guard allowsLiveActions else { return nil }
        let res = try await requireAPI().submitQRAuthDecision(challengeID: challenge.challengeId, decision: .approve, deviceName: UIDevice.current.name, biometricVerified: biometricVerified)
        await refreshAccountSummary(); router?.showToast("Approved sign-in for \(challenge.origin)."); return res
    }
    func denyQRSignIn(challenge: RegentQRSignInChallenge) async throws {
        guard allowsLiveActions else { return }
        _ = try await requireAPI().submitQRAuthDecision(challengeID: challenge.challengeId, decision: .deny, deviceName: UIDevice.current.name, biometricVerified: false)
        router?.showToast("Denied sign-in for \(challenge.origin).")
    }
    func registerDeviceToken(_ tokenData: Data) { state.pendingDeviceTokenHex = tokenData.map { String(format: "%02x", $0) }.joined(); Task { await flushPendingPushToken() } }
    func flushPendingPushToken() async {
        guard allowsExternalNetwork, let hex = state.pendingDeviceTokenHex, let api = apiClient, let userId = session?.privyUserID else { return }
        do { try await api.registerNativePushToken(userId: userId, deviceTokenHex: hex); Self.logger.info("Registered native APNs token") } catch { Self.logger.error("APNs token registration failed: \(error.localizedDescription, privacy: .public)") }
    }
    func rampOptions(direction: RampDirection, country: String, subdivision: String?) async throws -> RampOptions { guard allowsLiveActions else { throw RegentsWalletError.notSignedIn }; return try await requireAPI().rampOptions(direction: direction, country: country, subdivision: subdivision) }
    func createRampQuote(draft: RampDraft, amount: BaseUSDC) async throws -> RampTransaction {
        try requireExternalNetwork()
        guard allowsLiveActions, let session, let smart = session.smartAccountAddress, let api = apiClient, let walletController else { throw RegentsWalletError.walletNotReady }
        let res = try await api.quoteRamp(id: draft.id, direction: draft.direction, method: draft.method, amount: amount, amountSide: draft.side,
            country: draft.country, subdivision: draft.region, currency: draft.currency,
            paymentMethod: draft.method == .coinbase ? draft.paymentMethod : nil, walletAccessToken: try await walletController.cdpAccessToken())
        guard res.id == draft.id, res.direction == draft.direction, res.method == draft.method, res.amountSide == draft.side,
              BaseUSDC.parse(res.amount) == amount, res.currency == draft.currency, self.session == session,
              res.walletAddress.lowercased == smart.lowercased else { throw RegentsWalletError.invalidPreparedAction }
        storeRamp(res); return res
    }
    private func storeRamp(_ receipt: RampTransaction) {
        if let old = rampActivity.first(where: { $0.id == receipt.id }), let o = RampTransaction.date(old.updatedAt), let n = RampTransaction.date(receipt.updatedAt), o > n { return }
        rampActivity.removeAll { $0.id == receipt.id }; rampActivity.append(receipt); rampActivity.sort { $0.createdAt > $1.createdAt }; onSyncRampLiveActivity?(rampActivity)
    }
    func refreshRampActivity() async {
        guard allowsLiveActions, allowsExternalNetwork, isOnline, hasVerifiedLiveSession, let api = apiClient, let owner = session, let wallet = owner.smartAccountAddress, !rampActivityLoading else { return }
        let refresh = UUID(); state.rampRefreshID = refresh; rampActivityLoading = true; defer { if state.rampRefreshID == refresh { rampActivityLoading = false } }
        do {
            let owned = (try await api.rampActivity()).filter { $0.walletAddress.lowercased == wallet.lowercased }
            guard session == owner, refresh == state.rampRefreshID else { return }
            owned.forEach { storeRamp($0) }
            let maxDetails = max(1, currentPosture.maxConcurrentSecondaryRequests)
            let pending = owned.filter { [.pending, .transferRequired, .submitted].contains($0.status) }.sorted { $0.createdAt > $1.createdAt }.prefix(maxDetails)
            let updated = await withTaskGroup(of: Bool.self) { group in
                for item in pending { group.addTask { [weak self] in guard let self else { return false }; return (try? await self.refreshRamp(id: item.id)) != nil } }
                var all = true; for await ok in group where !ok { all = false }; return all
            }
            guard session == owner, refresh == state.rampRefreshID else { return }
            rampActivityError = updated ? nil : "Some receipts couldn’t be updated. Your last known status is shown."
        } catch let apiError as RegentsAPIError where apiError.isConnectivityError {
            guard session == owner, refresh == state.rampRefreshID else { return }
            if rampActivity.isEmpty { rampActivityError = nil }
        } catch { guard session == owner, refresh == state.rampRefreshID else { return }; rampActivityError = "Activity couldn’t be loaded." }
    }
    func refreshRamp(id: UUID) async throws -> RampTransaction {
        try requireExternalNetwork()
        guard allowsLiveActions, let api = apiClient, let owner = session, let wallet = owner.smartAccountAddress else { throw RegentsWalletError.walletNotReady }
        var receipt = try await api.rampTransaction(id: id)
        guard session == owner, receipt.id == id, receipt.walletAddress.lowercased == wallet.lowercased else { throw RegentsWalletError.invalidPreparedAction }
        storeRamp(receipt)
        if receipt.direction == .sell, receipt.transfer != nil, let walletController, let op = try await localSubmission(receipt)?.operation ?? receipt.userOperationHash {
            if receipt.userOperationHash == nil { receipt = try await api.recordRampSubmission(id: id, userOperationHash: op, transactionHash: nil) }
            if receipt.transactionHash == nil && receipt.status != .complete && receipt.status != .failed {
                let state = try await walletController.rampOperation(hash: op, wallet: wallet)
                if let hash = state.transactionHash, state.status.lowercased() == "complete" { receipt = try await api.recordRampSubmission(id: id, userOperationHash: op, transactionHash: hash) }
                else if ["failed", "dropped"].contains(state.status.lowercased()) { throw RampFlowError.operationFailed }
            }
            guard session == owner, receipt.id == id, receipt.walletAddress.lowercased == wallet.lowercased else { throw RegentsWalletError.invalidPreparedAction }
            storeRamp(receipt)
        }
        return receipt
    }
    private func reviewedCheckout(_ reviewed: RampTransaction, fallback: Bool = false) async throws -> RampTransaction {
        let cur = try await refreshRamp(id: reviewed.id)
        let unused = fallback && cur.direction == .buy && cur.method == .coinbase && cur.status == .pending && cur.providerId == nil
        guard cur.direction == reviewed.direction, cur.amount == reviewed.amount, cur.amountSide == reviewed.amountSide, cur.currency == reviewed.currency,
              cur.paymentMethod == reviewed.paymentMethod, cur.walletAddress == reviewed.walletAddress, cur.method == reviewed.method, cur.quote == reviewed.quote,
              cur.status == .awaitingCheckout || cur.canResumeCheckout || unused, (RampTransaction.date(cur.quote?.expiresAt) ?? .distantPast) > .now else { throw RampFlowError.changedQuote }
        return cur
    }
    @discardableResult
    func launchExpressCoinbaseAppCheckout(_ reviewed: RampTransaction) async throws -> RampCheckoutOutcome {
        try await openCoinbaseOrHostedCheckout(reviewed, requireDetailRoute: false)
    }
    func continueInCoinbase(_ reviewed: RampTransaction) async throws {
        _ = try await reviewedCheckout(reviewed)
        _ = try await openCoinbaseOrHostedCheckout(reviewed, requireDetailRoute: true)
    }
    @discardableResult
    private func openCoinbaseOrHostedCheckout(_ reviewed: RampTransaction, requireDetailRoute: Bool) async throws -> RampCheckoutOutcome {
        try requireExternalNetwork()
        guard let api = apiClient, let owner = session, let project = walletConfig?.cdpProjectID else { throw RegentsWalletError.walletNotReady }
        let stillActive: () -> Bool = { [weak self] in
            guard let self, self.session == owner, UIApplication.shared.applicationState == .active else { return false }
            return !requireDetailRoute || (self.router?.selectedTab == .wallet && self.router?.walletPath.last == reviewed.id)
        }
        await onBeforeRampCheckout?()
        if CapabilityCache.shared.coinbaseInstallation.supports(reviewed),
           let handoff = try? await CoinbaseAppCheckout.purchaseURL(receipt: reviewed.id, project: project, api: api) {
            guard stillActive() else { return .cancelled }
            if await UIApplication.shared.open(handoff, options: [.universalLinksOnly: true]) { return .completed }
        }
        guard stillActive() else { return .cancelled }
        let url = try await startRampCheckout(reviewed, fallback: true); guard stillActive() else { return .cancelled }
        return try await openHostedRamp(url, id: reviewed.id)
    }
    func startRampCheckout(_ reviewed: RampTransaction, fallback: Bool = false) async throws -> URL {
        try requireExternalNetwork()
        guard let api = apiClient, let owner = session else { throw RegentsWalletError.walletNotReady }
        let cur = try await reviewedCheckout(reviewed, fallback: fallback); await onBeforeRampCheckout?()
        let receipt: RampTransaction; do { receipt = try await api.startRampCheckout(id: reviewed.id) } catch { _ = try? await refreshRamp(id: reviewed.id); throw error }
        guard session == owner, receipt.id == reviewed.id, receipt.direction == reviewed.direction, receipt.method == reviewed.method,
              receipt.walletAddress.lowercased == owner.smartAccountAddress?.lowercased, let url = receipt.checkoutURL else { throw RampFlowError.checkoutUnavailable }
        storeRamp(receipt)
        guard receipt.quote?.fiatAmount == cur.quote?.fiatAmount, receipt.quote?.cryptoAmount == cur.quote?.cryptoAmount,
              receipt.quote?.fiatCurrency == cur.quote?.fiatCurrency, receipt.quote?.fees == cur.quote?.fees else { throw RampFlowError.changedQuote }
        return url
    }
    @discardableResult
    func openHostedRamp(_ url: URL, id: UUID) async throws -> RampCheckoutOutcome {
        guard state.activeRampBrowser == nil else { throw RampFlowError.checkoutUnavailable }
        let browser = RampBrowser(); state.activeRampBrowser = browser; defer { state.activeRampBrowser = nil }
        var outcome: RampCheckoutOutcome = .completed
        do { _ = try await browser.present(url) }
        catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin { outcome = .cancelled }
        _ = try? await refreshRamp(id: id); await refreshPortfolio()
        return outcome
    }
    func needsTransferCheck(_ receipt: RampTransaction) -> Bool { state.transferCheckCache[receipt.id] ?? false }
    func reviewRampTransfer(_ reviewed: RampTransaction) async throws -> RampTransaction {
        let cur = try await refreshRamp(id: reviewed.id)
        guard let w = session?.smartAccountAddress, let t = cur.transferForSigning(wallet: w, now: .now), reviewed.transfer == t else { throw RampFlowError.changedTransfer }
        if let prior = try await localSubmission(cur), prior.operation != nil || prior.transfer != t { throw RampFlowError.changedTransfer }
        return cur
    }
    func signRampTransfer(_ reviewed: RampTransaction) async throws {
        try requireExternalNetwork()
        guard !rampSigningIDs.contains(reviewed.id), let owner = session, let wallet = owner.smartAccountAddress, let walletController, let api = apiClient else { throw RegentsWalletError.walletNotReady }
        rampSigningIDs.insert(reviewed.id); defer { rampSigningIDs.remove(reviewed.id) }
        let fresh = try await reviewRampTransfer(reviewed)
        guard session == owner, fresh.walletAddress.lowercased == wallet.lowercased else { throw RampFlowError.changedTransfer }
        let previous = try await localSubmission(fresh); try await saveSubmission(nil, for: fresh)
        let hash: String
        do { hash = try await walletController.submitRampTransfer(fresh) }
        catch RegentsWalletError.signatureDeclined {
            if previous == nil { try FileManager.default.removeItem(at: submissionFile(fresh)); state.transferCheckCache[fresh.id] = false }
            throw RegentsWalletError.signatureDeclined
        } catch { throw RampFlowError.unknownSubmission }
        try await saveSubmission(hash, for: fresh); guard session == owner else { throw RegentsWalletError.notSignedIn }
        _ = try await api.recordRampSubmission(id: fresh.id, userOperationHash: hash, transactionHash: nil)
        _ = try await refreshRamp(id: fresh.id); await refreshPortfolio()
    }

    private func submissionFile(_ r: RampTransaction) -> URL {
        URL.applicationSupportDirectory.appending(path: "RegentsRampSubmissions", directoryHint: .isDirectory).appending(path: r.walletAddress.lowercased + "-" + r.id.uuidString)
    }
    private func localSubmission(_ r: RampTransaction) async throws -> RampLocalSubmission? {
        do { let s = try await Self.readSubmissionOffMain(at: submissionFile(r)); state.transferCheckCache[r.id] = s != nil; return s }
        catch { state.transferCheckCache[r.id] = true; throw error }
    }
    private func saveSubmission(_ op: String?, for r: RampTransaction) async throws {
        guard let t = r.transfer else { throw RampFlowError.changedTransfer }
        try await Self.writeSubmissionOffMain(RampLocalSubmission(operation: op, transfer: t), to: submissionFile(r)); state.transferCheckCache[r.id] = true
    }
    @concurrent private static func readSubmissionOffMain(at url: URL) async throws -> RampLocalSubmission? {
        do { let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }; let d = try h.readToEnd() ?? Data(); return d.isEmpty ? nil : try RegentsJSON.decode(RampLocalSubmission.self, from: d) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
        catch let e as POSIXError where e.code == .ENOENT { return nil }
        catch let e as NSError where (e.domain == NSCocoaErrorDomain && e.code == CocoaError.fileReadNoSuchFile.rawValue) || (e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT)) { return nil }
    }
    @concurrent private static func writeSubmissionOffMain(_ payload: RampLocalSubmission, to url: URL) async throws {
        let dir = url.deletingLastPathComponent(); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try RegentsJSON.encode(payload).write(to: url, options: [.atomic, .completeFileProtection])
        var v = URLResourceValues(); v.isExcludedFromBackup = true; var m = dir; try m.setResourceValues(v)
    }

    // MARK: - Persisted Agent Payment Request Submissions (W1 Anti-Double-Spend Reconciliation)

    private func paymentRequestSubmissionsDirectory() -> URL {
        URL.applicationSupportDirectory.appending(path: "RegentsPaymentRequestSubmissions", directoryHint: .isDirectory)
    }

    private func paymentRequestSubmissionFile(requestID: String, wallet: EVMAddress) -> URL {
        let safeID = Data(requestID.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return paymentRequestSubmissionsDirectory().appending(path: "\(wallet.lowercased)-\(safeID).json")
    }

    private func hydratePendingPaymentRequestSubmissions(for wallet: EVMAddress, epoch: UInt64) async {
        guard allowsLiveActions else { return }
        let subs = await Self.loadAllPaymentRequestSubmissionsOffMain(in: paymentRequestSubmissionsDirectory(), forWallet: wallet.lowercased)
        guard state.sessionEpoch == epoch else { return }
        var map: [String: String] = [:]
        for sub in subs { map[sub.requestId] = sub.userOperationHash }
        pendingPaymentRequestSubmissions = map
    }

    private func reconcilePendingPaymentRequestSubmissions(serverRequests: [MobilePaymentRequest], epoch: UInt64) async {
        guard allowsLiveActions, allowsExternalNetwork, isOnline, hasVerifiedLiveSession,
              !state.isReconcilingPaymentRequests,
              let smart = session?.smartAccountAddress,
              let api = apiClient, let walletController else { return }
        let subs = await Self.loadAllPaymentRequestSubmissionsOffMain(in: paymentRequestSubmissionsDirectory(), forWallet: smart.lowercased)
        guard state.sessionEpoch == epoch else { return }
        guard !subs.isEmpty else {
            if !pendingPaymentRequestSubmissions.isEmpty { pendingPaymentRequestSubmissions.removeAll() }
            return
        }
        state.isReconcilingPaymentRequests = true
        defer { state.isReconcilingPaymentRequests = false }

        var map: [String: String] = [:]
        for sub in subs { map[sub.requestId] = sub.userOperationHash }
        pendingPaymentRequestSubmissions = map

        let requestsByID = Dictionary(uniqueKeysWithValues: serverRequests.map { ($0.id, $0) })
        var confirmedAny = false

        for sub in subs {
            guard state.sessionEpoch == epoch else { return }
            let fileURL = paymentRequestSubmissionFile(requestID: sub.requestId, wallet: smart)
            if let existing = requestsByID[sub.requestId], existing.status != .waiting {
                pendingPaymentRequestSubmissions.removeValue(forKey: sub.requestId)
                await Self.deleteFileOffMain(at: fileURL)
                continue
            }
            var finalTxHash = sub.transactionHash
            var isCompleteOnChain = (finalTxHash != nil)
            if !isCompleteOnChain {
                do {
                    let opState = try await walletController.rampOperation(hash: sub.userOperationHash, wallet: smart)
                    let lowered = opState.status.lowercased()
                    if lowered == "complete" {
                        isCompleteOnChain = true
                        finalTxHash = opState.transactionHash ?? sub.userOperationHash
                    } else if lowered == "failed" || lowered == "dropped" {
                        pendingPaymentRequestSubmissions.removeValue(forKey: sub.requestId)
                        await Self.deleteFileOffMain(at: fileURL)
                        continue
                    }
                } catch {
                    Self.logger.debug("Deferred reconciliation check for request \(sub.requestId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    continue
                }
            }
            guard isCompleteOnChain else { continue }
            do {
                _ = try await api.confirmPaymentRequestPaid(
                    id: sub.requestId,
                    txHash: finalTxHash ?? sub.userOperationHash,
                    walletAccessToken: try await walletController.cdpAccessToken()
                )
                pendingPaymentRequestSubmissions.removeValue(forKey: sub.requestId)
                await Self.deleteFileOffMain(at: fileURL)
                confirmedAny = true
            } catch let apiErr as RegentsAPIError {
                if case .http(let status, _, _) = apiErr, status == 409 || status == 410 {
                    if let latest = try? await api.getPaymentRequest(id: sub.requestId), latest.status != .waiting {
                        pendingPaymentRequestSubmissions.removeValue(forKey: sub.requestId)
                        await Self.deleteFileOffMain(at: fileURL)
                        confirmedAny = true
                    }
                } else {
                    Self.logger.debug("Deferred payment confirmation for request \(sub.requestId, privacy: .public): \(apiErr.localizedDescription, privacy: .public)")
                }
            } catch {
                Self.logger.debug("Deferred payment confirmation for request \(sub.requestId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        if confirmedAny, state.sessionEpoch == epoch {
            if let refreshed = try? await api.listPaymentRequests(), state.sessionEpoch == epoch {
                paymentRequests = refreshed
                requestsLoadState = .loaded
                persistOfflineSnapshot()
                onSyncWidgets?()
            }
            router?.refreshHomeScreenQuickActions(waitingPaymentRequestCount: waitingPaymentRequestCount)
            await refreshPortfolio(silentOnConnectivity: true)
            await refreshSpendPolicies()
        } else {
            router?.refreshHomeScreenQuickActions(waitingPaymentRequestCount: waitingPaymentRequestCount)
        }
    }

    @concurrent private static func loadAllPaymentRequestSubmissionsOffMain(in dir: URL, forWallet walletLower: String) async -> [PaymentRequestLocalSubmission] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        let prefix = walletLower + "-"
        var results: [PaymentRequestLocalSubmission] = []
        for url in urls where url.lastPathComponent.lowercased().hasPrefix(prefix) && url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let sub = try? RegentsJSON.decode(PaymentRequestLocalSubmission.self, from: data),
                  sub.smartAccount.lowercased() == walletLower else { continue }
            results.append(sub)
        }
        return results
    }

    @concurrent private static func writePaymentRequestSubmissionOffMain(_ payload: PaymentRequestLocalSubmission, to url: URL) async throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try RegentsJSON.encode(payload).write(to: url, options: [.atomic, .completeFileProtection])
        var v = URLResourceValues(); v.isExcludedFromBackup = true; var m = dir; try m.setResourceValues(v)
    }

    @concurrent private static func deleteFileOffMain(at url: URL) async {
        try? FileManager.default.removeItem(at: url)
    }

    #if DEBUG
    func seedPreviewWallet(
        session: SignedInWalletSession?,
        portfolio: BasePortfolio?,
        accountSummary: RegentsAccountSummary?,
        spendPolicies: [RegentSpendPolicy],
        unifiedActivity: [UnifiedActivityItem],
        paymentRequests: [MobilePaymentRequest],
        requestsLoadState: RequestsLoadState = .loaded
    ) {
        self.session = session; self.portfolio = portfolio; self.accountSummary = accountSummary
        self.spendPolicies = spendPolicies; self.unifiedActivity = unifiedActivity; self.paymentRequests = paymentRequests
        self.requestsLoadState = requestsLoadState
    }
    #endif
}

private final class WindowPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let s = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return s.flatMap(\.windows).first(where: \.isKeyWindow) ?? s.first.map { ASPresentationAnchor(windowScene: $0) } ?? ASPresentationAnchor()
    }
}
private struct RampLocalSubmission: Codable, Sendable { let operation: String?; let transfer: RampTransaction.Transfer }
private struct PaymentRequestLocalSubmission: Codable, Sendable {
    let requestId: String
    let smartAccount: String
    let userOperationHash: String
    let transactionHash: String?
    let submittedAt: Date
}
private enum RampFlowError: LocalizedError {
    case checkoutUnavailable, changedQuote, changedTransfer, operationFailed, unknownSubmission
    var errorDescription: String? {
        switch self {
        case .checkoutUnavailable: "Coinbase checkout couldn’t open. Return to the receipt and try again."
        case .changedQuote: "This quote changed or expired. Review the current quote before continuing."
        case .changedTransfer: "The transfer instructions changed. Refresh this receipt before signing."
        case .unknownSubmission: "The wallet did not return a confirmation. Check this transfer before trying again."
        case .operationFailed: "The wallet reports that this transfer failed. Contact support with the receipt reference."
        }
    }
}
@MainActor private final class RampBrowser {
    private let provider = WindowPresentationContextProvider(); private var session: ASWebAuthenticationSession?, completion: CheckedContinuation<URL?, any Error>?
    func present(_ url: URL) async throws -> URL? {
        try await withCheckedThrowingContinuation { cont in
            completion = cont
            let c = ASWebAuthenticationSession(url: url, callbackURLScheme: "regentsmobile") { [weak self] r, e in Task { @MainActor in if let e { self?.finish(.failure(e)) } else { self?.finish(.success(r)) } } }
            session = c; c.presentationContextProvider = provider; c.prefersEphemeralWebBrowserSession = false
            if !c.start() { finish(.failure(RampFlowError.checkoutUnavailable)) }
        }
    }
    func cancel() { session?.cancel() }
    private func finish(_ r: Result<URL?, any Error>) { let p = completion; completion = nil; session = nil; p?.resume(with: r) }
}
