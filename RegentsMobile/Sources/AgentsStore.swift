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

    private func requireAPI() throws -> RegentsAPIClient {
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

    func refreshAgents(silentOnConnectivity: Bool = false) async {
        guard networkMonitor?.posture.isOnline ?? true, wallet?.hasLiveSession ?? true, let api = wallet?.apiClient else { return }
        isRefreshingAgents = true; defer { isRefreshingAgents = false }
        do {
            let response = try await api.listAgents()
            agents = response.agents; agentBalancesAvailable = response.balancesAvailable; onAgentsChanged?()
        } catch let apiError as RegentsAPIError where apiError.isConnectivityError && (silentOnConnectivity || !agents.isEmpty) {
            return
        } catch { router?.errorMessage = error.localizedDescription }
    }

    func addAgent(name: String, kind: AgentKind, address: EVMAddress) async throws -> MobileAgent {
        let added = try await requireAPI().addAgent(name: name, kind: kind, walletAddress: address)
        await refreshAgents(); return added
    }
    func renameAgent(id: String, name: String) async throws { _ = try await requireAPI().renameAgent(id: id, name: name); await refreshAgents() }
    func removeAgent(id: String) async throws { try await requireAPI().removeAgent(id: id); await refreshAgents() }
    func startAgentPairing(name: String, kind: AgentKind) async throws -> PairingCodeIssued { try await requireAPI().createPairingCode(name: name, kind: kind) }
    func pollAgentPairing(code: String) async throws -> PairingCodeStatus { try await requireAPI().pairingCodeStatus(code: code) }
    func confirmAgentPairing(code: String) async throws -> MobileAgent {
        let agent = try await requireAPI().confirmPairing(code: code)
        await RegentsAppDelegate.requestPaymentNotifications(); await refreshAgents(); return agent
    }
    func discardAgentPairing(code: String) async { try? await wallet?.apiClient?.discardPairing(code: code) }
    func clearOnSignOut() { agents = [] }
    #if DEBUG
    func seedPreviewAgents(_ agents: [MobileAgent]) { self.agents = agents }
    #endif
}
