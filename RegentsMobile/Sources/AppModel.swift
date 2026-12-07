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

    // Thin forwarding surface retained for shared entry points (zero stored state).
    var allowsLiveActions: Bool { router.allowsLiveActions }
    var hideBalances: Bool { get { preferences.hideBalances } set { preferences.hideBalances = newValue } }
    var requireBiometricAppLock: Bool { get { preferences.requireBiometricAppLock } set { preferences.requireBiometricAppLock = newValue } }
    var allowedConnections: AllowedConnectionsPolicy { get { preferences.allowedConnections } set { preferences.allowedConnections = newValue } }

    init() {
        let isPreview = !router.allowsLiveActions
        preferences = RegentPreferences(isPreview: isPreview)
        wallet = WalletStore(isPreview: isPreview)
        chat = ChatStore(preferences: preferences, isPreview: isPreview)
        wallet.router = router; wallet.agentsStore = agentsStore
        agentsStore.wallet = wallet; agentsStore.router = router
        chat.router = router; chat.wallet = wallet; chat.agentsStore = agentsStore; chat.cloakStore = cloak
        preferences.onHideBalancesChanged = { [weak self] in self?.syncWidgets() }
        preferences.onAppLockDisabled = { [weak self] in self?.isAppLocked = false; self?.appLockError = nil }
        agentsStore.onAgentsChanged = { [weak self] in self?.syncWidgets() }
        wallet.onSyncWidgets = { [weak self] in self?.syncWidgets() }
        wallet.onSyncRampLiveActivity = { [weak self] in self?.liveActivityCoordinator.syncRampSettlementActivity(transactions: $0) }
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
        CapabilityCache.shared.warmUp(); await chat.awaitInitialHydration(); cloak.startLANDiscovery()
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
        if RegentAppLockPolicy.shouldLock(appLockEnabled: preferences.requireBiometricAppLock, backgroundedAt: backgroundedAt) {
            isAppLocked = true; appLockError = nil; Task { await unlockAppWithBiometrics() }
        }
        backgroundedAt = nil
    }

    func unlockAppWithBiometrics() async {
        guard isAppLocked, !isAuthenticatingUnlock else { return }
        isAuthenticatingUnlock = true; appLockError = nil; defer { isAuthenticatingUnlock = false }
        do { try await RegentBiometricGate.authorize(reason: "Unlock Regents Wallet & Encrypted Chats", required: true); isAppLocked = false; RegentHapticEngine.shared.playTransactionConfirmed() }
        catch { appLockError = error.localizedDescription }
    }

    func handleNotificationRoute(requestID: String, declineImmediately: Bool) async {
        router.selectedTab = .requests
        if declineImmediately { try? await wallet.declinePaymentRequest(id: requestID) }
        else { router.deepLinkedPaymentRequestID = requestID; await wallet.refreshPaymentRequests() }
    }
}
