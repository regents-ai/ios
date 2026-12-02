import Foundation
import Synchronization

/// Transport-layer seam for private remote inference (Venice & Boundless).
/// v1 uses direct TLS HTTPS (which transparently inherits iOS VPN / Orbot).
/// Optional embedded Tor (Arti) plugs into this exact protocol without touching
/// provider clients, payment signers, or UI code.
public struct RemoteHTTPRequest: Sendable, Equatable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct RemoteHTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: AsyncThrowingStream<Data, any Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func readAll(maxBytes: Int = 2 * 1024 * 1024) async throws -> Data {
        var collected = Data()
        for try await chunk in body {
            collected.append(chunk)
            if collected.count > maxBytes {
                throw RemoteTransportError.responseTooLarge
            }
        }
        return collected
    }
}

public enum RemoteTransportError: Error, LocalizedError, Sendable {
    case insecureScheme
    case nonHTTPResponse
    case responseTooLarge
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .insecureScheme: "Only HTTPS connections are allowed for private remote models."
        case .nonHTTPResponse: "The remote server did not return an HTTP response."
        case .responseTooLarge: "The remote response exceeded the safety size limit."
        case .unreachable(let detail): "Connection failed: \(detail)"
        }
    }
}

public protocol RemoteTransport: Sendable {
    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse
    func send(_ request: RemoteHTTPRequest, onRequestSent: @escaping @Sendable () async -> Void) async throws -> RemoteHTTPResponse
}

public extension RemoteTransport {
    /// Existing transports can still send. Confirming an upload requires transport evidence.
    func send(_ request: RemoteHTTPRequest, onRequestSent: @escaping @Sendable () async -> Void) async throws -> RemoteHTTPResponse {
        try await send(request)
    }
}

/// Ephemeral direct-HTTPS transport (no persistent cookies, no disk cache, no redirects).
/// Automatically respects iOS system VPNs (including Orbot).
public final class DirectHTTPSTransport: RemoteTransport, Sendable {
    private let session: URLSession

    public init(timeout: TimeInterval = 90) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 3
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        self.session = URLSession(configuration: config, delegate: RequestDelegate(), delegateQueue: nil)
    }

    public func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse {
        try await send(request, delegate: nil)
    }

    public func send(_ request: RemoteHTTPRequest, onRequestSent: @escaping @Sendable () async -> Void) async throws -> RemoteHTTPResponse {
        let delegate = RequestDelegate(bodySize: request.body?.count ?? 0, onRequestSent: onRequestSent)
        return try await send(request, delegate: delegate)
    }

    private func send(_ request: RemoteHTTPRequest, delegate: RequestDelegate?) async throws -> RemoteHTTPResponse {
        guard request.url.scheme?.lowercased() == "https" else {
            throw RemoteTransportError.insecureScheme
        }

        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let bytes: URLSession.AsyncBytes
        let rawResponse: URLResponse
        do {
            (bytes, rawResponse) = try await session.bytes(for: urlRequest, delegate: delegate)
        } catch {
            throw RemoteTransportError.unreachable(error.localizedDescription)
        }

        guard let http = rawResponse as? HTTPURLResponse else {
            throw RemoteTransportError.nonHTTPResponse
        }

        await delegate?.confirmedUpload(bytes.task.countOfBytesSent)?.value
        var lowerHeaders: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String {
                lowerHeaders[k.lowercased()] = v
            }
        }

        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            let task = Task {
                do {
                    var buffer = Data()
                    buffer.reserveCapacity(4096)
                    for try await byte in bytes {
                        buffer.append(byte)
                        if byte == UInt8(ascii: "\n") || buffer.count >= 4096 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty {
                        continuation.yield(buffer)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }

        return RemoteHTTPResponse(status: http.statusCode, headers: lowerHeaders, body: stream)
    }
}

private final class RequestDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let bodySize: Int64
    private let onRequestSent: (@Sendable () async -> Void)?
    private let notification = Mutex<Task<Void, Never>?>(nil)

    init(bodySize: Int = 0, onRequestSent: (@Sendable () async -> Void)? = nil) {
        self.bodySize = Int64(bodySize)
        self.onRequestSent = onRequestSent
    }

    /// iOS may report the same upload through progress, response headers, and final metrics.
    @discardableResult
    func confirmedUpload(_ bytesSent: Int64) -> Task<Void, Never>? {
        guard bodySize > 0, bytesSent >= bodySize, let onRequestSent else { return nil }
        return notification.withLock { task in
            if task == nil { task = Task { await onRequestSent() } }
            return task
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        confirmedUpload(totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // Also covers an upload that finished just before an error or cancellation.
        confirmedUpload(task.countOfBytesSent)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// Incremental Server-Sent Events (`data:` lines) parser for OpenAI-compatible streams.
public struct SSEEventParser: Sendable {
    private var lineBuffer = Data()
    private var dataLines: [String] = []

    public init() {}

    public mutating func append(_ chunk: Data) -> [String] {
        var events: [String] = []
        for byte in chunk {
            if byte != UInt8(ascii: "\n") {
                lineBuffer.append(byte)
                continue
            }
            if lineBuffer.last == UInt8(ascii: "\r") {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)

            if line.isEmpty {
                if !dataLines.isEmpty {
                    events.append(dataLines.joined(separator: "\n"))
                    dataLines.removeAll(keepingCapacity: true)
                }
            } else if line.hasPrefix("data:") {
                let value = line.dropFirst(5)
                dataLines.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
            }
        }
        return events
    }
}
