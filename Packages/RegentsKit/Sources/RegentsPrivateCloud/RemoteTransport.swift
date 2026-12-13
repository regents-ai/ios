import Foundation
import RegentsCore
import Synchronization

/// Transport-layer seam for private remote inference (Venice & Boundless).
public struct RemoteHTTPRequest: Sendable, Equatable {
    public let method: String; public let url: URL; public let headers: [String: String]; public let body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method; self.url = url; self.headers = headers; self.body = body
    }
}

public struct RemoteHTTPResponse: Sendable {
    public let status: Int; public let headers: [String: String]; public let body: AsyncThrowingStream<Data, any Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status; self.headers = headers; self.body = body
    }

    public func readAll(maxBytes: Int = 2 * 1024 * 1024) async throws -> Data {
        var collected = Data()
        for try await chunk in body { collected.append(chunk); if collected.count > maxBytes { throw RemoteTransportError.responseTooLarge } }
        return collected
    }
}

public enum RemoteTransportError: Error, LocalizedError, Sendable, Equatable {
    case insecureScheme, nonHTTPResponse, responseTooLarge, offline, unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .insecureScheme: "Only HTTPS connections are allowed for private remote models."
        case .nonHTTPResponse: "The remote server did not return an HTTP response."
        case .responseTooLarge: "The remote response exceeded the safety size limit."
        case .offline: "You’re offline. Switch to an on-device model or reconnect to use Private Cloud."
        case .unreachable(let detail): "Connection failed: \(detail)"
        }
    }
}

public protocol RemoteTransport: Sendable {
    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse
    func send(_ request: RemoteHTTPRequest, onRequestSent: @escaping @Sendable () async -> Void) async throws -> RemoteHTTPResponse
}

public extension RemoteTransport {
    func send(_ request: RemoteHTTPRequest, onRequestSent: @escaping @Sendable () async -> Void) async throws -> RemoteHTTPResponse {
        try await send(request)
    }

    internal func sendJSON<T: Decodable>(
        _ request: RemoteHTTPRequest,
        expectedStatus: Set<Int> = [200],
        decodingError: (any Error) -> any Error,
        httpError: (Int, Data) -> any Error
    ) async throws -> T {
        let maxRetries = RegentsRetryPolicy.isIdempotentMethod(request.method) ? 1 : 0
        var attempt = 0
        while true {
            let response: RemoteHTTPResponse
            do {
                response = try await send(request)
            } catch let error as RemoteTransportError {
                if case .offline = error { throw error }
                if attempt < maxRetries {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(350))
                    continue
                }
                throw error
            } catch {
                if attempt < maxRetries && RegentsRetryPolicy.isTransientTransportError(error) {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(350))
                    continue
                }
                throw error
            }

            let data = try await response.readAll()
            if !expectedStatus.contains(response.status) {
                if attempt < maxRetries && RegentsRetryPolicy.isTransientHTTPStatus(response.status) {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(450))
                    continue
                }
                throw httpError(response.status, data)
            }
            do { return try RegentsJSON.decode(T.self, from: data) }
            catch { throw decodingError(error) }
        }
    }
}

/// Ephemeral direct-HTTPS transport (no persistent cookies, no disk cache, no redirects).
public final class DirectHTTPSTransport: RemoteTransport, Sendable {
    private let session: URLSession
    private let streamingTimeout: TimeInterval
    private let networkPosture: (@Sendable () -> RegentNetworkPosture)?

    public init(
        timeout: TimeInterval = 90,
        networkPosture: (@Sendable () -> RegentNetworkPosture)? = nil
    ) {
        self.streamingTimeout = timeout
        self.networkPosture = networkPosture
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.waitsForConnectivity = false
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = timeout; config.timeoutIntervalForResource = timeout * 3
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        self.session = URLSession(configuration: config, delegate: RequestDelegate(), delegateQueue: nil)
    }

    public func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse { try await send(request, delegate: nil) }

    public func send(_ request: RemoteHTTPRequest, onRequestSent: @escaping @Sendable () async -> Void) async throws -> RemoteHTTPResponse {
        try await send(request, delegate: RequestDelegate(bodySize: request.body?.count ?? 0, onRequestSent: onRequestSent))
    }

