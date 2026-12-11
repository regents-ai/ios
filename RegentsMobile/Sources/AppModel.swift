import Foundation
import Observation
import RegentsCore
import RegentsInkling

@Observable
@MainActor
final class AppModel {
    let router = NavigationRouter()
    let preferences: RegentPreferences
    let wallet: WalletStore
    let chat: ChatStore
    let agentsStore = AgentsStore()
    let cloak = CloakCompanionStore()
    let universalPrivacy = RegentUniversalPrivacyController()
    let liveActivityCoordinator = RegentsLiveActivityCoordinator()
    let networkMonitor = RegentNetworkMonitor()

    var isAppLocked = false
    private(set) var isAuthenticatingUnlock = false
    var appLockError: String?
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var hasCompletedInitialHydration = false
    @ObservationIgnored private var pendingOpenURLs: [URL] = []
    @ObservationIgnored private var pendingNotificationRoutes: [(requestID: String, declineImmediately: Bool)] = []

    // Thin forwarding surface retained for shared entry points (zero stored state).
    var allowsLiveActions: Bool { router.allowsLiveActions }
    var hideBalances: Bool { get { preferences.hideBalances } set { preferences.hideBalances = newValue } }
    var requireBiometricAppLock: Bool { get { preferences.requireBiometricAppLock } set { preferences.requireBiometricAppLock = newValue } }
    var allowedConnections: AllowedConnectionsPolicy { get { preferences.allowedConnections } set { preferences.allowedConnections = newValue } }

    init() {
        let isPreview = !router.allowsLiveActions
        preferences = RegentPreferences(isPreview: isPreview)
        isAppLocked = !isPreview && preferences.requireBiometricAppLock
        if !isPreview {
            // Start NWPathMonitor immediately on a background utility queue so live
            // Airplane Mode / Low Data Mode posture is known before bootstrap begins.
            networkMonitor.startIfNeeded()
        }
        wallet = WalletStore(isPreview: isPreview)
        chat = ChatStore(preferences: preferences, isPreview: isPreview)
        wallet.router = router; wallet.agentsStore = agentsStore; wallet.preferences = preferences; wallet.networkMonitor = networkMonitor
        agentsStore.wallet = wallet; agentsStore.router = router; agentsStore.networkMonitor = networkMonitor
        chat.router = router; chat.wallet = wallet; chat.agentsStore = agentsStore; chat.cloakStore = cloak; chat.networkMonitor = networkMonitor
        cloak.transport.allowedConnectionsProvider = { [weak preferences] in preferences?.allowedConnections ?? .cloudAllowed }
        cloak.transport.networkPostureProvider = { [weak networkMonitor] in networkMonitor?.posture ?? .onlineWiFi }
        networkMonitor.onConnectivityRestored = { [weak self] in
            guard let self, self.allowsLiveActions else { return }
            Task { await self.handleConnectivityRestored() }
        }
        networkMonitor.onWiFiRestored = { [weak self] in
            guard let self, self.allowsLiveActions else { return }
            self.cloak.startLANDiscovery()
            if self.cloak.isPairedAndConfirmed {
                Task { await self.cloak.refreshCompanionState() }
            }
        }
        networkMonitor.onDownloadWiFiAvailable = { [weak self] in
            Task { [weak self] in
                guard let self, self.allowsLiveActions, self.preferences.allowedConnections != .localOnly else { return }
                await self.chat.nanbeigeModelManager.resumeIfWaitingForWiFi()
                await self.chat.modelManager.resumeIfWaitingForWiFi()
            }
        }
        preferences.onHideBalancesChanged = { [weak self] in
            guard let self else { return }
            self.syncWidgets()
            self.liveActivityCoordinator.syncRampSettlementActivity(
                transactions: self.wallet.rampActivity,
                hideBalances: self.preferences.hideBalances || self.universalPrivacy.maskWidgets
            )
        }
        preferences.onAppLockDisabled = { [weak self] in self?.isAppLocked = false; self?.appLockError = nil; self?.flushDeferredRoutesAfterUnlock() }
        preferences.onAllowedConnectionsChanged = { [weak self] policy in
            Task {
                await self?.chat.nanbeigeModelManager.setAllowedConnections(policy)
                await self?.chat.modelManager.setAllowedConnections(policy)
            }
            self?.cloak.transport.handleAllowedConnectionsChanged(policy)
        }
        preferences.onSyncPrivacyFromPreferences = { [weak self] in
            guard let self else { return }
            self.universalPrivacy.syncFromPreferences(hideBalances: self.preferences.hideBalances, allowedConnections: self.preferences.allowedConnections)
        }
        agentsStore.onAgentsChanged = { [weak self] in
            self?.wallet.persistOfflineSnapshot()
            self?.syncWidgets()
        }
        wallet.onSyncWidgets = { [weak self] in self?.syncWidgets() }
        wallet.onSyncRampLiveActivity = { [weak self] txs in
            guard let self else { return }
            self.liveActivityCoordinator.syncRampSettlementActivity(
                transactions: txs,
                hideBalances: self.preferences.hideBalances || self.universalPrivacy.maskWidgets
            )
        }
        wallet.onSignOutEndLiveActivities = { [weak self] in
            self?.liveActivityCoordinator.endAllRampActivitiesImmediately()
        }
        wallet.onBeforeRampCheckout = { [weak chat] in await chat?.inklingEngine.unload() }
        wallet.onSignOutExtra = { [weak chat] in chat?.clearCloudOnSignOut() }
        chat.onModelStateChanged = { [weak self] state in
            guard let self else { return }
            let displayed = self.chat.pendingModelTransfer.map { self.chat.installState(for: $0) } ?? state
            self.liveActivityCoordinator.syncModelDownloadActivity(state: displayed)
            self.syncWidgets()
            if state.isInstalled {
                Task { await self.chat.inklingEngine.clearFailureIfInstalled() }
            }
        }
        chat.onRequestCloudReview = { [weak router] in router?.present(.cloudInspector) }
        universalPrivacy.attach(to: self)
        #if DEBUG
        if let mode = router.previewMode {
            PreviewFixtures.populate(mode: mode, router: router, preferences: preferences, wallet: wallet, chat: chat, agents: agentsStore, cloak: cloak) { self.isAppLocked = true }
        }
        #endif
    }

