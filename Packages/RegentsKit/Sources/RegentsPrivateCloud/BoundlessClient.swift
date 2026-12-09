import Foundation
import RegentsCore

// MARK: - OpenAI-Compatible Streaming Codec (Shared by Venice & Boundless)

public enum OpenAIStreamError: Error, LocalizedError, Sendable, Equatable {
    case providerError(String)
    case truncatedToolCall(String)

    public var errorDescription: String? {
        switch self {
        case .providerError(let message): message
        case .truncatedToolCall(let name): "Stream closed unexpectedly while receiving tool call “\(name)”."
        }
    }
}

public struct OpenAIStreamDelta: Sendable {
    public struct ToolDelta: Sendable {
        public let index: Int; public let id: String?; public let name: String?; public let argumentsChunk: String?
    }

    public let contentDelta: String?; public let reasoningDelta: String?; public let toolCallDeltas: [ToolDelta]
    public let finishReason: String?; public let completionTokens: Int?; public let costUSD: Decimal?
    public let errorMessage: String?

    public init(
        contentDelta: String?, reasoningDelta: String?, toolCallDeltas: [ToolDelta],
        finishReason: String?, completionTokens: Int?, costUSD: Decimal?, errorMessage: String? = nil
    ) {
        self.contentDelta = contentDelta; self.reasoningDelta = reasoningDelta; self.toolCallDeltas = toolCallDeltas
        self.finishReason = finishReason; self.completionTokens = completionTokens; self.costUSD = costUSD
        self.errorMessage = errorMessage
    }
}

