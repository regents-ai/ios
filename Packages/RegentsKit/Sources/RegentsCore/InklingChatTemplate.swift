import Foundation

/// Exact Swift implementation of `chat_template.jinja` shipped with
/// `shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB`.
public enum InklingChatTemplate {
    public static let eosTokenID = 200_006
    public static let padTokenID = 199_999
    /// A section's <|end_message|> can be followed by another section in the same response.
    public static let endOfTurnTokenIDs: Set<Int> = [eosTokenID, padTokenID]

    public static let systemToken = "<|message_system|>"
    public static let userToken = "<|message_user|>"
    public static let modelToken = "<|message_model|>"
    public static let toolToken = "<|message_tool|>"
    public static let contentText = "<|content_text|>"
    public static let contentThinking = "<|content_thinking|>"
    public static let contentXML = "<|content_xml|>"
    public static let contentInvokeToolJSON = "<|content_invoke_tool_json|>"
    public static let endMessage = "<|end_message|>"
    public static let endSampling = "<|content_model_end_sampling|>"

    public static func renderPrompt(
        messages: [ChatMessage],
        reasoningEffort: ReasoningEffort,
        tools: [RegentsToolSpec]
    ) -> String {
        var output = ""

        if !tools.isEmpty {
            let specsJSON = encodeToolsJSON(tools)
            output += "\(systemToken)tool_declare\(contentXML)\(specsJSON)\(endMessage)"
        }

        var effortEmitted = false
        let effortLine = "\(systemToken)\(contentText)Thinking effort level: \(reasoningEffort.templateValue)\(endMessage)"

        for message in messages {
            if !effortEmitted && message.role != .system {
                output += effortLine
                effortEmitted = true
            }

            switch message.role {
            case .system:
                output += "\(systemToken)\(contentText)\(message.text)\(endMessage)"

            case .user:
                output += "\(userToken)\(contentText)\(message.effectivePromptText)\(endMessage)"

            case .tool:
                let name = message.toolName ?? ""
                output += "\(toolToken)\(name)\(contentText)\(message.text)\(endMessage)"

            case .assistant:
                if let thinking = message.thinking, !thinking.isEmpty {
                    output += "\(modelToken)\(contentThinking)\(thinking)\(endMessage)"
                }
                if !message.text.isEmpty || (message.toolCalls.isEmpty && (message.thinking ?? "").isEmpty) {
                    output += "\(modelToken)\(contentText)\(message.text)\(endMessage)"
                }
                for call in message.toolCalls {
                    let canonical = canonicalInvokePayload(name: call.name, argumentsJSON: call.argumentsJSON)
                    output += "\(modelToken)\(call.name)\(contentInvokeToolJSON)\(canonical)\(endMessage)"
                }
                output += endSampling
            }
        }

        if !effortEmitted {
            output += effortLine
        }

        return output
    }

