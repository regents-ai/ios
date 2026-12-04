import Foundation

extension WritingModelOrders {
    public typealias TokenProvider = @Sendable () async throws -> (access: String, identity: String)

    /// The tokens are accepted only by the first-party Techtree orders endpoint.
    public static func techtree(site: Site, tokens: @escaping TokenProvider) -> WritingModelOrders {
        let api = TechtreeWritingOrderAPI(site: site, tokens: tokens)
        return WritingModelOrders(
            site: site,
            list: { try await api.list() },
            create: { try await api.create(requestID: $0) }
        )
    }
}

private struct TechtreeWritingOrderAPI: Sendable {
    private struct ListResponse: Decodable {
        let orders: [WritingModelOrder]
    }

    private struct Draft: Encodable {
        let product = WritingModelOrder.tweetWriterProduct
        let requestId: UUID
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoOrderRedirects(), delegateQueue: nil)
    }()

    let site: WritingModelOrders.Site
    let tokens: WritingModelOrders.TokenProvider

    func list() async throws -> [WritingModelOrder] {
        let response: ListResponse = try await request()
        return response.orders
    }

    func create(requestID: UUID) async throws -> WritingModelOrder {
        try await request(body: JSONEncoder().encode(Draft(requestId: requestID)))
    }

    private func request<Response: Decodable>(body: Data? = nil) async throws -> Response {
        let pair = try await tokens()
        try Task.checkCancellation()
        if pair.access.isEmpty || pair.identity.isEmpty { throw RegentsAPIError.unauthenticated }

        var url = URL(string: "https://\(site.rawValue)/api/v1/techtree/writing/orders")!
        if body == nil {
            url.append(queryItems: [.init(name: "includeShared", value: "true")])
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + pair.access, forHTTPHeaderField: "Authorization")
        request.setValue(pair.identity, forHTTPHeaderField: "Privy-Id-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpMethod = "GET"
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let (data, response) = try await Self.session.data(for: request)
        if let response = response as? HTTPURLResponse {
            if response.statusCode == 401 { throw RegentsAPIError.unauthenticated }
            if (200..<300).contains(response.statusCode) {
                return try Self.decoder().decode(Response.self, from: data)
            }
            throw RegentsAPIError.http(
                status: response.statusCode,
                code: "writing_orders_unavailable",
                message: "Couldn’t reach your training orders. Try again."
            )
        }
        throw RegentsAPIError.transport("Unexpected training orders response.")
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { source in
            let container = try source.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
                ?? (try? Date(text, strategy: .iso8601)) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an RFC 3339 date.")
        }
        return decoder
    }
}

private final class NoOrderRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