public enum OpenAIChatCodec {
    public static func encodeRequest(
        modelID: String, messages: [ChatMessage], tools: [RegentsToolSpec], stream: Bool = true,
        parameters: InferenceParameters = .balanced, extraFields: [String: Any] = [:]
    ) throws -> Data {
        let encodedMessages: [[String: Any]] = messages.map { m in
            switch m.role {
            case .system: return ["role": "system", "content": m.text]
            case .user: return ["role": "user", "content": m.text]
            case .tool:
                return ["role": "tool", "name": m.toolName ?? "tool", "tool_call_id": m.toolCalls.first?.id ?? m.id.uuidString, "content": m.text]
            case .assistant:
                var obj: [String: Any] = ["role": "assistant"]
                if !m.text.isEmpty { obj["content"] = m.text }
                if !m.toolCalls.isEmpty {
                    obj["tool_calls"] = m.toolCalls.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.argumentsJSON]] }
                }
                return obj
            }
        }
        var root: [String: Any] = [
            "model": modelID, "messages": encodedMessages, "stream": stream,
            "max_tokens": parameters.maxTokens, "temperature": parameters.temperature, "top_p": parameters.topP,
        ]
        if !parameters.stopSequences.isEmpty { root["stop"] = parameters.stopSequences }
        if !tools.isEmpty {
            root["tools"] = tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.parametersObject]] }
        }
        for (key, value) in extraFields { root[key] = value }
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    public static func decodeStreamChunk(_ data: Data) throws -> OpenAIStreamDelta {
        struct Chunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable {
                    struct ToolCall: Decodable { struct Function: Decodable { let name: String?; let arguments: String? }; let index: Int?; let id: String?; let function: Function? }
                    let content: String?; let reasoning_content: String?; let tool_calls: [ToolCall]?
                }
                let delta: Delta?; let finish_reason: String?
            }
            struct Usage: Decodable { let completion_tokens: Int? }
            struct Cost: Decodable { let usd: Decimal? }
            struct StreamErrorObject: Decodable { let message: String?; let error: String?; let type: String? }
            enum StreamErrorPayload: Decodable {
                case text(String)
                case object(StreamErrorObject)

                var message: String {
                    switch self {
                    case .text(let s): return s
                    case .object(let o): return o.message ?? o.error ?? o.type ?? "Upstream streaming error."
                    }
                }

                init(from decoder: any Decoder) throws {
                    let c = try decoder.singleValueContainer()
                    if let s = try? c.decode(String.self) { self = .text(s); return }
                    self = .object(try c.decode(StreamErrorObject.self))
                }
            }
            let choices: [Choice]?; let usage: Usage?; let cost: Cost?; let error: StreamErrorPayload?
        }

        let decoded = try RegentsJSON.decode(Chunk.self, from: data)
        let first = decoded.choices?.first
        let toolDeltas = (first?.delta?.tool_calls ?? []).map {
            OpenAIStreamDelta.ToolDelta(index: $0.index ?? 0, id: $0.id, name: $0.function?.name, argumentsChunk: $0.function?.arguments)
        }
        return OpenAIStreamDelta(
            contentDelta: first?.delta?.content, reasoningDelta: first?.delta?.reasoning_content, toolCallDeltas: toolDeltas,
            finishReason: first?.finish_reason, completionTokens: decoded.usage?.completion_tokens, costUSD: decoded.cost?.usd,
            errorMessage: decoded.error?.message
        )
    }

    static func runStream(
        transport: any RemoteTransport,
        trackTTFT: Bool = false,
        onRequestSent: @escaping @Sendable () async -> Void,
        makeRequest: @escaping @Sendable () async throws -> RemoteHTTPRequest,
        mapHTTPError: @escaping @Sendable (Int, Data) -> any Error
    ) -> AsyncThrowingStream<StreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let startedAt = trackTTFT ? ContinuousClock.now : nil
                    let request = try await makeRequest()
                    try Task.checkCancellation()
                    let response = try await transport.send(request, onRequestSent: onRequestSent)
                    guard response.status == 200 else { throw mapHTTPError(response.status, try await response.readAll()) }

                    var parser = SSEEventParser()
                    var toolAccumulator = OpenAIToolCallAccumulator()
                    var tokens: Int?; var costUSD: Decimal?; var firstTokenTime: Duration?
                    var sawFinish = false

                    func emitFinish(includeTTFT: Bool, cleanTermination: Bool) throws {
                        let calls = try toolAccumulator.finalizeValidated(requireCompleteJSON: !cleanTermination)
                        for call in calls { continuation.yield(.toolCall(call)) }
                        let ttft = includeTTFT ? firstTokenTime.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 } : nil
                        continuation.yield(.completed(GenerationMetrics(timeToFirstTokenSeconds: ttft, generatedTokens: tokens, costUSD: costUSD)))
                        continuation.finish()
                    }

                    func processEvent(_ event: String) throws -> Bool {
                        if event == "[DONE]" {
                            sawFinish = true
                            try emitFinish(includeTTFT: trackTTFT, cleanTermination: true)
                            return true
                        }
                        let delta = try decodeStreamChunk(Data(event.utf8))
                        if let errMsg = delta.errorMessage, !errMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            throw OpenAIStreamError.providerError(errMsg)
                        }
                        if delta.finishReason != nil { sawFinish = true }
                        if let think = delta.reasoningDelta, !think.isEmpty {
                            if let startedAt, firstTokenTime == nil { firstTokenTime = startedAt.duration(to: .now) }
                            continuation.yield(.thinking(think))
                        }
                        if let text = delta.contentDelta, !text.isEmpty {
                            if let startedAt, firstTokenTime == nil { firstTokenTime = startedAt.duration(to: .now) }
                            continuation.yield(.text(text))
                        }
                        toolAccumulator.ingest(delta.toolCallDeltas)
                        tokens = delta.completionTokens ?? tokens
                        costUSD = delta.costUSD ?? costUSD
                        return false
                    }

                    for try await chunk in response.body {
                        for event in parser.append(chunk) {
                            if try processEvent(event) { return }
                        }
                    }
                    for event in parser.finish() {
                        if try processEvent(event) { return }
                    }
                    try emitFinish(includeTTFT: trackTTFT, cleanTermination: sawFinish)
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public struct OpenAIToolCallAccumulator: Sendable {
    private struct Partial: Sendable { var id: String; var name: String; var args: String }
    private var partials: [Int: Partial] = [:]

    public init() {}

    public mutating func ingest(_ deltas: [OpenAIStreamDelta.ToolDelta]) {
        for delta in deltas {
            var current = partials[delta.index] ?? Partial(id: delta.id ?? UUID().uuidString, name: "", args: "")
            if let id = delta.id, !id.isEmpty { current.id = id }
            if let name = delta.name { current.name += name }
            if let args = delta.argumentsChunk { current.args += args }
            partials[delta.index] = current
        }
    }

    public func finalize() -> [ChatToolCall] {
        partials.keys.sorted().compactMap { index in
            guard let item = partials[index], !item.name.isEmpty else { return nil }
            return ChatToolCall(id: item.id, name: item.name, argumentsJSON: item.args.isEmpty ? "{}" : item.args)
        }
    }

    public func finalizeValidated(requireCompleteJSON: Bool) throws -> [ChatToolCall] {
        try partials.keys.sorted().compactMap { index in
            guard let item = partials[index], !item.name.isEmpty else { return nil }
            let args = item.args.trimmingCharacters(in: .whitespacesAndNewlines)
            if requireCompleteJSON && !args.isEmpty {
                guard let data = args.data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: data)) != nil else {
                    throw OpenAIStreamError.truncatedToolCall(item.name)
                }
            }
            return ChatToolCall(id: item.id, name: item.name, argumentsJSON: args.isEmpty ? "{}" : args)
        }
    }
}

// MARK: - Boundless (Tempo USDC.e MPP + Cloak Gateway Seam)

public struct BoundlessModel: Codable, Sendable, Equatable, Identifiable {
    public let id: String; public let ownedBy: String
    public let inputUSDPerMillion: Double; public let outputUSDPerMillion: Double
    public var displayName: String { id.split(separator: "/").last.map(String.init) ?? id }

    public init(id: String, ownedBy: String, inputUSDPerMillion: Double, outputUSDPerMillion: Double) {
        self.id = id; self.ownedBy = ownedBy; self.inputUSDPerMillion = inputUSDPerMillion; self.outputUSDPerMillion = outputUSDPerMillion
    }
}

