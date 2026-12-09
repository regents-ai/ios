import Foundation
import RegentsCore

/// Lossless incremental UTF-8 + Unicode-scalar token window decoder for on-device Inkling streaming.
///
/// Tracks emitted length by `UnicodeScalar` count (never Swift `Character` grapheme cluster count)
/// so Devanagari/Bengali/Tamil/Thai combining marks, viramas, emoji skin-tone modifiers, ZWJ
/// sequences, and regional-indicator flags are never dropped when split across token boundaries.
public struct InklingStreamingDecoder: Sendable {
    public private(set) var decodeWindowIDs: [Int] = []
    private var emittedScalarCount = 0

    public init() {}

    /// Appends a newly generated token ID and returns any newly completed Unicode scalar delta.
    public mutating func push(tokenID: Int, decode: ([Int]) -> String) -> String {
        decodeWindowIDs.append(tokenID)
        let decoded = decode(decodeWindowIDs)
        // Hold back incomplete multi-byte UTF-8 sequences until the trailing bytes arrive.
        if decoded.unicodeScalars.last == "\u{FFFD}" {
            return ""
        }
        let scalars = decoded.unicodeScalars
        let delta: String
        if scalars.count > emittedScalarCount {
            let startIdx = scalars.index(scalars.startIndex, offsetBy: emittedScalarCount)
            delta = String(scalars[startIdx...])
            emittedScalarCount = scalars.count
        } else {
            delta = ""
        }

        if shouldResetWindow(decodedScalars: scalars) {
            decodeWindowIDs.removeAll(keepingCapacity: true)
            emittedScalarCount = 0
        }
        return delta
    }

    /// Flushes any trailing buffered scalars when generation finishes cleanly.
    public mutating func finish(decode: ([Int]) -> String) -> String {
        guard !decodeWindowIDs.isEmpty else { return "" }
        let decoded = decode(decodeWindowIDs)
        let scalars = decoded.unicodeScalars
        defer {
            decodeWindowIDs.removeAll(keepingCapacity: false)
            emittedScalarCount = 0
        }
        guard scalars.count > emittedScalarCount else { return "" }
        let startIdx = scalars.index(scalars.startIndex, offsetBy: emittedScalarCount)
        return String(scalars[startIdx...])
    }

    private func shouldResetWindow(decodedScalars: String.UnicodeScalarView) -> Bool {
        guard let last = decodedScalars.last else { return false }
        let isSafeASCIIBoundary = last == "\n" || last == ">" || last == " "
        if decodeWindowIDs.count >= 64 && isSafeASCIIBoundary {
            return true
        }
        // Only force-reset at high window depth when not mid-grapheme (combining / ZWJ / regional indicator).
        if decodeWindowIDs.count >= 192 && !Self.isJoinerOrModifier(last) {
            return true
        }
        return decodeWindowIDs.count >= 256
    }

    private static func isJoinerOrModifier(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v == 0x200D || v == 0x200C || v == 0xFE0F || v == 0xFE0E { return true }
        // Regional indicator symbols (flags)
        if (0x1F1E6...0x1F1FF).contains(v) { return true }
        // Emoji skin tone modifiers
        if (0x1F3FB...0x1F3FF).contains(v) { return true }
        // Combining marks (Latin, Indic, Thai, general)
        if scalar.properties.canonicalCombiningClass != .notReordered { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }
}

/// Detects configured stop sequences anywhere inside streamed visible text (even when a token
/// carries trailing punctuation or a newline after the stop sequence) and trims cleanly at the match.
public struct InklingStopSequenceMatcher: Sendable {
    public let stopSequences: [String]
    private var accumulated = ""
    private var emittedCount = 0
    public private(set) var didHitStopSequence = false

    public init(stopSequences: [String]) {
        self.stopSequences = stopSequences.filter { !$0.isEmpty }
    }

    /// Consumes a visible text chunk and returns the safe prefix to emit (if any) before a stop match.
    public mutating func push(_ chunk: String) -> String {
        guard !didHitStopSequence, !chunk.isEmpty else { return "" }
        guard !stopSequences.isEmpty else { return chunk }

        accumulated += chunk
        let maxStopLen = stopSequences.map(\.count).max() ?? 0
        var earliestMatchStart: String.Index?

        for stop in stopSequences {
            if let range = accumulated.range(of: stop) {
                if let current = earliestMatchStart {
                    if range.lowerBound < current { earliestMatchStart = range.lowerBound }
                } else {
                    earliestMatchStart = range.lowerBound
                }
            }
        }

        if let stopStart = earliestMatchStart {
            didHitStopSequence = true
            let cutCount = accumulated.distance(from: accumulated.startIndex, to: stopStart)
            guard cutCount > emittedCount else { return "" }
            let emitStart = accumulated.index(accumulated.startIndex, offsetBy: emittedCount)
            emittedCount = cutCount
            return String(accumulated[emitStart..<stopStart])
        }

        // Hold back at most `maxStopLen - 1` characters so a split stop sequence across two chunks
        // is never leaked before being matched.
        let safeTotal = max(emittedCount, accumulated.count - max(0, maxStopLen - 1))
        guard safeTotal > emittedCount else { return "" }
        let startIdx = accumulated.index(accumulated.startIndex, offsetBy: emittedCount)
        let endIdx = accumulated.index(accumulated.startIndex, offsetBy: safeTotal)
        emittedCount = safeTotal
        return String(accumulated[startIdx..<endIdx])
    }

