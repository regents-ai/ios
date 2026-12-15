import Foundation
import Observation
import RegentsCore
import RegentsWallet

@MainActor
@Observable
final class AgentsStore {
    private(set) var agents: [MobileAgent] = []
    private(set) var agentBalancesAvailable = true
    private(set) var isRefreshingAgents = false
    @ObservationIgnored weak var wallet: WalletStore?
    @ObservationIgnored weak var router: NavigationRouter?
    @ObservationIgnored weak var networkMonitor: RegentNetworkMonitor?
    @ObservationIgnored var onAgentsChanged: (() -> Void)?
    @ObservationIgnored private var latestRefreshID = UUID()
    @ObservationIgnored private var activeRefreshCount = 0

    private func requireAPI() throws -> RegentsAPIClient {
        if wallet?.isExternalNetworkAllowed == false {
            throw RegentsAPIError.transport("Agent sync is paused in Local-Only mode. Allow connections in Settings to continue.")
        }
        if let posture = networkMonitor?.posture, !posture.isOnline {
            throw RegentsAPIError.offline
        }
        guard let api = wallet?.apiClient else { throw RegentsWalletError.notSignedIn }
        return api
    }

    func hydrateCachedAgents(_ cached: [MobileAgent]) {
        guard agents.isEmpty, !cached.isEmpty else { return }
        agents = cached
    }

    func writingModelOrders(session: SignedInWalletSession?, walletController: RegentsWalletController?, allowsLiveActions: Bool) -> WritingModelOrders {
        let account = allowsLiveActions ? session?.privyUserID : nil
        let host = Bundle.main.object(forInfoDictionaryKey: "RegentsWritingOrderHost") as? String
        let site = host.flatMap(WritingModelOrders.Site.init(rawValue:)) ?? .production
        return .techtree(site: site) { [walletController] in
            if let walletController, let account { return try await walletController.writingOrderTokens(for: account) }
            throw RegentsAPIError.unauthenticated
        }
    }

    func techtreeUpliftOrders(session: SignedInWalletSession?, walletController: RegentsWalletController?, allowsLiveActions: Bool) -> TechtreeUpliftOrders {
        let account = allowsLiveActions ? session?.privyUserID : nil
        let host = Bundle.main.object(forInfoDictionaryKey: "RegentsWritingOrderHost") as? String
        let site = host.flatMap(WritingModelOrders.Site.init(rawValue:)) ?? .production
        return .regents(site: site) { [walletController] in
            if let walletController, let account { return try await walletController.writingOrderTokens(for: account) }
            throw RegentsAPIError.unauthenticated
        }
    }

    func refreshAgents(silentOnConnectivity: Bool = false) async {
        guard wallet?.isExternalNetworkAllowed == true,
              networkMonitor?.posture.isOnline ?? true,
              wallet?.hasVerifiedLiveSession == true,
              let ownerID = wallet?.session?.privyUserID,
              let api = wallet?.apiClient else { return }
        let refreshID = UUID()
        latestRefreshID = refreshID
        activeRefreshCount += 1
        isRefreshingAgents = true
        defer {
            activeRefreshCount = max(0, activeRefreshCount - 1)
            isRefreshingAgents = activeRefreshCount > 0
        }
        do {
            let response = try await api.listAgents()
            guard wallet?.session?.privyUserID == ownerID, latestRefreshID == refreshID else { return }
            agents = response.agents; agentBalancesAvailable = response.balancesAvailable; onAgentsChanged?()
        } catch let apiError where apiError.isConnectivityError && (silentOnConnectivity || !agents.isEmpty) {
            return
        } catch {
            guard wallet?.session?.privyUserID == ownerID, latestRefreshID == refreshID else { return }
            router?.errorMessage = error.localizedDescription
        }
    }

    func addAgent(name: String, kind: AgentKind, address: EVMAddress) async throws -> MobileAgent {
        let added = try await requireAPI().addAgent(name: name, kind: kind, walletAddress: address)
        await refreshAgents(); return added
    }
    func renameAgent(id: String, name: String) async throws { _ = try await requireAPI().renameAgent(id: id, name: name); await refreshAgents() }
    func removeAgent(id: String) async throws {
        try await requireAPI().removeAgent(id: id)
        agents.removeAll { $0.id == id }
        onAgentsChanged?()
        await refreshAgents(silentOnConnectivity: true)
    }
    func startAgentPairing(name: String, kind: AgentKind) async throws -> PairingCodeIssued { try await requireAPI().createPairingCode(name: name, kind: kind) }
    func pollAgentPairing(code: String) async throws -> PairingCodeStatus { try await requireAPI().pairingCodeStatus(code: code) }
    func confirmAgentPairing(code: String) async throws -> MobileAgent {
        let agent = try await requireAPI().confirmPairing(code: code)
        await RegentsAppDelegate.requestPaymentNotifications(); await refreshAgents(); return agent
    }
    func discardAgentPairing(code: String) async {
        guard wallet?.isExternalNetworkAllowed == true else { return }
        try? await wallet?.apiClient?.discardPairing(code: code)
    }
    func clearOnSignOut() {
        latestRefreshID = UUID()
        activeRefreshCount = 0
        isRefreshingAgents = false
        agents = []
        agentBalancesAvailable = true
    }
    #if DEBUG
    func seedPreviewAgents(_ agents: [MobileAgent]) { self.agents = agents }
    #endif
}
