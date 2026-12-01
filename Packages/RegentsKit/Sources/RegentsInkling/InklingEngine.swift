import Foundation
import LookAtMyQuantInkling
import MLX
import OSLog
import RegentsCore
import Tokenizers

public enum InklingEngineError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedHardware(String)
    case checkpointNotInstalled
    case emptyPrompt
    case tokenizerLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedHardware(let reason):
            reason
        case .checkpointNotInstalled:
            "Inkling 2 Mini weights are not downloaded yet. Open the Control Deck or Model Picker to download or import the 9.45 GB checkpoint."
        case .emptyPrompt:
            "Cannot run inference on an empty prompt."
        case .tokenizerLoadFailed(let detail):
            "Failed to load Inkling tokenizer: \(detail)"
        }
    }
}

public enum InklingEnginePhase: Sendable, Equatable {
    case unloaded
    case loading
    case ready
    case generating
    case failed(String)

    public var label: String {
        switch self {
        case .unloaded: "Unloaded"
        case .loading: "Loading weights…"
        case .ready: "Loaded in RAM"
        case .generating: "Generating"
        case .failed: "Load failed"
        }
    }
}

/// Live telemetry snapshot exposed to the Cloak-style Control Deck and LM Studio Inspector.
public struct InklingRuntimeSnapshot: Sendable, Equatable {
    public var phase: InklingEnginePhase
    public var footprintCurrentGB: Double
    public var footprintPeakGB: Double
    public var physicalMemoryGB: Double
    public var thermalLabel: String
    public var kvCacheTokens: Int
    public var coldExpertHitRate: Double?
    public var loadDurationSeconds: Double?
    public var lastTokensPerSecond: Double?
    public var lastTTFTSeconds: Double?

    public static func initial() -> InklingRuntimeSnapshot {
        let mem = InklingMemoryInfo.footprintGB()
        let physical = Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000_000.0
        return InklingRuntimeSnapshot(
            phase: .unloaded,
            footprintCurrentGB: mem.current,
            footprintPeakGB: mem.peak,
            physicalMemoryGB: physical,
            thermalLabel: Self.currentThermalLabel(),
            kvCacheTokens: 0,
            coldExpertHitRate: nil,
            loadDurationSeconds: nil,
            lastTokensPerSecond: nil,
            lastTTFTSeconds: nil
        )
    }

    public static func currentThermalLabel() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Warm"
        case .critical: "Hot"
        @unknown default: "Unknown"
        }
    }
}

