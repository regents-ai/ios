import Foundation
import Observation
import RegentsCore
import UIKit

enum AppTab: String, CaseIterable, Identifiable { case chat, wallet, agents, work; var id: String { rawValue } }
enum AgentsSection: String, CaseIterable, Identifiable {
    case agents, requests
    var id: String { rawValue }
    var symbol: String { self == .agents ? "cpu" : "bell.badge" }
}
typealias RootTab = AppTab
struct StatusToast: Equatable, Identifiable { let id = UUID(); let message: String; let isError: Bool }

enum RootModal: Identifiable, Hashable {
    case signIn, expressFunding, veniceTopUp, unifiedActivity, vaultGuardian, qrScanner
    case commandPalette, controlDeck, modelPicker, inferenceInspector, cloudInspector
    case connectedVaults, settings, accountCard, threadList, trioSetup
    case fundingShortfall(RegentFundingShortfallContext), ramp(RampDirection)
    case sendUSDC(initialRecipient: MobileAgent?, initialPaymentQR: BasePaymentQR? = nil)
    case cloakRefill(CloakRefillTarget), paymentRequest(MobilePaymentRequest), spendPolicy(RegentSpendPolicy)
    case qrSignInApproval(RegentQRSignInChallenge), cloakRemoteApproval(CloakRemoteApprovalRequest)
    #if DEBUG
    case extensionsShowcase
    #endif

    var id: String {
        switch self {
        case .signIn: "signIn"; case .expressFunding: "expressFunding"; case .veniceTopUp: "veniceTopUp"; case .unifiedActivity: "unifiedActivity"
        case .vaultGuardian: "vaultGuardian"; case .qrScanner: "qrScanner"; case .commandPalette: "commandPalette"; case .controlDeck: "controlDeck"
        case .modelPicker: "modelPicker"; case .inferenceInspector: "inferenceInspector"; case .cloudInspector: "cloudInspector"; case .connectedVaults: "connectedVaults"
        case .settings: "settings"; case .accountCard: "accountCard"; case .threadList: "threadList"; case .trioSetup: "trioSetup"
        case .fundingShortfall(let c): "fundingShortfall-\(c.id.uuidString)"; case .ramp(let d): "ramp-\(d.rawValue)"
        case .sendUSDC(let r, let q): "sendUSDC-\(r?.id ?? "none")-\(q?.recipient.lowercased ?? "none")"
        case .cloakRefill(let t): "cloakRefill-\(t.id)"; case .paymentRequest(let r): "paymentRequest-\(r.id)"; case .spendPolicy(let p): "spendPolicy-\(p.id)"
        case .qrSignInApproval(let c): "qrSignIn-\(c.id)"; case .cloakRemoteApproval(let r): "cloakRemoteApproval-\(r.id.uuidString)"
        #if DEBUG
        case .extensionsShowcase: "extensionsShowcase"
        #endif
        }
    }
    static func == (lhs: RootModal, rhs: RootModal) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor
@Observable
final class NavigationRouter {
    #if DEBUG
    let previewMode = UIPreviewMode.current
    var previewDataPreset = PreviewDataPreset.initial {
        didSet { UserDefaults.standard.set(previewDataPreset.rawValue, forKey: PreviewDataPreset.defaultsKey) }
    }
    var pendingPreviewSheet: UIPreviewMode?
    #endif
    var allowsLiveActions: Bool {
        #if DEBUG
        if previewMode != nil { return false }
        #endif
        return true
    }
    var selectedTab: AppTab = .chat
    var selectedAgentsSection: AgentsSection = .agents
    var activeModal: RootModal?
    var walletPath: [UUID] = []
    var deepLinkedPaymentRequestID: String?
    var shouldOpenScreenshotSearch = false
    var pendingScannedQR: RegentUniversalQR?
    var pendingScannedPaymentQR: BasePaymentQR?
    var pendingAgentPairingCodeFromQR: String?
    var errorMessage: String?
    var statusMessage: String?

    var toast: StatusToast? { errorMessage.map { StatusToast(message: $0, isError: true) } ?? statusMessage.map { StatusToast(message: $0, isError: false) } }
    func present(_ modal: RootModal) { activeModal = modal }
    func dismissModal() { activeModal = nil }
    func showToast(_ message: String, isError: Bool = false) { if isError { errorMessage = message } else { statusMessage = message } }
    func openRampReceipt(id: UUID) { selectedTab = .wallet; walletPath = [id] }
    func clearPendingRoutingState() {
        pendingScannedQR = nil; pendingScannedPaymentQR = nil; pendingAgentPairingCodeFromQR = nil
        if case .qrSignInApproval = activeModal { activeModal = nil }
    }