    /// Flushes any remaining held-back tail characters once generation finishes without hitting a stop.
    public mutating func finish() -> String {
        guard !didHitStopSequence, !stopSequences.isEmpty, accumulated.count > emittedCount else { return "" }
        let startIdx = accumulated.index(accumulated.startIndex, offsetBy: emittedCount)
        emittedCount = accumulated.count
        return String(accumulated[startIdx...])
    }
}

/// Preserves system instructions, tool schemas, and the latest turns within the device's KV cache
/// budget by trimming oldest middle conversation turns instead of letting KV eviction silently
/// discard the system prompt first.
public enum InklingPromptBudgeter {
    public struct Result: Sendable, Equatable {
        public let prompt: String
        public let droppedMessageCount: Int
    }

    public static func fitPrompt(
        messages: [ChatMessage],
        reasoningEffort: ReasoningEffort,
        tools: [RegentsToolSpec],
        maxPromptTokens: Int,
        tokenCount: (String) -> Int
    ) -> Result {
        let fullPrompt = InklingChatTemplate.renderPrompt(messages: messages, reasoningEffort: reasoningEffort, tools: tools)
        guard maxPromptTokens > 0, tokenCount(fullPrompt) > maxPromptTokens else {
            return Result(prompt: fullPrompt, droppedMessageCount: 0)
        }

        let leadingSystem = Array(messages.prefix { $0.role == .system })
        let conversation = Array(messages.dropFirst(leadingSystem.count))
        guard !conversation.isEmpty else {
            return Result(prompt: fullPrompt, droppedMessageCount: 0)
        }

        // Always keep at least the final turn (or trailing user + tool chain).
        let minKeptSuffix: Int = {
            if let lastUser = conversation.lastIndex(where: { $0.role == .user }) {
                return max(1, conversation.count - lastUser)
            }
            return 1
        }()

        let omissionNotice = ChatMessage(
            role: .system,
            text: "[Earlier conversation turns were omitted to stay within the on-device context window.]"
        )

        var dropped = 0
        var keptSuffix = conversation.count
        while keptSuffix > minKeptSuffix {
            keptSuffix -= 1
            dropped += 1
            let candidateMessages = leadingSystem + [omissionNotice] + Array(conversation.suffix(keptSuffix))
            let rendered = InklingChatTemplate.renderPrompt(
                messages: candidateMessages,
                reasoningEffort: reasoningEffort,
                tools: tools
            )
            if tokenCount(rendered) <= maxPromptTokens {
                return Result(prompt: rendered, droppedMessageCount: dropped)
            }
        }

        // Even with only system + latest turn, trim the latest message text cleanly if needed
        // so system instructions and tool definitions are still preserved.
        let minimal = leadingSystem + (dropped > 0 ? [omissionNotice] : []) + Array(conversation.suffix(minKeptSuffix))
        var rendered = InklingChatTemplate.renderPrompt(messages: minimal, reasoningEffort: reasoningEffort, tools: tools)
        if tokenCount(rendered) > maxPromptTokens, let lastIdx = minimal.indices.last {
            let original = minimal[lastIdx].text
            var low = 0
            var high = original.count
            var best = rendered
            while low <= high {
                let mid = (low + high) / 2
                var probe = minimal
                let clipped = mid < original.count ? String(original.prefix(mid)) + "…" : original
                probe[lastIdx] = ChatMessage(
                    id: minimal[lastIdx].id,
                    role: minimal[lastIdx].role,
                    text: clipped,
                    toolName: minimal[lastIdx].toolName,
                    toolCalls: minimal[lastIdx].toolCalls
                )
                let probeRendered = InklingChatTemplate.renderPrompt(
                    messages: probe,
                    reasoningEffort: reasoningEffort,
                    tools: tools
                )
                if tokenCount(probeRendered) <= maxPromptTokens {
                    best = probeRendered
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            rendered = best
        }
        return Result(prompt: rendered, droppedMessageCount: dropped)
    }
}
