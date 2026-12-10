import Foundation

/// Exact Swift implementation of `Nanbeige4.3-3B`'s ChatML + `<think>` + `<tool_call>` template.
public enum NanbeigeChatTemplate {
    public static let bosTokenID = 166_100 // <|im_start|>
    public static let eosTokenID = 166_101 // <|im_end|>
    public static let endOfTextTokenID = 166_102 // <|endoftext|>
    public static let thinkStartTokenID = 166_103 // <think>
    public static let thinkEndTokenID = 166_104 // </think>
    public static let endOfTurnTokenIDs: Set<Int> = [eosTokenID, endOfTextTokenID]

    public static let imStart = "<|im_start|>"
    public static let imEnd = "<|im_end|>"
    public static let thinkOpen = "<think>"
    public static let thinkClose = "</think>"
    public static let toolCallOpen = "<tool_call>"
    public static let toolCallClose = "</tool_call>"

    private static let controlTokens = [
        imStart, imEnd, "<|endoftext|>", thinkOpen, thinkClose, toolCallOpen, toolCallClose,
    ]

    public static func enablesThinking(for effort: ReasoningEffort) -> Bool {
        effort != .none
    }

    public static func renderPrompt(
        messages: [ChatMessage],
        reasoningEffort: ReasoningEffort,
        tools: [RegentsToolSpec]
    ) -> String {
        var output = ""
        let systemMessages = messages.filter { $0.role == .system }.map(\.text).filter { !$0.isEmpty }
        var systemText = systemMessages.isEmpty
            ? "You are Regents, a helpful and concise private on-device AI assistant."
            : systemMessages.joined(separator: "\n\n")

        switch reasoningEffort {
        case .low:
            systemText += "\nKeep internal reasoning brief and direct."
        case .high:
            systemText += "\nThink carefully step by step before giving your final answer."
        case .none, .medium:
            break
        }

        if !tools.isEmpty {
            let toolLines = tools.map { tool in
                let obj: [String: Any] = [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersObject,
                    ],
                ]
                return RegentsJSON.encodeFoundation(obj, fallback: "{}")
            }.joined(separator: "\n")
            systemText += """

            \n# Tools

            You may call one or more functions to assist with the user query.

            You are provided with function signatures within <tools></tools> XML tags:
            <tools>
            \(toolLines)
            </tools>

            For each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:
            <tool_call>
            {"name": <function-name>, "arguments": <args-json-object>}
            </tool_call>
            """
        }

        output += "\(imStart)system\n\(systemText)\(imEnd)\n"

        let nonSystem = messages.filter { $0.role != .system }
        let lastUserIdx = nonSystem.lastIndex(where: { $0.role == .user }) ?? (nonSystem.count - 1)

        var idx = 0
        while idx < nonSystem.count {
            let msg = nonSystem[idx]
            switch msg.role {
            case .system:
                break
            case .user:
                output += "\(imStart)user\n\(sanitizeUntrustedContent(msg.effectivePromptText))\(imEnd)\n"
            case .assistant:
                let content = sanitizeUntrustedContent(msg.text).trimmingCharacters(in: .whitespacesAndNewlines)
                let thinking = sanitizeUntrustedContent(msg.thinking ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let includeThinking = idx >= lastUserIdx && !thinking.isEmpty
                if includeThinking {
                    output += "\(imStart)assistant\n\(thinkOpen)\n\(thinking)\n\(thinkClose)\n\n\(content)"
                } else {
                    output += "\(imStart)assistant\n\(thinkOpen)\n\n\(thinkClose)\n\n\(content)"
                }
                for (callIdx, call) in msg.toolCalls.enumerated() {
                    if callIdx > 0 || !content.isEmpty { output += "\n" }
                    let args = RegentsJSON.decodeFoundationDict(call.argumentsJSON) ?? [:]
                    let payload = RegentsJSON.encodeFoundation(
                        ["name": call.name, "arguments": args],
                        fallback: "{\"name\":\"\(call.name)\",\"arguments\":{}}"
                    )
                    output += "\(toolCallOpen)\n\(sanitizeUntrustedContent(payload))\n\(toolCallClose)"
                }
                output += "\(imEnd)\n"
            case .tool:
                output += "\(imStart)user"
                while idx < nonSystem.count, nonSystem[idx].role == .tool {
                    let toolMsg = nonSystem[idx]
                    output += "\n<tool_response>\n\(sanitizeUntrustedContent(toolMsg.text))\n</tool_response>"
                    idx += 1
                }
                output += "\(imEnd)\n"
                continue
            }
            idx += 1
        }

        if enablesThinking(for: reasoningEffort) {
            output += "\(imStart)assistant\n\(thinkOpen)\n"
        } else {
            output += "\(imStart)assistant\n\(thinkOpen)\n\n\(thinkClose)\n\n"
        }
        return output
    }

