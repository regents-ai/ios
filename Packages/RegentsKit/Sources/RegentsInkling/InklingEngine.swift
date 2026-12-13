import Foundation
import LookAtMyQuantInkling
import MLX
import os
import OSLog
import RegentsCore
import Tokenizers

public enum InklingEngineError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedHardware(String)
    case checkpointNotInstalled
    case emptyPrompt
    case tokenizerLoadFailed(String)
    case thermalThrottled
    case memoryPressure
    case modelUpdating

    public var errorDescription: String? {
        switch self {
        case .unsupportedHardware(let reason): reason
        case .checkpointNotInstalled:
            "On-device model weights are not downloaded yet. Open the Control Deck or Model Picker to download or import a checkpoint."
        case .emptyPrompt: "Cannot run inference on an empty prompt."
        case .tokenizerLoadFailed(let detail): "Failed to load Inkling tokenizer: \(detail)"
        case .thermalThrottled: "Paused on-device Inkling because this iPhone reached critical temperature. Let it cool down before continuing."
        case .memoryPressure: "Stopped on-device generation to preserve iPhone memory headroom."
        case .modelUpdating: "On-device model files are being updated. Try again in a moment."
        }
    }
}

public enum InklingEnginePhase: Sendable, Equatable {
    case unloaded, loading, ready, preparingPrompt, generating, failed(String)

    public var hasLoadedWeights: Bool {
        switch self {
        case .ready, .preparingPrompt, .generating: true
        case .unloaded, .loading, .failed: false
        }
    }

    public var label: String {
        switch self {
        case .unloaded: "Unloaded"
        case .loading: "Loading weights…"
        case .ready: "Loaded in RAM"
        case .preparingPrompt: "Reading prompt…"
        case .generating: "Generating"
        case .failed: "Load failed"
        }
    }
}

/// Live telemetry snapshot exposed to the Cloak-style Control Deck and LM Studio Inspector.
public struct InklingRuntimeSnapshot: Sendable, Equatable {
    public var phase: InklingEnginePhase
    public var loadedModelID: OnDeviceModelID?
    public var activeModelID: OnDeviceModelID?
    public var generationID: UUID?
    public var loadProgress: String?
    public var footprintCurrentGB: Double
    public var footprintPeakGB: Double
    public var physicalMemoryGB: Double
    public var thermalLabel: String
    public var kvCacheTokens: Int
    public var coldExpertHitRate: Double?
    public var loadDurationSeconds: Double?
    public var lastTokensPerSecond: Double?
    public var lastTTFTSeconds: Double?

    public func isLoaded(_ modelID: OnDeviceModelID) -> Bool {
        phase.hasLoadedWeights && loadedModelID == modelID
    }

    public func isLoading(_ modelID: OnDeviceModelID) -> Bool {
        phase == .loading && activeModelID == modelID
    }

    public func failureDetail(for modelID: OnDeviceModelID) -> String? {
        guard case .failed(let detail) = phase else { return nil }
        guard activeModelID == nil || activeModelID == modelID else { return nil }
        return detail
    }

