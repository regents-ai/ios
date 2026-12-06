import Foundation

/// Typed HTTP client for the Regents Mobile backend (`api-contract.openapiv3.yaml`).
/// Deep module: callers provide a base URL and a Privy access-token closure; all
/// auth headers, error-envelope decoding, and path encoding stay behind this seam.
public struct RegentsAPIClient: Sendable {
    public typealias TokenProvider = @Sendable () async throws -> String?
    public typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let baseURL: URL
    private let tokenProvider: TokenProvider
    private let loadData: DataLoader

    public init(
        baseURL: URL,
        tokenProvider: @escaping TokenProvider,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
        self.loadData = { request in
            try await session.data(for: request)
        }
    }

    public init(
        baseURL: URL,
        tokenProvider: @escaping TokenProvider,
        dataLoader: @escaping DataLoader
    ) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
        self.loadData = dataLoader
    }

    // MARK: - Auth & Wallet

    public func createCDPToken() async throws(RegentsAPIError) -> String {
        let response: CDPTokenResponse = try await send(method: "POST", path: "/auth/cdp-token")
        return response.token
    }

    public func fetchPortfolio(wallets: [EVMAddress]) async throws(RegentsAPIError) -> BasePortfolio {
        let joined = wallets.map(\.rawValue).joined(separator: ",")
        let response: MobilePortfolioResponse = try await send(
            method: "GET",
            path: "/mobile/portfolio",
            query: [URLQueryItem(name: "wallets", value: joined)]
        )
        return response.portfolio
    }

    public func fetchBaseBalances(address: EVMAddress, network: String = "base") async throws(RegentsAPIError) -> EvmBalancesResponse {
        try await send(
            method: "GET",
            path: "/balances/evm",
            query: [
                URLQueryItem(name: "address", value: address.rawValue),
                URLQueryItem(name: "network", value: network),
            ]
        )
    }

    /// Creates a hosted Coinbase Onramp URL for adding Base USDC.
    public func createHostedOnrampSession(
        partnerUserRef: String,
        destinationAddress: EVMAddress,
        redirectURL: String = "regentsmobile://onramp-return",
        idempotencyKey: String = UUID().uuidString
    ) async throws(RegentsAPIError) -> URL {
        struct ProxyBody: Encodable {
            let operation = "onramp_session"
            let partnerUserRef: String
            let idempotencyKey: String
            let body: SessionPayload

            struct SessionPayload: Encodable {
                let purchaseCurrency = "USDC"
                let destinationNetwork = "base"
                let destinationAddress: String
                let redirectUrl: String
            }
        }

        let payload = ProxyBody(
            partnerUserRef: partnerUserRef,
            idempotencyKey: idempotencyKey,
            body: .init(destinationAddress: destinationAddress.rawValue, redirectUrl: redirectURL)
        )
        let response: HostedOnrampSessionResponse = try await send(
            method: "POST",
            path: "/server/api",
            body: payload
        )
        guard let url = response.resolvedURL else {
            throw .decoding("missing hosted onramp URL")
        }
        return url
    }

    public func rampOptions(direction: RampDirection, country: String, subdivision: String?) async throws -> RampOptions {
        var query = [URLQueryItem(name: "direction", value: direction.rawValue), URLQueryItem(name: "country", value: country)]
        if let subdivision { query.append(URLQueryItem(name: "subdivision", value: subdivision)) }
        return try await send(method: "GET", path: "/mobile/ramps/options", query: query)
    }

    public func quoteRamp(
        id: UUID, direction: RampDirection, method: RampMethod, amount: BaseUSDC, amountSide: RampAmountSide,
        country: String, subdivision: String?, currency: String, paymentMethod: String?, walletAccessToken: String
    ) async throws -> RampTransaction {
        struct Body: Encodable {
            let id: String
            let direction: RampDirection
            let method: RampMethod
            let amount: String
            let amountSide: RampAmountSide
            let country: String
            let subdivision: String?
            let currency: String
            let paymentMethod: String?
            let walletAccessToken: String
        }
        let body = Body(id: id.uuidString.lowercased(), direction: direction, method: method, amount: amount.decimalString,
                        amountSide: amountSide, country: country, subdivision: subdivision, currency: currency,
                        paymentMethod: paymentMethod, walletAccessToken: walletAccessToken)
        return try await send(method: "POST", path: "/mobile/ramps", body: body)
    }

    public func rampActivity() async throws -> [RampTransaction] {
        struct Activity: Decodable { let transactions: [RampTransaction] }
        let response: Activity = try await send(method: "GET", path: "/mobile/ramps")
        return response.transactions
    }

    public func rampTransaction(id: UUID) async throws -> RampTransaction {
        try await send(method: "GET", path: "/mobile/ramps/\(id.uuidString.lowercased())")
    }

    public func startRampCheckout(id: UUID) async throws -> RampTransaction {
        struct Body: Encodable {}
        return try await send(method: "POST", path: "/mobile/ramps/\(id.uuidString.lowercased())/checkout", body: Body())
    }

    public func coinbaseAppAttestationChallenge(for id: UUID) async throws -> String {
        struct Empty: Encodable {}
        struct Result: Decodable { let challenge: String }
        let result: Result = try await send(method: "POST", path: coinbaseAppPath(id, "attestation-challenge"), body: Empty())
        return result.challenge
    }

    public func registerCoinbaseAppKey(for id: UUID, challenge: String, keyID: String, attestation: Data) async throws -> String {
        struct Body: Encodable { let challenge: String; let keyId: String; let attestation: Data }
        struct Result: Decodable { let keyId: String }
        let body = Body(challenge: challenge, keyId: keyID, attestation: attestation)
        let result: Result = try await send(method: "POST", path: coinbaseAppPath(id, "registration"), body: body)
        return result.keyId
    }

    public func coinbaseAppPurchaseChallenge(for id: UUID, keyID: String) async throws -> String {
        struct Body: Encodable { let keyId: String }
        struct Result: Decodable { let challenge: String }
        let result: Result = try await send(method: "POST", path: coinbaseAppPath(id, "purchase-challenge"), body: Body(keyId: keyID))
        return result.challenge
    }

    public func coinbaseAppSession(for id: UUID, challenge: String, keyID: String, assertion: Data) async throws -> URL {
        struct Body: Encodable { let challenge: String; let keyId: String; let assertion: Data }
        struct Result: Decodable { let onrampUrl: URL }
        let body = Body(challenge: challenge, keyId: keyID, assertion: assertion)
        let result: Result = try await send(method: "POST", path: coinbaseAppPath(id, "session"), body: body)
        let url = result.onrampUrl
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
        struct Body: Encodable { let userOperationHash: String; let transactionHash: String? }
        return try await send(method: "POST", path: "/mobile/ramps/\(id.uuidString.lowercased())/submission",
                              body: Body(userOperationHash: userOperationHash, transactionHash: transactionHash))
    }

    // MARK: - Native APNs Push Registration

    public func registerNativePushToken(userId: String, deviceTokenHex: String) async throws(RegentsAPIError) {
        struct Body: Encodable {
            let userId: String
            let pushToken: String
            let platform = "ios"
            let tokenType = "native"
        }
        struct Ack: Decodable { let success: Bool }
        let _: Ack = try await send(
            method: "POST",
            path: "/push-tokens",
            body: Body(userId: userId, pushToken: deviceTokenHex)
        )
    }

    // MARK: - My Agents & SIWA Pairing

    public func listAgents() async throws(RegentsAPIError) -> AgentsListResponse {
        try await send(method: "GET", path: "/mobile/agents")
    }

    public func addAgent(name: String, kind: AgentKind, walletAddress: EVMAddress) async throws(RegentsAPIError) -> MobileAgent {
        struct Body: Encodable {
            let name: String
            let kind: AgentKind
            let walletAddress: String
        }
        let response: SingleAgentResponse = try await send(
            method: "POST",
            path: "/mobile/agents",
            body: Body(name: name, kind: kind, walletAddress: walletAddress.rawValue)
        )
        return response.agent
    }

    public func createPairingCode(name: String, kind: AgentKind) async throws(RegentsAPIError) -> PairingCodeIssued {
        struct Body: Encodable {
            let name: String
            let kind: AgentKind
        }
        return try await send(
            method: "POST",
            path: "/mobile/agents/pairing-codes",
            body: Body(name: name, kind: kind)
        )
    }

    public func pairingCodeStatus(code: String) async throws(RegentsAPIError) -> PairingCodeStatus {
        try await send(method: "GET", path: "/mobile/agents/pairing-codes/\(encodedPathComponent(code))")
    }

    public func confirmPairing(code: String) async throws(RegentsAPIError) -> MobileAgent {
        let response: SingleAgentResponse = try await send(
            method: "POST",
            path: "/mobile/agents/pairing-codes/\(encodedPathComponent(code))/confirm"
        )
        return response.agent
    }

    public func discardPairing(code: String) async throws(RegentsAPIError) {
        struct Ack: Decodable { let discarded: Bool }
        let _: Ack = try await send(
            method: "DELETE",
            path: "/mobile/agents/pairing-codes/\(encodedPathComponent(code))"
        )
    }

    public func renameAgent(id: String, name: String) async throws(RegentsAPIError) -> MobileAgent {
        struct Body: Encodable { let name: String }
        let response: SingleAgentResponse = try await send(
            method: "PATCH",
            path: "/mobile/agents/\(encodedPathComponent(id))",
            body: Body(name: name)
        )
        return response.agent
    }

    public func removeAgent(id: String) async throws(RegentsAPIError) {
        struct Ack: Decodable { let removed: Bool }
        let _: Ack = try await send(
            method: "DELETE",
            path: "/mobile/agents/\(encodedPathComponent(id))"
        )
    }

    // MARK: - Payment Requests

    public func listPaymentRequests() async throws(RegentsAPIError) -> [MobilePaymentRequest] {
        let response: PaymentRequestsListResponse = try await send(method: "GET", path: "/mobile/payment-requests")
        return response.requests
    }

    public func getPaymentRequest(id: String) async throws(RegentsAPIError) -> MobilePaymentRequest {
        let response: PaymentRequestResponse = try await send(
            method: "GET",
            path: "/mobile/payment-requests/\(encodedPathComponent(id))"
        )
        return response.request
    }

    public func preparePaymentRequest(id: String, walletAddress: EVMAddress) async throws(RegentsAPIError) -> PreparedUsdcTransfer {
        struct Body: Encodable { let walletAddress: String }
        let response: PreparePaymentRequestResponse = try await send(
            method: "POST",
            path: "/mobile/payment-requests/\(encodedPathComponent(id))/prepare",
            body: Body(walletAddress: walletAddress.rawValue)
        )
        return response.walletAction
    }

    public func confirmPaymentRequestPaid(
        id: String,
        txHash: String,
        walletAccessToken: String
    ) async throws(RegentsAPIError) -> MobilePaymentRequest {
        struct Body: Encodable {
            let txHash: String
            let walletAccessToken: String
        }
        let response: PaymentRequestResponse = try await send(
            method: "POST",
            path: "/mobile/payment-requests/\(encodedPathComponent(id))/paid",
            body: Body(txHash: txHash, walletAccessToken: walletAccessToken)
        )
        return response.request
    }

    public func declinePaymentRequest(id: String) async throws(RegentsAPIError) -> MobilePaymentRequest {
        let response: PaymentRequestResponse = try await send(
            method: "POST",
            path: "/mobile/payment-requests/\(encodedPathComponent(id))/decline"
        )
        return response.request
    }

    // MARK: - Unified Regents Account, Spend Policies, Activity & QR Auth

    public func fetchAccountSummary(
        walletAddress: EVMAddress? = nil,
        privyIDToken: String? = nil
    ) async throws(RegentsAPIError) -> RegentsAccountSummary {
        var query: [URLQueryItem] = []
        if let walletAddress {
            query.append(URLQueryItem(name: "walletAddress", value: walletAddress.rawValue))
        }
        var extraHeaders: [String: String] = [:]
        if let privyIDToken, !privyIDToken.isEmpty {
            extraHeaders["Privy-Id-Token"] = privyIDToken
        }
        let response: RegentsAccountResponse = try await send(
            method: "GET",
            path: "/mobile/account",
            query: query,
            extraHeaders: extraHeaders
        )
        return response.account
    }

    public func listSpendPolicies() async throws(RegentsAPIError) -> [RegentSpendPolicy] {
        let response: SpendPoliciesListResponse = try await send(
            method: "GET",
            path: "/mobile/spend-policies"
        )
        return response.policies
    }

    public func upsertSpendPolicy(_ policy: RegentSpendPolicy) async throws(RegentsAPIError) -> RegentSpendPolicy {
        let response: SpendPolicySingleResponse = try await send(
            method: "PUT",
            path: "/mobile/spend-policies",
            body: UpdateSpendPolicyRequest(from: policy)
        )
        return response.policy
    }

    public func fetchUnifiedActivity(
        cursor: String? = nil,
        limit: Int = 50
    ) async throws(RegentsAPIError) -> UnifiedActivityPage {
        let clampedLimit = min(max(limit, 1), 100)
        var query = [
            URLQueryItem(name: "limit", value: String(clampedLimit)),
            URLQueryItem(name: "format", value: "json"),
        ]
        if let cursor, !cursor.isEmpty {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await send(
            method: "GET",
            path: "/mobile/activity",
            query: query
        )
    }

    public func fetchUnifiedActivityCSV(
        cursor: String? = nil,
        limit: Int = 100
    ) async throws(RegentsAPIError) -> String {
        let clampedLimit = min(max(limit, 1), 100)
        var query = [
            URLQueryItem(name: "limit", value: String(clampedLimit)),
            URLQueryItem(name: "format", value: "csv"),
        ]
        if let cursor, !cursor.isEmpty {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        let data = try await sendRawData(
            method: "GET",
            path: "/mobile/activity",
            query: query,
            accept: "text/csv",
            extraHeaders: [:],
            bodyData: nil
        )
        guard let csv = String(data: data, encoding: .utf8) else {
            throw .decoding("invalid UTF-8 CSV payload")
        }
        return csv
    }

    public func fetchQRAuthChallenge(challengeID: String) async throws(RegentsAPIError) -> RegentQRSignInChallenge {
        let response: QRAuthChallengeResponse = try await send(
            method: "GET",
            path: "/mobile/qr-auth/\(encodedPathComponent(challengeID))"
        )
        return response.challenge
    }

    public func submitQRAuthDecision(
        challengeID: String,
        decision: RegentQRSignInChallenge.Decision,
        deviceName: String? = nil,
        biometricVerified: Bool
    ) async throws(RegentsAPIError) -> QRAuthApproveResponse {
        try await send(
            method: "POST",
            path: "/mobile/qr-auth/approve",
            body: QRAuthApproveRequest(
                challengeId: challengeID,
                decision: decision,
                deviceName: deviceName,
                biometricVerified: biometricVerified
            )
        )
    }

    // MARK: - Internal Request Pipeline

    private func send<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        extraHeaders: [String: String] = [:]
    ) async throws(RegentsAPIError) -> Response {
        try await sendRaw(method: method, path: path, query: query, extraHeaders: extraHeaders, bodyData: nil)
    }

    private func send<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        extraHeaders: [String: String] = [:],
        body: Body
    ) async throws(RegentsAPIError) -> Response {
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(body)
        } catch {
            throw .decoding("failed to encode request body")
        }
        return try await sendRaw(method: method, path: path, query: query, extraHeaders: extraHeaders, bodyData: encoded)
    }

    private func sendRaw<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem],
        extraHeaders: [String: String],
        bodyData: Data?
    ) async throws(RegentsAPIError) -> Response {
        let data = try await sendRawData(
            method: method,
            path: path,
            query: query,
            accept: "application/json",
            extraHeaders: extraHeaders,
            bodyData: bodyData
        )
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw .decoding(error.localizedDescription)
        }
    }

    private func sendRawData(
        method: String,
        path: String,
        query: [URLQueryItem],
        accept: String,
        extraHeaders: [String: String],
        bodyData: Data?
    ) async throws(RegentsAPIError) -> Data {
        let token: String?
        do {
            token = try await tokenProvider()
        } catch {
            throw .unauthenticated
        }
        guard let token, !token.isEmpty else {
            throw .unauthenticated
        }

        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) else {
            throw .invalidURL
        }
        let cleanBase = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = cleanBase + path
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw .invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        if let bodyData {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }

        let data: Data
        let rawResponse: URLResponse
        do {
            (data, rawResponse) = try await loadData(request)
        } catch {
            throw .transport(error.localizedDescription)
        }

        guard let http = rawResponse as? HTTPURLResponse else {
            throw .transport("non-HTTP response")
        }

        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data) {
                throw .http(status: http.statusCode, code: envelope.error.code, message: envelope.error.message)
            }
            throw .http(
                status: http.statusCode,
                code: "HTTP\(http.statusCode)",
                message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            )
        }

        return data
    }

    private func encodedPathComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }
}