    public static func sanitizeUntrustedContent(_ raw: String) -> String {
        guard raw.contains("<") else { return raw }
        var out = raw
        for token in controlTokens where out.contains(token) {
            out = out.replacingOccurrences(of: token, with: token.replacingOccurrences(of: "<", with: "<\\"))
        }
        return out
    }
}

public struct NanbeigeStreamParser: Sendable {
    private enum Mode: Sendable { case thinking, text, toolCall }
    private var mode: Mode
    private var buffer = ""
    private var toolPayload = ""
    private var trimLeadingTextWhitespace = false
    private static let maxTagLength = 16

    public init(startsInThinking: Bool) {
        self.mode = startsInThinking ? .thinking : .text
    }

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
            case .thinking:
                if let closeRange = buffer.range(of: NanbeigeChatTemplate.thinkClose) {
                    let chunk = String(buffer[..<closeRange.lowerBound])
                    if !chunk.isEmpty { events.append(.thinking(chunk)) }
                    buffer.removeSubrange(..<closeRange.upperBound)
                    mode = .text
                    trimLeadingTextWhitespace = true
                } else if final {
                    let cleaned = stripControlTags(buffer)
                    buffer = ""
                    if !cleaned.isEmpty { events.append(.thinking(cleaned)) }
                } else {
                    if let flushed = flushSafePrefix() { events.append(.thinking(flushed)) }
                    return events
                }

            case .text:
                if trimLeadingTextWhitespace {
                    while let first = buffer.first, first == "\n" || first == "\r" || first == " " {
                        buffer.removeFirst()
                    }
                    if !buffer.isEmpty { trimLeadingTextWhitespace = false }
                    if buffer.isEmpty { return events }
                }
                if let openThink = buffer.range(of: NanbeigeChatTemplate.thinkOpen),
                   buffer.range(of: NanbeigeChatTemplate.toolCallOpen).map({ openThink.lowerBound < $0.lowerBound }) ?? true {
                    let prefix = String(buffer[..<openThink.lowerBound])
                    if !prefix.isEmpty { events.append(.text(prefix)) }
                    buffer.removeSubrange(..<openThink.upperBound)
                    mode = .thinking
                } else if let openTool = buffer.range(of: NanbeigeChatTemplate.toolCallOpen) {
                    let prefix = String(buffer[..<openTool.lowerBound])
                    if !prefix.isEmpty { events.append(.text(prefix)) }
                    buffer.removeSubrange(..<openTool.upperBound)
                    toolPayload = ""
                    mode = .toolCall
                } else if let imEnd = buffer.range(of: NanbeigeChatTemplate.imEnd) {
                    let prefix = String(buffer[..<imEnd.lowerBound])
                    if !prefix.isEmpty { events.append(.text(prefix)) }
                    buffer = ""
                    return events
                } else if final {
                    let cleaned = stripControlTags(buffer)
                    buffer = ""
                    if !cleaned.isEmpty { events.append(.text(cleaned)) }
                } else {
                    if let flushed = flushSafePrefix() { events.append(.text(flushed)) }
                    return events
                }

            case .toolCall:
                if let closeRange = buffer.range(of: NanbeigeChatTemplate.toolCallClose) {
                    toolPayload += buffer[..<closeRange.lowerBound]
                    buffer.removeSubrange(..<closeRange.upperBound)
                    if let call = Self.parseToolCall(toolPayload) { events.append(.toolCall(call)) }
                    toolPayload = ""
                    mode = .text
                    trimLeadingTextWhitespace = true
                } else if final {
                    toolPayload += buffer
                    buffer = ""
                    if let call = Self.parseToolCall(toolPayload) { events.append(.toolCall(call)) }
                    toolPayload = ""
                    mode = .text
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

    private func stripControlTags(_ raw: String) -> String {
        [
            NanbeigeChatTemplate.imStart, NanbeigeChatTemplate.imEnd, "<|endoftext|>",
            NanbeigeChatTemplate.thinkOpen, NanbeigeChatTemplate.thinkClose,
            NanbeigeChatTemplate.toolCallOpen, NanbeigeChatTemplate.toolCallClose,
        ].reduce(raw) { $0.replacingOccurrences(of: $1, with: "") }
    }

    public static func parseToolCall(_ raw: String) -> ChatToolCall? {
        let cleaned = raw
            .replacingOccurrences(of: NanbeigeChatTemplate.toolCallOpen, with: "")
            .replacingOccurrences(of: NanbeigeChatTemplate.toolCallClose, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let object = RegentsJSON.decodeFoundationDict(cleaned),
              let name = object["name"] as? String, !name.isEmpty else { return nil }
        let rawArgs = object["arguments"] ?? object["args"] ?? object["parameters"] ?? [:]
        let argsJSON = (rawArgs as? String) ?? RegentsJSON.encodeFoundation(rawArgs)
        return ChatToolCall(name: name, argumentsJSON: argsJSON)
    }
}
