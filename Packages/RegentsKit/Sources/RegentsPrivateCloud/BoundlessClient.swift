import Foundation
import RegentsCore

// MARK: - OpenAI-Compatible Streaming Codec (Shared by Venice & Boundless)

public struct OpenAIStreamDelta: Sendable {
    public struct ToolDelta: Sendable {
        public let index: Int
        public let id: String?
        public let name: String?
        public let argumentsChunk: String?
    }

    public let contentDelta: String?
    public let reasoningDelta: String?
    public let toolCallDeltas: [ToolDelta]
    public let finishReason: String?
    public let completionTokens: Int?
    public let costUSD: Decimal?
}

public enum OpenAIChatCodec {
    public static func encodeRequest(
        modelID: String,
        messages: [ChatMessage],
        tools: [RegentsToolSpec],
        stream: Bool = true,
        parameters: InferenceParameters = .balanced,
        extraFields: [String: Any] = [:]
    ) throws -> Data {
        var encodedMessages: [[String: Any]] = []
        for message in messages {
            switch message.role {
            case .system:
                encodedMessages.append(["role": "system", "content": message.text])
            case .user:
                encodedMessages.append(["role": "user", "content": message.text])
            case .tool:
                encodedMessages.append([
                    "role": "tool",
                    "name": message.toolName ?? "tool",
                    "tool_call_id": message.toolCalls.first?.id ?? message.id.uuidString,
                    "content": message.text,
                ])
            case .assistant:
                var obj: [String: Any] = ["role": "assistant"]
                if !message.text.isEmpty {
                    obj["content"] = message.text
                }
                if !message.toolCalls.isEmpty {
                    obj["tool_calls"] = message.toolCalls.map { call in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": [
                                "name": call.name,
                                "arguments": call.argumentsJSON,
                            ],
                        ]
                    }
                }
                encodedMessages.append(obj)
            }
        }

        var root: [String: Any] = [
            "model": modelID,
            "messages": encodedMessages,
            "stream": stream,
            "max_tokens": parameters.maxTokens,
            "temperature": parameters.temperature,
            "top_p": parameters.topP,
        ]
        if !parameters.stopSequences.isEmpty {
            root["stop"] = parameters.stopSequences
        }
        if !tools.isEmpty {
            root["tools"] = tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersObject,
                    ],
                ]
            }
        }
        for (key, value) in extraFields {
            root[key] = value
        }

        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    public static func decodeStreamChunk(_ data: Data) throws -> OpenAIStreamDelta {
        struct Chunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable {
                    struct ToolCall: Decodable {
                        struct Function: Decodable {
                            let name: String?
                            let arguments: String?
                        }
                        let index: Int?
                        let id: String?
                        let function: Function?
                    }
                    let content: String?
                    let reasoning_content: String?
                    let tool_calls: [ToolCall]?
                }
                let delta: Delta?
                let finish_reason: String?
            }
            struct Usage: Decodable { let completion_tokens: Int? }
            struct Cost: Decodable { let usd: Decimal? }

            let choices: [Choice]?
            let usage: Usage?
            let cost: Cost?
        }

        let decoded = try JSONDecoder().decode(Chunk.self, from: data)
        let first = decoded.choices?.first
        let toolDeltas = (first?.delta?.tool_calls ?? []).map { tc in
            OpenAIStreamDelta.ToolDelta(
                index: tc.index ?? 0,
                id: tc.id,
                name: tc.function?.name,
                argumentsChunk: tc.function?.arguments
            )
        }
        return OpenAIStreamDelta(
            contentDelta: first?.delta?.content,
            reasoningDelta: first?.delta?.reasoning_content,
            toolCallDeltas: toolDeltas,
            finishReason: first?.finish_reason,
            completionTokens: decoded.usage?.completion_tokens,
            costUSD: decoded.cost?.usd
        )
    }
}

public struct OpenAIToolCallAccumulator: Sendable {
    private struct Partial: Sendable {
        var id: String
        var name: String
        var args: String
    }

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
            let args = item.args.isEmpty ? "{}" : item.args
            return ChatToolCall(id: item.id, name: item.name, argumentsJSON: args)
        }
    }
}