    func handleRoute(_ route: RegentsAppRoute, chat: ChatStore, wallet: WalletStore) {
        switch route {
        case .newPrivateChat:
            selectedTab = .chat; if !RegentsAppRouteRelay.canReuseActiveThreadForPrivateChat(chat.activeThread) { _ = chat.createNewThread(route: .onDeviceInkling(effort: .medium)) }
        case .wallet: selectedTab = .wallet
        case .requests: selectedTab = .agents; selectedAgentsSection = .requests; Task { await wallet.refreshPaymentRequests() }
        case .pairedScreenshots: selectedTab = .agents; selectedAgentsSection = .agents; shouldOpenScreenshotSearch = true
        }
    }

    func handleIncomingURL(_ url: URL, chat: ChatStore, wallet: WalletStore, cloak: CloakCompanionStore) {
        guard let route = RegentsDeepLinkRoute.parse(url) else { return }
        switch route {
        case .requests(let id): selectedTab = .agents; selectedAgentsSection = .requests; if let id { deepLinkedPaymentRequestID = id; Task { await wallet.refreshPaymentRequests() } }
        case .agents(let ss): selectedTab = .agents; selectedAgentsSection = .agents; if ss { shouldOpenScreenshotSearch = true }
        case .wallet(let rampID, let send):
            selectedTab = .wallet; if let rampID { openRampReceipt(id: rampID) }
            if send { present(wallet.isSignedIn ? .sendUSDC(initialRecipient: nil) : .signIn) }
            Task { await wallet.refreshRampActivity() }
        case .cloakPair(let u): selectedTab = .chat; do { try cloak.reviewPairingURL(u) } catch { cloak.notice = error.localizedDescription }; present(.controlDeck)
        case .chat(let new): selectedTab = .chat; if new { _ = chat.createNewThread(route: .onDeviceInkling(effort: .medium)) }
        case .shareInbox(let id): selectedTab = .chat; Task { await chat.ingestSharedInbox(specificID: id) }
        }
    }

    func handleScannedQR(_ qr: RegentUniversalQR, wallet: WalletStore, cloak: CloakCompanionStore) {
        pendingScannedQR = qr
        switch qr {
        case .regentsAuth(let auth):
            guard wallet.isSignedIn else { present(.signIn); showToast("Sign in on iPhone first to approve \(auth.originHost)."); return }
            Task { present(.qrSignInApproval(await wallet.loadQRAuthChallenge(auth, allowsLiveActions: allowsLiveActions))) }
        case .cloakPairing(let c):
            selectedTab = .chat
            if let invite = try? CloakPairingInvite(version: c.version, invite: c.invite, lanOrigin: c.lanURL, tailscaleOrigin: c.tailscaleURL,
                bonjourServiceName: c.bonjourServiceName, deviceName: c.deviceName ?? c.preferredURL?.host ?? "Cloak Desktop", fingerprint: c.fingerprint) {
                Task { await cloak.pair(invite: invite, router: self) }
            } else {
                if let legacy = c.legacyCloakPairURL { do { try cloak.reviewPairingURL(legacy) } catch { cloak.notice = error.localizedDescription } }
                present(.controlDeck)
            }
        case .agentPairing(let a): selectedTab = .agents; selectedAgentsSection = .agents; pendingAgentPairingCodeFromQR = a.code; showToast("Agent pairing code ready: \(a.code)")
        case .basePayment(let p): pendingScannedPaymentQR = p; selectedTab = .wallet; present(wallet.isSignedIn ? .sendUSDC(initialRecipient: nil, initialPaymentQR: p) : .signIn)
        }
    }

    func refreshHomeScreenQuickActions(waitingPaymentRequestCount: Int) {
        guard allowsLiveActions else { return }
        UIApplication.shared.shortcutItems = RegentQuickAction.allCases.map {
            UIApplicationShortcutItem(type: $0.rawValue, localizedTitle: $0.title, localizedSubtitle: $0.subtitle(pendingRequestCount: waitingPaymentRequestCount),
                                      icon: UIApplicationShortcutIcon(systemImageName: $0.systemSymbol), userInfo: nil)
        }
    }

    func handleQuickAction(type: String, chat: ChatStore, wallet: WalletStore, cloak: CloakCompanionStore) {
        if let action = RegentQuickAction(rawValue: type) { handleIncomingURL(action.deepLinkURL, chat: chat, wallet: wallet, cloak: cloak) }
    }
}
