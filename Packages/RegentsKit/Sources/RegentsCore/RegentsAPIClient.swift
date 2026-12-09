import Foundation

/// Typed HTTP client for the Regents Mobile backend (`api-contract.openapiv3.yaml`).
/// Deep module: callers provide a base URL and a Privy access-token closure; all
/// auth headers, error-envelope decoding, and path encoding stay behind this seam.
public struct RegentsAPIClient: Sendable {
    public typealias TokenProvider = @Sendable () async throws -> String?
    public typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private struct EmptyBody: Encodable {}
    private struct IgnoredResponse: Decodable {}

    public static let defaultSession: URLSession = RegentsHTTP.ephemeralNoRedirectSession()

    public let baseURL: URL
    private let tokenProvider: TokenProvider
    private let loadData: DataLoader
    private let retryPolicy: RegentsRetryPolicy
    private let networkPosture: (@Sendable () -> RegentNetworkPosture)?

    public init(
        baseURL: URL,
        tokenProvider: @escaping TokenProvider,
        session: URLSession = RegentsAPIClient.defaultSession,
        retryPolicy: RegentsRetryPolicy = .default,
        networkPosture: (@Sendable () -> RegentNetworkPosture)? = nil
    ) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
        self.loadData = { try await session.data(for: $0) }
        self.retryPolicy = retryPolicy
        self.networkPosture = networkPosture
    }

    public init(
        baseURL: URL,
        tokenProvider: @escaping TokenProvider,
        retryPolicy: RegentsRetryPolicy = .default,
        networkPosture: (@Sendable () -> RegentNetworkPosture)? = nil,
        dataLoader: @escaping DataLoader
    ) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
        self.retryPolicy = retryPolicy
        self.networkPosture = networkPosture
        self.loadData = dataLoader
    }

    // MARK: - Auth & Wallet

    public func createCDPToken() async throws(RegentsAPIError) -> String {
        let res: CDPTokenResponse = try await send("POST", "/auth/cdp-token")
        return res.token
    }

    public func fetchPortfolio(wallets: [EVMAddress]) async throws(RegentsAPIError) -> BasePortfolio {
        let res: MobilePortfolioResponse = try await send(
            "GET", "/mobile/portfolio", query: [.init(name: "wallets", value: wallets.map(\.rawValue).joined(separator: ","))]
        )
        return res.portfolio
    }

    public func fetchBaseBalances(address: EVMAddress, network: String = "base") async throws(RegentsAPIError) -> EvmBalancesResponse {
        try await send("GET", "/balances/evm", query: [.init(name: "address", value: address.rawValue), .init(name: "network", value: network)])
    }

    public func createHostedOnrampSession(
        partnerUserRef: String, destinationAddress: EVMAddress,
        redirectURL: String = "regentsmobile://onramp-return", idempotencyKey: String = UUID().uuidString
    ) async throws(RegentsAPIError) -> URL {
        struct ProxyBody: Encodable {
            struct SessionPayload: Encodable {
                let purchaseCurrency = "USDC", destinationNetwork = "base"
                let destinationAddress: String, redirectUrl: String
            }
            let operation = "onramp_session", partnerUserRef: String, idempotencyKey: String, body: SessionPayload
        }
        let res: HostedOnrampSessionResponse = try await send(
            "POST", "/server/api",
            body: ProxyBody(partnerUserRef: partnerUserRef, idempotencyKey: idempotencyKey,
                            body: .init(destinationAddress: destinationAddress.rawValue, redirectUrl: redirectURL))
        )
        guard let url = res.resolvedURL else { throw .decoding("missing hosted onramp URL") }
        return url
    }

    public func rampOptions(direction: RampDirection, country: String, subdivision: String?) async throws -> RampOptions {
        var query = [URLQueryItem(name: "direction", value: direction.rawValue), URLQueryItem(name: "country", value: country)]
        if let subdivision { query.append(.init(name: "subdivision", value: subdivision)) }
        return try await send("GET", "/mobile/ramps/options", query: query)
    }

    public func quoteRamp(
        id: UUID, direction: RampDirection, method: RampMethod, amount: BaseUSDC, amountSide: RampAmountSide,
        country: String, subdivision: String?, currency: String, paymentMethod: String?, walletAccessToken: String
    ) async throws -> RampTransaction {
        struct Body: Encodable {
            let id: String, direction: RampDirection, method: RampMethod, amount: String, amountSide: RampAmountSide
            let country: String, subdivision: String?, currency: String, paymentMethod: String?, walletAccessToken: String
        }
        return try await send(
            "POST", "/mobile/ramps",
            body: Body(id: id.uuidString.lowercased(), direction: direction, method: method, amount: amount.decimalString,
                       amountSide: amountSide, country: country, subdivision: subdivision, currency: currency,
                       paymentMethod: paymentMethod, walletAccessToken: walletAccessToken)
        )
    }

    public func rampActivity() async throws -> [RampTransaction] {
        struct Activity: Decodable { let transactions: [RampTransaction] }
        let res: Activity = try await send("GET", "/mobile/ramps")
        return res.transactions
    }

    public func rampTransaction(id: UUID) async throws -> RampTransaction {
        try await send("GET", "/mobile/ramps/\(id.uuidString.lowercased())")
    }

    public func startRampCheckout(id: UUID) async throws -> RampTransaction {
        try await send("POST", "/mobile/ramps/\(id.uuidString.lowercased())/checkout", body: EmptyBody())
    }

    public func coinbaseAppAttestationChallenge(for id: UUID) async throws -> String {
        struct Result: Decodable { let challenge: String }
        let res: Result = try await send("POST", coinbaseAppPath(id, "attestation-challenge"), body: EmptyBody())
        return res.challenge
    }

    public func registerCoinbaseAppKey(for id: UUID, challenge: String, keyID: String, attestation: Data) async throws -> String {
        struct Body: Encodable { let challenge: String, keyId: String, attestation: Data }
        struct Result: Decodable { let keyId: String }
        let res: Result = try await send("POST", coinbaseAppPath(id, "registration"), body: Body(challenge: challenge, keyId: keyID, attestation: attestation))
        return res.keyId
    }

    public func coinbaseAppPurchaseChallenge(for id: UUID, keyID: String) async throws -> String {
        struct Body: Encodable { let keyId: String }
        struct Result: Decodable { let challenge: String }
        let res: Result = try await send("POST", coinbaseAppPath(id, "purchase-challenge"), body: Body(keyId: keyID))
        return res.challenge
    }

    public func coinbaseAppSession(for id: UUID, challenge: String, keyID: String, assertion: Data) async throws -> URL {
        struct Body: Encodable { let challenge: String, keyId: String, assertion: Data }
        struct Result: Decodable { let onrampUrl: URL }
        let res: Result = try await send("POST", coinbaseAppPath(id, "session"), body: Body(challenge: challenge, keyId: keyID, assertion: assertion))
        let url = res.onrampUrl
        guard url.scheme?.lowercased() == "https", ["coinbase.com", "www.coinbase.com"].contains(url.host?.lowercased()),
              url.path == "/onramp", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
                  $0.name == "sessionToken" && $0.value?.isEmpty == false
              }) == true else { throw RegentsAPIError.invalidURL }
        return url
    }

    private func coinbaseAppPath(_ id: UUID, _ operation: String) -> String {
        "/mobile/ramps/\(id.uuidString.lowercased())/app2app/\(operation)"
    }

    public func recordRampSubmission(id: UUID, userOperationHash: String, transactionHash: String?) async throws -> RampTransaction {
        struct Body: Encodable { let userOperationHash: String, transactionHash: String? }
        return try await send("POST", "/mobile/ramps/\(id.uuidString.lowercased())/submission", body: Body(userOperationHash: userOperationHash, transactionHash: transactionHash))
    }

    // MARK: - Native APNs Push Registration

    public func registerNativePushToken(userId: String, deviceTokenHex: String) async throws(RegentsAPIError) {
        struct Body: Encodable { let userId: String, pushToken: String, platform = "ios", tokenType = "native" }
        let _: IgnoredResponse = try await send("POST", "/push-tokens", body: Body(userId: userId, pushToken: deviceTokenHex))
    }

    // MARK: - My Agents & SIWA Pairing

    public func listAgents() async throws(RegentsAPIError) -> AgentsListResponse {
        try await send("GET", "/mobile/agents")
    }

    public func addAgent(name: String, kind: AgentKind, walletAddress: EVMAddress) async throws(RegentsAPIError) -> MobileAgent {
        struct Body: Encodable { let name: String, kind: AgentKind, walletAddress: String }
        let res: SingleAgentResponse = try await send("POST", "/mobile/agents", body: Body(name: name, kind: kind, walletAddress: walletAddress.rawValue))
        return res.agent
    }

    public func createPairingCode(name: String, kind: AgentKind) async throws(RegentsAPIError) -> PairingCodeIssued {
        struct Body: Encodable { let name: String, kind: AgentKind }
        return try await send("POST", "/mobile/agents/pairing-codes", body: Body(name: name, kind: kind))
    }

    public func pairingCodeStatus(code: String) async throws(RegentsAPIError) -> PairingCodeStatus {
        try await send("GET", "/mobile/agents/pairing-codes/\(RegentsHTTP.encodedPathComponent(code))")
    }

    public func confirmPairing(code: String) async throws(RegentsAPIError) -> MobileAgent {
        let res: SingleAgentResponse = try await send("POST", "/mobile/agents/pairing-codes/\(RegentsHTTP.encodedPathComponent(code))/confirm")
        return res.agent
    }

    public func discardPairing(code: String) async throws(RegentsAPIError) {
        let _: IgnoredResponse = try await send("DELETE", "/mobile/agents/pairing-codes/\(RegentsHTTP.encodedPathComponent(code))")
    }

    public func renameAgent(id: String, name: String) async throws(RegentsAPIError) -> MobileAgent {
        struct Body: Encodable { let name: String }
        let res: SingleAgentResponse = try await send("PATCH", "/mobile/agents/\(RegentsHTTP.encodedPathComponent(id))", body: Body(name: name))
        return res.agent
    }

    public func removeAgent(id: String) async throws(RegentsAPIError) {
        let _: IgnoredResponse = try await send("DELETE", "/mobile/agents/\(RegentsHTTP.encodedPathComponent(id))")
    }

    // MARK: - Payment Requests

    public func listPaymentRequests() async throws(RegentsAPIError) -> [MobilePaymentRequest] {
        let res: PaymentRequestsListResponse = try await send("GET", "/mobile/payment-requests")
        return res.requests
    }

    public func getPaymentRequest(id: String) async throws(RegentsAPIError) -> MobilePaymentRequest {
        let res: PaymentRequestResponse = try await send("GET", "/mobile/payment-requests/\(RegentsHTTP.encodedPathComponent(id))")
        return res.request
    }

    public func preparePaymentRequest(id: String, walletAddress: EVMAddress) async throws(RegentsAPIError) -> PreparedUsdcTransfer {
        try await preparePaymentRequestWithPolicy(id: id, walletAddress: walletAddress).walletAction
    }

    public func preparePaymentRequestWithPolicy(id: String, walletAddress: EVMAddress) async throws(RegentsAPIError) -> PreparePaymentRequestResponse {
        struct Body: Encodable { let walletAddress: String }
        return try await send(
            "POST", "/mobile/payment-requests/\(RegentsHTTP.encodedPathComponent(id))/prepare",
            body: Body(walletAddress: walletAddress.rawValue)
        )
    }

    public func confirmPaymentRequestPaid(id: String, txHash: String, walletAccessToken: String) async throws(RegentsAPIError) -> MobilePaymentRequest {
        struct Body: Encodable { let txHash: String, walletAccessToken: String }
        let res: PaymentRequestResponse = try await send(
            "POST", "/mobile/payment-requests/\(RegentsHTTP.encodedPathComponent(id))/paid",
            body: Body(txHash: txHash, walletAccessToken: walletAccessToken)
        )
        return res.request
    }

    public func declinePaymentRequest(id: String) async throws(RegentsAPIError) -> MobilePaymentRequest {
        let res: PaymentRequestResponse = try await send("POST", "/mobile/payment-requests/\(RegentsHTTP.encodedPathComponent(id))/decline")
        return res.request
    }

    // MARK: - Account, Spend Policies, Activity, Directory, Inbox & QR Auth

    public func fetchAccountSummary(
        walletAddress: EVMAddress? = nil,
        walletKind: RegentsLinkedWallet.Kind? = nil,
        privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> RegentsAccountSummary {
        var query: [URLQueryItem] = []
        var headers: [String: String] = [:]
        if let walletAddress {
            query.append(.init(name: "walletAddress", value: walletAddress.rawValue))
            headers["X-Smart-Account-Address"] = walletAddress.rawValue
        }
        if let walletKind {
            query.append(.init(name: "walletKind", value: walletKind.rawValue))
        }
        if let privyIDToken, !privyIDToken.isEmpty {
            headers["Privy-Id-Token"] = privyIDToken
        }
        let res: RegentsAccountResponse = try await send("GET", "/mobile/account", query: query, extraHeaders: headers)
        return res.account
    }

    @discardableResult
    public func registerMobileWallet(
        address: EVMAddress,
        kind: RegentsLinkedWallet.Kind = .smartAccount,
        label: String = "iOS Smart Account (CDP)",
        platform: String = "ios",
        chainId: Int = Int(BaseChain.chainID),
        privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> RegisterMobileWalletResponse {
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        return try await send(
            "POST",
            "/mobile/account/wallet",
            extraHeaders: headers,
            body: RegisterMobileWalletRequest(address: address.rawValue, kind: kind, label: label, platform: platform, chainId: chainId)
        )
    }

    public func fetchDirectory(privyIDToken: String? = nil) async throws(RegentsAPIError) -> RegentsMachineDirectory {
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        return try await send("GET", "/mobile/directory", extraHeaders: headers)
    }

    public func mintMachinePass(
        machineId: String,
        targetKind: MachinePassTargetKind,
        backgroundPoll: Bool = false,
        privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> MachinePassResponse {
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        return try await send(
            "POST",
            "/mobile/directory/machines/\(RegentsHTTP.encodedPathComponent(machineId))/pass",
            extraHeaders: headers,
            body: MachinePassRequest(targetKind: targetKind, backgroundPoll: backgroundPoll)
        )
    }

    public func fetchInbox(
        status: UnifiedInboxItem.Status? = nil,
        limit: Int = 50,
        privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> UnifiedInboxResponse {
        var query = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100)))]
        if let status {
            query.append(.init(name: "status", value: status.rawValue))
        }
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        return try await send("GET", "/mobile/inbox", query: query, extraHeaders: headers)
    }

    public func ackInboxItem(
        id: String,
        status: UnifiedInboxAckStatus,
        privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> UnifiedInboxItem {
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        let res: UnifiedInboxAckResponse = try await send(
            "POST",
            "/mobile/inbox/\(RegentsHTTP.encodedPathComponent(id))/ack",
            extraHeaders: headers,
            body: UnifiedInboxAckRequest(status: status)
        )
        return res.item
    }

    public func listSpendPolicies() async throws(RegentsAPIError) -> [RegentSpendPolicy] {
        let res: SpendPoliciesListResponse = try await send("GET", "/mobile/spend-policies")
        return res.policies
    }

    public func upsertSpendPolicy(_ policy: RegentSpendPolicy) async throws(RegentsAPIError) -> RegentSpendPolicy {
        let res: SpendPolicySingleResponse = try await send("PUT", "/mobile/spend-policies", body: UpdateSpendPolicyRequest(from: policy))
        return res.policy
    }

    public func fetchUnifiedActivity(cursor: String? = nil, limit: Int = 50) async throws(RegentsAPIError) -> UnifiedActivityPage {
        try await send("GET", "/mobile/activity", query: activityQuery(format: "json", cursor: cursor, limit: limit))
    }

    public func fetchUnifiedActivityCSV(cursor: String? = nil, limit: Int = 100) async throws(RegentsAPIError) -> String {
        let data = try await sendRawData("GET", "/mobile/activity", query: activityQuery(format: "csv", cursor: cursor, limit: limit), accept: "text/csv", extraHeaders: [:], bodyData: nil)
        guard let csv = String(data: data, encoding: .utf8) else { throw .decoding("invalid UTF-8 CSV payload") }
        return csv
    }

    private func activityQuery(format: String, cursor: String?, limit: Int) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100))), URLQueryItem(name: "format", value: format)]
        if let cursor, !cursor.isEmpty { query.append(.init(name: "cursor", value: cursor)) }
        return query
    }

    public func fetchQRAuthChallenge(challengeID: String, privyIDToken: String? = nil) async throws(RegentsAPIError) -> RegentQRSignInChallenge {
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        let res: QRAuthChallengeResponse = try await send("GET", "/mobile/qr-auth/\(RegentsHTTP.encodedPathComponent(challengeID))", extraHeaders: headers)
        return res.challenge
    }

    public func submitQRAuthDecision(
        challengeID: String, decision: RegentQRSignInChallenge.Decision, deviceName: String? = nil, biometricVerified: Bool, privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> QRAuthApproveResponse {
        let headers = (privyIDToken?.isEmpty == false) ? ["Privy-Id-Token": privyIDToken!] : [:]
        return try await send("POST", "/mobile/qr-auth/approve", extraHeaders: headers, body: QRAuthApproveRequest(challengeId: challengeID, decision: decision, deviceName: deviceName, biometricVerified: biometricVerified))
    }

    // MARK: - Internal Request Pipeline

    private func send<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], extraHeaders: [String: String] = [:]
    ) async throws(RegentsAPIError) -> Response {
        try await sendRaw(method, path, query: query, extraHeaders: extraHeaders, bodyData: nil)
    }

    private func send<Body: Encodable, Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], extraHeaders: [String: String] = [:], body: Body
    ) async throws(RegentsAPIError) -> Response {
        let encoded: Data
        do { encoded = try RegentsJSON.encode(body) } catch { throw .decoding("failed to encode request body") }
        return try await sendRaw(method, path, query: query, extraHeaders: extraHeaders, bodyData: encoded)
    }

    private func sendRaw<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem], extraHeaders: [String: String], bodyData: Data?
    ) async throws(RegentsAPIError) -> Response {
        let data = try await sendRawData(method, path, query: query, accept: "application/json", extraHeaders: extraHeaders, bodyData: bodyData)
        do { return try RegentsJSON.decode(Response.self, from: data) } catch { throw .decoding(error.localizedDescription) }
    }

    private func sendRawData(
        _ method: String, _ path: String, query: [URLQueryItem], accept: String, extraHeaders: [String: String], bodyData: Data?
    ) async throws(RegentsAPIError) -> Data {
        if let posture = networkPosture?(), !posture.isOnline {
            throw .offline
        }
        let token: String?
        do { token = try await tokenProvider() } catch {
            if RegentsRetryPolicy.isOfflineError(error) { throw .offline }
            throw .unauthenticated
        }
        guard let token, !token.isEmpty else { throw .unauthenticated }
        guard let url = RegentsHTTP.buildURL(base: baseURL, path: path, query: query) else { throw .invalidURL }
        let timeout: TimeInterval = {
            if RegentsRetryPolicy.isIdempotentMethod(method) {
                return networkPosture?().recommendedAPIReadTimeout ?? 18
            }
            return 30
        }()
        let request = RegentsHTTP.makeJSONRequest(
            url: url, method: method, bearerToken: token, accept: accept,
            extraHeaders: extraHeaders, bodyData: bodyData, timeout: timeout
        )
        return try await RegentsHTTP.sendRaw(
            request: request,
            loader: loadData,
            retryPolicy: retryPolicy,
            networkPosture: networkPosture
        )
    }
}