    func syncWidgets() {
        liveActivityCoordinator.syncWidgetSnapshot(wallet: wallet, chat: chat, agents: agentsStore, preferences: preferences, universalPrivacy: universalPrivacy, allowsLiveActions: allowsLiveActions)
    }

    func bootstrap() async {
        // Phase 1: Parallel off-main disk hydration (chat threads, local memory, cached wallet/agents/catalogs, Cloak state).
        async let nbPolicySync: Void = chat.nanbeigeModelManager.setAllowedConnections(preferences.allowedConnections)
        async let policySync: Void = chat.modelManager.setAllowedConnections(preferences.allowedConnections)
        async let chatHydration: Void = chat.awaitInitialHydration()
        async let walletCacheHydration: Void = wallet.hydrateOfflineSnapshotIfNeeded()
        _ = await (nbPolicySync, policySync, chatHydration, walletCacheHydration)
        hasCompletedInitialHydration = true
        flushDeferredRoutesAfterUnlock()

        let posture = networkMonitor.posture
        if posture.isWiFi || posture.isOnline {
            cloak.startLANDiscovery()
        }

        // Phase 2: Parallel network-aware live sync (fails fast / skips cleanly in Airplane Mode).
        let shouldSyncCloak = cloak.isPairedAndConfirmed && (posture.isWiFi || posture.isOnline)
        let shouldSyncCatalogs = preferences.allowedConnections.allowsRemoteAI && posture.isOnline
        async let walletRestore: Void = wallet.restoreSessionIfConfigured()
        async let cloakSync: Void = refreshCloakIfNeeded(shouldSyncCloak)
        async let catalogSync: Void = refreshCatalogsIfNeeded(shouldSyncCatalogs)
        _ = await (walletRestore, cloakSync, catalogSync)
    }

    func handleForegroundTransition() async {
        let posture = networkMonitor.posture
        let canReachLAN = posture.isWiFi || posture.isOnline
        if canReachLAN {
            cloak.startLANDiscovery()
        }
        let shouldSyncCloakState = cloak.isPairedAndConfirmed && canReachLAN
        let shouldRestoreWallet = posture.isOnline && wallet.needsLiveSessionRestore
        let shouldRefreshWallet = posture.isOnline && !shouldRestoreWallet && wallet.isSignedIn

        async let inbox: Void = chat.ingestSharedInbox()
        async let localModel: Void = refreshLocalModelState()
        async let cloakDeliveries: Void = syncCloakDeliveriesIfNeeded(canReachLAN)
        async let cloakState: Void = refreshCloakIfNeeded(shouldSyncCloakState)
        async let walletSync: Void = syncWalletOnResume(shouldRestore: shouldRestoreWallet, shouldRefresh: shouldRefreshWallet, force: false)
        _ = await (inbox, localModel, cloakDeliveries, cloakState, walletSync)
    }

