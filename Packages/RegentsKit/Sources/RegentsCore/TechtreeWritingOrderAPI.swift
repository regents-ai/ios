import Foundation

extension WritingModelOrders {
    public typealias TokenProvider = @Sendable () async throws -> (access: String, identity: String)

    public static func techtree(site: Site, tokens: @escaping TokenProvider) -> WritingModelOrders {
        let api = TechtreeWritingOrderAPI(site: site, tokens: tokens)
        return WritingModelOrders(site: site, list: { try await api.list() }, create: { try await api.create(requestID: $0) })
    }
}

private struct TechtreeWritingOrderAPI: Sendable {
    private struct ListResponse: Decodable { let orders: [WritingModelOrder] }
    private struct Draft: Encodable { let product = WritingModelOrder.tweetWriterProduct; let requestId: UUID }

    private static let session = RegentsHTTP.ephemeralNoRedirectSession()
    let site: WritingModelOrders.Site
    let tokens: WritingModelOrders.TokenProvider

    func list() async throws -> [WritingModelOrder] {
        let response: ListResponse = try await request()
        return response.orders
    }

    func create(requestID: UUID) async throws -> WritingModelOrder {
        try await request(body: RegentsJSON.encode(Draft(requestId: requestID)))
    }

    private func request<Response: Decodable>(body: Data? = nil) async throws -> Response {
        let pair = try await tokens()
        try Task.checkCancellation()
        if pair.access.isEmpty || pair.identity.isEmpty { throw RegentsAPIError.unauthenticated }

        var url = URL(string: "https://\(site.rawValue)/api/v1/techtree/writing/orders")!
        if body == nil { url.append(queryItems: [.init(name: "includeShared", value: "true")]) }
        let req = RegentsHTTP.makeJSONRequest(
            url: url, method: body == nil ? "GET" : "POST", bearerToken: pair.access,
            extraHeaders: ["Privy-Id-Token": pair.identity], bodyData: body, cachePolicy: .reloadIgnoringLocalCacheData
        )
        let (data, response) = try await Self.session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw RegentsAPIError.transport("Unexpected training orders response.")
        }
        if http.statusCode == 401 { throw RegentsAPIError.unauthenticated }
        guard (200..<300).contains(http.statusCode) else {
            throw RegentsAPIError.http(status: http.statusCode, code: "writing_orders_unavailable", message: "Couldn’t reach your training orders. Try again.")
        }
        return try RegentsJSON.decodeRFC3339(Response.self, from: data)
    }
}