/// On-device inference actor running `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB` via
/// LookAtMyQuant's streaming cold-expert Apple Silicon Metal (MLX) runtime.
///
/// Features:
/// - Explicit Pre-Warm (`prepare`) and Eject (`unload`) with live RAM/thermal telemetry
/// - Multi-turn KV cache prefix reuse per thread (prefills only delta tokens on follow-up turns)
/// - Full LM Studio sampling controls (greedy fast path at temp=0, or temperature/top-k/top-p/rep-penalty)
/// - Stop sequence matching & instant cancellation
/// - Deterministic Simulator preview stream when running on iOS Simulator
public actor InklingEngine {
    private static let logger = Logger(subsystem: "dev.regents.mobile", category: "InklingEngine")
    private static let eosTokenIDs: Set<Int> = [200_010, 200_006, 199_999]

    #if !targetEnvironment(simulator)
    private var model: Inkling2Model?
    private var tokenizer: (any Tokenizer)?
    private var loadedDirectory: URL?
    private var activeCache: Inkling2Cache?
    private var cachedThreadID: UUID?
    private var cachedTokenIDs: [Int] = []
    #else
    private var simulatorLoaded = false
    private var simulatorCachedTokens = 0
    #endif

    private var snapshot: InklingRuntimeSnapshot = .initial()
    private var telemetryContinuations: [UUID: AsyncStream<InklingRuntimeSnapshot>.Continuation] = [:]

    public init() {}

    public func currentSnapshot() -> InklingRuntimeSnapshot {
        refreshSystemStats()
        return snapshot
    }

    public func telemetryStream() -> AsyncStream<InklingRuntimeSnapshot> {
        let id = UUID()
        refreshSystemStats()
        let initial = snapshot
        return AsyncStream { continuation in
            continuation.yield(initial)
            self.telemetryContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeTelemetryContinuation(id) }
            }
        }
    }

    private func removeTelemetryContinuation(_ id: UUID) {
        telemetryContinuations.removeValue(forKey: id)
    }

    private func publishSnapshot() {
        refreshSystemStats()
        let snap = snapshot
        for cont in telemetryContinuations.values {
            cont.yield(snap)
        }
    }

    private func refreshSystemStats() {
        let mem = InklingMemoryInfo.footprintGB()
        snapshot.footprintCurrentGB = mem.current
        snapshot.footprintPeakGB = mem.peak
        snapshot.thermalLabel = InklingRuntimeSnapshot.currentThermalLabel()
        #if !targetEnvironment(simulator)
        snapshot.kvCacheTokens = activeCache?.seqLen ?? 0
        if let stats = model?.split?.stats, stats.calls > 0 {
            let hits = Double(stats.kept + stats.cached)
            snapshot.coldExpertHitRate = hits / Double(stats.calls)
        }
        #else
        snapshot.kvCacheTokens = simulatorCachedTokens
        #endif
    }

    public func isLoaded() -> Bool {
        #if targetEnvironment(simulator)
        return simulatorLoaded
        #else
        return model != nil && tokenizer != nil
        #endif
    }

    /// Clears the active multi-turn KV cache while keeping model weights warm in RAM.
    public func clearKVCache() {
        #if !targetEnvironment(simulator)
        activeCache = nil
        cachedThreadID = nil
        cachedTokenIDs.removeAll(keepingCapacity: false)
        MLX.Memory.clearCache()
        #else
        simulatorCachedTokens = 0
        #endif
        publishSnapshot()
    }

    /// Loads `Inkling2Model` and `AutoTokenizer` eagerly (Warm Up) or lazily before first turn.
    public func prepare(modelDirectory: URL) async throws {
        let hardware = InklingHardwareGate.current()

        #if targetEnvironment(simulator)
        _ = hardware
        if !simulatorLoaded {
            snapshot.phase = .loading
            publishSnapshot()
            try? await Task.sleep(for: .milliseconds(150))
            simulatorLoaded = true
            snapshot.loadDurationSeconds = 0.15
        }
        snapshot.phase = .ready
        publishSnapshot()
        return
        #else
        guard case .supported(_, let splitCacheBytes, let mlxCacheLimit) = hardware else {
            let err = InklingEngineError.unsupportedHardware(hardware.summaryText)
            snapshot.phase = .failed(err.localizedDescription)
            publishSnapshot()
            throw err
        }

        if loadedDirectory == modelDirectory, model != nil, tokenizer != nil {
            snapshot.phase = .ready
            publishSnapshot()
            return
        }

        guard FileManager.default.fileExists(atPath: modelDirectory.appending(path: "config.json").path),
              FileManager.default.fileExists(atPath: modelDirectory.appending(path: "split.json").path)
        else {
            throw InklingEngineError.checkpointNotInstalled
        }

        unload()
        snapshot.phase = .loading
        publishSnapshot()

        InklingSplitStore.cacheBytesOverride = splitCacheBytes
        MLX.Memory.cacheLimit = mlxCacheLimit

        let loadStart = Date()
        do {
            let loadedTokenizer: any Tokenizer
            do {
                loadedTokenizer = try await AutoTokenizer.from(modelFolder: modelDirectory, strict: false)
            } catch {
                throw InklingEngineError.tokenizerLoadFailed(error.localizedDescription)
            }

            let loadedModel = try Inkling2Model(directory: modelDirectory)
            self.tokenizer = loadedTokenizer
            self.model = loadedModel
            self.loadedDirectory = modelDirectory

            let elapsed = Date().timeIntervalSince(loadStart)
            snapshot.loadDurationSeconds = elapsed
            snapshot.phase = .ready
            publishSnapshot()

            let mem = InklingMemoryInfo.footprintGB()
            Self.logger.info(
                "Loaded Inkling-2-Mini in \(elapsed, format: .fixed(precision: 2))s (current=\(mem.current, format: .fixed(precision: 2)) GB, peak=\(mem.peak, format: .fixed(precision: 2)) GB)"
            )
        } catch {
            snapshot.phase = .failed(error.localizedDescription)
            publishSnapshot()
            throw error
        }
        #endif
    }

    /// Evicts resident weights, KV cache, and MLX allocator cache immediately.
    /// Call on memory warnings, scene backgrounding, user Eject, or before web auth sheets.
    public func unload() {
        #if !targetEnvironment(simulator)
        activeCache = nil
        cachedThreadID = nil
        cachedTokenIDs.removeAll(keepingCapacity: false)
        model = nil
        tokenizer = nil
        loadedDirectory = nil
        MLX.Memory.clearCache()
        Self.logger.info("Unloaded Inkling-2-Mini weights and cleared MLX cache")
        #else
        simulatorLoaded = false
        simulatorCachedTokens = 0
        #endif
        snapshot.phase = .unloaded
        snapshot.kvCacheTokens = 0
        snapshot.coldExpertHitRate = nil
        publishSnapshot()
    }

    public nonisolated func streamChat(
        threadID: UUID = UUID(),
        messages: [ChatMessage],
        effort: ReasoningEffort,
        tools: [RegentsToolSpec],
        modelDirectory: URL,
        parameters: InferenceParameters = .balanced
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runGeneration(
                        threadID: threadID,
                        messages: messages,
                        effort: effort,
                        tools: tools,
                        modelDirectory: modelDirectory,
                        parameters: parameters,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
                    await self.finishGenerationState(resetCache: true)
                    continuation.finish()
                } catch {
                    await self.finishGenerationState(resetCache: true)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func finishGenerationState(resetCache: Bool) {
        if resetCache {
            #if !targetEnvironment(simulator)
            activeCache = nil
            cachedThreadID = nil
            cachedTokenIDs.removeAll(keepingCapacity: false)
            #endif
        }
        if isLoaded() {
            snapshot.phase = .ready
        } else {
            snapshot.phase = .unloaded
        }
        publishSnapshot()
    }

    private func runGeneration(
        threadID: UUID,
        messages: [ChatMessage],
        effort: ReasoningEffort,
        tools: [RegentsToolSpec],
        modelDirectory: URL,
        parameters: InferenceParameters,
        continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation
    ) async throws {
        let prompt = InklingChatTemplate.renderPrompt(
            messages: messages,
            reasoningEffort: effort,
            tools: tools
        )
        guard !prompt.isEmpty else {
            throw InklingEngineError.emptyPrompt
        }

        #if targetEnvironment(simulator)
        try await prepare(modelDirectory: modelDirectory)
        snapshot.phase = .generating
        publishSnapshot()
        try await runSimulatorPreview(
            messages: messages,
            effort: effort,
            tools: tools,
            parameters: parameters,
            continuation: continuation
        )
        snapshot.phase = .ready
        publishSnapshot()
        #else
        try await prepare(modelDirectory: modelDirectory)
        guard let target = model, let tok = tokenizer else {
            throw InklingEngineError.checkpointNotInstalled
        }

        snapshot.phase = .generating
        publishSnapshot()

        let promptIDs = tok.encode(text: prompt, addSpecialTokens: false)
        guard !promptIDs.isEmpty else {
            throw InklingEngineError.emptyPrompt
        }

        // Reuse resident multi-turn KV cache whenever this thread's new prompt strictly extends
        // the previously evaluated prefix (prefilling only delta tokens!).
        let cache: Inkling2Cache
        let prefillIDs: [Int]
        let reusedPrefixCount: Int
        if let existing = activeCache,
           cachedThreadID == threadID,
           !cachedTokenIDs.isEmpty,
           promptIDs.count > cachedTokenIDs.count,
           promptIDs.starts(with: cachedTokenIDs),
           existing.seqLen == cachedTokenIDs.count
        {
            cache = existing
            prefillIDs = Array(promptIDs[cachedTokenIDs.count...])
            reusedPrefixCount = cachedTokenIDs.count
        } else {
            cache = target.makeCache()
            prefillIDs = promptIDs
            reusedPrefixCount = 0
            cachedThreadID = threadID
            cachedTokenIDs = []
        }

        activeCache = cache
        var parser = InklingStreamParser()
        var decodeWindowIDs: [Int] = []
        var emittedWindowChars = 0
        var generatedTokenIDs: [Int] = []
        var emittedVisibleText = ""
        let stopSequences = parameters.stopSequences

        let start = Date()
        var currentToken = nextToken(
            target: target,
            inputIDs: prefillIDs,
            cache: cache,
            recentTokens: promptIDs,
            parameters: parameters
        )
        MLX.Memory.clearCache()
        let firstTokenAt = Date()
        let ttft = firstTokenAt.timeIntervalSince(start)
        target.split?.markPrefillDone()

        var generatedCount = 0
        var hitStopSequence = false
        var lastTelemetryAt = Date.distantPast

        func emitDecodedToken(_ tokenID: Int) {
            decodeWindowIDs.append(tokenID)
            let decoded = tok.decode(tokens: decodeWindowIDs, skipSpecialTokens: false)
            guard !decoded.hasSuffix("\u{FFFD}") else { return }
            if decoded.count > emittedWindowChars {
                let delta = String(decoded.dropFirst(emittedWindowChars))
                emittedWindowChars = decoded.count
                for event in parser.push(delta) {
                    if case .text(let chunk) = event, !stopSequences.isEmpty {
                        emittedVisibleText += chunk
                        if stopSequences.contains(where: { emittedVisibleText.hasSuffix($0) }) {
                            hitStopSequence = true
                            return
                        }
                    }
                    continuation.yield(event)
                }
            }
            if decodeWindowIDs.count >= 64, let last = decoded.last, last == "\n" || last == ">" {
                decodeWindowIDs.removeAll(keepingCapacity: true)
                emittedWindowChars = 0
            }
        }

        if !Self.eosTokenIDs.contains(currentToken) {
            generatedCount += 1
            generatedTokenIDs.append(currentToken)
            emitDecodedToken(currentToken)
        }

        while generatedCount < parameters.maxTokens
            && !Self.eosTokenIDs.contains(currentToken)
            && !hitStopSequence
        {
            try Task.checkCancellation()

            let recent = Array((promptIDs + generatedTokenIDs).suffix(64))
            let nextTok: Int = autoreleasepool {
                nextToken(
                    target: target,
                    inputIDs: [currentToken],
                    cache: cache,
                    recentTokens: recent,
                    parameters: parameters
                )
            }

            currentToken = nextTok
            if Self.eosTokenIDs.contains(currentToken) {
                break
            }
            generatedCount += 1
            generatedTokenIDs.append(currentToken)
            emitDecodedToken(currentToken)

            let now = Date()
            if now.timeIntervalSince(lastTelemetryAt) >= 0.4 {
                lastTelemetryAt = now
                let dt = max(now.timeIntervalSince(firstTokenAt), 1e-6)
                snapshot.lastTokensPerSecond = Double(max(1, generatedCount - 1)) / dt
                snapshot.lastTTFTSeconds = ttft
                publishSnapshot()
            }
            await Task.yield()
        }

        if !decodeWindowIDs.isEmpty && !hitStopSequence {
            let decoded = tok.decode(tokens: decodeWindowIDs, skipSpecialTokens: false)
            if decoded.count > emittedWindowChars {
                let tail = String(decoded.dropFirst(emittedWindowChars))
                for event in parser.push(tail) {
                    continuation.yield(event)
                }
            }
        }
        for event in parser.finish() {
            continuation.yield(event)
        }

        // Persist exact token prefix state for next turn's KV cache reuse.
        if Self.eosTokenIDs.contains(currentToken) {
            // Feed EOS cleanly? Leave cache aligned with exact tokens already evaluated in cache.seqLen.
            cachedTokenIDs = promptIDs + generatedTokenIDs.dropLast(max(0, (promptIDs.count + generatedTokenIDs.count) - cache.seqLen))
        } else {
            cachedTokenIDs = promptIDs + generatedTokenIDs.dropLast(max(0, (promptIDs.count + generatedTokenIDs.count) - cache.seqLen))
        }

        MLX.Memory.clearCache()
        let decodeElapsed = max(Date().timeIntervalSince(firstTokenAt), 1e-6)
        let tps = generatedCount > 1 ? Double(generatedCount - 1) / decodeElapsed : 0
        let peakGB = InklingMemoryInfo.footprintGB().peak

        snapshot.lastTokensPerSecond = tps
        snapshot.lastTTFTSeconds = ttft
        snapshot.phase = .ready
        publishSnapshot()

        continuation.yield(.completed(GenerationMetrics(
            tokensPerSecond: tps,
            timeToFirstTokenSeconds: ttft,
            generatedTokens: generatedCount,
            promptTokens: promptIDs.count,
            cachedPrefixTokens: reusedPrefixCount,
            peakMemoryGB: peakGB,
            costUSD: 0
        )))
        #endif
    }

    #if !targetEnvironment(simulator)
    private func nextToken(
        target: Inkling2Model,
        inputIDs: [Int],
        cache: Inkling2Cache,
        recentTokens: [Int],
        parameters: InferenceParameters
    ) -> Int {
        if parameters.usesGreedyFastPath {
            let (preds, _) = target.forwardGreedy(inputIDs, cache: cache, allPositions: false)
            let arr = preds[0, 0]
            eval(arr)
            cache.evalState()
            return Int(arr.item(Int32.self))
        }

        let (logits, _) = target.forwardCore(inputIDs, cache: cache, allLogits: false)
        let lastLogits = logits[0, 0].asType(.float32)
        eval(lastLogits)
        cache.evalState()
        let hostLogits = lastLogits.asArray(Float.self)
        return InklingSampler.sample(
            logits: hostLogits,
            recentTokens: recentTokens,
            parameters: parameters
        )
    }
    #endif

    #if targetEnvironment(simulator)
    private func runSimulatorPreview(
        messages: [ChatMessage],
        effort: ReasoningEffort,
        tools: [RegentsToolSpec],
        parameters: InferenceParameters,
        continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation
    ) async throws {
        let start = Date()
        var parser = InklingStreamParser()
        let scripted = buildSimulatorEnvelope(
            messages: messages,
            effort: effort,
            tools: tools,
            parameters: parameters
        )

        let prevTokens = simulatorCachedTokens
        let promptEst = max(12, messages.reduce(0) { $0 + $1.effectivePromptText.count / 4 })
        let chunkSize = 20
        var cursor = scripted.startIndex
        var tokenEstimate = 0
        while cursor < scripted.endIndex {
            try Task.checkCancellation()
            let next = scripted.index(cursor, offsetBy: chunkSize, limitedBy: scripted.endIndex) ?? scripted.endIndex
            let piece = String(scripted[cursor..<next])
            cursor = next
            tokenEstimate += max(1, piece.count / 4)
            for event in parser.push(piece) {
                continuation.yield(event)
            }
            try await Task.sleep(for: .milliseconds(14))
        }

        for event in parser.finish() {
            continuation.yield(event)
        }

        simulatorCachedTokens = promptEst + tokenEstimate
        let elapsed = max(Date().timeIntervalSince(start), 0.05)
        let tps = Double(tokenEstimate) / elapsed
        snapshot.lastTokensPerSecond = tps
        snapshot.lastTTFTSeconds = 0.08
        continuation.yield(.completed(GenerationMetrics(
            tokensPerSecond: tps,
            timeToFirstTokenSeconds: 0.08,
            generatedTokens: tokenEstimate,
            promptTokens: promptEst,
            cachedPrefixTokens: min(prevTokens, promptEst),
            peakMemoryGB: 0.14,
            costUSD: 0
        )))
    }

    private func buildSimulatorEnvelope(
        messages: [ChatMessage],
        effort: ReasoningEffort,
        tools: [RegentsToolSpec],
        parameters: InferenceParameters
    ) -> String {
        let m = InklingChatTemplate.modelToken
        let think = InklingChatTemplate.contentThinking
        let text = InklingChatTemplate.contentText
        let invoke = InklingChatTemplate.contentInvokeToolJSON
        let end = InklingChatTemplate.endMessage
        let eos = InklingChatTemplate.endSampling

        if let last = messages.last, last.role == .tool {
            let summary = "Here is the live Regents data from `\(last.toolName ?? "tool")`:\n\n```json\n\(last.text)\n```"
            return "\(m)\(text)\(summary)\(end)\(eos)"
        }

        let userText = messages.last(where: { $0.role == .user })?.effectivePromptText ?? ""
        let lower = userText.lowercased()

        if !tools.isEmpty {
            if lower.contains("balance") || (lower.contains("usdc") && !lower.contains("send") && !lower.contains("pay")) {
                let call = #"{"args":{},"name":"get_wallet_balance"}"#
                return "\(m)\(think)Checking the connected Base Smart Account balance via Regents tools.\(end)\(m)get_wallet_balance\(invoke)\(call)\(end)\(eos)"
            }
            if lower.contains("agent") && !lower.contains("pay") && !lower.contains("send") {
                let call = #"{"args":{},"name":"list_agents"}"#
                return "\(m)\(think)Listing paired Regents agents for this account.\(end)\(m)list_agents\(invoke)\(call)\(end)\(eos)"
            }
            if lower.contains("request") {
                let call = #"{"args":{"status":"waiting"},"name":"list_payment_requests"}"#
                return "\(m)\(think)Checking waiting agent payment requests.\(end)\(m)list_payment_requests\(invoke)\(call)\(end)\(eos)"
            }
            if lower.contains("pay ") || lower.contains("send ") {
                let call = #"{"args":{"amount_usdc":"5.00","note":"Drafted from Regents Chat","recipient":"0x1111111111111111111111111111111111111111"},"name":"draft_agent_payment"}"#
                return "\(m)\(think)Preparing a human-signed Base USDC payment draft. Funds will never move until you tap Sign & Send.\(end)\(m)draft_agent_payment\(invoke)\(call)\(end)\(eos)"
            }
        }

        let thinkingSection = effort == .none
            ? ""
            : "\(m)\(think)Running Simulator preview (effort: \(effort.label), temp: \(String(format: "%.2f", parameters.temperature)), top-p: \(String(format: "%.2f", parameters.topP)), max: \(parameters.maxTokens)).\(end)"

        let reply = """
        ### Inkling 2 Mini · Simulator Preview

        Received: **"\(userText.prefix(120))"**

        - **Effort:** `\(effort.label)` · **Sampling:** `temp=\(String(format: "%.2f", parameters.temperature))` `top_p=\(String(format: "%.2f", parameters.topP))` `top_k=\(parameters.topK)`
        - **Privacy:** 100% on-device Apple Silicon MLX on an 8 GB+ iPhone (`0 bytes sent`)

        ```swift
        // Real device inference runs LookAtMyQuantInkling on Metal
        let effort = ReasoningEffort.\(effort.rawValue)
        ```
        """
        return "\(thinkingSection)\(m)\(text)\(reply)\(end)\(eos)"
    }
    #endif
}
