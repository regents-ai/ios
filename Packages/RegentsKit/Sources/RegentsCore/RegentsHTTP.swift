import Foundation

/// Shared URLSession & JSON HTTP pipeline helpers for RegentsKit clients.
public enum RegentsHTTP {
    public final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        public override init() {}
        public func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    public static func ephemeralNoRedirectSession(timeout: TimeInterval = 30) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    public static func buildURL(base: URL, path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else { return nil }
        let cleanBase = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = cleanBase + path
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    public static func makeJSONRequest(
        url: URL,
        method: String,
        bearerToken: String? = nil,
        accept: String = "application/json",
        extraHeaders: [String: String] = [:],
        bodyData: Data? = nil,
        timeout: TimeInterval = 30,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        if let bodyData {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }
        return request
    }

    public static func encodedPathComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    public static func sendRaw(
        request: URLRequest,
        loader: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) async throws(RegentsAPIError) -> Data {
        let data: Data
        let rawResponse: URLResponse
        do {
            (data, rawResponse) = try await loader(request)
        } catch {
            throw .transport(error.localizedDescription)
        }
        guard let http = rawResponse as? HTTPURLResponse else {
            throw .transport("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? RegentsJSON.decode(APIErrorEnvelope.self, from: data) {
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
}
