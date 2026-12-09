import Foundation
import Observation
import RegentsCore

@MainActor
@Observable
final class CloakCompanionStore {
    let transport = CloakCompanionTransport()
    private(set) var incomingTransfers: [CloakTranscript] = []
    private(set) var lastCloakDelivery: String?
    private(set) var exchangingCloak = false
    private(set) var guardianBundle: CloakVaultGuardianBundle?
    private(set) var hasGuardianBundle = false
    private(set) var screenshotFolders: [CloakScreenshotFolder] = []
    private(set) var screenshotResults: [CloakScreenshotResult] = []
    var pendingInvite: CloakPairingInvite?
    var notice: String?

    var pairedEndpoint: CloakPairedMacEndpoint? { transport.pairedMac }
    var pairedMacs: [CloakPairedMacEndpoint] { transport.pairedMacs }
    var activeMacID: UUID? { transport.activeMacID }
    var discoveredMacs: [CloakDiscoveredMac] { transport.discoveredMacs }
    var walletsSummary: CloakLocalWalletsSummary? { transport.walletsSummary }
    var controlStatus: CloakRemoteControlStatus? { transport.controlStatus }
    var pendingApprovals: [CloakRemoteApprovalRequest] { transport.pendingApprovals }
    var remoteModels: [CloakMeshModel] { transport.remoteModels }
    var isLoadingRemoteModels: Bool { transport.isLoadingRemoteModels }
    var isPairedAndConfirmed: Bool { transport.isPairedAndConfirmed }
    var pairedDeviceName: String { transport.pairedDeviceName }
    var pairedPlatform: CloakDesktopPlatform { transport.pairedPlatform }
    var activeRoute: CloakTransportRoute { transport.activeRoute }

    func hydrate() async {
        await transport.hydrate()
        await refreshGuardianStatus()
    }

    func startLANDiscovery() { transport.startLANDiscovery() }
    func stopLANDiscovery() { transport.stopLANDiscovery() }
    func refreshCompanionState(force: Bool = false) async { await transport.refreshCompanionState(force: force) }
    func fetchRemoteModels() async throws -> [CloakMeshModel] { try await transport.fetchRemoteModels() }
    func setAppsPaused(_ paused: Bool) async throws -> CloakRemoteControlStatus { try await transport.setAppsPaused(paused) }
    func setEarnServing(provider: String, start: Bool) async throws -> CloakRemoteControlStatus { try await transport.setEarnServing(provider: provider, start: start) }
    func lockDesktopToLocalOnly() async throws -> CloakRemoteControlStatus { try await transport.lockDesktopToLocalOnly() }
    func refreshGuardianStatus() async { hasGuardianBundle = await CloakCompanionKeychain.hasStoredGuardianBundleOffMain() }

    func reviewPairingURL(_ url: URL) throws {
        let invite = try CloakPairingInvite.parseURL(url)
        guard transport.canPair(fingerprint: invite.fingerprint) else {
            throw CloakCompanionTransportError.conflict(
                "You can pair up to \(CloakPairedDesktopRoster.maxPairedDesktops) Cloak Desktops. Disconnect one to add another."
            )
        }
        pendingInvite = invite
        notice = nil
    }

    func reviewPairingInput(_ raw: String) throws {
        let invite = try CloakPairingInvite.parse(raw)
        guard transport.canPair(fingerprint: invite.fingerprint) else {
            throw CloakCompanionTransportError.conflict(
                "You can pair up to \(CloakPairedDesktopRoster.maxPairedDesktops) Cloak Desktops. Disconnect one to add another."
            )
        }
        pendingInvite = invite
        notice = nil
    }

    func selectDesktop(_ id: UUID) async {
        transport.selectDesktop(id)
        incomingTransfers = []
        notice = nil
        if transport.isPairedAndConfirmed {
            await transport.refreshCompanionState(force: true)
        }
    }

    func pair(invite: CloakPairingInvite, router: NavigationRouter) async {
        do {
            try await transport.pair(with: invite)
            pendingInvite = nil
            await transport.refreshCompanionState(force: true)
            notice = nil
            router.showToast("Paired \(transport.pairedDeviceName) over \(transport.activeRoute.label).")
        } catch {
            notice = error.localizedDescription
            router.present(.controlDeck)
        }
    }

    func disconnect(id: UUID? = nil) async throws {
        let targetID = id ?? pairedEndpoint?.id
        let wasActive = (targetID == nil || targetID == pairedEndpoint?.id)
        try await transport.disconnect(id: targetID)
        if wasActive {
            incomingTransfers = []
            pendingInvite = nil
            lastCloakDelivery = nil
        }
        notice = nil
        if transport.isPairedAndConfirmed {
            await transport.refreshCompanionState(force: true)
        }
    }

    func discardPendingPairing() {
        transport.disconnectLocally(id: pairedEndpoint?.id)
        pendingInvite = nil
        notice = nil
    }

    func acknowledgeIncoming(_ id: UUID) async {
        do {
            try await transport.acknowledgeTransfer(id)
            incomingTransfers.removeAll { $0.id == id }
        } catch {
            notice = "Saved on iPhone. Reopen the delivery to confirm receipt with Cloak."
        }
    }

    func syncCloak(chat: ChatStore) async {
        guard !exchangingCloak, let mac = pairedEndpoint else { return }
        exchangingCloak = true
        defer { exchangingCloak = false }
        do {
            try await transport.confirmDeviceStatus()
            guard let confirmedMac = pairedEndpoint, confirmedMac.id == mac.id, confirmedMac.confirmed else { return }
            incomingTransfers = try await transport.fetchIncomingTransfers()
            for thread in chat.threads where thread.pendingCloakPeer == confirmedMac.id {
                guard let snapshot = thread.pendingCloakTransfer else { continue }
                try await transport.sendTranscript(snapshot)
                if chat.threads.first(where: { $0.id == thread.id })?.pendingCloakTransfer?.id == snapshot.id {
                    try await chat.removeQueuedCloak(thread.id)
                    lastCloakDelivery = "Sent “\(snapshot.title)” to \(confirmedMac.deviceName)."
                }
            }
            notice = nil
        } catch {
            notice = error.localizedDescription
        }
    }
}