    func handleConnectivityRestored() async {
        let posture = networkMonitor.posture
        guard posture.isOnline else { return }
        cloak.startLANDiscovery()
        let shouldRestoreWallet = wallet.needsLiveSessionRestore
        let shouldRefreshWallet = !shouldRestoreWallet && wallet.isSignedIn
        let shouldSyncCloak = cloak.isPairedAndConfirmed
        let shouldSyncCatalogs = preferences.allowedConnections.allowsRemoteAI

        async let walletSync: Void = syncWalletOnResume(shouldRestore: shouldRestoreWallet, shouldRefresh: shouldRefreshWallet, force: true)
        async let cloakSync: Void = refreshCloakIfNeeded(shouldSyncCloak, force: true)
        async let catalogs: Void = refreshCatalogsIfNeeded(shouldSyncCatalogs)
        _ = await (walletSync, cloakSync, catalogs)
    }

    private func refreshLocalModelState() async {
        _ = await chat.nanbeigeModelManager.refreshLocalState()
        _ = await chat.modelManager.refreshLocalState()
    }

    private func syncCloakDeliveriesIfNeeded(_ enabled: Bool) async {
        guard enabled else { return }
        await cloak.syncCloak(chat: chat)
    }

    private func refreshCloakIfNeeded(_ enabled: Bool, force: Bool = false) async {
        guard enabled else { return }
        await cloak.refreshCompanionState(force: force)
    }

    private func refreshCatalogsIfNeeded(_ enabled: Bool) async {
        guard enabled else { return }
        await chat.refreshPrivateCloudCatalogsIfStale()
    }

    private func syncWalletOnResume(shouldRestore: Bool, shouldRefresh: Bool, force: Bool) async {
        if shouldRestore {
            await wallet.restoreSessionIfConfigured()
        } else if shouldRefresh {
            await wallet.refreshAllRegentsData(force: force)
        }
    }

    func markBackgrounded() {
        backgroundedAt = Date()
    }

    func handleBackgroundTransition() async {
        if backgroundedAt == nil { backgroundedAt = Date() }
        cloak.stopLANDiscovery(); await chat.flushForBackground(); syncWidgets()
        router.refreshHomeScreenQuickActions(waitingPaymentRequestCount: wallet.waitingPaymentRequestCount)
    }

    func evaluateAppLockOnForeground() {
        guard allowsLiveActions else { return }
        if isAppLocked {
            Task { await unlockAppWithBiometrics() }
        } else if RegentAppLockPolicy.shouldLock(appLockEnabled: preferences.requireBiometricAppLock, backgroundedAt: backgroundedAt) {
            isAppLocked = true; appLockError = nil; Task { await unlockAppWithBiometrics() }
        }
        backgroundedAt = nil
    }

    func unlockAppWithBiometrics() async {
        guard isAppLocked, !isAuthenticatingUnlock else { return }
        isAuthenticatingUnlock = true; appLockError = nil; defer { isAuthenticatingUnlock = false }
        do {
            let verified = try await RegentBiometricGate.authorize(reason: "Unlock Regents Wallet & Encrypted Chats", required: true)
            guard verified else { appLockError = "Authentication is required to unlock Regents."; return }
            isAppLocked = false; RegentHapticEngine.shared.playTransactionConfirmed()
            flushDeferredRoutesAfterUnlock()
        } catch { appLockError = error.localizedDescription }
    }

    func handleIncomingURL(_ url: URL) {
        guard allowsLiveActions else { return }
        if isAppLocked || !hasCompletedInitialHydration {
            if !pendingOpenURLs.contains(url) { pendingOpenURLs.append(url) }
            return
        }
        router.handleIncomingURL(url, chat: chat, wallet: wallet, cloak: cloak)
    }

    func handleNotificationRoute(requestID: String, declineImmediately: Bool) async {
        if isAppLocked || !hasCompletedInitialHydration {
            pendingNotificationRoutes.append((requestID, declineImmediately))
            return
        }
        router.selectedTab = .agents
        router.selectedAgentsSection = .requests
        if declineImmediately { try? await wallet.declinePaymentRequest(id: requestID) }
        else { router.deepLinkedPaymentRequestID = requestID; await wallet.refreshPaymentRequests() }
    }

    private func flushDeferredRoutesAfterUnlock() {
        guard !isAppLocked, hasCompletedInitialHydration else { return }
        RegentsAppRouteRelay.shared.flushIfUnlocked()
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs.removeAll()
            for url in urls {
                router.handleIncomingURL(url, chat: chat, wallet: wallet, cloak: cloak)
            }
        }
        if !pendingNotificationRoutes.isEmpty {
            let routes = pendingNotificationRoutes
            pendingNotificationRoutes.removeAll()
            for notif in routes {
                Task { await handleNotificationRoute(requestID: notif.requestID, declineImmediately: notif.declineImmediately) }
            }
        }
    }
}