    public static func initial() -> InklingRuntimeSnapshot {
        let mem = InklingMemoryInfo.footprintGB()
        return InklingRuntimeSnapshot(
            phase: .unloaded, loadedModelID: nil, activeModelID: nil, footprintCurrentGB: mem.current, footprintPeakGB: mem.peak,
            physicalMemoryGB: Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000_000.0,
            thermalLabel: currentThermalLabel(), kvCacheTokens: 0, coldExpertHitRate: nil,
            loadDurationSeconds: nil, lastTokensPerSecond: nil, lastTTFTSeconds: nil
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
public actor InklingEngine {
    private struct UncheckedBox<T>: @unchecked Sendable { let value: T }
    private final class GenerationHandle: @unchecked Sendable {
        private struct State {
            var task: Task<Void, Never>?
            var cancelled = false
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        func attach(_ task: Task<Void, Never>) {
            let shouldCancel = state.withLock { s -> Bool in
                s.task = task
                return s.cancelled
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func cancel() {
            let taskToCancel = state.withLock { s -> Task<Void, Never>? in
                s.cancelled = true
                return s.task
            }
            taskToCancel?.cancel()
        }
    }
    private struct ActiveLoad {
        let id: UUID
        let directoryPath: String
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Void, Never>]
    }
    private static let logger = Logger(subsystem: "dev.regents.mobile", category: "InklingEngine")
    private static let minAvailableMemoryBytes: UInt64 = 384 * 1024 * 1024
    private static let decodeMemoryCheckInterval = 16
    private var activeLoad: ActiveLoad?
    private var lastLoadOutcomes: [UUID: Result<Void, Error>] = [:]
    private var idleUnload: Task<Void, Never>?
    private var thermalMonitorTask: Task<Void, Never>?
    private var loadID: UUID?
    private var loadedDirectory: URL?
    private var loadingDirectory: URL?
    private var maxGlobalKVLen: Int = 2048
    private var generationAbortError: InklingEngineError?
    private var pendingKVCacheClear = false
    private var storageUpdateLockCount = 0
    private var lockedDirectoryCounts: [String: Int] = [:]
    private var activeGenerations: [UUID: (directoryPath: String, handle: GenerationHandle)] = [:]
    private var storageAbortedGenerationIDs: Set<UUID> = []
    private var generationWaiters: [CheckedContinuation<Void, Never>] = []

    #if !targetEnvironment(simulator)
    private enum LoadedModel {
        case inkling(Inkling2Model)
        case nanbeige(NanbeigeModel)

        var isNanbeige: Bool { if case .nanbeige = self { true } else { false } }
        var splitStore: InklingSplitStore? {
            if case .inkling(let m) = self { return m.split }
            return nil
        }
    }

    private enum ActiveKVCache {
        case inkling(Inkling2Cache)
        case nanbeige(NanbeigeCache)

        var seqLen: Int {
            switch self {
            case .inkling(let c): c.seqLen
            case .nanbeige(let c): c.seqLen
            }
        }

        func evalState() {
            switch self {
            case .inkling(let c): c.evalState()
            case .nanbeige(let c): c.evalState()
            }
        }
    }

    private var model: LoadedModel?
    private var tokenizer: (any Tokenizer)?
    private var activeCache: ActiveKVCache?
    private var cachedThreadID: UUID?
    private var cachedTokenIDs: [Int] = []
    private var activeDetachedLoader: (id: UUID, directoryPath: String, task: Task<UncheckedBox<LoadedModel>, any Error>)?
    #else
    private var simulatorLoaded = false
    private var simulatorCachedTokens = 0
    #endif

    private var snapshot: InklingRuntimeSnapshot = .initial()
    private var telemetryContinuations: [UUID: AsyncStream<InklingRuntimeSnapshot>.Continuation] = [:]

    public init() {}

    deinit {
        thermalMonitorTask?.cancel()
    }

    private func ensureThermalMonitor() {
        guard thermalMonitorTask == nil else { return }
        thermalMonitorTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: ProcessInfo.thermalStateDidChangeNotification) {
                guard !Task.isCancelled else { return }
                if ProcessInfo.processInfo.thermalState == .critical {
                    await self?.handleCriticalThermalState()
                }
            }
        }
    }

    private func handleCriticalThermalState() {
        Self.logger.warning("Critical thermal state reached — unloading on-device Inkling weights")
        generationAbortError = .thermalThrottled
        unload()
    }

    public func clearFailureIfInstalled(for modelID: OnDeviceModelID? = nil) {
        if case .failed = snapshot.phase,
           modelID == nil || snapshot.activeModelID == nil || snapshot.activeModelID == modelID {
            snapshot.phase = isLoaded() ? .ready : .unloaded
            if !isLoaded() {
                snapshot.loadedModelID = nil
                snapshot.activeModelID = nil
            }
            publishSnapshot()
        }
    }

    private nonisolated static func resolveModelID(for modelDirectory: URL) -> OnDeviceModelID {
        let folder = modelDirectory.lastPathComponent
        if folder == InklingCheckpointSpec.nanbeige43_3B.localFolderName
            || folder.lowercased().contains("nanbeige")
            || NanbeigeConfig.isNanbeigeDirectory(modelDirectory) {
            return .nanbeige43_3B
        }
        return .inkling2Mini
    }

    internal nonisolated static func normalizedDirectoryKey(_ url: URL) -> String {
        let fm = FileManager.default
        let standardized = url.standardizedFileURL
        var current = standardized
        var missingComponents: [String] = []
        while current.path != "/" && !fm.fileExists(atPath: current.path) {
            missingComponents.append(current.lastPathComponent)
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        let symlinkResolved = current.resolvingSymlinksInPath().standardizedFileURL
        let values = try? symlinkResolved.resourceValues(forKeys: [.canonicalPathKey, .volumeSupportsCaseSensitiveNamesKey])
        var resolved: URL
        if let canonical = values?.canonicalPath {
            resolved = URL(fileURLWithPath: canonical).standardizedFileURL
        } else {
            resolved = symlinkResolved
        }
        for component in missingComponents.reversed() {
            resolved.appendPathComponent(component)
        }
        var path = resolved.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        for prefix in ["/private/var", "/private/tmp", "/private/etc"] {
            if path == prefix {
                path = String(path.dropFirst("/private".count))
                break
            } else if path.hasPrefix(prefix + "/") {
                path = String(path.dropFirst("/private".count))
                break
            }
        }
        if values?.volumeSupportsCaseSensitiveNames == false {
            path = path.lowercased()
        }
        return path
    }

    private func isDirectoryLocked(_ modelDirectory: URL) -> Bool {
        storageUpdateLockCount > 0 || (lockedDirectoryCounts[Self.normalizedDirectoryKey(modelDirectory)] ?? 0) > 0
    }

    public func isUsing(modelDirectory: URL) -> Bool {
        let path = Self.normalizedDirectoryKey(modelDirectory)
        if loadedDirectory.map(Self.normalizedDirectoryKey) == path { return true }
        if loadingDirectory.map(Self.normalizedDirectoryKey) == path { return true }
        if activeGenerations.values.contains(where: { $0.directoryPath == path }) { return true }
        #if !targetEnvironment(simulator)
        if activeDetachedLoader?.directoryPath == path { return true }
        #endif
        return false
    }

    private nonisolated static func availableProcMemoryBytes() -> UInt64? {
        #if os(iOS)
        return UInt64(os_proc_available_memory())
        #else
        return nil
        #endif
    }

    private func recordLoadProgress(id: UUID, loaded: Int, total: Int) {
        guard loadID == id else { return }
        snapshot.loadProgress = "Loaded \(loaded) of \(total) layers"
        publishSnapshot()
    }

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

    private func removeTelemetryContinuation(_ id: UUID) { telemetryContinuations.removeValue(forKey: id) }

    private func publishSnapshot() {
        refreshSystemStats()
        let snap = snapshot
        for cont in telemetryContinuations.values { cont.yield(snap) }
    }

    private func refreshSystemStats() {
        let mem = InklingMemoryInfo.footprintGB()
        snapshot.footprintCurrentGB = mem.current
        snapshot.footprintPeakGB = mem.peak
        snapshot.thermalLabel = InklingRuntimeSnapshot.currentThermalLabel()
        #if !targetEnvironment(simulator)
        snapshot.kvCacheTokens = activeCache?.seqLen ?? 0
        if let stats = model?.splitStore?.stats, stats.calls > 0 {
            snapshot.coldExpertHitRate = Double(stats.kept + stats.cached) / Double(stats.calls)
        } else {
            snapshot.coldExpertHitRate = nil
        }
        #else
        snapshot.kvCacheTokens = simulatorCachedTokens
        #endif
    }

    public func isLoaded() -> Bool {
        #if targetEnvironment(simulator)
        simulatorLoaded
        #else
        model != nil && tokenizer != nil
        #endif
    }

    /// Clears the active multi-turn KV cache while keeping model weights warm in RAM.
    public func clearKVCache() {
        if snapshot.generationID != nil {
            pendingKVCacheClear = true
            return
        }
        pendingKVCacheClear = false
        #if !targetEnvironment(simulator)
        activeCache = nil; cachedThreadID = nil; cachedTokenIDs.removeAll(keepingCapacity: false)
        model?.splitStore?.clearCache(); MLX.Memory.clearCache()
        #else
        simulatorCachedTokens = 0
        #endif
        publishSnapshot()
    }

    /// Loads `Inkling2Model` or `NanbeigeModel` and `AutoTokenizer` eagerly (Warm Up) or lazily before first turn.
    public func prepare(modelDirectory: URL) async throws {
        ensureThermalMonitor()
        guard !isDirectoryLocked(modelDirectory) else {
            throw InklingEngineError.modelUpdating
        }
        guard ProcessInfo.processInfo.thermalState != .critical else {
            unload()
            throw InklingEngineError.thermalThrottled
        }
        try Task.checkCancellation()
        idleUnload?.cancel()
        let targetPath = Self.normalizedDirectoryKey(modelDirectory)
        while let existingLoad = activeLoad {
            let sameTarget = existingLoad.directoryPath == targetPath
            let outcome = await awaitLoadCompletion(loadID: existingLoad.id)
            try Task.checkCancellation()
            if sameTarget, case .failure(let error) = outcome, !(error is CancellationError) {
                throw error
            }
        }
        guard !isDirectoryLocked(modelDirectory) else {
            throw InklingEngineError.modelUpdating
        }
        // Prevent double-loading 4+ GB weights while a previously cancelled detached loader is still unwinding.
        #if !targetEnvironment(simulator)
        while let pendingID = activeDetachedLoader?.id {
            await awaitAndDropDetachedLoader(id: pendingID, cancel: false)
            try Task.checkCancellation()
        }
        #endif
        guard !isDirectoryLocked(modelDirectory) else {
            throw InklingEngineError.modelUpdating
        }
        let targetModelID = Self.resolveModelID(for: modelDirectory)
        if loadedDirectory.map(Self.normalizedDirectoryKey) == targetPath, isLoaded() {
            let changed = snapshot.loadedModelID != targetModelID || snapshot.activeModelID != targetModelID
            snapshot.loadedModelID = targetModelID
            snapshot.activeModelID = targetModelID
            if changed { publishSnapshot() }
            scheduleIdleUnload()
            return
        }
        if isLoaded() { discardWeights() }

        let id = UUID()
        loadID = id
        loadingDirectory = modelDirectory
        snapshot.phase = .loading
        snapshot.loadedModelID = nil
        snapshot.activeModelID = targetModelID
        snapshot.loadProgress = nil
        publishSnapshot()
        let task = Task<Void, Never> {
            let outcome: Result<Void, Error>
            do {
                try await loadWeights(modelDirectory: modelDirectory)
                if loadID == id {
                    guard !isDirectoryLocked(modelDirectory) else {
                        discardWeights()
                        loadingDirectory = nil
                        snapshot.activeModelID = nil
                        throw InklingEngineError.modelUpdating
                    }
                    loadedDirectory = modelDirectory
                    loadingDirectory = nil
                    snapshot.loadedModelID = targetModelID
                    snapshot.activeModelID = targetModelID
                    snapshot.phase = .ready
                }
                outcome = .success(())
            } catch {
                if loadID == id {
                    loadingDirectory = nil
                    let isCancelledOrUpdating = error is CancellationError || (error as? InklingEngineError) == .modelUpdating
                    snapshot.loadedModelID = nil
                    snapshot.activeModelID = isCancelledOrUpdating ? nil : targetModelID
                    snapshot.phase = isCancelledOrUpdating ? .unloaded : .failed(error.localizedDescription)
                }
                outcome = .failure(error)
            }
            completeActiveLoad(id: id, outcome: outcome)
        }
        activeLoad = ActiveLoad(id: id, directoryPath: targetPath, task: task, waiters: [:])
        let outcome = await awaitLoadCompletion(loadID: id)
        try Task.checkCancellation()
        if case .failure(let error) = outcome {
            throw error
        }
    }

    private func awaitLoadCompletion(loadID: UUID) async -> Result<Void, Error>? {
        guard activeLoad?.id == loadID else { return lastLoadOutcomes[loadID] }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard var load = activeLoad, load.id == loadID else {
                    continuation.resume()
                    return
                }
                if Task.isCancelled {
                    if load.waiters.isEmpty {
                        load.task.cancel()
                    }
                    continuation.resume()
                    return
                }
                load.waiters[waiterID] = continuation
                activeLoad = load
            }
        } onCancel: {
            Task { await self.cancelLoadWaiter(loadID: loadID, waiterID: waiterID) }
        }
        return lastLoadOutcomes[loadID]
    }

    private func cancelLoadWaiter(loadID: UUID, waiterID: UUID) {
        guard var load = activeLoad, load.id == loadID else { return }
        if let continuation = load.waiters.removeValue(forKey: waiterID) {
            activeLoad = load
            continuation.resume()
        }
        if activeLoad?.id == loadID, activeLoad?.waiters.isEmpty == true {
            activeLoad?.task.cancel()
        }
    }

    private func completeActiveLoad(id: UUID, outcome: Result<Void, Error>) {
        lastLoadOutcomes[id] = outcome
        if lastLoadOutcomes.count > 16 {
            lastLoadOutcomes.removeAll(keepingCapacity: true)
            lastLoadOutcomes[id] = outcome
        }
        if let load = activeLoad, load.id == id {
            activeLoad = nil
            for continuation in load.waiters.values {
                continuation.resume()
            }
        }
        if loadID == id {
            finishLoad()
        }
    }

    private func finishLoad() {
        loadID = nil; snapshot.loadProgress = nil
        publishSnapshot(); scheduleIdleUnload()
    }

    private func scheduleIdleUnload() {
        idleUnload?.cancel()
        guard snapshot.generationID == nil, isLoaded() else { return }
        idleUnload = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        guard !Task.isCancelled, snapshot.generationID == nil else { return }
        unload()
    }

    private func loadWeights(modelDirectory: URL) async throws {
        try Task.checkCancellation()
        let hardware = InklingHardwareGate.current()

        #if targetEnvironment(simulator)
        _ = hardware
        let start = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for: .milliseconds(150))
        try Task.checkCancellation()
        guard !isDirectoryLocked(modelDirectory) else { throw InklingEngineError.modelUpdating }
        simulatorLoaded = true
        snapshot.loadDurationSeconds = ProcessInfo.processInfo.systemUptime - start
        #else
        guard case .supported(let memoryGB, let splitCacheBytes, let mlxCacheLimit) = hardware else {
            throw InklingEngineError.unsupportedHardware(hardware.summaryText)
        }
        let markerURL = modelDirectory.appending(path: ".download-in-progress")
        if FileManager.default.fileExists(atPath: markerURL.path) {
            if let reason = try? String(contentsOf: markerURL, encoding: .utf8), !reason.isEmpty {
                throw InklingEngineError.checkpointNotInstalled
            }
            throw InklingEngineError.modelUpdating
        }
        guard FileManager.default.fileExists(atPath: modelDirectory.appending(path: "config.json").path) else {
            throw InklingEngineError.checkpointNotInstalled
        }
        let isNanbeige = NanbeigeConfig.isNanbeigeDirectory(modelDirectory)
        if isNanbeige {
            let hasWeights = FileManager.default.fileExists(atPath: modelDirectory.appending(path: "model.safetensors").path)
                || ((try? FileManager.default.contentsOfDirectory(at: modelDirectory, includingPropertiesForKeys: nil)
                    .contains { $0.pathExtension == "safetensors" }) ?? false)
            guard hasWeights else { throw InklingEngineError.checkpointNotInstalled }
        } else {
            guard FileManager.default.fileExists(atPath: modelDirectory.appending(path: "split.json").path) else {
                throw InklingEngineError.checkpointNotInstalled
            }
        }

        InklingSplitStore.cacheBytesOverride = splitCacheBytes
        MLX.Memory.cacheLimit = mlxCacheLimit

        let loadStart = ProcessInfo.processInfo.systemUptime
        let loadedTokenizer: any Tokenizer
        do { loadedTokenizer = try await AutoTokenizer.from(modelFolder: modelDirectory, strict: false) }
        catch {
            try Task.checkCancellation()
            throw InklingEngineError.tokenizerLoadFailed(error.localizedDescription)
        }
        try Task.checkCancellation()
        let compactPrefill = memoryGB < Double(InklingHardwareGate.highMemoryThresholdBytes) / 1e9
        maxGlobalKVLen = compactPrefill ? 2048 : 4096
        let currentLoadID = loadID
        var committed = false
        defer {
            // Runs after the inner loader scope releases `modelLoader` and `loadedModelBox`.
            if !committed {
                MLX.Memory.clearCache()
            }
        }
        try await { () async throws in
            let modelLoader = Task.detached(priority: .userInitiated) { [weak self] () throws -> UncheckedBox<LoadedModel> in
                let loadedModel: LoadedModel
                if isNanbeige {
                    let m = try NanbeigeModel(directory: modelDirectory, compactPrefill: compactPrefill) { loaded, total in
                        if let currentLoadID {
                            Task { await self?.recordLoadProgress(id: currentLoadID, loaded: loaded, total: total) }
                        }
                    }
                    loadedModel = .nanbeige(m)
                } else {
                    let m = try Inkling2Model(directory: modelDirectory, compactPrefill: compactPrefill) { loaded, total in
                        if let currentLoadID {
                            Task { await self?.recordLoadProgress(id: currentLoadID, loaded: loaded, total: total) }
                        }
                    }
                    loadedModel = .inkling(m)
                }
                return UncheckedBox(value: loadedModel)
            }
            let loaderID = UUID()
            let directoryPath = Self.normalizedDirectoryKey(modelDirectory)
            activeDetachedLoader = (id: loaderID, directoryPath: directoryPath, task: modelLoader)
            defer {
                if activeDetachedLoader?.id == loaderID {
                    activeDetachedLoader = nil
                }
            }
            let loadedModelBox = try await withTaskCancellationHandler {
                try await modelLoader.value
            } onCancel: {
                modelLoader.cancel()
                Task { await self.finishDetachedLoaderCleanup(id: loaderID) }
            }
            try Task.checkCancellation()
            guard !isDirectoryLocked(modelDirectory) else {
                throw InklingEngineError.modelUpdating
            }
            tokenizer = loadedTokenizer; model = loadedModelBox.value
            snapshot.loadDurationSeconds = ProcessInfo.processInfo.systemUptime - loadStart
            committed = true
        }()
        #endif
    }

    /// Cancels active generation and weight loading, waits for unwinding to complete, unloads weights from RAM,
    /// and prevents reloading until `endStorageUpdate(for:)` is called.
    /// Pass `modelDirectory` to scope locking and unloading to a single checkpoint folder, or `nil` for all models.
    public func beginStorageUpdate(for modelDirectory: URL? = nil) async {
        let targetPath = modelDirectory.map(Self.normalizedDirectoryKey)
        if let targetPath {
            lockedDirectoryCounts[targetPath, default: 0] += 1
        } else {
            storageUpdateLockCount += 1
        }

        func matchesTarget(_ url: URL?) -> Bool {
            guard let targetPath else { return true }
            return url.map(Self.normalizedDirectoryKey) == targetPath
        }
        func matchesTargetPath(_ path: String?) -> Bool {
            guard let targetPath else { return true }
            return path == targetPath
        }
        func matchingGenerationIDs() -> [UUID] {
            guard let targetPath else { return Array(activeGenerations.keys) }
            return activeGenerations.compactMap { $0.value.directoryPath == targetPath ? $0.key : nil }
        }

        let hasMatchingCleanup: Bool = {
            #if !targetEnvironment(simulator)
            matchesTargetPath(activeDetachedLoader?.directoryPath)
            #else
            false
            #endif
        }()
        guard matchesTarget(loadedDirectory) || matchesTarget(loadingDirectory) || !matchingGenerationIDs().isEmpty || hasMatchingCleanup else {
            return
        }

        if matchesTarget(loadedDirectory) || matchesTarget(loadingDirectory) {
            idleUnload?.cancel()
            idleUnload = nil
        }
        if matchesTarget(loadingDirectory) {
            activeLoad?.task.cancel()
        }

        while true {
            let matchedGenerations = matchingGenerationIDs()
            guard !matchedGenerations.isEmpty else { break }
            generationAbortError = nil
            for genID in matchedGenerations {
                storageAbortedGenerationIDs.insert(genID)
                activeGenerations[genID]?.handle.cancel()
            }
            await withCheckedContinuation { continuation in
                generationWaiters.append(continuation)
            }
        }
        while let pendingLoad = activeLoad, matchesTargetPath(pendingLoad.directoryPath) {
            pendingLoad.task.cancel()
            await pendingLoad.task.value
        }
        #if !targetEnvironment(simulator)
        while let pendingID = activeDetachedLoader.flatMap({ matchesTargetPath($0.directoryPath) ? $0.id : nil }) {
            await awaitAndDropDetachedLoader(id: pendingID, cancel: true)
        }
        #endif
        if targetPath == nil || matchesTarget(loadedDirectory) || matchesTarget(loadingDirectory) {
            unload()
        }
    }

    /// Releases a storage-update lock acquired by `beginStorageUpdate(for:)`.
    public func endStorageUpdate(for modelDirectory: URL? = nil) {
        if let targetPath = modelDirectory.map(Self.normalizedDirectoryKey) {
            if let current = lockedDirectoryCounts[targetPath], current > 1 {
                lockedDirectoryCounts[targetPath] = current - 1
            } else {
                lockedDirectoryCounts.removeValue(forKey: targetPath)
            }
        } else {
            storageUpdateLockCount = max(0, storageUpdateLockCount - 1)
        }
    }

    #if !targetEnvironment(simulator)
    private func awaitAndDropDetachedLoader(id: UUID, cancel: Bool) async {
        var dropped = false
        do {
            guard let pending = activeDetachedLoader, pending.id == id else { return }
            if cancel { pending.task.cancel() }
            _ = try? await pending.task.value
            if activeDetachedLoader?.id == id {
                activeDetachedLoader = nil
            }
            dropped = true
        }
        // `pending` and `activeDetachedLoader` have dropped their references to the detached Task
        // (and its 4+ GB LoadedModel result) before flushing the MLX buffer cache.
        if dropped {
            MLX.Memory.clearCache()
        }
    }

    private func finishDetachedLoaderCleanup(id: UUID) async {
        await awaitAndDropDetachedLoader(id: id, cancel: true)
    }
    #endif

    /// Evicts resident weights, KV cache, and MLX allocator cache immediately.
    public func unload() {
        idleUnload?.cancel(); idleUnload = nil
        if let load = activeLoad {
            activeLoad = nil
            load.task.cancel()
            lastLoadOutcomes[load.id] = .failure(CancellationError())
            for continuation in load.waiters.values {
                continuation.resume()
            }
        }
        loadID = nil; loadingDirectory = nil
        snapshot.generationID = nil; snapshot.loadProgress = nil; snapshot.activeModelID = nil
        discardWeights()
        snapshot.phase = .unloaded
        publishSnapshot()
    }

    private func discardWeights() {
        loadedDirectory = nil
        snapshot.loadedModelID = nil
        #if !targetEnvironment(simulator)
        activeCache = nil; cachedThreadID = nil; cachedTokenIDs.removeAll(keepingCapacity: false)
        model = nil; tokenizer = nil; MLX.Memory.clearCache()
        Self.logger.info("Unloaded Inkling-2-Mini weights and cleared MLX cache")
        #else
        simulatorLoaded = false; simulatorCachedTokens = 0
        #endif
        snapshot.kvCacheTokens = 0; snapshot.coldExpertHitRate = nil
        snapshot.lastTokensPerSecond = nil; snapshot.lastTTFTSeconds = nil; snapshot.loadDurationSeconds = nil
    }

    public nonisolated func streamChat(
        threadID: UUID = UUID(), generationID: UUID = UUID(), messages: [ChatMessage],
        effort: ReasoningEffort, tools: [RegentsToolSpec], modelDirectory: URL,
        parameters: InferenceParameters = .balanced
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let handle = GenerationHandle()
            let task = Task {
                do {
                    var completed = false
                    defer {
                        if #available(iOS 27, macOS 27, *) {
                            await withTaskCancellationShield { await self.finishGenerationState(id: generationID, completed: completed) }
                        } else {
                            await self.finishGenerationState(id: generationID, completed: completed)
                        }
                    }
                    try await self.runGeneration(
                        threadID: threadID, generationID: generationID, handle: handle, messages: messages, effort: effort,
                        tools: tools, modelDirectory: modelDirectory, parameters: parameters, continuation: continuation
                    )
                    completed = true
                } catch is CancellationError {
                    if !Task.isCancelled, let abort = await self.consumeGenerationAbortError() {
                        continuation.finish(throwing: abort)
                        return
                    }
                    // Consumer stop closes the stream normally after the partial cache is released.
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                continuation.finish()
            }
            handle.attach(task)
            continuation.onTermination = { _ in handle.cancel() }
        }
    }