    private func send(_ request: RemoteHTTPRequest, delegate: RequestDelegate?) async throws -> RemoteHTTPResponse {
        guard request.url.scheme?.lowercased() == "https" else { throw RemoteTransportError.insecureScheme }
        if let posture = networkPosture?(), !posture.isOnline {
            throw RemoteTransportError.offline
        }
        let isIdempotentRead = RegentsRetryPolicy.isIdempotentMethod(request.method)
        let requestTimeout = isIdempotentRead
            ? (networkPosture?().recommendedAPIReadTimeout ?? min(streamingTimeout, 20))
            : streamingTimeout
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        urlRequest.httpMethod = request.method; urlRequest.httpBody = request.body
        for (key, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: key) }
        if isIdempotentRead && urlRequest.value(forHTTPHeaderField: "Accept-Encoding") == nil {
            urlRequest.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
        }

        let bytes: URLSession.AsyncBytes; let rawResponse: URLResponse
        do { (bytes, rawResponse) = try await session.bytes(for: urlRequest, delegate: delegate) }
        catch {
            if RegentsRetryPolicy.isOfflineError(error) { throw RemoteTransportError.offline }
            throw RemoteTransportError.unreachable(error.localizedDescription)
        }
        guard let http = rawResponse as? HTTPURLResponse else { throw RemoteTransportError.nonHTTPResponse }
        await delegate?.confirmedUpload(bytes.task.countOfBytesSent)?.value

        var lowerHeaders: [String: String] = [:]
        for (key, value) in http.allHeaderFields { if let k = key as? String, let v = value as? String { lowerHeaders[k.lowercased()] = v } }

        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            let task = Task {
                do {
                    var buffer = Data(); buffer.reserveCapacity(4096)
                    for try await byte in bytes {
                        buffer.append(byte)
                        if byte == UInt8(ascii: "\n") || buffer.count >= 4096 { continuation.yield(buffer); buffer.removeAll(keepingCapacity: true) }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return RemoteHTTPResponse(status: http.statusCode, headers: lowerHeaders, body: stream)
    }
}

private final class RequestDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let bodySize: Int64
    private let onRequestSent: (@Sendable () async -> Void)?
    private let notification = Mutex<Task<Void, Never>?>(nil)

    init(bodySize: Int = 0, onRequestSent: (@Sendable () async -> Void)? = nil) {
        self.bodySize = Int64(bodySize); self.onRequestSent = onRequestSent
    }

    @discardableResult
    func confirmedUpload(_ bytesSent: Int64) -> Task<Void, Never>? {
        guard bodySize > 0, bytesSent >= bodySize, let onRequestSent else { return nil }
        return notification.withLock { task in if task == nil { task = Task { await onRequestSent() } }; return task }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        confirmedUpload(totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        confirmedUpload(task.countOfBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Incremental Server-Sent Events (`data:` lines) parser for OpenAI-compatible streams.
public struct SSEEventParser: Sendable {
    private var lineBuffer = Data()
    private var dataLines: [String] = []

    public init() {}

    public mutating func append(_ chunk: Data) -> [String] {
        var events: [String] = []
        for byte in chunk {
            if byte != UInt8(ascii: "\n") { lineBuffer.append(byte); continue }
            if lineBuffer.last == UInt8(ascii: "\r") { lineBuffer.removeLast() }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            if line.isEmpty {
                if !dataLines.isEmpty { events.append(dataLines.joined(separator: "\n")); dataLines.removeAll(keepingCapacity: true) }
            } else if line.hasPrefix("data:") {
                let value = line.dropFirst(5)
                dataLines.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
            }
        }
        return events
    }

    /// Flushes any buffered trailing line / data event when the HTTP stream reaches EOF without a final blank line.
    public mutating func finish() -> [String] {
        var events: [String] = []
        if !lineBuffer.isEmpty {
            if lineBuffer.last == UInt8(ascii: "\r") { lineBuffer.removeLast() }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: false)
            if line.hasPrefix("data:") {
                let value = line.dropFirst(5)
                dataLines.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
            }
        }
        if !dataLines.isEmpty {
            events.append(dataLines.joined(separator: "\n"))
            dataLines.removeAll(keepingCapacity: false)
        }
        return events
    }
}