// MARK: - Boundless (Tempo USDC.e MPP + Cloak Gateway Seam)

public struct BoundlessModel: Sendable, Equatable, Identifiable {
    public let id: String
    public let ownedBy: String
    public let inputUSDPerMillion: Double
    public let outputUSDPerMillion: Double

    public var displayName: String {
        let short = id.split(separator: "/").last.map(String.init) ?? id
        return short
    }

    public init(id: String, ownedBy: String, inputUSDPerMillion: Double, outputUSDPerMillion: Double) {
        self.id = id
        self.ownedBy = ownedBy
        self.inputUSDPerMillion = inputUSDPerMillion
        self.outputUSDPerMillion = outputUSDPerMillion
    }
}

/// Payment seam for Boundless inference:
/// 1. `.tempoMPP(BoundlessMPPPayer)` — native in-process Tempo mainnet (`chain 4217`)
///    `USDC.e` MPP payment channel (same protocol as Cloak's `cloak-sender`).
/// 2. `.cloakGateway(baseURL:apiKey:)` — connects to a user-configured HTTPS Cloak /
///    Boundless gateway carrying bearer auth.
public protocol BoundlessMPPPayer: Sendable {
    func complete(requestBody: Data) async throws -> Data
    func complete(requestBody: Data, onRequestSent: @escaping @Sendable () async -> Void) async throws -> Data
}

public extension BoundlessMPPPayer {
    func complete(requestBody: Data, onRequestSent: @escaping @Sendable () async -> Void) async throws -> Data {
        try await complete(requestBody: requestBody)
    }
}

public enum BoundlessAuth: Sendable {
    case tempoMPP(any BoundlessMPPPayer)
    case bearerGateway(endpointURL: URL, apiKey: String)
}

public enum BoundlessError: Error, LocalizedError, Sendable {
    case notConfigured
    case insufficientTempoFunds
    case paymentChallengeFailed(String)
    case http(Int, String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Configure a Boundless Tempo USDC.e wallet or Cloak gateway in Settings → Private Cloud."
        case .insufficientTempoFunds:
            "Not enough Tempo USDC.e to pay for this Boundless request."
        case .paymentChallengeFailed(let detail):
            "Boundless MPP payment failed: \(detail)"
        case .http(let code, let detail):
            "Boundless error (\(code)): \(detail)"
        case .decoding(let detail):
            "Could not decode Boundless response: \(detail)"
        }
    }
}

public struct BoundlessClient: Sendable {
    public static let mppRoot = "https://api.inference.boundless.network/mpp"
    public static let tempoChainID: UInt64 = 4217
    public static let tempoUSDCEContract = "0x20c000000000000000000000b9537d11c60e8b50"

    private let transport: any RemoteTransport

    public init(transport: any RemoteTransport = DirectHTTPSTransport()) {
        self.transport = transport
    }