    private func consumeGenerationAbortError() -> InklingEngineError? {
        let err = generationAbortError
        generationAbortError = nil
        return err
    }

    private func finishGenerationState(id: UUID, completed: Bool) {
        storageAbortedGenerationIDs.remove(id)
        if activeGenerations.removeValue(forKey: id) != nil {
            let waiters = generationWaiters
            generationWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        guard snapshot.generationID == id else { return }
        if !completed || pendingKVCacheClear {
            pendingKVCacheClear = false
            #if !targetEnvironment(simulator)
            activeCache = nil; cachedThreadID = nil; cachedTokenIDs.removeAll(keepingCapacity: false)
            #else
            simulatorCachedTokens = 0
            #endif
            if !completed {
                snapshot.lastTokensPerSecond = nil; snapshot.lastTTFTSeconds = nil
            }
        }
        #if !targetEnvironment(simulator)
        model?.splitStore?.clearCache(); MLX.Memory.clearCache()
        #endif
        snapshot.generationID = nil
        if case .failed = snapshot.phase { publishSnapshot(); return }
        if isLoaded() {
            snapshot.phase = .ready
        } else {
            snapshot.phase = .unloaded
            snapshot.loadedModelID = nil
            snapshot.activeModelID = nil
        }
        publishSnapshot()
        scheduleIdleUnload()
    }

    private func checkGeneration(_ id: UUID) throws {
        if let abort = generationAbortError {
            generationAbortError = nil
            throw abort
        }
        if ProcessInfo.processInfo.thermalState == .critical {
            handleCriticalThermalState()
            generationAbortError = nil
            throw InklingEngineError.thermalThrottled
        }
        guard !storageAbortedGenerationIDs.contains(id) else { throw CancellationError() }
        try Task.checkCancellation()
        guard snapshot.generationID == id else { throw CancellationError() }
    }

    private func runGeneration(
        threadID: UUID, generationID: UUID, handle: GenerationHandle, messages: [ChatMessage], effort: ReasoningEffort,
        tools: [RegentsToolSpec], modelDirectory: URL, parameters: InferenceParameters,
        continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        guard !isDirectoryLocked(modelDirectory) else { throw InklingEngineError.modelUpdating }
        activeGenerations[generationID] = (directoryPath: Self.normalizedDirectoryKey(modelDirectory), handle: handle)
        generationAbortError = nil
        pendingKVCacheClear = false
        snapshot.generationID = generationID; snapshot.lastTTFTSeconds = nil; snapshot.lastTokensPerSecond = nil
        let isNanbeige = NanbeigeConfig.isNanbeigeDirectory(modelDirectory)
            || modelDirectory.lastPathComponent.lowercased().contains("nanbeige")
        let prompt = isNanbeige
            ? NanbeigeChatTemplate.renderPrompt(messages: messages, reasoningEffort: effort, tools: tools)
            : InklingChatTemplate.renderPrompt(messages: messages, reasoningEffort: effort, tools: tools)
        guard !prompt.isEmpty else { throw InklingEngineError.emptyPrompt }

        try await prepare(modelDirectory: modelDirectory)
        try checkGeneration(generationID)
        snapshot.phase = .preparingPrompt
        publishSnapshot()
        #if targetEnvironment(simulator)
        snapshot.phase = .generating
        publishSnapshot()
        try await runSimulatorPreview(
            generationID: generationID, messages: messages, effort: effort,
            tools: tools, parameters: parameters, isNanbeige: isNanbeige, continuation: continuation
        )
        #else
        guard let tok = tokenizer, let loadedModel = model else { throw InklingEngineError.checkpointNotInstalled }
        let useNanbeigeTemplate = loadedModel.isNanbeige
        let reservedGenerationTokens = min(256, max(64, maxGlobalKVLen / 4))
        let maxPromptTokens = max(256, maxGlobalKVLen - reservedGenerationTokens)
        let renderFn: ([ChatMessage], ReasoningEffort, [RegentsToolSpec]) -> String = { msgs, eff, tls in
            if useNanbeigeTemplate {
                return NanbeigeChatTemplate.renderPrompt(messages: msgs, reasoningEffort: eff, tools: tls)
            }
            return InklingChatTemplate.renderPrompt(messages: msgs, reasoningEffort: eff, tools: tls)
        }
        let budgeted = InklingPromptBudgeter.fitPrompt(
            messages: messages,
            reasoningEffort: effort,
            tools: tools,
            maxPromptTokens: maxPromptTokens,
            render: renderFn,
            tokenCount: { tok.encode(text: $0, addSpecialTokens: false).count }
        )
        if budgeted.droppedMessageCount > 0 {
            Self.logger.info("Trimmed \(budgeted.droppedMessageCount) oldest on-device turns to keep system instructions within \(self.maxGlobalKVLen)-token KV window")
        }
        let promptIDs = tok.encode(text: budgeted.prompt, addSpecialTokens: false)
        guard !promptIDs.isEmpty else { throw InklingEngineError.emptyPrompt }

        let cache: ActiveKVCache; let prefillIDs: [Int]; let reusedPrefixCount: Int
        if let existing = activeCache, cachedThreadID == threadID, !cachedTokenIDs.isEmpty,
           promptIDs.count > cachedTokenIDs.count, promptIDs.starts(with: cachedTokenIDs),
           existing.seqLen == cachedTokenIDs.count {
            cache = existing; prefillIDs = Array(promptIDs[cachedTokenIDs.count...]); reusedPrefixCount = cachedTokenIDs.count
        } else {
            cache = try makeGenerationCache(); prefillIDs = promptIDs; reusedPrefixCount = 0; cachedThreadID = threadID
        }

        cachedTokenIDs = []
        activeCache = cache
        var inklingParser = InklingStreamParser()
        var nanbeigeParser = NanbeigeStreamParser(startsInThinking: NanbeigeChatTemplate.enablesThinking(for: effort))
        var streamingDecoder = InklingStreamingDecoder()
        var stopMatcher = InklingStopSequenceMatcher(stopSequences: parameters.stopSequences)
        var generatedTokenIDs: [Int] = []
        let endOfTurnIDs = useNanbeigeTemplate ? NanbeigeChatTemplate.endOfTurnTokenIDs : InklingChatTemplate.endOfTurnTokenIDs

        let start = ProcessInfo.processInfo.systemUptime
        var currentToken = try nextToken(inputIDs: prefillIDs, cache: cache, recentTokens: Array(promptIDs.suffix(64)), parameters: parameters)
        MLX.Memory.clearCache()
        try checkGeneration(generationID)
        let firstTokenAt = ProcessInfo.processInfo.systemUptime
        let ttft = firstTokenAt - start
        snapshot.lastTTFTSeconds = ttft
        snapshot.phase = .generating
        publishSnapshot()
        model?.splitStore?.markPrefillDone()

        let reasoningStart = useNanbeigeTemplate
            ? NanbeigeChatTemplate.thinkStartTokenID
            : tok.convertTokenToId(InklingChatTemplate.contentThinking)
        let sectionEnd = useNanbeigeTemplate
            ? NanbeigeChatTemplate.thinkEndTokenID
            : tok.convertTokenToId(InklingChatTemplate.endMessage)
        var inReasoning = useNanbeigeTemplate && NanbeigeChatTemplate.enablesThinking(for: effort)
        var reasoningCount = 0; var generatedCount = 0; var hitStopSequence = false
        var lastTelemetryAt = firstTokenAt; var lastTelemetryCount = 1

        func emitParsedEvents(_ events: [StreamEvent]) {
            for event in events {
                if case .text(let chunk) = event, !stopMatcher.stopSequences.isEmpty {
                    let safe = stopMatcher.push(chunk)
                    if !safe.isEmpty { continuation.yield(.text(safe)) }
                    if stopMatcher.didHitStopSequence { hitStopSequence = true; return }
                } else {
                    continuation.yield(event)
                }
            }
        }

        func emitDecodedToken(_ tokenID: Int) {
            if tokenID == reasoningStart { inReasoning = true }
            else if tokenID == sectionEnd { inReasoning = false }
            else if inReasoning { reasoningCount += 1 }
            let delta = streamingDecoder.push(tokenID: tokenID) { ids in
                tok.decode(tokens: ids, skipSpecialTokens: false)
            }
            if !delta.isEmpty {
                let parsed = useNanbeigeTemplate ? nanbeigeParser.push(delta) : inklingParser.push(delta)
                emitParsedEvents(parsed)
            }
        }

        if !endOfTurnIDs.contains(currentToken) {
            generatedCount += 1; generatedTokenIDs.append(currentToken); emitDecodedToken(currentToken)
        }

        while generatedCount < parameters.maxTokens
            && !endOfTurnIDs.contains(currentToken) && !hitStopSequence {
            try checkGeneration(generationID)
            if ProcessInfo.processInfo.thermalState == .critical {
                handleCriticalThermalState()
                throw InklingEngineError.thermalThrottled
            }
            if generatedCount > 0 && generatedCount.isMultiple(of: Self.decodeMemoryCheckInterval) {
                MLX.Memory.clearCache()
                if let avail = Self.availableProcMemoryBytes(), avail < Self.minAvailableMemoryBytes {
                    Self.logger.warning("Low available memory (\(avail) bytes) during on-device decode — stopping gracefully")
                    clearKVCache()
                    throw InklingEngineError.memoryPressure
                }
            }
            let recentOutput = generatedTokenIDs.suffix(64)
            let recent = Array(promptIDs.suffix(64 - recentOutput.count)) + recentOutput
            let nextTok: Int = try autoreleasepool {
                try nextToken(inputIDs: [currentToken], cache: cache, recentTokens: recent, parameters: parameters)
            }
            currentToken = nextTok
            if endOfTurnIDs.contains(currentToken) { break }
            generatedCount += 1; generatedTokenIDs.append(currentToken); emitDecodedToken(currentToken)

            let now = ProcessInfo.processInfo.systemUptime
            let interval = now - lastTelemetryAt
            if interval >= 0.4 {
                snapshot.lastTokensPerSecond = Double(generatedCount - lastTelemetryCount) / interval
                lastTelemetryAt = now; lastTelemetryCount = generatedCount
                publishSnapshot()
            }
            await Task.yield()
        }

        try checkGeneration(generationID)
        if !hitStopSequence {
            let tail = streamingDecoder.finish { ids in
                tok.decode(tokens: ids, skipSpecialTokens: false)
            }
            if !tail.isEmpty {
                let parsed = useNanbeigeTemplate ? nanbeigeParser.push(tail) : inklingParser.push(tail)
                emitParsedEvents(parsed)
            }
        }
        if !hitStopSequence {
            emitParsedEvents(useNanbeigeTemplate ? nanbeigeParser.finish() : inklingParser.finish())
        }
        let trailingStopSafe = stopMatcher.finish()
        if !trailingStopSafe.isEmpty {
            continuation.yield(.text(trailingStopSafe))
        }

        cachedTokenIDs = Array((promptIDs + generatedTokenIDs).prefix(cache.seqLen))
        let decodeElapsed = max(ProcessInfo.processInfo.systemUptime - firstTokenAt, 1e-6)
        let tps = generatedCount > 1 ? Double(generatedCount - 1) / decodeElapsed : 0
        snapshot.lastTokensPerSecond = tps; snapshot.lastTTFTSeconds = ttft
        continuation.yield(.completed(GenerationMetrics(
            tokensPerSecond: tps, timeToFirstTokenSeconds: ttft, generatedTokens: generatedCount,
            reasoningTokens: reasoningCount, promptTokens: promptIDs.count, cachedPrefixTokens: reusedPrefixCount,
            peakMemoryGB: InklingMemoryInfo.footprintGB().peak, costUSD: 0
        )))
        #endif
    }

    #if !targetEnvironment(simulator)
    private func makeGenerationCache() throws -> ActiveKVCache {
        guard let model else { throw InklingEngineError.checkpointNotInstalled }
        switch model {
        case .inkling(let m): return .inkling(m.makeCache(maxGlobalKVLen: maxGlobalKVLen))
        case .nanbeige(let m): return .nanbeige(m.makeCache(maxKVLen: maxGlobalKVLen))
        }
    }

    private func nextToken(inputIDs: [Int], cache: ActiveKVCache, recentTokens: [Int], parameters: InferenceParameters) throws -> Int {
        guard let model else { throw InklingEngineError.checkpointNotInstalled }
        let output: MLXArray
        switch (model, cache) {
        case (.inkling(let m), .inkling(let c)):
            output = try m.forwardLast(inputIDs, cache: c, greedy: parameters.usesGreedyFastPath)
        case (.nanbeige(let m), .nanbeige(let c)):
            output = try m.forwardLast(inputIDs, cache: c, greedy: parameters.usesGreedyFastPath)
        default:
            throw InklingEngineError.checkpointNotInstalled
        }
        if parameters.usesGreedyFastPath {
            let arr = output[0, 0]
            switch cache {
            case .nanbeige:
                // Every updated KV slice is consumed by SDPA during `forwardLast`, so a single
                // `eval(arr)` commits the entire graph + KV updates in one Metal command buffer.
                eval(arr)
            case .inkling(let c):
                eval(arr); c.evalState()
            }
            return Int(arr.item(Int32.self))
        }
        let lastLogits = output[0, 0].asType(.float32)
        switch cache {
        case .nanbeige:
            eval(lastLogits)
        case .inkling(let c):
            eval(lastLogits); c.evalState()
        }
        return InklingSampler.sample(logits: lastLogits.asArray(Float.self), recentTokens: recentTokens, parameters: parameters)
    }
    #endif

    #if targetEnvironment(simulator)
    private func runSimulatorPreview(
        generationID: UUID, messages: [ChatMessage], effort: ReasoningEffort,
        tools: [RegentsToolSpec], parameters: InferenceParameters, isNanbeige: Bool,
        continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation
    ) async throws {
        var parser = InklingStreamParser()
        let scripted = buildSimulatorEnvelope(messages: messages, effort: effort, tools: tools, parameters: parameters, isNanbeige: isNanbeige)
        let promptEst = max(12, messages.reduce(0) { $0 + $1.effectivePromptText.count / 4 })
        var cursor = scripted.startIndex; var tokenEstimate = 0
        while cursor < scripted.endIndex {
            try checkGeneration(generationID)
            let next = scripted.index(cursor, offsetBy: 20, limitedBy: scripted.endIndex) ?? scripted.endIndex
            let piece = String(scripted[cursor..<next])
            cursor = next; tokenEstimate += max(1, piece.count / 4)
            for event in parser.push(piece) { continuation.yield(event) }
            try await Task.sleep(for: .milliseconds(14))
        }
        try checkGeneration(generationID)
        for event in parser.finish() { continuation.yield(event) }
        simulatorCachedTokens = promptEst + tokenEstimate
        continuation.yield(.completed(GenerationMetrics(costUSD: 0)))
    }

    private func buildSimulatorEnvelope(
        messages: [ChatMessage], effort: ReasoningEffort, tools: [RegentsToolSpec], parameters: InferenceParameters, isNanbeige: Bool
    ) -> String {
        let m = InklingChatTemplate.modelToken, think = InklingChatTemplate.contentThinking
        let text = InklingChatTemplate.contentText, invoke = InklingChatTemplate.contentInvokeToolJSON
        let end = InklingChatTemplate.endMessage, eos = InklingChatTemplate.endSampling

        if let last = messages.last, last.role == .tool {
            return "\(m)\(text)Here is the live Regents data from `\(last.toolName ?? "tool")`:\n\n```json\n\(last.text)\n```\(end)\(eos)"
        }

        let userText = messages.last(where: { $0.role == .user })?.effectivePromptText ?? ""
        let lower = userText.lowercased()
        if !tools.isEmpty {
            if lower.contains("balance") || (lower.contains("usdc") && !lower.contains("send") && !lower.contains("pay")) {
                return "\(m)\(think)Checking the connected Base Smart Account balance via Regents tools.\(end)\(m)get_wallet_balance\(invoke){\"args\":{},\"name\":\"get_wallet_balance\"}\(end)\(eos)"
            }
            if lower.contains("agent") && !lower.contains("pay") && !lower.contains("send") {
                return "\(m)\(think)Listing paired Regents agents for this account.\(end)\(m)list_agents\(invoke){\"args\":{},\"name\":\"list_agents\"}\(end)\(eos)"
            }
            if lower.contains("request") {
                return "\(m)\(think)Checking waiting agent payment requests.\(end)\(m)list_payment_requests\(invoke){\"args\":{\"status\":\"waiting\"},\"name\":\"list_payment_requests\"}\(end)\(eos)"
            }
            if lower.contains("pay ") || lower.contains("send ") {
                let call = #"{"args":{"amount_usdc":"5.00","note":"Drafted from Regents Chat","recipient":"0x1111111111111111111111111111111111111111"},"name":"draft_agent_payment"}"#
                return "\(m)\(think)Preparing a human-signed Base USDC payment draft. Funds will never move until you tap Sign & Send.\(end)\(m)draft_agent_payment\(invoke)\(call)\(end)\(eos)"
            }
        }

        let thinkingSection = effort == .none ? "" : "\(m)\(think)Running Simulator preview (effort: \(effort.label), temp: \(String(format: "%.2f", parameters.temperature)), top-p: \(String(format: "%.2f", parameters.topP)), max: \(parameters.maxTokens)).\(end)"
        let modelTitle = isNanbeige ? "Nanbeige 4.3 3B" : "Inkling 2 Mini"
        let reply = """
        ### \(modelTitle) · Simulator Preview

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
