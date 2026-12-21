import Foundation
import Observation
import RegentsCore

/// Minimal queue interface decoupling `CloakCompanionStore` from `ChatStore`.
@MainActor
protocol CloakTranscriptSyncQueue: AnyObject {
    func pendingCloakTranscripts(for peerID: UUID) -> [(threadID: UUID, snapshot: CloakTranscript)]
    func hasPendingCloakTranscript(threadID: UUID, snapshotID: UUID) -> Bool
    func removeQueuedCloak(_ id: UUID) async throws
}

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
    var discoveredMacs: [CloakDiscoveredMac] { transport.discoveredMacs }
    var walletsSummary: CloakLocalWalletsSummary? { transport.walletsSummary }
    var controlStatus: CloakRemoteControlStatus? { transport.controlStatus }
    var darkbloomMonitor: CloakDarkbloomMonitor? { transport.controlStatus?.darkbloom }
    var darkbloomTelemetryHistory: [DarkbloomTelemetrySample] { transport.darkbloomTelemetryHistory }
    var pendingApprovals: [CloakRemoteApprovalRequest] { transport.pendingApprovals }
    var lastLockdownDeliveryState: CloakRemoteCommandDeliveryState? { transport.lastLockdownDeliveryState }
    var lastLockdownNotice: String? { transport.lastLockdownNotice }
    var remoteModels: [CloakMeshModel] { transport.remoteModels }
    var agentHomeSnapshot: CloakAgentHomeSnapshot? { transport.agentHomeSnapshot }
    var desktopAllowances: CloakDesktopAllowancesResponse? { transport.desktopAllowances }
    var aztecHandoffs: [CloakAztecHandoffSession] { transport.aztecHandoffs }
    var aztecHandoffSnapshot: CloakAztecHandoffListResponse? { transport.aztecHandoffSnapshot }
    var isLoadingRemoteModels: Bool { transport.isLoadingRemoteModels }
    var isLoadingAgentHome: Bool { transport.isLoadingAgentHome }
    var isLoadingAllowances: Bool { transport.isLoadingAllowances }
    var isLoadingAztecHandoffs: Bool { transport.isLoadingAztecHandoffs }
    var supportsOpenFaceBrowse: Bool { transport.supportsOpenFaceBrowse }
    var supportsAgentHome: Bool { transport.supportsAgentHome }
    var supportsClearSign: Bool { transport.supportsClearSign }
    var supportsWorkOps: Bool { transport.supportsWorkOps }
    var supportsSecretsBroker: Bool { transport.supportsSecretsBroker }
    var supportsAztecZkTls: Bool { transport.supportsAztecZkTls }
    var isRefreshing: Bool { transport.isRefreshing }
    var isPairing: Bool { transport.isPairing }
    var isPairedAndConfirmed: Bool { transport.isPairedAndConfirmed }
    var pairedDeviceName: String { transport.pairedDeviceName }
    var pairedPlatform: CloakDesktopPlatform { transport.pairedPlatform }
    var activeRoute: CloakTransportRoute { transport.activeRoute }

    init() {
        transport.onDisconnected = { [weak self] in
            self?.clearStoreOnDisconnect()
        }
    }

    private func clearStoreOnDisconnect() {
        incomingTransfers = []
        lastCloakDelivery = nil
        pendingInvite = nil
        notice = nil
        screenshotFolders = []
        screenshotResults = []
    }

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
    func setTaskmarketWorker(action: String? = nil, autoAccept: Bool? = nil) async throws -> CloakRemoteControlStatus { try await transport.setTaskmarketWorker(action: action, autoAccept: autoAccept) }
    func performTaskmarketTaskAction(taskID: String, action: String) async throws -> CloakRemoteControlStatus { try await transport.performTaskmarketTaskAction(taskID: taskID, action: action) }
    func fetchTaskmarketTasks(limit: Int = 25, cursor: String? = nil) async throws -> CloakTaskmarketTasksPage { try await transport.fetchTaskmarketTasks(limit: limit, cursor: cursor) }
    func fetchApproval(id: UUID) async throws -> CloakRemoteApprovalRequest { try await transport.fetchApproval(id: id) }
    func fetchAztecApproval(id: UUID) async throws -> CloakRemoteApprovalRequest { try await transport.fetchAztecApproval(id: id) }
    func fetchPendingApprovals() async throws -> [CloakRemoteApprovalRequest] { try await transport.fetchPendingApprovals() }
    func lockDesktopToLocalOnly() async throws -> CloakRemoteControlStatus { try await transport.lockDesktopToLocalOnly() }
    func triggerStrictOfflineSession() async throws -> CloakRemoteControlStatus { try await transport.triggerStrictOfflineSession() }
    func rotatePolicyEpoch() async throws -> CloakRemoteControlStatus { try await transport.rotatePolicyEpoch() }
    func preemptMemoryForChat(modelID: String? = nil) async throws -> CloakRemoteControlStatus { try await transport.preemptMemoryForChat(modelID: modelID) }
    func fetchAgentHomeStatus() async throws -> CloakAgentHomeSnapshot { try await transport.fetchAgentHomeStatus() }
    func captureIntoContextPack(packID: String, title: String, content: String, source: String = "iphone") async throws -> CloakAgentHomeCaptureResponse {
        try await transport.captureIntoContextPack(packID: packID, title: title, content: content, source: source)
    }
    func discoverOpenFaceModels(query: String = "", verifiedOnly: Bool = true, limit: Int = 20) async throws -> OpenFaceDiscoverResponse {
        try await transport.discoverOpenFaceModels(query: query, verifiedOnly: verifiedOnly, limit: limit)
    }
    func stageOpenFaceModel(_ request: OpenFaceStageRequest) async throws -> OpenFaceStageResponse {
        try await transport.stageOpenFaceModel(request)
    }
    func fetchDesktopAllowances() async throws -> CloakDesktopAllowancesResponse {
        try await transport.fetchDesktopAllowances()
    }
    func fetchAztecHandoffs() async throws -> CloakAztecHandoffListResponse {
        try await transport.fetchAztecHandoffs()
    }
    func createAztecHandoff(_ request: CloakAztecCreateHandoffRequest) async throws -> CloakAztecHandoffSession {
        try await transport.createAztecHandoff(request)
    }
    func fetchAztecHandoff(sessionId: String) async throws -> CloakAztecHandoffSession {
        try await transport.fetchAztecHandoff(sessionId: sessionId)
    }
    func submitAztecProof(_ request: CloakAztecSubmitProofRequest) async throws -> CloakAztecHandoffSession {
        try await transport.submitAztecProof(request)
    }
    func stagePOIDHProof(
        _ request: CloakPOIDHStageProofRequest,
        preflight: CloakPOIDHPreflightReport
    ) async throws -> CloakPOIDHStageProofResponse {
        try await transport.stagePOIDHProof(request, preflight: preflight)
    }
    func stopActiveEngine(engineID: String) async throws -> CloakRemoteControlStatus {
        try await transport.stopActiveEngine(engineID: engineID)
    }
    func revokeAllBrokerLeases() async throws -> CloakRemoteControlStatus {
        try await transport.revokeAllBrokerLeases()
    }
    func requestLANEmbeddings(texts: [String]) async throws -> CloakLANEmbeddingsResponse {
        try await transport.requestLANEmbeddings(texts: texts)
    }
    func requestSystemOneDecision(prompt: String) async throws -> CloakSystemOneDecisionResponse {
        try await transport.requestSystemOneDecision(prompt: prompt)
    }
    func refreshGuardianStatus() async { hasGuardianBundle = await CloakCompanionKeychain.hasStoredGuardianBundleOffMain() }

    func reviewPairingURL(_ url: URL) throws {
        guard pairedEndpoint == nil else {
            throw CloakCompanionTransportError.conflict("Disconnect your current desktop before pairing another one.")
        }
        pendingInvite = try CloakPairingInvite.parseURL(url)
        notice = nil
    }

    func reviewPairingInput(_ raw: String) throws {
        guard pairedEndpoint == nil else {
            throw CloakCompanionTransportError.conflict("Disconnect your current desktop before pairing another one.")
        }
        pendingInvite = try CloakPairingInvite.parse(raw)
        notice = nil
    }

    func pair(invite: CloakPairingInvite, router: NavigationRouter) async {
        guard !transport.isPairing else { return }
        do {
            try await transport.pair(with: invite)
            pendingInvite = nil
            notice = nil
            if transport.isPairedAndConfirmed {
                await transport.refreshCompanionState(force: true)
                router.showToast("Paired \(transport.pairedDeviceName) over \(transport.activeRoute.label).")
            } else {
                notice = "Approve this iPhone in Cloak Desktop to finish pairing."
                router.showToast("Approval requested on \(transport.pairedDeviceName).")
                router.present(.controlDeck)
            }
        } catch {
            notice = error.localizedDescription
            router.present(.controlDeck)
        }
    }

    func disconnect() async throws {
        try await transport.disconnect()
    }

    func forceDisconnectLocally() {
        transport.forceDisconnectLocally()
    }

    func discardPendingPairing() {
        transport.disconnectLocally()
    }

    func pullIncomingTransfers() async throws -> [CloakTranscript] {
        guard let mac = pairedEndpoint, mac.confirmed else { throw CloakCompanionTransportError.notPaired }
        let fetched = try await transport.fetchIncomingTransfers()
        guard pairedEndpoint?.id == mac.id else { return [] }
        incomingTransfers = fetched
        return fetched
    }

    func acknowledgeIncoming(_ id: UUID) async {
        do {
            try await transport.acknowledgeTransfer(id)
            incomingTransfers.removeAll { $0.id == id }
        } catch {
            notice = "Saved on iPhone. Reopen the delivery to confirm receipt with Cloak."
        }
    }

    func syncCloak(chat: any CloakTranscriptSyncQueue) async {
        guard !exchangingCloak, let mac = pairedEndpoint else { return }
        exchangingCloak = true
        defer { exchangingCloak = false }
        do {
            try await transport.confirmDeviceStatus()
            guard let confirmedMac = pairedEndpoint, confirmedMac.id == mac.id, confirmedMac.confirmed else { return }
            incomingTransfers = try await transport.fetchIncomingTransfers()
            for item in chat.pendingCloakTranscripts(for: confirmedMac.id) {
                try await transport.sendTranscript(item.snapshot)
                if chat.hasPendingCloakTranscript(threadID: item.threadID, snapshotID: item.snapshot.id) {
                    try await chat.removeQueuedCloak(item.threadID)
                    lastCloakDelivery = "Sent “\(item.snapshot.title)” to \(confirmedMac.deviceName)."
                }
            }
            notice = nil
        } catch {
            if transport.pairedMac == nil {
                incomingTransfers = []
                lastCloakDelivery = nil
            }
            if transport.lastLockdownDeliveryState == .executed,
               transport.controlStatus?.securityProfile == .localOnly,
               case CloakCompanionTransportError.unreachable = error {
                notice = "Desktop locked to Local Only (companion listener paused while Local Only is active)."
            } else {
                notice = error.localizedDescription
            }
        }
    }
}
