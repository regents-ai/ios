import Foundation

/// Bounded retry policy for strictly idempotent HTTP reads (`GET` / `HEAD`) on flaky or
/// low-bandwidth links. Mutating methods (`POST`, `PUT`, `PATCH`, `DELETE`) are NEVER retried.
public struct RegentsRetryPolicy: Sendable, Equatable {
    public let maxIdempotentRetries: Int
    public let baseDelaySeconds: TimeInterval
    public let maxDelaySeconds: TimeInterval

    public static let `default` = RegentsRetryPolicy(maxIdempotentRetries: 2, baseDelaySeconds: 0.35, maxDelaySeconds: 4.0)
    public static let none = RegentsRetryPolicy(maxIdempotentRetries: 0, baseDelaySeconds: 0, maxDelaySeconds: 0)

    public init(maxIdempotentRetries: Int = 2, baseDelaySeconds: TimeInterval = 0.35, maxDelaySeconds: TimeInterval = 4.0) {
        self.maxIdempotentRetries = max(0, maxIdempotentRetries)
        self.baseDelaySeconds = max(0, baseDelaySeconds)
        self.maxDelaySeconds = max(0, maxDelaySeconds)
    }

    public static func isIdempotentMethod(_ method: String?) -> Bool {
        switch method?.uppercased() {
        case "GET", "HEAD": true
        default: false
        }
    }

    public static func isTransientHTTPStatus(_ statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (502...504).contains(statusCode)
    }

    public static func isTransientTransportError(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        switch ns.code {
        case NSURLErrorTimedOut,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorResourceUnavailable:
            return true
        default:
            return false
        }
    }

    public static func isOfflineError(_ error: any Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && (
            ns.code == NSURLErrorNotConnectedToInternet
            || ns.code == NSURLErrorDataNotAllowed
            || ns.code == NSURLErrorInternationalRoamingOff
        )
    }

    public func delaySeconds(attempt: Int, retryAfterHeader: String? = nil) -> TimeInterval {
        if let raw = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
           let seconds = TimeInterval(raw), seconds > 0 {
            return min(seconds, maxDelaySeconds)
        }
        let exponential = baseDelaySeconds * pow(2.0, Double(max(0, attempt)))
        let capped = min(exponential, maxDelaySeconds)
        guard capped > 0 else { return 0 }
        let jitter = Double.random(in: 0.75...1.15)
        return min(capped * jitter, maxDelaySeconds)
    }
}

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

    public static func ephemeralNoRedirectSession(timeout: TimeInterval = 25) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout * 2, 45)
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
        timeout: TimeInterval = 20,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if extraHeaders["Accept-Encoding"] == nil && extraHeaders["accept-encoding"] == nil {
            request.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
        }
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
        loader: @Sendable (URLRequest) async throws -> (Data, URLResponse),
        retryPolicy: RegentsRetryPolicy = .default,
        networkPosture: (@Sendable () -> RegentNetworkPosture)? = nil,
        sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) async throws(RegentsAPIError) -> Data {
        if let posture = networkPosture?(), !posture.isOnline {
            throw .offline
        }

        let maxRetries = RegentsRetryPolicy.isIdempotentMethod(request.httpMethod)
            ? retryPolicy.maxIdempotentRetries
            : 0

        var attempt = 0
        while true {
            if let posture = networkPosture?(), !posture.isOnline {
                throw .offline
            }

            let data: Data
            let rawResponse: URLResponse
            do {
                (data, rawResponse) = try await loader(request)
            } catch {
                if RegentsRetryPolicy.isOfflineError(error) {
                    throw .offline
                }
                if attempt < maxRetries && RegentsRetryPolicy.isTransientTransportError(error) {
                    let delay = retryPolicy.delaySeconds(attempt: attempt)
                    attempt += 1
                    do { try await sleep(delay) } catch { throw .transport("Request canceled.") }
                    continue
                }
                throw .transport(error.localizedDescription)
            }

            guard let http = rawResponse as? HTTPURLResponse else {
                throw .transport("non-HTTP response")
            }

            if (200..<300).contains(http.statusCode) {
                return data
            }

            if attempt < maxRetries && RegentsRetryPolicy.isTransientHTTPStatus(http.statusCode) {
                let delay = retryPolicy.delaySeconds(
                    attempt: attempt,
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
                )
                attempt += 1
                do { try await sleep(delay) } catch { throw .transport("Request canceled.") }
                continue
            }

            if let envelope = try? RegentsJSON.decode(APIErrorEnvelope.self, from: data) {
                throw .http(status: http.statusCode, code: envelope.error.code, message: envelope.error.message)
            }
            throw .http(
                status: http.statusCode,
                code: "HTTP\(http.statusCode)",
                message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            )
        }
    }
}