public protocol BoundlessMPPPayer: Sendable {
    func complete(requestBody: Data) async throws -> Data
    func complete(requestBody: Data, onRequestSent: @escaping @Sendable () async -> Void) async throws -> Data
}

public extension BoundlessMPPPayer {
    func complete(requestBody: Data, onRequestSent: @escaping @Sendable () async -> Void) async throws -> Data { try await complete(requestBody: requestBody) }
}

public enum BoundlessAuth: Sendable { case tempoMPP(any BoundlessMPPPayer), bearerGateway(endpointURL: URL, apiKey: String) }

public enum BoundlessError: Error, LocalizedError, Sendable {
    case notConfigured, insufficientTempoFunds, paymentChallengeFailed(String), http(Int, String), decoding(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Configure a Boundless Tempo USDC.e wallet or Cloak gateway in Settings → Private Cloud."
        case .insufficientTempoFunds: "Not enough Tempo USDC.e to pay for this Boundless request."
        case .paymentChallengeFailed(let detail): "Boundless MPP payment failed: \(detail)"
        case .http(let code, let detail): "Boundless error (\(code)): \(detail)"
        case .decoding(let detail): "Could not decode Boundless response: \(detail)"
        }
    }
}

public struct BoundlessClient: Sendable {
    public static let mppRoot = "https://api.inference.boundless.network/mpp"
    public static let tempoChainID: UInt64 = 4217
    public static let tempoUSDCEContract = "0x20c000000000000000000000b9537d11c60e8b50"
    private let transport: any RemoteTransport

    public init(transport: any RemoteTransport = DirectHTTPSTransport()) { self.transport = transport }

    public func fetchModels() async throws -> [BoundlessModel] {
        struct Payload: Decodable {
            struct Pricing: Decodable { let input: Double?; let output: Double? }
            struct Entry: Decodable { let id: String; let owned_by: String?; let pricing: Pricing? }
            let data: [Entry]
        }
        let payload: Payload = try await transport.sendJSON(
            RemoteHTTPRequest(method: "GET", url: URL(string: Self.mppRoot + "/v1/models")!),
            decodingError: { _ in BoundlessError.decoding("models list") },
            httpError: { BoundlessError.http($0, String(decoding: $1.prefix(200), as: UTF8.self)) }
        )
        return payload.data.map {
            BoundlessModel(id: $0.id, ownedBy: $0.owned_by ?? "boundless",
                           inputUSDPerMillion: $0.pricing?.input ?? 0, outputUSDPerMillion: $0.pricing?.output ?? 0)
        }
    }

    public func streamChat(
        modelID: String, messages: [ChatMessage], tools: [RegentsToolSpec], auth: BoundlessAuth,
        parameters: InferenceParameters = .balanced, onRequestSent: @escaping @Sendable () async -> Void = {}
    ) -> AsyncThrowingStream<StreamEvent, any Error> {
        switch auth {
        case .bearerGateway(let endpointURL, let apiKey):
            return OpenAIChatCodec.runStream(transport: transport, onRequestSent: onRequestSent) {
                let body = try OpenAIChatCodec.encodeRequest(modelID: modelID, messages: messages, tools: tools, stream: true, parameters: parameters)
                return RemoteHTTPRequest(method: "POST", url: endpointURL,
                                         headers: ["content-type": "application/json", "authorization": "Bearer \(apiKey)"], body: body)
            } mapHTTPError: { status, errData in
                status == 402 ? BoundlessError.insufficientTempoFunds : BoundlessError.http(status, String(decoding: errData.prefix(200), as: UTF8.self))
            }
        case .tempoMPP(let payer):
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        let body = try OpenAIChatCodec.encodeRequest(modelID: modelID, messages: messages, tools: tools, stream: false, parameters: parameters)
                        try Task.checkCancellation()
                        try emitNonStreamingCompletion(try await payer.complete(requestBody: body, onRequestSent: onRequestSent), to: continuation)
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    private func emitNonStreamingCompletion(_ data: Data, to continuation: AsyncThrowingStream<StreamEvent, any Error>.Continuation) throws {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    struct ToolCall: Decodable { struct Function: Decodable { let name: String; let arguments: String }; let id: String?; let function: Function }
                    let content: String?; let reasoning_content: String?; let tool_calls: [ToolCall]?
                }
                let message: Message
            }
            struct Usage: Decodable { let completion_tokens: Int? }
            let choices: [Choice]; let usage: Usage?
        }

        let decoded = try RegentsJSON.decode(Completion.self, from: data)
        guard let message = decoded.choices.first?.message else { throw BoundlessError.decoding("empty completion choices") }
        if let thinking = message.reasoning_content, !thinking.isEmpty { continuation.yield(.thinking(thinking)) }
        if let text = message.content, !text.isEmpty { continuation.yield(.text(text)) }
        for call in message.tool_calls ?? [] {
            continuation.yield(.toolCall(ChatToolCall(id: call.id ?? UUID().uuidString, name: call.function.name, argumentsJSON: call.function.arguments)))
        }
        continuation.yield(.completed(GenerationMetrics(generatedTokens: decoded.usage?.completion_tokens)))
    }
}