    private static func encodeToolsJSON(_ tools: [RegentsToolSpec]) -> String {
        let objects: [[String: Any]] = tools.map { tool in
            [
                "description": tool.description,
                "name": tool.name,
                "parameters": tool.parametersObject,
                "type": "function",
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return json
    }

    private static func canonicalInvokePayload(name: String, argumentsJSON: String) -> String {
        let parsedArgs: Any = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let payload: [String: Any] = ["name": name, "args": parsedArgs]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{\"name\":\"\(name)\",\"args\":{}}"
        }
        return json
    }
}

/// Incremental streaming parser for Inkling-2-Mini output tokens.
/// Separates `<|content_thinking|>`, `<|content_text|>`, and
/// `<|content_invoke_tool_json|>` envelopes cleanly while preventing partial
/// protocol tags from leaking into visible UI text.
public struct InklingStreamParser: Sendable {
    private enum Mode: Sendable {
        case header
        case thinking
        case text
        case toolJSON
    }

    private var mode: Mode = .header
    private var buffer = ""
    private var toolPayload = ""

    private static let maxTagLength = 32

    public init() {}

    public mutating func push(_ piece: String) -> [StreamEvent] {
        buffer += piece
        return drain(final: false)
    }

    public mutating func finish() -> [StreamEvent] {
        drain(final: true)
    }

    private mutating func drain(final: Bool) -> [StreamEvent] {
        var events: [StreamEvent] = []

        while !buffer.isEmpty {
            switch mode {
            case .header:
                let candidates: [(Range<String.Index>, Mode?)] = [
                    buffer.range(of: InklingChatTemplate.contentThinking).map { ($0, .thinking) },
                    buffer.range(of: InklingChatTemplate.contentText).map { ($0, .text) },
                    buffer.range(of: InklingChatTemplate.contentInvokeToolJSON).map { ($0, .toolJSON) },
                    buffer.range(of: InklingChatTemplate.endSampling).map { ($0, nil) },
                ].compactMap { $0 }

                if let earliest = candidates.min(by: { $0.0.lowerBound < $1.0.lowerBound }) {
                    buffer.removeSubrange(..<earliest.0.upperBound)
                    if let nextMode = earliest.1 {
                        if nextMode == .toolJSON { toolPayload = "" }
                        mode = nextMode
                    }
                } else if final {
                    // Fallback if a model omits protocol headers completely.
                    let stripped = stripOrphanTags(buffer)
                    buffer = ""
                    if !stripped.isEmpty {
                        events.append(.text(stripped))
                    }
                } else {
                    // Wait for enough bytes to identify the opening content tag.
                    return events
                }

            case .thinking:
                if let range = buffer.range(of: InklingChatTemplate.endMessage) {
                    let chunk = String(buffer[..<range.lowerBound])
                    if !chunk.isEmpty { events.append(.thinking(chunk)) }
                    buffer.removeSubrange(..<range.upperBound)
                    mode = .header
                } else if final {
                    let chunk = stripOrphanTags(buffer)
                    buffer = ""
                    if !chunk.isEmpty { events.append(.thinking(chunk)) }
                } else {
                    let safeCount = safeFlushLength(for: buffer)
                    if safeCount > 0 {
                        let splitIndex = buffer.index(buffer.startIndex, offsetBy: safeCount)
                        events.append(.thinking(String(buffer[..<splitIndex])))
                        buffer.removeSubrange(..<splitIndex)
                    }
                    return events
                }

            case .text:
                if let range = buffer.range(of: InklingChatTemplate.endMessage) {
                    let chunk = String(buffer[..<range.lowerBound])
                    if !chunk.isEmpty { events.append(.text(chunk)) }
                    buffer.removeSubrange(..<range.upperBound)
                    mode = .header
                } else if let range = buffer.range(of: InklingChatTemplate.endSampling) {
                    let chunk = String(buffer[..<range.lowerBound])
                    if !chunk.isEmpty { events.append(.text(chunk)) }
                    buffer.removeSubrange(..<range.upperBound)
                    mode = .header
                } else if final {
                    let chunk = stripOrphanTags(buffer)
                    buffer = ""
                    if !chunk.isEmpty { events.append(.text(chunk)) }
                } else {
                    let safeCount = safeFlushLength(for: buffer)
                    if safeCount > 0 {
                        let splitIndex = buffer.index(buffer.startIndex, offsetBy: safeCount)
                        events.append(.text(String(buffer[..<splitIndex])))
                        buffer.removeSubrange(..<splitIndex)
                    }
                    return events
                }

            case .toolJSON:
                if let range = buffer.range(of: InklingChatTemplate.endMessage) {
                    toolPayload += buffer[..<range.lowerBound]
                    buffer.removeSubrange(..<range.upperBound)
                    if let call = Self.parseToolCall(toolPayload) {
                        events.append(.toolCall(call))
                    }
                    toolPayload = ""
                    mode = .header
                } else if final {
                    toolPayload += buffer
                    buffer = ""
                    if let call = Self.parseToolCall(toolPayload) {
                        events.append(.toolCall(call))
                    }
                    toolPayload = ""
                    mode = .header
                } else {
                    let safeCount = safeFlushLength(for: buffer)
                    if safeCount > 0 {
                        let splitIndex = buffer.index(buffer.startIndex, offsetBy: safeCount)
                        toolPayload += buffer[..<splitIndex]
                        buffer.removeSubrange(..<splitIndex)
                    }
                    return events
                }
            }
        }

        return events
    }

    private func safeFlushLength(for text: String) -> Int {
        guard let marker = text.lastIndex(of: "<") else {
            return text.count
        }
        let tailLen = text.distance(from: marker, to: text.endIndex)
        if tailLen <= Self.maxTagLength {
            return text.distance(from: text.startIndex, to: marker)
        }
        return text.count
    }

    private func stripOrphanTags(_ raw: String) -> String {
        let tags = [
            InklingChatTemplate.modelToken,
            InklingChatTemplate.contentText,
            InklingChatTemplate.contentThinking,
            InklingChatTemplate.endMessage,
            InklingChatTemplate.endSampling,
            "<|content_invoke_tool_text|>",
            "<|content_tool_error|>",
        ]
        return tags.reduce(raw) { acc, tag in acc.replacingOccurrences(of: tag, with: "") }
    }

    public static func parseToolCall(_ raw: String) -> ChatToolCall? {
        let cleaned = raw
            .replacingOccurrences(of: InklingChatTemplate.contentInvokeToolJSON, with: "")
            .replacingOccurrences(of: InklingChatTemplate.endMessage, with: "")
            .replacingOccurrences(of: InklingChatTemplate.endSampling, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let data = cleaned.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = object["name"] as? String, !name.isEmpty
        else {
            return nil
        }

        let rawArgs = object["args"] ?? object["arguments"] ?? object["parameters"] ?? [:]
        let argsJSON: String
        if let str = rawArgs as? String {
            argsJSON = str
        } else if let encoded = try? JSONSerialization.data(withJSONObject: rawArgs, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let str = String(data: encoded, encoding: .utf8)
        {
            argsJSON = str
        } else {
            argsJSON = "{}"
        }
        return ChatToolCall(name: name, argumentsJSON: argsJSON)
    }
}
