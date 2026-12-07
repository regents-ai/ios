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
    @ObservationIgnored private var pendingOpenURL: URL?
    @ObservationIgnored private var pendingNotificationRoute: (requestID: String, declineImmediately: Bool)?

    // Thin forwarding surface retained for shared entry points (zero stored state).
    var allowsLiveActions: Bool { router.allowsLiveActions }
    var hideBalances: Bool { get { preferences.hideBalances } set { preferences.hideBalances = newValue } }
    var requireBiometricAppLock: Bool { get { preferences.requireBiometricAppLock } set { preferences.requireBiometricAppLock = newValue } }
    var allowedConnections: AllowedConnectionsPolicy { get { preferences.allowedConnections } set { preferences.allowedConnections = newValue } }

    init() {
        let isPreview = !router.allowsLiveActions
        preferences = RegentPreferences(isPreview: isPreview)
        isAppLocked = !isPreview && preferences.requireBiometricAppLock
        wallet = WalletStore(isPreview: isPreview)
        chat = ChatStore(preferences: preferences, isPreview: isPreview)
        wallet.router = router; wallet.agentsStore = agentsStore; wallet.preferences = preferences
        agentsStore.wallet = wallet; agentsStore.router = router
        chat.router = router; chat.wallet = wallet; chat.agentsStore = agentsStore; chat.cloakStore = cloak
        cloak.transport.allowedConnectionsProvider = { [weak preferences] in preferences?.allowedConnections ?? .cloudAllowed }
        preferences.onHideBalancesChanged = { [weak self] in
            guard let self else { return }
            self.syncWidgets()
            self.liveActivityCoordinator.syncRampSettlementActivity(
                transactions: self.wallet.rampActivity,
                hideBalances: self.preferences.hideBalances || self.universalPrivacy.maskWidgets
            )
        }
        preferences.onAppLockDisabled = { [weak self] in self?.isAppLocked = false; self?.appLockError = nil; self?.flushDeferredRoutesAfterUnlock() }
        preferences.onAllowedConnectionsChanged = { [weak chat] policy in Task { await chat?.modelManager.setAllowedConnections(policy) } }
        agentsStore.onAgentsChanged = { [weak self] in self?.syncWidgets() }
        wallet.onSyncWidgets = { [weak self] in self?.syncWidgets() }
        wallet.onSyncRampLiveActivity = { [weak self] txs in
            guard let self else { return }
            self.liveActivityCoordinator.syncRampSettlementActivity(
                transactions: txs,
                hideBalances: self.preferences.hideBalances || self.universalPrivacy.maskWidgets
            )
        }
        wallet.onBeforeRampCheckout = { [weak chat] in await chat?.inklingEngine.unload() }
        wallet.onSignOutExtra = { [weak chat] in chat?.clearCloudOnSignOut() }
        chat.onModelStateChanged = { [weak self] in self?.liveActivityCoordinator.syncModelDownloadActivity(state: $0); self?.syncWidgets() }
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
        CapabilityCache.shared.warmUp()
        await chat.modelManager.setAllowedConnections(preferences.allowedConnections)
        await chat.awaitInitialHydration(); cloak.startLANDiscovery()
        await wallet.restoreSessionIfConfigured()
        if cloak.isPairedAndConfirmed { await cloak.refreshCompanionState() }
        if preferences.allowedConnections.allowsRemoteAI { await chat.refreshPrivateCloudCatalogs() }
    }

    func handleBackgroundTransition() async {
        backgroundedAt = Date(); cloak.stopLANDiscovery(); await chat.flushForBackground(); syncWidgets()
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
        if isAppLocked { pendingOpenURL = url; return }
        router.handleIncomingURL(url, chat: chat, wallet: wallet, cloak: cloak)
    }

    func handleNotificationRoute(requestID: String, declineImmediately: Bool) async {
        if isAppLocked { pendingNotificationRoute = (requestID, declineImmediately); return }
        router.selectedTab = .requests
        if declineImmediately { try? await wallet.declinePaymentRequest(id: requestID) }
        else { router.deepLinkedPaymentRequestID = requestID; await wallet.refreshPaymentRequests() }
    }

    private func flushDeferredRoutesAfterUnlock() {
        guard !isAppLocked else { return }
        RegentsAppRouteRelay.shared.flushIfUnlocked()
        if let url = pendingOpenURL {
            pendingOpenURL = nil
            router.handleIncomingURL(url, chat: chat, wallet: wallet, cloak: cloak)
        }
        if let notif = pendingNotificationRoute {
            pendingNotificationRoute = nil
            Task { await handleNotificationRoute(requestID: notif.requestID, declineImmediately: notif.declineImmediately) }
        }
    }
}
