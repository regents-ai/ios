import Foundation
import Observation
import OSLog
import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import RegentsWallet
import Security

struct PendingProviderSwitch: Identifiable, Equatable { let id = UUID(); let threadID: UUID; let from, to: InferenceRoute; let priorMessageCount: Int }

extension OnDeviceModelID {
    func route(effort: ReasoningEffort) -> InferenceRoute {
        switch self {
        case .nanbeige43_3B: .onDeviceNanbeige(effort: effort)
        case .inkling2Mini: .onDeviceInkling(effort: effort)
        }
    }
}

@MainActor @Observable
final class ChatStore {
    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "ChatStore")
    struct RuntimeTelemetryPoint: Identifiable, Sendable { let id = UUID(); let timestamp: Date; let tokensPerSecond, footprintGB: Double }
    private actor ChatStorePersistenceActor {
        private struct SaveJob {
            let seq: UInt64
            let store: EncryptedChatStore
            let snapshot: [ChatThread]
            let onFailure: @Sendable (Error) -> Void
        }
        private var latestJobs: [URL: SaveJob] = [:]
        private var workerTask: Task<Void, Never>?

        func enqueue(store: EncryptedChatStore, snapshot: [ChatThread], seq: UInt64, onFailure: @escaping @Sendable (Error) -> Void) {
            if let existing = latestJobs[store.fileURL], existing.seq > seq { return }
            latestJobs[store.fileURL] = SaveJob(seq: seq, store: store, snapshot: snapshot, onFailure: onFailure)
            guard workerTask == nil else { return }
            workerTask = Task { await self.drainLoop() }
        }

        func saveImmediately(store: EncryptedChatStore, snapshot: [ChatThread], seq: UInt64) async throws {
            await flush()
            if let existing = latestJobs[store.fileURL], existing.seq <= seq {
                latestJobs.removeValue(forKey: store.fileURL)
            }
            try store.save(snapshot)
        }

        private func drainLoop() async {
            while let (url, job) = latestJobs.first {
                latestJobs.removeValue(forKey: url)
                do { try job.store.save(job.snapshot) } catch { job.onFailure(error) }
            }
            workerTask = nil
        }

        func flush() async {
            while let task = workerTask {
                await task.value
            }
        }
    }
    private struct ProposedTurn { let thread: ChatThread; let sourceID: UUID; let clearsDraft: Bool }
    private struct CloudCatalogSnapshot: Codable, Sendable {
        let veniceModels: [VeniceModel]
        let boundlessModels: [BoundlessModel]
    }
    private struct LocalHydrationResult: Sendable {
        let localMemory: LocalMemoryStore.Contents, veniceAPIKey, boundlessGatewayURL, boundlessGatewayKey: String
        let cachedCatalog: RegentCachedSnapshot<CloudCatalogSnapshot>?
        let historyResult: Result<(EncryptedChatStore, [ChatThread]), Error>
    }
    private enum HistoryOpenMode { case initial, existing, separate }
    private struct InternalState {
        let persistenceActor = ChatStorePersistenceActor()
        let catalogCache = RegentDiskSnapshotStore<CloudCatalogSnapshot>(
            fileURL: RegentDiskSnapshotStore<CloudCatalogSnapshot>.defaultCacheURL(filename: "cloud-catalogs.v1.json")
        )
        var catalogCachedAt: Date?
        var hydrationTask: Task<Void, Never>?, chatStore: EncryptedChatStore?, hasUnsavedHistoryChanges = false
        var pendingChatWalletApprovals = 0, streamingRedaction: RedactionMap?, streamingTask: Task<Void, Never>?
        var pendingTurn: (proposed: ProposedTurn, source: ChatThread)?, drafts: [UUID: ChatDraft] = [:]
        var draftSaveTask: Task<Void, Never>?, modelStateTask: Task<Void, Never>?, nanbeigeModelStateTask: Task<Void, Never>?, telemetryTask: Task<Void, Never>?
        var sharedRemoteTransport: DirectHTTPSTransport?
        var veniceClient: VeniceClient?
        var boundlessClient: BoundlessClient?
        var persistenceSequence: UInt64 = 0
        var pendingToolRoundReviewContinuation: CheckedContinuation<(approved: Bool, autoApproveRest: Bool), Never>?
        var autoApproveCloudToolRoundsForCurrentTurn = false
        var catalogRefreshTask: Task<Void, Never>?
        var inFlightInboxIDs: Set<UUID> = []
        var hasExplicitLocalMemoryMutation = false
        var localModelSwapCounts: [OnDeviceModelID: Int] = [:]
    }

    let preferences: RegentPreferences, hardwareStatus: InklingHardwareStatus, inklingEngine = InklingEngine(), modelManager: InklingModelManager, nanbeigeModelManager: InklingModelManager
    let localMemoryStore = LocalMemoryStore(), speechPlayer = LocalSpeechPlayer()
    var veniceClient: VeniceClient {
        if let existing = state.veniceClient { return existing }
        let client = VeniceClient(transport: ensureRemoteTransport())
        state.veniceClient = client
        return client
    }
    var boundlessClient: BoundlessClient {
        if let existing = state.boundlessClient { return existing }
        let client = BoundlessClient(transport: ensureRemoteTransport())
        state.boundlessClient = client
        return client
    }
    private func ensureRemoteTransport() -> DirectHTTPSTransport {
        if let existing = state.sharedRemoteTransport { return existing }
        let created = DirectHTTPSTransport(networkPosture: { RegentNetworkState.shared.posture })
        state.sharedRemoteTransport = created
        return created
    }
    var localMemory: LocalMemoryStore.Contents = .init()
    private(set) var modelInstallState: InklingModelInstallState = .notInstalled
    private(set) var nanbeigeInstallState: InklingModelInstallState = .notInstalled
    private(set) var modelHasStoredFiles = false
    private(set) var nanbeigeHasStoredFiles = false
    private(set) var engineSnapshot: InklingRuntimeSnapshot = .initial()
    private(set) var telemetryHistory: [RuntimeTelemetryPoint] = []
    private(set) var veniceModels: [VeniceModel] = []
    private(set) var boundlessModels: [BoundlessModel] = []
    private(set) var isLoadingCloudCatalogs = false
    private(set) var veniceBalance: VeniceAccountBalance?
    var pendingCloudReview: PreparedCloudRequest?
    private(set) var isPendingCloudToolRound = false
    var pendingProviderSwitch: PendingProviderSwitch?
    private(set) var isHydratingHistory = false
    private(set) var chatHistoryRecoveryMessage: String?
    private(set) var chatHistoryURL = URL.applicationSupportDirectory.appending(path: "RegentsChat/threads.sealed")
    private(set) var threads: [ChatThread] = []
    var selectedThreadID: UUID?
    private(set) var streamingThreadID: UUID?
    private(set) var streamingMessageID: UUID?
    private(set) var activeStreamingRoute: InferenceRoute?
    /// One entry per press still signing, so repeat presses of one approval each keep the spinner up.
    private(set) var signingApprovalIDs: [String] = []
    var lastModelOpError: String?

    @ObservationIgnored private var state = InternalState()
    @ObservationIgnored weak var router: NavigationRouter?
    @ObservationIgnored weak var wallet: WalletStore?
    @ObservationIgnored weak var agentsStore: AgentsStore?
    @ObservationIgnored weak var cloakStore: CloakCompanionStore?
    @ObservationIgnored weak var networkMonitor: RegentNetworkMonitor?
    @ObservationIgnored var onModelStateChanged: (@MainActor (OnDeviceModelID, InklingModelInstallState) -> Void)?
    @ObservationIgnored var onRequestCloudReview: (@MainActor () -> Void)?

    #if DEBUG
    private var previewVeniceCreditOverride: Decimal?? = nil
    #endif

    var isStreaming: Bool { streamingThreadID != nil }
    var veniceCreditUSD: Decimal? {
        #if DEBUG
        if let override = previewVeniceCreditOverride { return override }
        if !preferences.allowsLiveActions, wallet?.isSignedIn == true { return Decimal(1840) / 100 }
        #endif
        return veniceBalance?.usd
    }
    var historySwitchUnavailableReason: String? { state.pendingChatWalletApprovals > 0 ? "Finish the pending wallet approval to switch histories." : (isStreaming ? "Stop the current reply to switch histories." : nil) }
    var sortedThreads: [ChatThread] { threads.sorted { $0.isPinned != $1.isPinned ? $0.isPinned : $0.updatedAt > $1.updatedAt } }
    var activeThread: ChatThread? {
        get { selectedThreadID.flatMap { id in threads.first { $0.id == id } } ?? sortedThreads.first }
        set { guard let u = newValue, let i = threadIndex(u.id) else { return }; threads[i] = u; persistThreads() }
    }

    init(preferences: RegentPreferences, isPreview: Bool) {
        self.preferences = preferences
        if isPreview {
            hardwareStatus = InklingHardwareGate.evaluate(isSimulator: false, hasMetal: true, physicalMemoryBytes: 8_000_000_000)
            let previewDir = FileManager.default.temporaryDirectory.appending(path: "RegentsShowcase")
            modelManager = InklingModelManager(storage: .init(baseDirectory: previewDir, spec: .inkling2Mini))
            nanbeigeModelManager = InklingModelManager(storage: .init(baseDirectory: previewDir, spec: .nanbeige43_3B))
        } else {
            modelManager = InklingModelManager(storage: .defaultApplicationSupport(spec: .inkling2Mini), deferDiskInspection: true)
            nanbeigeModelManager = InklingModelManager(storage: .defaultApplicationSupport(spec: .nanbeige43_3B), deferDiskInspection: true)
            hardwareStatus = InklingHardwareGate.current(); let savedID = preferences.chatHistoryID
            if let savedID, let id = UUID(uuidString: savedID) { chatHistoryURL = chatHistoryURL.deletingLastPathComponent().appending(path: "\(id.uuidString).sealed") }
            if savedID == nil { let t = makeDefaultThread(); threads = [t]; selectedThreadID = t.id } else { isHydratingHistory = true }
            let url = chatHistoryURL, first = savedID == nil, mem = localMemoryStore, catalogCache = state.catalogCache
            let initialPolicy = preferences.allowedConnections, manager = modelManager, nbManager = nanbeigeModelManager
            Task {
                await manager.setAllowedConnections(initialPolicy)
                await nbManager.setAllowedConnections(initialPolicy)
            }
            state.hydrationTask = Task(priority: .userInitiated) { [weak self] in await self?.hydrateLocalState(historyURL: url, firstOpen: first, memoryStore: mem, catalogCache: catalogCache) }
            startObservingStreams()
        }
    }

    private func threadIndex(_ id: UUID?) -> Int? { id.flatMap { target in threads.firstIndex { $0.id == target } } }
    private func messageIndices(threadID: UUID?, messageID: UUID?) -> (Int, Int)? { guard let t = threadIndex(threadID), let mID = messageID, let m = threads[t].messages.firstIndex(where: { $0.id == mID }) else { return nil }; return (t, m) }
    private func insertAndSelect(_ thread: ChatThread, persist: Bool = true) { threads.insert(thread, at: 0); selectedThreadID = thread.id; if persist { persistThreads() } }
    private func mutateThread(_ id: UUID, _ body: (inout ChatThread) -> Void) { guard let i = threadIndex(id) else { return }; body(&threads[i]); threads[i].updatedAt = Date(); persistThreads() }
    private func requireRemoteAI(for route: InferenceRoute) -> Bool {
        guard !route.privacyBoundary.leavesDevice || preferences.allowedConnections.allowsRemoteAI else {
            router?.errorMessage = preferences.allowedConnections.refusalMessage(for: route.shortProviderName)
            return false
        }
        if route.privacyBoundary.leavesDevice, let posture = networkMonitor?.posture, !posture.isOnline {
            router?.errorMessage = "You’re offline. Switch to an on-device model or reconnect to use \(route.shortProviderName)."
            return false
        }
        return true
    }
    private func runModelOp(preview: (() -> Void)? = nil, _ op: () async throws -> String) async {
        lastModelOpError = nil
        #if DEBUG
        if !preferences.allowsLiveActions { preview?(); return }
        #endif
        do { router?.showToast(try await op()) } catch {
            if !(error is CancellationError) {
                lastModelOpError = error.localizedDescription
                router?.errorMessage = error.localizedDescription
            }
        }
    }
    private func recordHistoryError(_ error: Error) { let m = Self.chatHistoryExplanation(for: error); if chatHistoryRecoveryMessage != nil { router?.errorMessage = m }; chatHistoryRecoveryMessage = m }
    func awaitInitialHydration() async { await state.hydrationTask?.value }
    func draft(for threadID: UUID) -> ChatDraft {
        if let d = state.drafts[threadID] { return d }
        let d = ChatDraft(text: threads.first { $0.id == threadID }?.draftText ?? "") { [weak self] in self?.scheduleDraftSave() }; state.drafts[threadID] = d; return d
    }
    func manager(for modelID: OnDeviceModelID) -> InklingModelManager {
        switch modelID {
        case .nanbeige43_3B: nanbeigeModelManager
        case .inkling2Mini: modelManager
        }
    }

    func installState(for modelID: OnDeviceModelID) -> InklingModelInstallState {
        switch modelID {
        case .nanbeige43_3B: nanbeigeInstallState
        case .inkling2Mini: modelInstallState
        }
    }

    func hasStoredLocalFiles(for modelID: OnDeviceModelID) -> Bool {
        switch modelID {
        case .nanbeige43_3B: nanbeigeHasStoredFiles
        case .inkling2Mini: modelHasStoredFiles
        }
    }

    private func isSwappingLocalModel(_ target: OnDeviceModelID) -> Bool {
        (state.localModelSwapCounts[target] ?? 0) > 0
    }

    var hasAnyOnDeviceModelInstalled: Bool {
        nanbeigeInstallState.isInstalled || modelInstallState.isInstalled
    }

    var pendingModelTransfer: OnDeviceModelID? {
        if nanbeigeInstallState.isActive { return .nanbeige43_3B }
        if modelInstallState.isActive { return .inkling2Mini }
        if nanbeigeInstallState == .waitingForWiFi { return .nanbeige43_3B }
        if modelInstallState == .waitingForWiFi { return .inkling2Mini }
        return nil
    }

    var preferredInstalledOnDeviceModel: OnDeviceModelID {
        if nanbeigeInstallState.isInstalled { return .nanbeige43_3B }
        if modelInstallState.isInstalled { return .inkling2Mini }
        return .nanbeige43_3B
    }

    func preferredOnDeviceRoute(effort: ReasoningEffort = .medium) -> InferenceRoute {
        preferredInstalledOnDeviceModel.route(effort: effort)
    }

    private func makeDefaultThread() -> ChatThread {
        ChatThread(
            title: "New Chat",
            route: (hardwareStatus.canRunOnDevice || hardwareStatus.isSimulatorMock)
                ? preferredOnDeviceRoute(effort: .medium)
                : .venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B", tier: .private),
            toolsEnabled: false
        )
    }

    @concurrent private static func loadLocalStateOffMain(
        historyURL: URL, firstOpen: Bool, memoryStore: LocalMemoryStore,
        catalogCache: RegentDiskSnapshotStore<CloudCatalogSnapshot>
    ) async -> LocalHydrationResult {
        let mem = memoryStore.load(), v = PrivateCloudKeychain.loadString(for: .veniceAPIKey) ?? "", bURL = PrivateCloudKeychain.loadString(for: .boundlessGatewayURL) ?? "", bKey = PrivateCloudKeychain.loadString(for: .boundlessGatewayKey) ?? ""
        let cachedCatalog = catalogCache.load()
        let res: Result<(EncryptedChatStore, [ChatThread]), Error>
        do { let s = EncryptedChatStore(fileURL: historyURL, key: try PrivateCloudKeychain.loadOrCreateChatKey(forHistoryAt: historyURL, allowCreation: firstOpen)); res = .success((s, try s.load(allowMissingFile: firstOpen))) }
        catch { res = .failure(error) }
        return LocalHydrationResult(localMemory: mem, veniceAPIKey: v, boundlessGatewayURL: bURL, boundlessGatewayKey: bKey, cachedCatalog: cachedCatalog, historyResult: res)
    }

    private func hydrateLocalState(
        historyURL: URL, firstOpen: Bool, memoryStore: LocalMemoryStore,
        catalogCache: RegentDiskSnapshotStore<CloudCatalogSnapshot>
    ) async {
        async let cloakLoad: Void = cloakStore?.hydrate() ?? ()
        let result = await Self.loadLocalStateOffMain(historyURL: historyURL, firstOpen: firstOpen, memoryStore: memoryStore, catalogCache: catalogCache); _ = await cloakLoad
        if !state.hasExplicitLocalMemoryMutation && localMemory.isEmpty { localMemory = result.localMemory }
        if let cached = result.cachedCatalog {
            if veniceModels.isEmpty { veniceModels = cached.payload.veniceModels }
            if boundlessModels.isEmpty { boundlessModels = cached.payload.boundlessModels }
            state.catalogCachedAt = cached.savedAt
        }
        preferences.applyHydratedKeychain(veniceAPIKey: result.veniceAPIKey, boundlessGatewayURL: result.boundlessGatewayURL, boundlessGatewayKey: result.boundlessGatewayKey)
        defer { isHydratingHistory = false }; guard state.chatStore == nil else { return }
        switch result.historyResult {
        case .success(let (store, loaded)):
            var merged = loaded
            for local in threads where (!local.messages.isEmpty || !(state.drafts[local.id]?.text.isEmpty ?? true)) && !merged.contains(where: { $0.id == local.id }) { merged.insert(local, at: 0) }
            if merged.isEmpty { merged = threads.isEmpty ? [makeDefaultThread()] : threads }
            applyOpenedHistory(store: store, url: historyURL, loaded: merged, remember: !firstOpen || !loaded.isEmpty)
        case .failure(let error): recordHistoryError(error)
        }
    }

    func openChatHistory() { guard state.chatStore == nil else { return }; do { try openChatHistory(at: chatHistoryURL, mode: preferences.chatHistoryID == nil ? .initial : .existing) } catch { recordHistoryError(error) } }
    func startSeparateChatHistory() {
        guard state.chatStore == nil else { return }
        do { try openChatHistory(at: chatHistoryURL.deletingLastPathComponent().appending(path: "\(UUID().uuidString).sealed"), mode: .separate) }
        catch { router?.errorMessage = "The separate history couldn’t be saved. Your previous history is unchanged." }
    }
    func otherChatHistoryURLs() -> [URL] {
        guard preferences.allowsLiveActions else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: chatHistoryURL.deletingLastPathComponent(), includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.lastPathComponent != chatHistoryURL.lastPathComponent && $0.pathExtension == "sealed" && ($0.lastPathComponent == "threads.sealed" || UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func reopenChatHistory(at url: URL) async -> String? {
        if let historySwitchUnavailableReason { return historySwitchUnavailableReason }
        if state.hasUnsavedHistoryChanges, let store = state.chatStore { do { try await saveCurrentHistory(in: store) } catch { return "Your latest chat changes couldn’t be saved. This history stays open." } }
        do { try openChatHistory(at: url, mode: .existing); return nil } catch { return Self.chatHistoryExplanation(for: error) }
    }
    private func openChatHistory(at url: URL, mode: HistoryOpenMode) throws {
        let store = EncryptedChatStore(fileURL: url, key: try PrivateCloudKeychain.loadOrCreateChatKey(forHistoryAt: url, allowCreation: mode != .existing))
        var loaded = try store.load(allowMissingFile: mode != .existing); if loaded.isEmpty { loaded = [makeDefaultThread()] }
        if mode == .separate { try store.save(loaded) }; state.draftSaveTask?.cancel(); state.drafts.removeAll()
        applyOpenedHistory(store: store, url: url, loaded: loaded, remember: mode != .initial || !loaded.isEmpty)
    }
    private func applyOpenedHistory(store: EncryptedChatStore, url: URL, loaded: [ChatThread], remember: Bool) {
        if remember { rememberSavedHistory(at: url) }
        state.chatStore = store; chatHistoryURL = url; let sorted = loaded.sorted { $0.updatedAt > $1.updatedAt }
        if threads != sorted { threads = sorted }
        if selectedThreadID == nil || !threads.contains(where: { $0.id == selectedThreadID }) { selectedThreadID = sortedThreads.first?.id }
        chatHistoryRecoveryMessage = nil
    }
    private func scheduleDraftSave() { guard state.chatStore != nil else { return }; state.hasUnsavedHistoryChanges = true; state.draftSaveTask?.cancel(); state.draftSaveTask = Task { do { try await Task.sleep(for: .milliseconds(300)) } catch { return }; persistThreads() } }
    private func rememberSavedHistory(at url: URL) { let name = url.deletingPathExtension().lastPathComponent; if preferences.chatHistoryID != name { preferences.chatHistoryID = name } }
    private static func chatHistoryExplanation(for error: Error) -> String {
        let f = error as NSError
        switch (f.domain, f.code) {
        case (NSOSStatusErrorDomain, Int(errSecInteractionNotAllowed)), (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue): return "Regents couldn’t access chat storage. If this iPhone just restarted, unlock it and retry. Any saved history is preserved."
        case (NSCocoaErrorDomain, CocoaError.fileReadNoSuchFile.rawValue): return "The selected history file is unavailable. Retry when the original file is back on this iPhone."
        case (NSOSStatusErrorDomain, Int(errSecItemNotFound)), (NSOSStatusErrorDomain, Int(errSecDecode)): return "The original device key is unavailable. Your encrypted history is preserved and needs that key to open."
        default: return "Regents couldn’t read the encrypted history. Any saved file is preserved on this iPhone."
        }
    }

    private static func resolveHasStoredFiles(
        state: InklingModelInstallState,
        manager: InklingModelManager
    ) async -> Bool {
        switch state {
        case .installed, .paused, .downloading, .verifying:
            true
        case .notInstalled:
            false
        case .checkingManifest, .waitingForWiFi, .failed:
            await manager.hasStoredFiles()
        }
    }

    private func startObservingStreams() {
        state.modelStateTask?.cancel(); state.modelStateTask = Task { [weak self] in guard let self else { return }
            for await next in await self.modelManager.stateStream() where !Task.isCancelled {
                let hasFiles = await Self.resolveHasStoredFiles(state: next, manager: self.modelManager)
                self.modelHasStoredFiles = hasFiles
                self.modelInstallState = next
                self.onModelStateChanged?(.inkling2Mini, next)
            }
        }
        state.nanbeigeModelStateTask?.cancel(); state.nanbeigeModelStateTask = Task { [weak self] in guard let self else { return }
            for await next in await self.nanbeigeModelManager.stateStream() where !Task.isCancelled {
                let hasFiles = await Self.resolveHasStoredFiles(state: next, manager: self.nanbeigeModelManager)
                self.nanbeigeHasStoredFiles = hasFiles
                self.nanbeigeInstallState = next
                self.onModelStateChanged?(.nanbeige43_3B, next)
            }
        }
        state.telemetryTask?.cancel(); state.telemetryTask = Task { [weak self] in guard let self else { return }
            for await snap in await self.inklingEngine.telemetryStream() where !Task.isCancelled {
                self.engineSnapshot = snap
                if let tps = snap.lastTokensPerSecond, tps > 0.05 { self.telemetryHistory.append(.init(timestamp: Date(), tokensPerSecond: tps, footprintGB: snap.footprintCurrentGB)); if self.telemetryHistory.count > 24 { self.telemetryHistory.removeFirst(self.telemetryHistory.count - 24) } }
            }
        }
    }

    func flushForBackground() async {
        stopStreaming(interruption: .background)
        if state.hasUnsavedHistoryChanges, let store = state.chatStore {
            let snapshot = prepareSnapshot(in: store)
            state.persistenceSequence &+= 1
            let seq = state.persistenceSequence
            let logger = Self.logger
            await state.persistenceActor.enqueue(store: store, snapshot: snapshot, seq: seq) { [weak self] error in
                logger.error("Failed to persist encrypted chat store: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor [weak self] in self?.state.hasUnsavedHistoryChanges = true }
            }
        }
        await state.persistenceActor.flush()
        speechPlayer.stop()
        await inklingEngine.unload()
    }
    func handleMemoryWarning() async {
        Self.logger.warning("Received iOS memory warning — evicting on-device MLX weights"); AnswerTextView.clearCache(); QRCodeView.clearCache()
        if let a = threads.first(where: { $0.id == streamingThreadID }), (a.route.isHybridAuto || a.route.isOnDevice) { stopStreaming(interruption: .memoryPressure) }; await inklingEngine.unload()
    }
    func warmUpLocalModel(for modelID: OnDeviceModelID? = nil) async {
        let target = modelID ?? activeThread?.route.onDeviceModelID ?? preferredInstalledOnDeviceModel
        let mgr = manager(for: target)
        await runModelOp(preview: {
            self.engineSnapshot.phase = .ready
            self.engineSnapshot.loadedModelID = target
            self.engineSnapshot.activeModelID = target
            self.engineSnapshot.footprintCurrentGB = target == .nanbeige43_3B ? 3.55 : 4.28
        }) {
            guard !isSwappingLocalModel(target) else { throw InklingEngineError.modelUpdating }
            try await inklingEngine.prepare(modelDirectory: mgr.storage.modelDirectory)
            return "\(target.displayName) loaded into RAM."
        }
    }
    func ejectLocalModel() async {
        await runModelOp(preview: {
            self.engineSnapshot.phase = .unloaded
            self.engineSnapshot.loadedModelID = nil
            self.engineSnapshot.activeModelID = nil
            self.engineSnapshot.footprintCurrentGB = 0.21
            self.engineSnapshot.kvCacheTokens = 0
            self.engineSnapshot.lastTokensPerSecond = nil
            self.engineSnapshot.coldExpertHitRate = nil
        }) {
            stopStreaming()
            await inklingEngine.unload()
            return "Ejected on-device model from RAM."
        }
    }
    func clearLocalKVCache() async { await runModelOp(preview: { self.engineSnapshot.kvCacheTokens = 0 }) { await inklingEngine.clearKVCache(); return "Cleared KV prefix cache." } }
    private func isStreamingLocalModel(_ target: OnDeviceModelID) -> Bool {
        guard isStreaming else { return false }
        if let route = activeStreamingRoute {
            if let routeModel = route.onDeviceModelID { return routeModel == target }
            return route.isHybridAuto && (engineSnapshot.activeModelID == target || engineSnapshot.loadedModelID == target)
        }
        return engineSnapshot.activeModelID == target || engineSnapshot.loadedModelID == target
    }
    private func beginLocalModelSwap(for target: OnDeviceModelID) async {
        state.localModelSwapCounts[target, default: 0] += 1
        if isStreamingLocalModel(target) {
            stopStreaming()
        }
        await inklingEngine.beginStorageUpdate(for: manager(for: target).storage.modelDirectory)
    }
    private func endLocalModelSwap(for target: OnDeviceModelID) async {
        await inklingEngine.endStorageUpdate(for: manager(for: target).storage.modelDirectory)
        if let count = state.localModelSwapCounts[target], count > 1 {
            state.localModelSwapCounts[target] = count - 1
        } else {
            state.localModelSwapCounts.removeValue(forKey: target)
        }
    }
    private func makeFileSwapHooks(for target: OnDeviceModelID) -> (before: @Sendable () async -> Void, after: @Sendable () async -> Void) {
        let engine = inklingEngine
        let targetDirectory = manager(for: target).storage.modelDirectory
        let before: @Sendable () async -> Void = { [weak self] in
            if let self {
                await self.beginLocalModelSwap(for: target)
            } else {
                await engine.beginStorageUpdate(for: targetDirectory)
            }
        }
        let after: @Sendable () async -> Void = { [weak self] in
            if let self {
                await self.endLocalModelSwap(for: target)
            } else {
                await engine.endStorageUpdate(for: targetDirectory)
            }
        }
        return (before, after)
    }
    func startLocalModelDownload(for target: OnDeviceModelID, networkPolicy: InklingDownloadNetworkPolicy = .wifiOnly) async {
        lastModelOpError = nil
        #if DEBUG
        guard preferences.allowsLiveActions else { return }
        #endif
        let mgr = manager(for: target)
        let current = await mgr.currentState()
        guard !current.isInstalled else { return }
        if await inklingEngine.isUsing(modelDirectory: mgr.storage.modelDirectory) {
            await beginLocalModelSwap(for: target)
            await endLocalModelSwap(for: target)
        }
        let hooks = makeFileSwapHooks(for: target)
        await mgr.startDownload(
            networkPolicy: networkPolicy,
            beforeFileSwap: hooks.before,
            afterFileSwap: hooks.after
        )
    }
    func resumeLocalModelDownloadsIfWaitingForWiFi() async {
        #if DEBUG
        guard preferences.allowsLiveActions else { return }
        #endif
        for target in OnDeviceModelID.allCases {
            let mgr = manager(for: target)
            guard await mgr.currentState() == .waitingForWiFi else { continue }
            if await inklingEngine.isUsing(modelDirectory: mgr.storage.modelDirectory) {
                await beginLocalModelSwap(for: target)
                await endLocalModelSwap(for: target)
            }
            let hooks = makeFileSwapHooks(for: target)
            await mgr.resumeIfWaitingForWiFi(beforeFileSwap: hooks.before, afterFileSwap: hooks.after)
        }
    }
    func importLocalCheckpointFolder(_ folderURL: URL, for modelID: OnDeviceModelID? = nil) async {
        await runModelOp {
            let target = modelID ?? InklingCheckpointSpec.detectModelID(in: folderURL)
            let hooks = makeFileSwapHooks(for: target)
            try await manager(for: target).importLocalDirectory(
                from: folderURL,
                beforeSwap: hooks.before,
                afterSwap: hooks.after
            )
            return "Imported and verified \(target.displayName)."
        }
    }
    func deleteLocalModel(_ target: OnDeviceModelID) async {
        let wasInstalled = installState(for: target).isInstalled
        await runModelOp {
            await beginLocalModelSwap(for: target)
            do {
                try await manager(for: target).deleteModel()
                await endLocalModelSwap(for: target)
                return wasInstalled
                    ? "Deleted \(target.displayName) weights."
                    : "Deleted \(target.displayName) local files."
            } catch {
                await endLocalModelSwap(for: target)
                throw error
            }
        }
    }
    func verifyInstalledCheckpoint(for target: OnDeviceModelID) async {
        await runModelOp {
            do {
                let n = try await manager(for: target).verifyInstalledCheckpoint()
                return "Verified \(n) \(target.displayName) files."
            } catch {
                if (error as? InklingModelError)?.isIntegrityError == true {
                    let targetDir = manager(for: target).storage.modelDirectory
                    if await inklingEngine.isUsing(modelDirectory: targetDir) {
                        await beginLocalModelSwap(for: target)
                        await endLocalModelSwap(for: target)
                    }
                }
                throw error
            }
        }
    }
    func saveLocalMemory(_ updated: LocalMemoryStore.Contents) { state.hasExplicitLocalMemoryMutation = true; localMemory = updated; guard preferences.allowsLiveActions else { return }; do { try localMemoryStore.save(updated); router?.showToast("Saved local-only USER.md & MEMORY.md.") } catch { router?.errorMessage = error.localizedDescription } }

    func refreshPrivateCloudCatalogsIfStale() async {
        let posture = networkMonitor?.posture ?? .onlineWiFi
        guard posture.isOnline else { return }
        if let savedAt = state.catalogCachedAt,
           !veniceModels.isEmpty,
           Date().timeIntervalSince(savedAt) < posture.recommendedCatalogRefreshInterval {
            await refreshVeniceBalance()
            return
        }
        await refreshPrivateCloudCatalogs()
    }

    func refreshPrivateCloudCatalogs() async {
        let posture = networkMonitor?.posture ?? .onlineWiFi
        guard preferences.allowsLiveActions, preferences.allowedConnections.allowsRemoteAI, posture.isOnline else { return }
        if let existing = state.catalogRefreshTask {
            await existing.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            self.isLoadingCloudCatalogs = true
            defer {
                self.isLoadingCloudCatalogs = false
                self.state.catalogRefreshTask = nil
            }
            let vClient = self.veniceClient, bClient = self.boundlessClient
            async let v: [VeniceModel]? = try? await vClient.fetchModels(includeAnonymous: false)
            async let b: [BoundlessModel]? = try? await bClient.fetchModels()
            var updated = false
            if let f = await v { self.veniceModels = f; updated = true }
            if let f = await b { self.boundlessModels = f; updated = true }
            if updated {
                let now = Date()
                self.state.catalogCachedAt = now
                let snapshot = CloudCatalogSnapshot(veniceModels: self.veniceModels, boundlessModels: self.boundlessModels)
                let cache = self.state.catalogCache
                Task.detached(priority: .utility) { _ = try? cache.save(snapshot, savedAt: now) }
            }
            await self.refreshVeniceBalance()
        }
        state.catalogRefreshTask = task
        await task.value
    }
    func resolveVeniceAuth() async throws -> VeniceAuth {
        let key = preferences.veniceAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !preferences.useVeniceWalletX402, !key.isEmpty { return .apiKey(key) }
        if let c = wallet?.walletController, wallet?.isSignedIn == true, wallet?.hasLiveSession == true { return .wallet(try await c.makeVeniceWalletSigner()) }
        if !key.isEmpty { return .apiKey(key) }; throw VeniceError.invalidCredentials
    }
    func refreshVeniceBalance() async {
        let posture = networkMonitor?.posture ?? .onlineWiFi
        guard preferences.allowedConnections.allowsRemoteAI else {
            veniceBalance = nil
            return
        }
        guard posture.isOnline else { return }
        let auth: VeniceAuth
        do {
            auth = try await resolveVeniceAuth()
        } catch VeniceError.invalidCredentials {
            veniceBalance = nil
            return
        } catch {
            return
        }
        do {
            veniceBalance = try await veniceClient.fetchBalance(auth: auth)
        } catch VeniceError.invalidCredentials {
            veniceBalance = nil
        } catch {
            // Preserve last known balance on transient connectivity failures.
        }
    }
    func topUpVeniceWithBaseUSDC(amount: BaseUSDC) async throws -> VeniceTopUpReceipt {
        guard let c = wallet?.walletController else { throw RegentsWalletError.notConfigured }
        let receipt = try await veniceClient.topUpWithBaseUSDC(amount: amount, terms: try await veniceClient.fetchTopUpTerms(), signer: try await c.makeVeniceWalletSigner())
        await refreshVeniceBalance(); await wallet?.refreshPortfolio(); router?.showToast("Credited \(receipt.creditedUSD.formatted(.currency(code: "USD"))) to Venice via Base USDC x402."); return receipt
    }
    func clearCloudOnSignOut() { stopStreaming(); veniceBalance = nil }

    func ingestSharedInbox(specificID: UUID? = nil) async {
        guard preferences.allowsLiveActions else { return }
        await awaitInitialHydration()
        let loaded: [RegentsSharedInboxItem] = await Task.detached(priority: .userInitiated) {
            specificID.flatMap { RegentsSharedInboxItem.load(id: $0).map { [$0] } } ?? RegentsSharedInboxItem.pendingIDs().compactMap { RegentsSharedInboxItem.load(id: $0) }.sorted { $0.createdAt < $1.createdAt }
        }.value
        let claimed = loaded.filter { state.inFlightInboxIDs.insert($0.id).inserted }
        guard !claimed.isEmpty else { return }
        defer { for item in claimed { state.inFlightInboxIDs.remove(item.id) } }

        let contextPackItems = claimed.filter { $0.destination == .cloakContextPack }
        let chatItems = claimed.filter { $0.destination == .chat }

        if !contextPackItems.isEmpty {
            let contentParts = contextPackItems.flatMap { item in
                [item.promptText, item.sharedURL ?? "", item.sharedText ?? ""]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            let joined = contentParts.joined(separator: "\n\n")
            let firstPackItem = contextPackItems[0]
            let title = firstPackItem.attachmentDisplayName
                ?? firstPackItem.sharedURL.flatMap { URL(string: $0)?.host }
                ?? "Shared capture"
            router?.selectedTab = .agents
            router?.selectedAgentsSection = .agents
            router?.pendingContextPackDraft = ContextPackShareDraft(
                title: String(title.prefix(120)),
                content: String(joined.prefix(4_000))
            )
            for p in contextPackItems { Task.detached(priority: .utility) { RegentsSharedInboxItem.remove(item: p) } }
            router?.showToast("Ready to capture shared item into a Cloak Context Pack.")
        }

        guard !chatItems.isEmpty else { return }

        let target = (activeThread?.messages.isEmpty == true && activeThread?.route.privacyBoundary.leavesDevice == false) ? activeThread! : createNewThread(route: preferredOnDeviceRoute(effort: .medium))
        router?.selectedTab = .chat; selectedThreadID = target.id
        let d = draft(for: target.id)
        for item in chatItems {
            let textParts = [item.promptText, item.sharedURL ?? "", item.sharedText ?? ""].filter { !$0.isEmpty }
            if !textParts.isEmpty {
                let joined = textParts.joined(separator: "\n\n")
                d.text = d.text.isEmpty ? joined : "\(d.text)\n\n\(joined)"
            }
            if let file = item.attachmentFilename, let fileURL = RegentsSharedInboxItem.attachmentURL(filename: file) {
                d.beginImport()
                do {
                    let extracted = item.attachmentKind == .image
                        ? try await LocalDocumentExtractor.extractFromImageData(try await Self.readFileOffMain(at: fileURL), suggestedName: item.attachmentDisplayName ?? "Shared Photo")
                        : try await LocalDocumentExtractor.extractFromFile(at: fileURL)
                    d.attachments.append(extracted)
                } catch {
                    router?.errorMessage = "Shared attachment could not be extracted: \(error.localizedDescription)"
                }
                d.endImport()
            }
        }
        for p in chatItems { Task.detached(priority: .utility) { RegentsSharedInboxItem.remove(item: p) } }
        let countLabel = chatItems.count == 1 ? "shared item" : "\(chatItems.count) shared items"
        router?.showToast("Loaded \(countLabel) into private on-device chat.")
    }
    @concurrent private static func readFileOffMain(at url: URL) async throws -> Data { let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }; return try h.readToEnd() ?? Data() }

    func createNewThread(route: InferenceRoute? = nil, toolsEnabled: Bool = false) -> ChatThread {
        let defaultLocal = preferredOnDeviceRoute(effort: .medium)
        let fallback: InferenceRoute = preferences.allowedConnections.allowsRemoteAI ? (activeThread?.route ?? defaultLocal) : defaultLocal
        let thread = ChatThread(title: "New Chat", route: route ?? fallback, toolsEnabled: toolsEnabled, parameters: activeThread?.parameters ?? .balanced)
        insertAndSelect(thread); return thread
    }
    func deleteThread(id: UUID) {
        if streamingThreadID == id { stopStreaming() }
        if pendingProviderSwitch?.threadID == id { pendingProviderSwitch = nil }
        if let speakingID = speechPlayer.speakingMessageID,
           threads.first(where: { $0.id == id })?.messages.contains(where: { $0.id == speakingID }) == true {
            speechPlayer.stop()
        }
        state.drafts[id] = nil
        if state.pendingTurn?.proposed.sourceID == id || pendingCloudReview?.threadID == id { cancelPendingCloudReview() }
        threads.removeAll { $0.id == id }
        if threads.isEmpty { _ = createNewThread() } else if selectedThreadID == id { selectedThreadID = sortedThreads.first?.id }
        persistThreads()
    }
    func togglePinThread(id: UUID) { guard let i = threadIndex(id) else { return }; threads[i].isPinned.toggle(); persistThreads() }
    func requiresProviderSwitchConfirmation(_ newRoute: InferenceRoute, for threadID: UUID) -> Bool {
        guard let i = threadIndex(threadID) else { return false }
        let thread = threads[i]
        let mayLeaveDevice = newRoute.privacyBoundary.leavesDevice
            || (newRoute.isHybridAuto && preferences.allowedConnections.allowsRemoteAI)
        let hasContext = !thread.messages.isEmpty || !thread.systemPrompt.isEmpty
        return mayLeaveDevice && hasContext && thread.route.shortProviderName != newRoute.shortProviderName
    }
    @discardableResult
    func requestRouteChange(_ newRoute: InferenceRoute, for threadID: UUID) -> Bool {
        if streamingThreadID == threadID {
            router?.showToast("Stop the current reply before switching models.")
            return false
        }
        guard let i = threadIndex(threadID), requireRemoteAI(for: newRoute) else { return false }
        let thread = threads[i]
        if requiresProviderSwitchConfirmation(newRoute, for: threadID) {
            pendingProviderSwitch = PendingProviderSwitch(
                threadID: threadID, from: thread.route, to: newRoute,
                priorMessageCount: thread.messages.count { $0.role == .user || $0.role == .assistant }
            )
            return false
        }
        updateRoute(newRoute, for: threadID)
        return true
    }
    func confirmProviderSwitchNewThread(_ p: PendingProviderSwitch) { pendingProviderSwitch = nil; _ = createNewThread(route: p.to, toolsEnabled: activeThread?.toolsEnabled ?? false) }
    func confirmProviderSwitchSendContext(_ p: PendingProviderSwitch) { pendingProviderSwitch = nil; updateRoute(p.to, for: p.threadID) }
    func cancelProviderSwitch() { pendingProviderSwitch = nil }
    func updateRoute(_ route: InferenceRoute, for threadID: UUID) {
        if streamingThreadID == threadID {
            router?.showToast("Stop the current reply before switching models.")
            return
        }
        guard requireRemoteAI(for: route) else { return }
        mutateThread(threadID) { $0.route = route }
    }
    func setToolsEnabled(_ enabled: Bool, for threadID: UUID) {
        if streamingThreadID == threadID {
            router?.showToast("Stop the current reply before changing tools.")
            return
        }
        mutateThread(threadID) { $0.toolsEnabled = enabled }
        Task { await inklingEngine.clearKVCache() }
    }
    func updateThreadParameters(_ parameters: InferenceParameters, systemPrompt: String, effortOverride: ReasoningEffort?, for threadID: UUID) {
        guard let i = threadIndex(threadID) else { return }; let changed = threads[i].systemPrompt != systemPrompt
        mutateThread(threadID) {
            $0.parameters = parameters; $0.systemPrompt = systemPrompt
            if let effortOverride {
                if let modelID = $0.route.onDeviceModelID {
                    $0.route = modelID.route(effort: effortOverride)
                } else if case .hybridAuto(_, let preferred) = $0.route {
                    $0.route = .hybridAuto(effort: effortOverride, preferredDesktopModel: preferred)
                }
            }
        }
        if changed { Task { await inklingEngine.clearKVCache() } }
    }
    func forkThread(atMessageID messageID: UUID, in threadID: UUID) { guard let src = threads.first(where: { $0.id == threadID }), let pos = src.messages.firstIndex(where: { $0.id == messageID }) else { return }; insertAndSelect(branch(of: src, messages: Array(src.messages[...pos]))); router?.showToast("Forked chat at selected message.") }
    private func branch(of src: ChatThread, messages: [ChatMessage]) -> ChatThread { var fork = ChatThread(title: "\(src.title) (Fork)", route: src.route, toolsEnabled: src.toolsEnabled, systemPrompt: src.systemPrompt, parameters: src.parameters, messages: messages); fork.cloakThreadID = src.cloakThreadID ?? src.id; return fork }
    func tryMessageInCloud(promptText: String, route: InferenceRoute) { guard requireRemoteAI(for: route) else { return }; sendUserMessage(promptText, attachments: [], in: createNewThread(route: route, toolsEnabled: false).id) }
    func regenerateAssistantMessage(messageID: UUID, in threadID: UUID) {
        guard let src = threads.first(where: { $0.id == threadID }), let pos = src.messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }) else { return }
        var thread = src; let preceding = Array(src.messages[..<pos])
        if pos + 1 < src.messages.count || src.route.privacyBoundary.leavesDevice || src.messages[pos].cloudReceipt != nil { thread = branch(of: src, messages: preceding) } else { thread.messages = preceding }
        dispatch(ProposedTurn(thread: thread, sourceID: src.id, clearsDraft: false))
    }
    func editAndResendUserMessage(messageID: UUID, newText: String, in threadID: UUID) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let src = threads.first(where: { $0.id == threadID }), let pos = src.messages.firstIndex(where: { $0.id == messageID && $0.role == .user }) else { return }
        var thread = pos + 1 < src.messages.count ? branch(of: src, messages: Array(src.messages[...pos])) : src; thread.messages[pos].text = trimmed; dispatch(ProposedTurn(thread: thread, sourceID: src.id, clearsDraft: false))
    }
    func stopStreaming() { stopStreaming(interruption: nil) }
    private func stopStreaming(interruption: ChatMessage.Interruption?) {
        if state.pendingToolRoundReviewContinuation != nil { cancelPendingCloudReview() }
        state.streamingTask?.cancel(); state.streamingTask = nil
        if let t = threadIndex(streamingThreadID) {
            if let (_, m) = messageIndices(threadID: streamingThreadID, messageID: streamingMessageID) { restoreCloudAliases(threadIndex: t, messageIndex: m); threads[t].messages[m].wasStopped = true; threads[t].messages[m].interruption = interruption }
            else if streamingMessageID == nil { var r = ChatMessage(role: .assistant, text: ""); r.wasStopped = true; r.interruption = interruption; threads[t].messages.append(r) }
            persistThreads()
        }
        streamingMessageID = nil; streamingThreadID = nil; activeStreamingRoute = nil; state.streamingRedaction = nil; state.autoApproveCloudToolRoundsForCurrentTurn = false
    }
    func hybridCascadeDecision(for route: InferenceRoute) -> CloakHybridCascadeDecision? {
        guard case .hybridAuto(let effort, let preferredDesktopModel) = route else { return nil }
        let paired = cloakStore?.pairedEndpoint
        let isPairedConfirmed = cloakStore?.isPairedAndConfirmed == true
        let hasLAN = paired?.lanOrigin != nil || !(cloakStore?.discoveredMacs.isEmpty ?? true)
        let hasTailscale = paired?.tailscaleOrigin != nil
        let isInklingReady = hasAnyOnDeviceModelInstalled || hardwareStatus.isSimulatorMock
        let posture = networkMonitor?.posture ?? .onlineWiFi
        return CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: preferences.allowedConnections,
            isPairedDesktopConfirmed: isPairedConfirmed,
            desktopActiveRoute: cloakStore?.activeRoute ?? .offline,
            hasLANOrigin: hasLAN,
            hasTailscaleOrigin: hasTailscale,
            preferredDesktopModel: preferredDesktopModel,
            isOnDeviceInklingInstalled: isInklingReady,
            onDeviceEffort: effort,
            fallbackCloudRoute: defaultCloudFallbackRoute(),
            isInternetOnline: posture.isOnline,
            isLocalWiFiAvailable: posture.isWiFi || posture.isOnline
        ))
    }

    private func defaultCloudFallbackRoute() -> InferenceRoute? {
        guard preferences.allowedConnections.allowsRemoteAI else { return nil }
        if let tee = veniceModels.first(where: { $0.tier == .tee }) {
            return .venice(modelID: tee.id, modelName: tee.name, tier: .tee)
        }
        if let priv = veniceModels.first(where: { $0.tier == .private }) {
            return .venice(modelID: priv.id, modelName: priv.name, tier: .private)
        }
        let bURL = preferences.boundlessGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let bKey = preferences.boundlessGatewayKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if let b = boundlessModels.first, URL(string: bURL) != nil, !bKey.isEmpty {
            return .boundless(modelID: b.id, modelName: b.displayName)
        }
        let hasVeniceAuth = !preferences.veniceAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || wallet?.isSignedIn == true
        if hasVeniceAuth {
            return .venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B", tier: .private)
        }
        return nil
    }

    func sendUserMessage(_ text: String, attachments: [LocalAttachment] = [], in threadID: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines); guard (!trimmed.isEmpty || !attachments.isEmpty), var thread = threads.first(where: { $0.id == threadID }) else { return }
        let willEscalateToCloud: Bool = {
            if thread.route.privacyBoundary.leavesDevice { return true }
            if case .privateCloud = hybridCascadeDecision(for: thread.route) { return true }
            return false
        }()
        if willEscalateToCloud && !attachments.isEmpty { router?.errorMessage = "Attachments stay on this device. Remove them or choose an on-device model to send."; return }
        thread.messages.append(ChatMessage(role: .user, text: trimmed, attachments: attachments))
        if thread.title == "New Chat" { thread.title = String((trimmed.isEmpty ? attachments.first?.name ?? "Attachment" : trimmed).prefix(42)) }
        dispatch(ProposedTurn(thread: thread, sourceID: threadID, clearsDraft: true))
    }
    private func dispatch(_ turn: ProposedTurn) {
        var prepared: PreparedCloudRequest?
        var effectiveCloudRoute: InferenceRoute?
        if turn.thread.route.privacyBoundary.leavesDevice {
            effectiveCloudRoute = turn.thread.route
        } else if let decision = hybridCascadeDecision(for: turn.thread.route) {
            switch decision {
            case .privateCloud(let cloudRoute): effectiveCloudRoute = cloudRoute
            case .unavailable(let reason): router?.errorMessage = reason; return
            case .cloakDesktop, .onDeviceInkling: break
            }
        }
        if let cloudRoute = effectiveCloudRoute {
            guard requireRemoteAI(for: cloudRoute) else { return }
            var cloudThread = turn.thread; cloudThread.route = cloudRoute
            do { prepared = try prepareCloudRequest(for: cloudThread) } catch { router?.errorMessage = error.localizedDescription; return }
            if preferences.reviewBeforeCloudSend, let source = threads.first(where: { $0.id == turn.sourceID }) {
                isPendingCloudToolRound = false
                state.pendingTurn = (turn, source)
                pendingCloudReview = prepared
                onRequestCloudReview?()
                return
            }
        }
        commit(turn, cloudPrepared: prepared)
    }
    private func commit(_ turn: ProposedTurn, cloudPrepared: PreparedCloudRequest?) {
        let checkRoute = cloudPrepared?.route ?? turn.thread.route
        guard let idx = threadIndex(turn.sourceID), (cloudPrepared == nil || requireRemoteAI(for: checkRoute)) else { return }
        stopStreaming(); var thread = turn.thread; thread.updatedAt = Date()
        if thread.id == turn.sourceID { threads[idx].messages = thread.messages; threads[idx].updatedAt = thread.updatedAt; if threads[idx].title == "New Chat" { threads[idx].title = thread.title } } else { insertAndSelect(thread, persist: false) }
        if turn.clearsDraft { state.drafts[turn.sourceID]?.text = ""; state.drafts[turn.sourceID]?.attachments = [] }
        persistThreads(); if preferences.allowsLiveActions { startAssistantStreaming(threadID: thread.id, cloudPrepared: cloudPrepared) }
    }
    func approvePendingCloudReview(autoApproveToolRounds: Bool = false) {
        if let continuation = state.pendingToolRoundReviewContinuation {
            state.pendingToolRoundReviewContinuation = nil
            pendingCloudReview = nil
            isPendingCloudToolRound = false
            continuation.resume(returning: (true, autoApproveToolRounds))
            return
        }
        guard let prepared = pendingCloudReview, let pending = state.pendingTurn else { return }
        cancelPendingCloudReview()
        guard let cur = threads.first(where: { $0.id == pending.source.id }), cur.messages == pending.source.messages, cur.route == pending.source.route, cur.toolsEnabled == pending.source.toolsEnabled, cur.systemPrompt == pending.source.systemPrompt, cur.parameters == pending.source.parameters else { router?.errorMessage = "This conversation changed during review. Review your message again before sending."; return }
        state.autoApproveCloudToolRoundsForCurrentTurn = autoApproveToolRounds
        commit(pending.proposed, cloudPrepared: prepared)
    }
    func cancelPendingCloudReview() {
        pendingCloudReview = nil
        isPendingCloudToolRound = false
        state.pendingTurn = nil
        if let continuation = state.pendingToolRoundReviewContinuation {
            state.pendingToolRoundReviewContinuation = nil
            continuation.resume(returning: (false, false))
        }
    }

    private func prepareCloudRequest(for thread: ChatThread) throws -> PreparedCloudRequest {
        var redaction = RedactionMap(), totalReplacements = 0, wireMessages: [CloudWireMessage] = []
        let policy = preferences.privacyShieldPolicy
        func shieldText(_ raw: String, scanSecrets: Bool) throws -> String {
            var content = raw
            if policy.blockSecrets && scanSecrets {
                let found = SecretTripwire.scan(content)
                if !found.isEmpty { throw PrivacyShieldError.secretBlocked(found) }
            }
            if policy.maskEntities {
                let (masked, count) = redaction.mask(content, privateTerms: policy.privateTerms)
                content = masked
                totalReplacements += count
            }
            return content
        }
        func append(_ text: String, role: String, toolName: String? = nil, toolCalls: [ChatToolCall] = []) throws {
            let scanSecrets = (role != ChatRole.assistant.rawValue)
            let content = try shieldText(text, scanSecrets: scanSecrets)
            var shieldedCalls: [ChatToolCall] = []
            for call in toolCalls {
                let shieldedArgs = try shieldText(call.argumentsJSON, scanSecrets: true)
                shieldedCalls.append(ChatToolCall(id: call.id, name: call.name, argumentsJSON: shieldedArgs))
            }
            wireMessages.append(CloudWireMessage(index: wireMessages.count, role: role, content: content, toolName: toolName, toolCalls: shieldedCalls))
        }
        let sys = buildSystemPrompt(for: thread, includeLocalMemory: false)
        if !sys.isEmpty { try append(sys, role: "system") }
        let turns = thread.messages.filter { $0.role == .user || $0.role == .assistant || $0.role == .tool }
        for (i, msg) in turns.enumerated() {
            if msg.role == .user && i + 1 < turns.count && turns[i + 1].role == .user { continue }
            if msg.wasStopped && msg.text.isEmpty && msg.toolCalls.isEmpty { continue }
            try append(msg.text, role: msg.role.rawValue, toolName: msg.toolName, toolCalls: msg.toolCalls)
        }
        let outgoingText: String = {
            if wireMessages.last?.role == "tool" {
                var trailingTools: [CloudWireMessage] = []
                for msg in wireMessages.reversed() {
                    if msg.role == "tool" { trailingTools.append(msg) } else { break }
                }
                return trailingTools.reversed().map { msg in
                    if let name = msg.toolName, !name.isEmpty { return "[\(name)]\n\(msg.content)" }
                    return msg.content
                }.joined(separator: "\n\n")
            }
            return wireMessages.last(where: { $0.role == "user" })?.content ?? ""
        }()
        return PreparedCloudRequest(
            threadID: thread.id,
            route: thread.route,
            wireMessages: wireMessages,
            outgoingText: outgoingText,
            redactionMap: redaction,
            replacementCount: totalReplacements,
            priorTurnCount: max(0, wireMessages.filter { $0.role == "user" || $0.role == "assistant" }.count - 1)
        )
    }
    private func buildSystemPrompt(for thread: ChatThread, includeLocalMemory: Bool) -> String { [thread.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines), thread.toolsEnabled ? RegentsToolSpec.assistantSystemPrompt : "", includeLocalMemory ? (localMemory.localPromptBlock ?? "") : ""].filter { !$0.isEmpty }.joined(separator: "\n\n") }
    private func startAssistantStreaming(threadID: UUID, cloudPrepared: PreparedCloudRequest?) {
        let requestedAt = ProcessInfo.processInfo.systemUptime; streamingThreadID = threadID
        state.streamingTask = Task { [weak self] in guard let self else { return }
            await self.runAssistantLoop(threadID: threadID, initialCloudPrepared: cloudPrepared, maxToolRounds: 3, requestedAt: requestedAt)
            guard !Task.isCancelled else { return }
            self.streamingMessageID = nil
            self.streamingThreadID = nil
            self.activeStreamingRoute = nil
            self.state.streamingRedaction = nil
            self.state.autoApproveCloudToolRoundsForCurrentTurn = false
            self.state.streamingTask = nil
        }
    }

    private func runAssistantLoop(threadID: UUID, initialCloudPrepared: PreparedCloudRequest?, maxToolRounds: Int, requestedAt: TimeInterval) async {
        guard let startIdx = threadIndex(threadID) else { return }
        let startThread = threads[startIdx]
        let frozenRoute = startThread.route
        let frozenToolsEnabled = startThread.toolsEnabled
        let frozenParameters = startThread.parameters
        let frozenSystemPrompt = startThread.systemPrompt
        let tools = frozenToolsEnabled ? RegentsToolSpec.assistantCatalog : []

        var effectiveRoute: InferenceRoute
        var hybridFallbackInklingEffort: ReasoningEffort?
        var hybridFallbackCloudRoute: InferenceRoute?

        if case .hybridAuto(let effort, _) = frozenRoute {
            if let initial = initialCloudPrepared {
                effectiveRoute = initial.route
            } else if let decision = hybridCascadeDecision(for: frozenRoute) {
                switch decision {
                case .cloakDesktop(let modelID, _, let canFallbackInkling, let cloudFallback):
                    effectiveRoute = .cloakMac(modelName: modelID ?? "")
                    if canFallbackInkling { hybridFallbackInklingEffort = effort }
                    hybridFallbackCloudRoute = cloudFallback
                case .onDeviceInkling(let resolvedEffort):
                    effectiveRoute = preferredOnDeviceRoute(effort: resolvedEffort)
                case .privateCloud(let cloudRoute):
                    effectiveRoute = cloudRoute
                case .unavailable(let reason):
                    router?.errorMessage = reason; return
                }
            } else {
                effectiveRoute = preferredOnDeviceRoute(effort: effort)
            }
        } else {
            effectiveRoute = frozenRoute
        }

        activeStreamingRoute = effectiveRoute
        var cloudPrepared = initialCloudPrepared
        for round in 0 ..< maxToolRounds {
            guard !Task.isCancelled, let idx = threadIndex(threadID) else { return }
            var threadSnapshot = threads[idx]
            threadSnapshot.route = effectiveRoute
            threadSnapshot.toolsEnabled = frozenToolsEnabled
            threadSnapshot.parameters = frozenParameters
            threadSnapshot.systemPrompt = frozenSystemPrompt

            let isCloud = effectiveRoute.privacyBoundary.leavesDevice
            let promptMessages: [ChatMessage]; let preparedRequest: PreparedCloudRequest?
            if isCloud {
                guard requireRemoteAI(for: effectiveRoute) else { return }
                let p: PreparedCloudRequest
                if round == 0, let initial = cloudPrepared {
                    p = initial
                    cloudPrepared = nil
                } else {
                    do { p = try prepareCloudRequest(for: threadSnapshot) } catch { router?.errorMessage = error.localizedDescription; return }
                    if preferences.reviewBeforeCloudSend && !state.autoApproveCloudToolRoundsForCurrentTurn {
                        isPendingCloudToolRound = true
                        pendingCloudReview = p
                        onRequestCloudReview?()
                        let decision = await withTaskCancellationHandler {
                            await withCheckedContinuation { continuation in
                                state.pendingToolRoundReviewContinuation = continuation
                            }
                        } onCancel: {
                            Task { @MainActor [weak self] in
                                self?.cancelPendingCloudReview()
                            }
                        }
                        guard !Task.isCancelled, decision.approved else { return }
                        if decision.autoApproveRest {
                            state.autoApproveCloudToolRoundsForCurrentTurn = true
                        }
                        guard requireRemoteAI(for: effectiveRoute) else { return }
                    }
                }
                state.streamingRedaction = p.redactionMap
                preparedRequest = p
                promptMessages = p.wireMessages.map {
                    ChatMessage(role: ChatRole(rawValue: $0.role) ?? .user, text: $0.content, toolName: $0.toolName, toolCalls: $0.toolCalls)
                }
            } else {
                preparedRequest = nil
                var msgs = threadSnapshot.messages.filter { !$0.wasStopped || !$0.text.isEmpty || !$0.toolCalls.isEmpty }
                let sys = buildSystemPrompt(for: threadSnapshot, includeLocalMemory: true)
                if !sys.isEmpty { msgs.insert(ChatMessage(role: .system, text: sys), at: 0) }
                promptMessages = msgs
            }
            guard !Task.isCancelled, let currentIdx = threadIndex(threadID) else { return }
            let assistantID = UUID(); streamingMessageID = assistantID; var reply = ChatMessage(id: assistantID, role: .assistant, text: ""); reply.answerModel = effectiveRoute.displayTitle; threads[currentIdx].messages.append(reply); var emittedToolCalls: [ChatToolCall] = []
            do {
                if case .cloakMac(let requestedModel) = effectiveRoute {
                    do {
                        try await consumeCloakMeshStream(
                            threadID: threadID, messageID: assistantID, requestedModel: requestedModel,
                            messages: promptMessages, parameters: frozenParameters, requestedAt: requestedAt
                        )
                    } catch let err as CloakCompanionTransportError {
                        let hasPartialText = messageIndices(threadID: threadID, messageID: assistantID).map { !threads[$0.0].messages[$0.1].text.isEmpty } ?? false
                        guard case .unreachable = err, !hasPartialText else { throw err }
                        if let effort = hybridFallbackInklingEffort {
                            effectiveRoute = preferredOnDeviceRoute(effort: effort)
                            activeStreamingRoute = effectiveRoute
                            if let (t, m) = messageIndices(threadID: threadID, messageID: assistantID) {
                                threads[t].messages[m].answerModel = effectiveRoute.displayTitle
                            }
                            let localStream = try await makeInferenceStream(threadID: threadID, messageID: assistantID, route: effectiveRoute, messages: promptMessages, tools: tools, parameters: frozenParameters) {}
                            try await consumeStandardStream(localStream, threadID: threadID, messageID: assistantID, isCloud: false, requestedAt: requestedAt, emittedToolCalls: &emittedToolCalls)
                        } else if let cloudFallback = hybridFallbackCloudRoute, preferences.allowedConnections.allowsRemoteAI, !preferences.reviewBeforeCloudSend, threadSnapshot.messages.last?.attachments.isEmpty ?? true {
                            effectiveRoute = cloudFallback
                            activeStreamingRoute = effectiveRoute
                            var cloudThread = threadSnapshot; cloudThread.route = cloudFallback
                            let prepared = try prepareCloudRequest(for: cloudThread)
                            state.streamingRedaction = prepared.redactionMap
                            let cloudMsgs = prepared.wireMessages.map {
                                ChatMessage(role: ChatRole(rawValue: $0.role) ?? .user, text: $0.content, toolName: $0.toolName, toolCalls: $0.toolCalls)
                            }
                            if let (t, m) = messageIndices(threadID: threadID, messageID: assistantID) {
                                threads[t].messages[m].answerModel = cloudFallback.displayTitle
                            }
                            let cloudStream = try await makeInferenceStream(threadID: threadID, messageID: assistantID, route: cloudFallback, messages: cloudMsgs, tools: tools, parameters: frozenParameters) { [weak self] in
                                await self?.recordSentRequest(prepared, messageID: assistantID)
                            }
                            try await consumeStandardStream(cloudStream, threadID: threadID, messageID: assistantID, isCloud: true, requestedAt: requestedAt, emittedToolCalls: &emittedToolCalls)
                            if let (t, m) = messageIndices(threadID: threadID, messageID: assistantID) { restoreCloudAliases(threadIndex: t, messageIndex: m) }
                        } else {
                            throw err
                        }
                    }
                } else {
                    let stream = try await makeInferenceStream(threadID: threadID, messageID: assistantID, route: effectiveRoute, messages: promptMessages, tools: tools, parameters: frozenParameters) { [weak self] in if let preparedRequest { await self?.recordSentRequest(preparedRequest, messageID: assistantID) } }
                    try await consumeStandardStream(stream, threadID: threadID, messageID: assistantID, isCloud: isCloud, requestedAt: requestedAt, emittedToolCalls: &emittedToolCalls)
                    if isCloud, let (t, m) = messageIndices(threadID: threadID, messageID: assistantID) { restoreCloudAliases(threadIndex: t, messageIndex: m) }
                }
                try Task.checkCancellation()
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                if let (t, m) = messageIndices(threadID: threadID, messageID: assistantID) {
                    restoreCloudAliases(threadIndex: t, messageIndex: m)
                    if threads[t].messages[m].text.isEmpty {
                        threads[t].messages[m].text = "Unable to complete response: \(error.localizedDescription)"
                    } else {
                        threads[t].messages[m].wasStopped = true
                    }
                }
                router?.errorMessage = error.localizedDescription; persistThreads(); return
            }
            persistThreads(); guard frozenToolsEnabled, !emittedToolCalls.isEmpty else { return }
            let ctx = RegentsToolContext(walletAddress: wallet?.session?.smartAccountAddress?.rawValue, usdcBalance: wallet?.primaryHoldings?.usdcBalance, ethBalance: wallet?.primaryHoldings?.ethBalance, agents: agentsStore?.agents ?? [], paymentRequests: wallet?.paymentRequests ?? []); var needsApproval = false
            for call in emittedToolCalls {
                let unredactedCall: ChatToolCall = {
                    guard let map = state.streamingRedaction else { return call }
                    let restoredArgs = map.restore(call.argumentsJSON).restored
                    return ChatToolCall(id: call.id, name: call.name, argumentsJSON: restoredArgs)
                }()
                let res = RegentsToolExecutor.execute(unredactedCall, context: ctx)
                if res.walletApproval != nil { needsApproval = true }
                if let t = threadIndex(threadID) {
                    threads[t].messages.append(ChatMessage(role: .tool, text: res.outputJSON, toolName: unredactedCall.name, toolCalls: [unredactedCall], walletApproval: res.walletApproval))
                    threads[t].updatedAt = Date()
                }
            }
            persistThreads(); if needsApproval { return }
        }
    }

    private func consumeStandardStream(
        _ stream: AsyncThrowingStream<StreamEvent, any Error>,
        threadID: UUID, messageID: UUID, isCloud: Bool, requestedAt: TimeInterval,
        emittedToolCalls: inout [ChatToolCall]
    ) async throws {
        var pendingThinking = "", pendingText = "", lastFlush: TimeInterval = 0
        var recordedFirstVisible = isCloud
        func flush(force: Bool) -> Bool {
            guard !pendingThinking.isEmpty || !pendingText.isEmpty else { return true }
            let now = ProcessInfo.processInfo.systemUptime
            guard force || (now - lastFlush) >= (1.0 / 18.0) else { return true }
            guard let (t, m) = messageIndices(threadID: threadID, messageID: messageID) else {
                pendingThinking.removeAll(keepingCapacity: true)
                pendingText.removeAll(keepingCapacity: true)
                return false
            }
            if !pendingThinking.isEmpty { threads[t].messages[m].thinking = (threads[t].messages[m].thinking ?? "") + pendingThinking; pendingThinking.removeAll(keepingCapacity: true) }
            if !pendingText.isEmpty { threads[t].messages[m].text += pendingText; pendingText.removeAll(keepingCapacity: true) }
            lastFlush = now
            return true
        }
        streamLoop: for try await event in stream {
            try Task.checkCancellation()
            switch event {
            case .thinking(let c):
                pendingThinking += c
                if !flush(force: false) { break streamLoop }
            case .text(let c):
                var forceFirst = false
                if !recordedFirstVisible && c.contains(where: { !$0.isWhitespace && !$0.isNewline }) {
                    guard let (t, m) = messageIndices(threadID: threadID, messageID: messageID) else { break streamLoop }
                    if threads[t].messages[m].metrics?.timeToFirstVisibleAnswerSeconds == nil {
                        var met = GenerationMetrics()
                        met.timeToFirstVisibleAnswerSeconds = ProcessInfo.processInfo.systemUptime - requestedAt
                        threads[t].messages[m].metrics = met
                    }
                    recordedFirstVisible = true
                    forceFirst = true
                }
                pendingText += c
                if !flush(force: forceFirst) { break streamLoop }
            case .toolCall(let call):
                guard flush(force: true), let (t, m) = messageIndices(threadID: threadID, messageID: messageID) else { break streamLoop }
                emittedToolCalls.append(call); threads[t].messages[m].toolCalls.append(call)
            case .completed(var met):
                guard flush(force: true), let (t, m) = messageIndices(threadID: threadID, messageID: messageID) else { break streamLoop }
                met.timeToFirstVisibleAnswerSeconds = threads[t].messages[m].metrics?.timeToFirstVisibleAnswerSeconds
                threads[t].messages[m].metrics = met
            }
        }
        if !Task.isCancelled { _ = flush(force: true) }
    }

    private func consumeCloakMeshStream(
        threadID: UUID, messageID: UUID, requestedModel: String,
        messages: [ChatMessage], parameters: InferenceParameters, requestedAt: TimeInterval
    ) async throws {
        guard let transport = cloakStore?.transport else { throw CloakCompanionTransportError.notPaired }
        let lastUserIndex = messages.lastIndex(where: { $0.role == .user })
        let rawUserPrompt = lastUserIndex.map { messages[$0].effectivePromptText } ?? ""
        let systemPrefix = messages
            .filter { $0.role == .system }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let prompt: String = {
            guard !systemPrefix.isEmpty else { return rawUserPrompt }
            let maxBytes = 32_000
            let suffix = "\n\n[User]\n\(rawUserPrompt)"
            let header = "[Instructions]\n"
            let remaining = maxBytes - header.utf8.count - suffix.utf8.count
            guard remaining > 64 else { return rawUserPrompt }
            if systemPrefix.utf8.count <= remaining {
                return header + systemPrefix + suffix
            }
            var clipped = ""
            var bytes = 0
            for ch in systemPrefix {
                let len = String(ch).utf8.count
                if bytes + len > remaining { break }
                clipped.append(ch)
                bytes += len
            }
            return header + clipped + suffix
        }()
        let prior: [CloakChatHistoryEntry] = messages.enumerated().compactMap { idx, m -> CloakChatHistoryEntry? in
            if idx == lastUserIndex { return nil }
            guard !m.wasStopped, m.toolCalls.isEmpty, m.walletApproval == nil,
                  let role = CloakTranscript.Role(rawValue: m.role.rawValue) else { return nil }
            let rawText = (m.role == .user ? m.effectivePromptText : m.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty, !rawText.hasPrefix("Unable to complete response:") else { return nil }
            return CloakChatHistoryEntry(role: role, text: rawText)
        }
        let trimmedModel = requestedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedWireModel: String? = {
            guard !trimmedModel.isEmpty else { return nil }
            if trimmedModel == transport.pairedDeviceName && !transport.remoteModels.contains(where: { $0.id == trimmedModel }) {
                return nil
            }
            return trimmedModel
        }()
        let req = CloakChatTurnRequest(
            turnID: messageID,
            threadID: threads.first(where: { $0.id == threadID })?.cloakThreadID ?? threadID,
            prompt: prompt, history: prior, model: resolvedWireModel, maxTokens: parameters.maxTokens
        )
        let stream = transport.streamChatTurn(req)
        var pendingText = "", lastFlush: TimeInterval = 0
        var receivedDone = false
        func flush(force: Bool) {
            guard !pendingText.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard force || (now - lastFlush) >= (1.0 / 18.0) else { return }
            guard let (t, m) = messageIndices(threadID: threadID, messageID: messageID) else { pendingText.removeAll(keepingCapacity: true); return }
            threads[t].messages[m].text += pendingText
            pendingText.removeAll(keepingCapacity: true)
            lastFlush = now
        }
        for try await event in stream {
            try Task.checkCancellation()
            guard let (t, m) = messageIndices(threadID: threadID, messageID: messageID) else { break }
            switch event {
            case .meta(let meta):
                if meta.darkbloomYielded { threads[t].messages[m].darkbloomYielded = true }
                let metaModel = meta.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if !metaModel.isEmpty { threads[t].messages[m].answerModel = metaModel }
            case .delta(let delta):
                let first = threads[t].messages[m].metrics?.timeToFirstVisibleAnswerSeconds == nil && !delta.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if first {
                    var met = GenerationMetrics()
                    met.timeToFirstVisibleAnswerSeconds = ProcessInfo.processInfo.systemUptime - requestedAt
                    threads[t].messages[m].metrics = met
                }
                pendingText += delta.text
                flush(force: first)
            case .done(let done):
                receivedDone = true
                flush(force: true)
                if threads[t].messages[m].text.isEmpty && !done.reply.isEmpty {
                    threads[t].messages[m].text = done.reply
                }
                let doneModel = done.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if !doneModel.isEmpty { threads[t].messages[m].answerModel = doneModel }
                var met = GenerationMetrics(timeToFirstTokenSeconds: done.latencyMs > 0 ? Double(done.latencyMs) / 1000.0 : nil)
                met.timeToFirstVisibleAnswerSeconds = threads[t].messages[m].metrics?.timeToFirstVisibleAnswerSeconds
                threads[t].messages[m].metrics = met
            case .error(let payload):
                flush(force: true)
                throw CloakCompanionTransportError.serverError(500, payload.message)
            }
        }
        if !Task.isCancelled { flush(force: true) }
        if !receivedDone && !Task.isCancelled {
            if let (t, m) = messageIndices(threadID: threadID, messageID: messageID), !threads[t].messages[m].text.isEmpty {
                threads[t].messages[m].wasStopped = true
            }
            throw CloakCompanionTransportError.serverError(502, "Cloak Desktop stream ended before completing the response.")
        }
    }

    private func restoreCloudAliases(threadIndex t: Int, messageIndex m: Int) { guard let map = state.streamingRedaction else { return }; let res = map.restore(threads[t].messages[m].text); threads[t].messages[m].text = res.restored; threads[t].messages[m].cloudReceipt?.restoredPlaceholderCount = res.restoredCount }
    private func recordSentRequest(_ req: PreparedCloudRequest, messageID: UUID) { guard let (t, m) = messageIndices(threadID: req.threadID, messageID: messageID) else { return }; threads[t].messages[m].cloudReceipt = SentCloudReceipt(from: req); persistThreads() }
    private func makeInferenceStream(threadID: UUID, messageID: UUID, route: InferenceRoute, messages: [ChatMessage], tools: [RegentsToolSpec], parameters: InferenceParameters, onRequestSent: @escaping @Sendable () async -> Void) async throws -> AsyncThrowingStream<StreamEvent, any Error> {
        switch route {
        case .onDeviceNanbeige(let effort), .onDeviceInkling(let effort), .hybridAuto(let effort, _):
            let target = route.onDeviceModelID ?? preferredInstalledOnDeviceModel
            guard !isSwappingLocalModel(target) else { throw InklingEngineError.modelUpdating }
            let directory = manager(for: target).storage.modelDirectory
            #if compiler(>=6.4) && canImport(FoundationModels)
            if #available(iOS 27.0, *), target == .inkling2Mini, tools.isEmpty,
               let stream = InklingLanguageModel(
                   engine: inklingEngine, modelDirectory: directory, threadID: threadID,
                   effort: effort, parameters: parameters
               ).chatStream(messages: messages, generationID: messageID) {
                return stream
            }
            #endif
            return inklingEngine.streamChat(
                threadID: threadID, generationID: messageID, messages: messages,
                effort: effort, tools: tools, modelDirectory: directory, parameters: parameters
            )
        case .cloakMac:
            throw CloakCompanionTransportError.serverError(0, "Cloak Mesh streaming must run through consumeCloakMeshStream.")
        case .venice(let modelID, _, _):
            guard preferences.allowedConnections.allowsRemoteAI else { throw RegentsAPIError.transport(preferences.allowedConnections.refusalMessage(for: "Venice")) }
            return veniceClient.streamChat(modelID: modelID, messages: messages, tools: tools, auth: try await resolveVeniceAuth(), parameters: parameters, onRequestSent: onRequestSent)
        case .boundless(let modelID, _):
            guard preferences.allowedConnections.allowsRemoteAI else { throw RegentsAPIError.transport(preferences.allowedConnections.refusalMessage(for: "Boundless")) }
            let raw = preferences.boundlessGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines), key = preferences.boundlessGatewayKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let endpoint = URL(string: raw), !key.isEmpty else { throw BoundlessError.notConfigured }
            return boundlessClient.streamChat(modelID: modelID, messages: messages, tools: tools, auth: .bearerGateway(endpointURL: endpoint, apiKey: key), parameters: parameters, onRequestSent: onRequestSent)
        }
    }

    func approveWalletDraft(threadID: UUID, messageID: UUID) async {
        guard let approval = threads.first(where: { $0.id == threadID })?.messages.first(where: { $0.id == messageID })?.walletApproval, approval.state == .awaitingUser, let wallet else { return }
        guard let recipient = EVMAddress(approval.recipientAddress), let amount = BaseUSDC.parse(approval.amountUSDC) else { router?.errorMessage = "Draft transfer parameters are invalid."; return }
        signingApprovalIDs.append(approval.id)
        state.pendingChatWalletApprovals += 1
        defer {
            if let i = signingApprovalIDs.firstIndex(of: approval.id) { signingApprovalIDs.remove(at: i) }
            state.pendingChatWalletApprovals -= 1
        }
        do {
            let res = try await wallet.sendBaseUSDC(to: recipient, amount: amount)
            guard let (t, m) = messageIndices(threadID: threadID, messageID: messageID), threads[t].messages[m].walletApproval?.id == approval.id else { return }
            threads[t].messages[m].walletApproval?.state = .signed
            threads[t].messages[m].walletApproval?.txHash = res.transactionHash ?? res.userOperationHash
            persistThreads()
        } catch {
            router?.errorMessage = error.localizedDescription
        }
    }
    func dismissWalletDraft(threadID: UUID, messageID: UUID) {
        guard let (t, m) = messageIndices(threadID: threadID, messageID: messageID),
              let approval = threads[t].messages[m].walletApproval,
              approval.state == .awaitingUser,
              !signingApprovalIDs.contains(approval.id) else { return }
        threads[t].messages[m].walletApproval?.state = .dismissed
        persistThreads()
    }
    private func mutateAndSave(_ id: UUID, _ mutate: (inout ChatThread) -> Void) async throws { guard let store = state.chatStore, let i = threadIndex(id) else { return }; let orig = threads[i]; mutate(&threads[i]); do { try await saveCurrentHistory(in: store) } catch { if let cur = threadIndex(id) { threads[cur] = orig }; throw error } }
    func queueCloak(_ snapshot: CloakTranscript, from id: UUID, to peer: UUID) async throws {
        guard let i = threadIndex(id), threads[i].pendingCloakTransfer == nil, cloakStore?.pairedEndpoint?.id == peer, cloakStore?.isPairedAndConfirmed == true else { throw CloakCompanionTransportError.conflict("Reopen the chat and review the current desktop before sending.") }
        try snapshot.validate(); try await mutateAndSave(id) { $0.pendingCloakPeer = peer; $0.pendingCloakTransfer = snapshot }
    }
    func removeQueuedCloak(_ id: UUID) async throws { try await mutateAndSave(id) { $0.pendingCloakTransfer = nil; $0.pendingCloakPeer = nil } }
    func openCloak(_ snapshot: CloakTranscript, from peer: UUID) async throws {
        guard let store = state.chatStore, let cloakStore, cloakStore.isPairedAndConfirmed, cloakStore.pairedEndpoint?.id == peer, cloakStore.incomingTransfers.contains(snapshot) else { throw CloakCompanionTransportError.conflict("Refresh to review this chat again.") }
        try snapshot.validate(); let existing = threads.first { $0.cloakReceivedTransferID == snapshot.id && $0.cloakReceivedPeer == peer }
        var thread = existing ?? snapshot.localThread(); thread.cloakReceivedPeer = peer
        if existing == nil { threads.insert(thread, at: 0); do { try await saveCurrentHistory(in: store) } catch { threads.removeAll { $0.id == thread.id }; throw error } }
        selectedThreadID = thread.id; await cloakStore.acknowledgeIncoming(snapshot.id)
    }
    func importCloakCompanionThread(_ thread: ChatThread) { if let e = threads.first(where: { $0.cloakReceivedTransferID != nil && $0.cloakReceivedTransferID == thread.cloakReceivedTransferID }) { selectedThreadID = e.id; return }; insertAndSelect(thread) }
    func answerCloakQuestion(_ thread: ChatThread) { guard !isStreaming, let cur = threads.first(where: { $0.id == thread.id }), cur.cloakReceivedTransferID != nil, cur.messages.last?.role == .user, cur.route.isOnDevice else { return }; dispatch(ProposedTurn(thread: cur, sourceID: cur.id, clearsDraft: false)) }
    private func prepareSnapshot(in store: EncryptedChatStore) -> [ChatThread] { state.draftSaveTask?.cancel(); state.draftSaveTask = nil; rememberSavedHistory(at: store.fileURL); state.hasUnsavedHistoryChanges = false; return threads.map { var s = $0; if let t = state.drafts[$0.id]?.text { s.draftText = t.isEmpty ? nil : t }; return s } }
    private func saveCurrentHistory(in store: EncryptedChatStore) async throws {
        let snapshot = prepareSnapshot(in: store)
        state.persistenceSequence &+= 1
        let seq = state.persistenceSequence
        do { try await state.persistenceActor.saveImmediately(store: store, snapshot: snapshot, seq: seq) }
        catch { state.hasUnsavedHistoryChanges = true; throw error }
    }
    private func persistThreads() {
        guard let store = state.chatStore else { return }
        let snapshot = prepareSnapshot(in: store), actor = state.persistenceActor, logger = Self.logger
        state.persistenceSequence &+= 1
        let seq = state.persistenceSequence
        Task { [weak self] in
            guard let self else { return }
            await actor.enqueue(store: store, snapshot: snapshot, seq: seq) { [weak self] error in
                logger.error("Failed to persist encrypted chat store: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor [weak self] in self?.state.hasUnsavedHistoryChanges = true }
            }
        }
    }
    #if DEBUG
    func seedPreviewChat(
        threads: [ChatThread], selectedThreadID: UUID, modelInstallState: InklingModelInstallState,
        engineSnapshot: InklingRuntimeSnapshot, telemetryHistory: [RuntimeTelemetryPoint],
        veniceModels: [VeniceModel], boundlessModels: [BoundlessModel],
        localMemory: LocalMemoryStore.Contents? = nil, veniceCreditOverride: Decimal?? = nil
    ) {
        self.threads = threads; self.selectedThreadID = selectedThreadID; self.modelInstallState = modelInstallState
        self.modelHasStoredFiles = {
            switch modelInstallState {
            case .installed, .paused, .downloading, .verifying: true
            default: false
            }
        }()
        self.nanbeigeHasStoredFiles = {
            switch nanbeigeInstallState {
            case .installed, .paused, .downloading, .verifying: true
            default: false
            }
        }()
        self.engineSnapshot = engineSnapshot; self.telemetryHistory = telemetryHistory
        self.veniceModels = veniceModels; self.boundlessModels = boundlessModels
        self.localMemory = localMemory ?? LocalMemoryStore.Contents()
        self.previewVeniceCreditOverride = veniceCreditOverride
    }
    #endif
}

extension ChatStore: CloakTranscriptSyncQueue {
    func pendingCloakTranscripts(for peerID: UUID) -> [(threadID: UUID, snapshot: CloakTranscript)] {
        threads.compactMap { thread in
            guard thread.pendingCloakPeer == peerID, let snapshot = thread.pendingCloakTransfer else { return nil }
            return (thread.id, snapshot)
        }
    }

    func hasPendingCloakTranscript(threadID: UUID, snapshotID: UUID) -> Bool {
        threads.first(where: { $0.id == threadID })?.pendingCloakTransfer?.id == snapshotID
    }
}
