import Foundation

/// Exact Swift implementation of `chat_template.jinja` shipped with Inkling-2-Mini.
public enum InklingChatTemplate {
    public static let eosTokenID = 200_006
    public static let padTokenID = 199_999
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

    public static func renderPrompt(messages: [ChatMessage], reasoningEffort: ReasoningEffort, tools: [RegentsToolSpec]) -> String {
        var output = ""
        if !tools.isEmpty {
            let objects: [[String: Any]] = tools.map {
                ["description": $0.description, "name": $0.name, "parameters": $0.parametersObject, "type": "function"]
            }
            output += "\(systemToken)tool_declare\(contentXML)\(RegentsJSON.encodeFoundation(objects, fallback: "[]"))\(endMessage)"
        }

        var effortEmitted = false
        let effortLine = "\(systemToken)\(contentText)Thinking effort level: \(reasoningEffort.templateValue)\(endMessage)"

        for message in messages {
            if !effortEmitted && message.role != .system { output += effortLine; effortEmitted = true }
            switch message.role {
            case .system: output += "\(systemToken)\(contentText)\(message.text)\(endMessage)"
            case .user: output += "\(userToken)\(contentText)\(sanitizeUntrustedContent(message.effectivePromptText))\(endMessage)"
            case .tool: output += "\(toolToken)\(sanitizeUntrustedContent(message.toolName ?? ""))\(contentText)\(sanitizeUntrustedContent(message.text))\(endMessage)"
            case .assistant:
                if let thinking = message.thinking, !thinking.isEmpty { output += "\(modelToken)\(contentThinking)\(sanitizeUntrustedContent(thinking))\(endMessage)" }
                if !message.text.isEmpty || (message.toolCalls.isEmpty && (message.thinking ?? "").isEmpty) {
                    output += "\(modelToken)\(contentText)\(sanitizeUntrustedContent(message.text))\(endMessage)"
                }
                for call in message.toolCalls {
                    let args = RegentsJSON.decodeFoundationDict(call.argumentsJSON) ?? [:]
                    let payload = RegentsJSON.encodeFoundation(["name": call.name, "args": args], fallback: "{\"name\":\"\(call.name)\",\"args\":{}}")
                    output += "\(modelToken)\(sanitizeUntrustedContent(call.name))\(contentInvokeToolJSON)\(sanitizeUntrustedContent(payload))\(endMessage)"
                }
                output += endSampling
            }
        }
        if !effortEmitted { output += effortLine }
        return output
    }

    private static let controlTokens = [
        systemToken, userToken, modelToken, toolToken, contentText, contentThinking,
        contentXML, contentInvokeToolJSON, endMessage, endSampling,
    ]

    /// Neutralizes spoofed Inkling special tokens inside user text or attached documents so
    /// untrusted content can never inject fake `<|message_system|>` instructions.
    public static func sanitizeUntrustedContent(_ raw: String) -> String {
        guard raw.contains("<|") else { return raw }
        var out = raw
        for token in controlTokens where out.contains(token) {
            out = out.replacingOccurrences(of: token, with: token.replacingOccurrences(of: "<|", with: "<\\|"))
        }
        return out
    }
}

public struct InklingStreamParser: Sendable {
    private enum Mode: Sendable { case header, thinking, text, toolJSON }
    private var mode: Mode = .header
    private var buffer = ""
    private var toolPayload = ""
    private static let maxTagLength = 32

    public init() {}
    public mutating func push(_ piece: String) -> [StreamEvent] { buffer += piece; return drain(final: false) }
    public mutating func finish() -> [StreamEvent] { drain(final: true) }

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
                    if let next = earliest.1 { if next == .toolJSON { toolPayload = "" }; mode = next }
                } else if final {
                    let stripped = stripOrphanTags(buffer); buffer = ""
                    if !stripped.isEmpty { events.append(.text(stripped)) }
                } else { return events }

            case .thinking, .text:
                let isThinking = mode == .thinking
                let closeRange = buffer.range(of: InklingChatTemplate.endMessage)
                    ?? (isThinking ? nil : buffer.range(of: InklingChatTemplate.endSampling))
                if let range = closeRange {
                    let chunk = String(buffer[..<range.lowerBound])
                    if !chunk.isEmpty { events.append(isThinking ? .thinking(chunk) : .text(chunk)) }
                    buffer.removeSubrange(..<range.upperBound)
                    mode = .header
                } else if final {
                    let chunk = stripOrphanTags(buffer); buffer = ""
                    if !chunk.isEmpty { events.append(isThinking ? .thinking(chunk) : .text(chunk)) }
                } else {
                    if let flushed = flushSafePrefix() { events.append(isThinking ? .thinking(flushed) : .text(flushed)) }
                    return events
                }

            case .toolJSON:
                if let range = buffer.range(of: InklingChatTemplate.endMessage) {
                    toolPayload += buffer[..<range.lowerBound]; buffer.removeSubrange(..<range.upperBound)
                    if let call = Self.parseToolCall(toolPayload) { events.append(.toolCall(call)) }
                    toolPayload = ""; mode = .header
                } else if final {
                    toolPayload += buffer; buffer = ""
                    if let call = Self.parseToolCall(toolPayload) { events.append(.toolCall(call)) }
                    toolPayload = ""; mode = .header
                } else {
                    if let flushed = flushSafePrefix() { toolPayload += flushed }
                    return events
                }
            }
        }
        return events
    }

    private mutating func flushSafePrefix() -> String? {
        let count: Int
        if let marker = buffer.lastIndex(of: "<"), buffer.distance(from: marker, to: buffer.endIndex) <= Self.maxTagLength {
            count = buffer.distance(from: buffer.startIndex, to: marker)
        } else {
            count = buffer.count
        }
        guard count > 0 else { return nil }
        let idx = buffer.index(buffer.startIndex, offsetBy: count)
        let prefix = String(buffer[..<idx])
        buffer.removeSubrange(..<idx)
        return prefix
    }

    private func stripOrphanTags(_ raw: String) -> String {
        [
            InklingChatTemplate.modelToken, InklingChatTemplate.contentText, InklingChatTemplate.contentThinking,
            InklingChatTemplate.endMessage, InklingChatTemplate.endSampling, "<|content_invoke_tool_text|>", "<|content_tool_error|>",
        ].reduce(raw) { $0.replacingOccurrences(of: $1, with: "") }
    }

    public static func parseToolCall(_ raw: String) -> ChatToolCall? {
        let cleaned = [InklingChatTemplate.contentInvokeToolJSON, InklingChatTemplate.endMessage, InklingChatTemplate.endSampling]
            .reduce(raw) { $0.replacingOccurrences(of: $1, with: "") }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let object = RegentsJSON.decodeFoundationDict(cleaned),
              let name = object["name"] as? String, !name.isEmpty else { return nil }
        let rawArgs = object["args"] ?? object["arguments"] ?? object["parameters"] ?? [:]
        let argsJSON = (rawArgs as? String) ?? RegentsJSON.encodeFoundation(rawArgs)
        return ChatToolCall(name: name, argumentsJSON: argsJSON)
    }
}
