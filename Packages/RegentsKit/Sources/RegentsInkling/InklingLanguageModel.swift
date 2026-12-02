#if compiler(>=6.4) && canImport(FoundationModels)
import Foundation
import FoundationModels
import RegentsCore

/// Runs Foundation Models text sessions on the same local checkpoint as Regents Chat.
@available(iOS 27.0, macOS 27.0, *)
public struct InklingLanguageModel: LanguageModel {
    private let engine: InklingEngine
    private let threadID: UUID
    private let effort: ReasoningEffort
    private let parameters: InferenceParameters
    public let executorConfiguration: URL
    public var capabilities: LanguageModelCapabilities { .init([.reasoning]) }

    public init(engine: InklingEngine, modelDirectory: URL, threadID: UUID = UUID(),
                effort: ReasoningEffort = .medium, parameters: InferenceParameters = .balanced) {
        self.engine = engine
        self.threadID = threadID
        self.effort = effort
        self.parameters = parameters
        executorConfiguration = modelDirectory
    }

    // Session snapshots can coalesce text or omit a reasoning-only turn. The chat
    // inspector needs every original event, including the final device measurements.
    private var generationID: UUID?
    private var onEvent: (@Sendable (StreamEvent) -> Void)?

    public struct Executor: LanguageModelExecutor {
        public init(configuration: URL) {}

        public func respond(to request: LanguageModelExecutorGenerationRequest, model: InklingLanguageModel,
                            streamingInto channel: LanguageModelExecutorGenerationChannel) async throws {
            if request.schema != nil {
                throw LanguageModelError.unsupportedCapability(.init(capability: .guidedGeneration, debugDescription: "Inkling supports free-form text."))
            }
            if !request.enabledToolDefinitions.isEmpty {
                throw LanguageModelError.unsupportedCapability(.init(capability: .toolCalling, debugDescription: "Use Regents Chat to run Regents tools."))
            }
            let options = request.generationOptions
            var parameters = model.parameters
            if let maxTokens = options.maximumResponseTokens { parameters.maxTokens = min(max(1, maxTokens), 8192) }
            if let temperature = options.temperature { parameters.temperature = temperature }
            if let mode = options.samplingMode {
                switch mode.kind {
                case .greedy:
                    parameters.temperature = 0
                case .randomTopK(let k, seed: nil):
                    parameters.topK = k
                    parameters.topP = 1
                    parameters.temperature = options.temperature ?? 1
                case .randomProbabilityThreshold(let p, seed: nil):
                    parameters.topP = p
                    parameters.topK = 0
                    parameters.temperature = options.temperature ?? 1
                default:
                    throw InklingSessionError.unsupportedSampling
                }
            }
            let effort: ReasoningEffort
            switch request.contextOptions.reasoningLevel {
            case nil: effort = model.effort
            case .light: effort = .low
            case .moderate: effort = .medium
            case .deep: effort = .high
            case .custom(let name):
                guard let requested = ReasoningEffort(rawValue: name) else { throw InklingSessionError.unsupportedReasoning }
                effort = requested
            @unknown default: throw InklingSessionError.unsupportedReasoning
            }
            let messages = try InklingLanguageModel.messages(from: request.transcript)
            let events = model.engine.streamChat(
                threadID: model.threadID, generationID: model.generationID ?? request.id, messages: messages,
                effort: effort, tools: [], modelDirectory: model.executorConfiguration, parameters: parameters
            )
            var completion: GenerationMetrics?
            for try await event in events {
                try Task.checkCancellation()
                // Parsed text fragments may split or combine tokenizer outputs. The
                // device's measured totals arrive with completion, never from text length.
                switch event {
                case .thinking(let text):
                    await channel.send(.reasoning(action: .appendText(text, tokenCount: 0)))
                case .text(let text):
                    await channel.send(.response(action: .appendText(text, tokenCount: 0)))
                case .completed(let metrics):
                    completion = metrics
                    if let prompt = metrics.promptTokens, let generated = metrics.generatedTokens,
                       let reasoning = metrics.reasoningTokens, let cached = metrics.cachedPrefixTokens {
                        await channel.send(.response(action: .updateUsage(
                            input: .init(totalTokenCount: prompt, cachedTokenCount: cached),
                            output: .init(totalTokenCount: generated, reasoningTokenCount: reasoning)
                        )))
                    }
                    continue
                case .toolCall:
                    throw LanguageModelError.unsupportedCapability(.init(capability: .toolCalling, debugDescription: "This Inkling session has no tools."))
                }
                model.onEvent?(event)
            }
            try Task.checkCancellation()
            // The engine closes its stream after finishing the turn's cache cleanup.
            if let completion { model.onEvent?(.completed(completion)) }
        }
    }