    /// Reads the public Boundless model catalog directly from `/mpp/v1/models`.
    public func fetchModels() async throws -> [BoundlessModel] {
        let url = URL(string: Self.mppRoot + "/v1/models")!
        let response = try await transport.send(RemoteHTTPRequest(method: "GET", url: url))
        let data = try await response.readAll()
        guard response.status == 200 else {
            throw BoundlessError.http(response.status, String(decoding: data.prefix(200), as: UTF8.self))
        }
        struct Payload: Decodable {
            struct Pricing: Decodable { let input: Double?; let output: Double? }
            struct Entry: Decodable {
                let id: String
                let owned_by: String?
                let pricing: Pricing?
            }
            let data: [Entry]
        }
        guard let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw BoundlessError.decoding("models list")
        }
        return decoded.data.map {
            BoundlessModel(
                id: $0.id,
                ownedBy: $0.owned_by ?? "boundless",
                inputUSDPerMillion: $0.pricing?.input ?? 0,
                outputUSDPerMillion: $0.pricing?.output ?? 0
            )
        }
    }

    public func streamChat(
        modelID: String,
        messages: [ChatMessage],
        tools: [RegentsToolSpec],
        auth: BoundlessAuth,
        parameters: InferenceParameters = .balanced,
        onRequestSent: @escaping @Sendable () async -> Void = {}
    ) -> AsyncThrowingStream<StreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch auth {
                    case .tempoMPP(let payer):
                        let body = try OpenAIChatCodec.encodeRequest(
                            modelID: modelID,
                            messages: messages,
                            tools: tools,
                            stream: false,
                            parameters: parameters
                        )
                        try Task.checkCancellation()
                        let completionData = try await payer.complete(requestBody: body, onRequestSent: onRequestSent)
                        try emitNonStreamingCompletion(completionData, to: continuation)
                        continuation.finish()

                    case .bearerGateway(let endpointURL, let apiKey):
                        let body = try OpenAIChatCodec.encodeRequest(
                            modelID: modelID,
                            messages: messages,
                            tools: tools,
                            stream: true,
                            parameters: parameters
                        )
                        let req = RemoteHTTPRequest(
                            method: "POST",
                            url: endpointURL,
                            headers: [
                                "content-type": "application/json",
                                "authorization": "Bearer \(apiKey)",
                            ],
                            body: body
                        )
                        try Task.checkCancellation()
                        let response = try await transport.send(req, onRequestSent: onRequestSent)
                        guard response.status == 200 else {
                            let errData = try await response.readAll()
                            if response.status == 402 { throw BoundlessError.insufficientTempoFunds }
                            throw BoundlessError.http(response.status, String(decoding: errData.prefix(200), as: UTF8.self))
                        }

                        var parser = SSEEventParser()
                        var toolAccumulator = OpenAIToolCallAccumulator()
                        var tokens: Int?
                        for try await chunk in response.body {
                            for event in parser.append(chunk) {
                                if event == "[DONE]" {
                                    for call in toolAccumulator.finalize() {
                                        continuation.yield(.toolCall(call))
                                    }
                                    continuation.yield(.completed(GenerationMetrics(generatedTokens: tokens)))
                                    continuation.finish()
                                    return
                                }
                                let delta = try OpenAIChatCodec.decodeStreamChunk(Data(event.utf8))
                                if let think = delta.reasoningDelta, !think.isEmpty { continuation.yield(.thinking(think)) }
                                if let text = delta.contentDelta, !text.isEmpty { continuation.yield(.text(text)) }
                                toolAccumulator.ingest(delta.toolCallDeltas)
                                if let count = delta.completionTokens { tokens = count }
                            }
                        }
                        for call in toolAccumulator.finalize() {
                            continuation.yield(.toolCall(call))
                        }
                        continuation.yield(.completed(GenerationMetrics(generatedTokens: tokens)))
                        continuation.finish()
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func emitNonStreamingCompletion(
        _ data: Data,
        to continuation: AsyncThrowingStream<StreamEvent, any Error>.Continuation
    ) throws {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    struct ToolCall: Decodable {
                        struct Function: Decodable { let name: String; let arguments: String }
                        let id: String?
                        let function: Function
                    }
                    let content: String?
                    let reasoning_content: String?
                    let tool_calls: [ToolCall]?
                }
                let message: Message
            }
            struct Usage: Decodable { let completion_tokens: Int? }
            let choices: [Choice]
            let usage: Usage?
        }

        let decoded = try JSONDecoder().decode(Completion.self, from: data)
        guard let message = decoded.choices.first?.message else {
            throw BoundlessError.decoding("empty completion choices")
        }
        if let thinking = message.reasoning_content, !thinking.isEmpty {
            continuation.yield(.thinking(thinking))
        }
        if let text = message.content, !text.isEmpty {
            continuation.yield(.text(text))
        }
        for call in message.tool_calls ?? [] {
            continuation.yield(.toolCall(ChatToolCall(
                id: call.id ?? UUID().uuidString,
                name: call.function.name,
                argumentsJSON: call.function.arguments
            )))
        }
        continuation.yield(.completed(GenerationMetrics(generatedTokens: decoded.usage?.completion_tokens)))
    }
}