    /// Returns nil for turns whose native tool history must go through the Regents executor.
    public func chatStream(messages: [ChatMessage], generationID: UUID) -> AsyncThrowingStream<StreamEvent, Error>? {
        guard let prompt = messages.last, prompt.role == .user,
              messages.allSatisfy({ $0.role != .tool && $0.toolCalls.isEmpty }) else { return nil }
        let history = Transcript(entries: messages.dropLast().flatMap(Self.entries))
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var model = self
                    model.generationID = generationID
                    model.onEvent = { event in
                        continuation.yield(event)
                        // A token limit can produce only reasoning. Native completion is valid
                        // even when Foundation Models subsequently reports an empty answer.
                        if case .completed = event { continuation.finish() }
                    }
                    let session = LanguageModelSession(model: model, transcript: history)
                    for try await _ in session.streamResponse(to: prompt.effectivePromptText) {
                        try Task.checkCancellation()
                    }
                    try Task.checkCancellation()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { termination in
                if case .cancelled = termination { task.cancel() }
            }
        }
    }

    private static func entries(for message: ChatMessage) -> [Transcript.Entry] {
        let text = Transcript.Segment.text(.init(content: message.effectivePromptText))
        let id = message.id.uuidString
        switch message.role {
        case .system: return [.instructions(.init(id: id, segments: [text], toolDefinitions: []))]
        case .user: return [.prompt(.init(id: id, segments: [text]))]
        case .assistant:
            let response = Transcript.Entry.response(.init(id: id, metadata: [:], segments: [text]))
            if let thought = message.thinking, !thought.isEmpty {
                return [.reasoning(.init(id: id + "-reasoning", segments: [.text(.init(content: thought))])), response]
            }
            return [response]
        case .tool: return []
        }
    }

    static func messages(from transcript: Transcript) throws -> [ChatMessage] {
        var messages: [ChatMessage] = []
        for entry in transcript {
            func text(_ segments: [Transcript.Segment]) throws -> String {
                try segments.map {
                    guard case .text(let segment) = $0 else {
                        throw LanguageModelError.unsupportedTranscriptContent(.init(unsupportedContent: [entry], debugDescription: "Inkling accepts text segments."))
                    }
                    return segment.content
                }.joined()
            }
            switch entry {
            case .instructions(let instructions):
                messages.append(try ChatMessage(role: .system, text: text(instructions.segments)))
            case .prompt(let prompt):
                messages.append(try ChatMessage(role: .user, text: text(prompt.segments)))
            case .reasoning(let reasoning):
                messages.append(try ChatMessage(role: .assistant, text: "", thinking: text(reasoning.segments)))
            case .response(let response):
                let content = try text(response.segments)
                if let last = messages.indices.last, messages[last].thinking != nil, messages[last].text.isEmpty {
                    messages[last].text = content
                } else {
                    messages.append(ChatMessage(role: .assistant, text: content))
                }
            default:
                throw LanguageModelError.unsupportedTranscriptContent(.init(unsupportedContent: [entry], debugDescription: "This Inkling session accepts text conversations."))
            }
        }
        return messages
    }
}

private enum InklingSessionError: LocalizedError {
    case unsupportedSampling
    case unsupportedReasoning
    var errorDescription: String? {
        switch self {
        case .unsupportedSampling: "Inkling supports greedy, top-k and top-p sampling without a fixed seed."
        case .unsupportedReasoning: "Inkling supports none, low, medium and high reasoning effort."
        }
    }
}
#endif
