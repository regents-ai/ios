import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import OSLog
import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import RegentsWallet
import Security
import SwiftUI
import UIKit

enum AppTab: String, CaseIterable, Identifiable {
    case chat
    case wallet
    case agents
    case requests

    var id: String { rawValue }
}

struct PendingProviderSwitch: Identifiable, Equatable {
    let id = UUID()
    let threadID: UUID
    let from: InferenceRoute
    let to: InferenceRoute
    let priorMessageCount: Int
}

@Observable
@MainActor
final class AppModel {
    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "AppModel")

    #if DEBUG
    let previewMode = UIPreviewMode.current
    private var pendingPreviewSheet: UIPreviewMode?
    var showingExtensionsShowcase = false
    #endif

    var allowsLiveActions: Bool {
        #if DEBUG
        if previewMode != nil { return false }
        #endif
        return true
    }

    // MARK: - Public Mobile Config (from Info.plist; zero secrets)

    let walletConfig: RegentsWalletConfig?
    let apiBaseURL: URL

    // MARK: - Navigation & Global Banners

    var selectedTab: AppTab = .chat
    var deepLinkedPaymentRequestID: String?
    var showingSignInSheet = false
    var showingSettingsSheet = false
    var showingCommandPalette = false
    var shouldOpenSendSheet = false
    var showingUniversalQRScanner = false
    var showingExpressFundingSheet = false
    var showingUnifiedActivitySheet = false
    var showingVaultGuardianSheet = false
    var pendingScannedQR: RegentUniversalQR?
    var pendingScannedPaymentQR: BasePaymentQR?
    var pendingQRSignInChallenge: RegentQRSignInChallenge?
    var pendingCloakApproval: CloakRemoteApprovalRequest?
    var pendingAgentPairingCodeFromQR: String?
    #if DEBUG
    var previewShortfallContext: RegentFundingShortfallContext?
    var previewSpendPolicy: RegentSpendPolicy?
    #endif
    var showingModelPicker = false
    var showingInspector = false
    let cloakPeer = CloakPeer()
    let cloakCompanion = CloakCompanionTransport()
    let universalPrivacy = RegentUniversalPrivacyController()
    var showingCloakHandoff = false
    private(set) var lastCloakDelivery: String?
    private(set) var exchangingCloak = false
    var showingControlDeckSheet = false
    var errorMessage: String?
    var statusMessage: String?

    // MARK: - Unified Regents Account, Spend Policies & Unified Activity

    private(set) var accountSummary: RegentsAccountSummary?
    private(set) var isRefreshingAccount = false
    private(set) var spendPolicies: [RegentSpendPolicy] = []
    private(set) var unifiedActivity: [UnifiedActivityItem] = []
    private(set) var unifiedActivityNextCursor: String?
    private(set) var isLoadingUnifiedActivity = false

    // MARK: - Auth & Base Smart Account Wallet

    private let walletController: RegentsWalletController?
    private(set) var session: SignedInWalletSession?
    private(set) var isRestoringSession = false
    private(set) var portfolio: BasePortfolio?
    private(set) var isRefreshingWallet = false
    var walletPath: [UUID] = []
    private(set) var rampActivity: [RampTransaction] = []
    private(set) var rampActivityError: String?
    private(set) var rampActivityLoading = false
    private var rampRefreshID: UUID?
    private var activeRampBrowser: RampBrowser?
    private(set) var rampSigningIDs: Set<UUID> = []

    // MARK: - Agents & Payment Requests

    private(set) var agents: [MobileAgent] = []
    private(set) var agentBalancesAvailable = true
    private(set) var paymentRequests: [MobilePaymentRequest] = []
    private(set) var isRefreshingAgents = false
    enum RequestsLoadState: Equatable {
        case idle, loading, loaded, failed(String)
    }
    private(set) var requestsLoadState: RequestsLoadState = .idle
    private var latestRequestsRefresh: UUID?

    var waitingPaymentRequestCount: Int {
        paymentRequests.filter { $0.status == .waiting }.count
    }

    var primaryHoldings: BaseWalletHoldings? {
        guard let addr = session?.smartAccountAddress?.lowercased else {
            return portfolio?.wallets.first
        }
        return portfolio?.wallets.first { $0.walletAddress.lowercased() == addr } ?? portfolio?.wallets.first
    }

    var ownerEOAHoldings: BaseWalletHoldings? {
        guard let addr = session?.ownerEOAAddress?.lowercased else { return nil }
        return portfolio?.wallets.first { $0.walletAddress.lowercased() == addr }
    }

    /// Overflow-safe aggregate Base USDC across the Smart Account, distinct Owner EOA, and paired agents.
    var totalEcosystemUSDC: BaseUSDC? {
        var seenAddresses = Set<String>()
        var amounts: [BaseUSDC] = []
        for wallet in portfolio?.wallets ?? [] {
            let key = wallet.walletAddress.lowercased()
            if seenAddresses.insert(key).inserted,
               let parsed = BaseUSDC.parse(wallet.usdcBalance, allowZero: true) {
                amounts.append(parsed)
            }
        }
        for agent in agents {
            let key = agent.walletAddress.lowercased()
            if seenAddresses.insert(key).inserted,
               let raw = agent.usdcBalance,
               let parsed = BaseUSDC.parse(raw, allowZero: true) {
                amounts.append(parsed)
            }
        }
        guard !amounts.isEmpty else { return nil }
        return BaseUSDC.sum(amounts)
    }

    var shouldOpenScreenshotSearch = false

    struct RuntimeTelemetryPoint: Identifiable, Sendable {
        let id = UUID()
        let timestamp: Date
        let tokensPerSecond: Double
        let footprintGB: Double
    }

    private(set) var telemetryHistory: [RuntimeTelemetryPoint] = []

    /// Masks sensitive USDC / ETH / Venice balances on screen when enabled.
    var hideBalances: Bool {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(hideBalances, forKey: "regents.privacy.hideBalances")
            liveActivityCoordinator.syncWidgetSnapshot(from: self)
        }
    }

    let liveActivityCoordinator = RegentsLiveActivityCoordinator()
    let networkMonitor = RegentNetworkMonitor()

    /// Require Face ID / Touch ID / device passcode confirmation before signing irreversible Base USDC transfers.
    var requireBiometricForSigning: Bool {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(requireBiometricForSigning, forKey: "regents.security.requireBiometricForSigning")
        }
    }

    /// Optional biometric app lock after backgrounding past the 30-second grace window.
    var requireBiometricAppLock: Bool {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(requireBiometricAppLock, forKey: "regents.security.requireBiometricAppLock")
            if !requireBiometricAppLock {
                isAppLocked = false
                appLockError = nil
            }
        }
    }

    var isAppLocked = false
    private(set) var isAuthenticatingUnlock = false
    var appLockError: String?
    private var backgroundedAt: Date?

    var isSignedIn: Bool { session != nil }

    var writingModelOrders: WritingModelOrders {
        let account = allowsLiveActions ? session?.privyUserID : nil
        let host = Bundle.main.object(forInfoDictionaryKey: "RegentsWritingOrderHost") as? String
        let site = host.flatMap(WritingModelOrders.Site.init(rawValue:)) ?? .production
        return .techtree(site: site) { [walletController] in
            if let walletController, let account {
                return try await walletController.writingOrderTokens(for: account)
            }
            throw RegentsAPIError.unauthenticated
        }
    }

    // MARK: - On-Device Inkling-2-Mini & Live Telemetry

    let hardwareStatus: InklingHardwareStatus
    let inklingEngine = InklingEngine()
    let modelManager: InklingModelManager
    private(set) var modelInstallState: InklingModelInstallState = .notInstalled
    private(set) var engineSnapshot: InklingRuntimeSnapshot = .initial()
    private var modelStateTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?

    // MARK: - Cloak Security Profile, Privacy Shield, Local Memory & Voice

    var allowedConnections: AllowedConnectionsPolicy {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(allowedConnections.rawValue, forKey: "regents.security.allowedConnections")
        }
    }

    var privacyShieldPolicy: PrivacyShieldPolicy {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(privacyShieldPolicy.blockSecrets, forKey: "regents.shield.blockSecrets")
            UserDefaults.standard.set(privacyShieldPolicy.maskEntities, forKey: "regents.shield.maskEntities")
        }
    }

    var privateTermsText: String {
        didSet {
            privacyShieldPolicy.privateTerms = PrivacyShieldPolicy.parsePrivateTerms(privateTermsText)
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(privateTermsText, forKey: "regents.shield.privateTerms")
        }
    }

    var reviewBeforeCloudSend: Bool {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(reviewBeforeCloudSend, forKey: "regents.cloud.reviewBeforeSend")
        }
    }

    let localMemoryStore = LocalMemoryStore()
    var localMemory: LocalMemoryStore.Contents
    let speechPlayer = LocalSpeechPlayer()

    var pendingCloudReview: PreparedCloudRequest?
    var pendingProviderSwitch: PendingProviderSwitch?
    private struct ProposedTurn {
        let thread: ChatThread
        let sourceID: UUID
        let clearsDraft: Bool
    }
    private var pendingTurn: (proposed: ProposedTurn, source: ChatThread)?
    @ObservationIgnored private var drafts: [UUID: ChatDraft] = [:]

    @ObservationIgnored private var draftSaveTask: Task<Void, Never>?

    func draft(for threadID: UUID) -> ChatDraft {
        if let draft = drafts[threadID] { return draft }
        let saved = threads.first { $0.id == threadID }?.draftText
        let draft = ChatDraft(text: saved ?? "") { [weak self] in
            self?.scheduleDraftSave()
        }
        drafts[threadID] = draft
        return draft
    }

    // MARK: - Cloak Private Remote Models (Venice & Boundless)

    let veniceClient = VeniceClient()
    let boundlessClient = BoundlessClient()

    private(set) var veniceModels: [VeniceModel] = []
    private(set) var boundlessModels: [BoundlessModel] = []
    private(set) var isLoadingCloudCatalogs = false
    private(set) var veniceBalance: VeniceAccountBalance?

    var veniceCreditUSD: Decimal? {
        #if DEBUG
        if previewMode != nil, isSignedIn { return Decimal(1840) / 100 }
        #endif
        return veniceBalance?.usd
    }

    var veniceAPIKey: String {
        didSet {
            guard allowsLiveActions, !isHydratingKeychain else { return }
            let trimmed = veniceAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            Self.persistKeychainStringOffMain(trimmed, for: .veniceAPIKey)
        }
    }

    var useVeniceWalletX402: Bool {
        didSet {
            guard allowsLiveActions else { return }
            UserDefaults.standard.set(useVeniceWalletX402, forKey: "regents.venice.useX402")
        }
    }

    var boundlessGatewayURL: String {
        didSet {
            guard allowsLiveActions, !isHydratingKeychain else { return }
            let trimmed = boundlessGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
            Self.persistKeychainStringOffMain(trimmed, for: .boundlessGatewayURL)
        }
    }

    var boundlessGatewayKey: String {
        didSet {
            guard allowsLiveActions, !isHydratingKeychain else { return }
            let trimmed = boundlessGatewayKey.trimmingCharacters(in: .whitespacesAndNewlines)
            Self.persistKeychainStringOffMain(trimmed, for: .boundlessGatewayKey)
        }
    }

    // MARK: - Encrypted Dual-Mode Chat

    private actor ChatStorePersistenceActor {
        private var pendingTask: Task<Void, Never>?

        func enqueue(store: EncryptedChatStore, snapshot: [ChatThread], onFailure: @escaping @Sendable (Error) -> Void) {
            let previous = pendingTask
            let task = Task {
                await previous?.value
                do {
                    try store.save(snapshot)
                } catch {
                    onFailure(error)
                }
            }
            pendingTask = task
        }

        func flush() async {
            await pendingTask?.value
        }
    }

    @ObservationIgnored private var isHydratingKeychain = false
    @ObservationIgnored private let persistenceActor = ChatStorePersistenceActor()
    @ObservationIgnored private var hydrationTask: Task<Void, Never>?
    private(set) var isHydratingHistory = false
    @ObservationIgnored private var chatStore: EncryptedChatStore?
    @ObservationIgnored private var hasUnsavedHistoryChanges = false
    private var pendingChatWalletApprovals = 0
    var historySwitchUnavailableReason: String? {
        if pendingChatWalletApprovals > 0 { return "Finish the pending wallet approval to switch histories." }
        if isStreaming { return "Stop the current reply to switch histories." }
        return nil
    }
    private(set) var chatHistoryRecoveryMessage: String?
    private static let historySelectionKey = "regents.chat.historyID"
    private(set) var chatHistoryURL = URL.applicationSupportDirectory.appending(path: "RegentsChat/threads.sealed")
    private(set) var threads: [ChatThread] = []
    var selectedThreadID: UUID?
    private(set) var streamingThreadID: UUID?
    private(set) var streamingMessageID: UUID?
    private var streamingRedaction: RedactionMap?
    var isStreaming: Bool { streamingThreadID != nil }
    private var streamingTask: Task<Void, Never>?
    private var pendingDeviceTokenHex: String?

    var sortedThreads: [ChatThread] {
        threads.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    var activeThread: ChatThread? {
        get {
            guard let id = selectedThreadID else { return sortedThreads.first }
            return threads.first { $0.id == id }
        }
        set {
            guard let updated = newValue,
                  let idx = threads.firstIndex(where: { $0.id == updated.id })
            else { return }
            threads[idx] = updated
            persistThreads()
        }
    }

    // MARK: - Init

    init() {
        #if DEBUG
        if let previewMode {
            apiBaseURL = URL(string: "https://example.invalid")!
            hardwareStatus = InklingHardwareGate.evaluate(isSimulator: false, hasMetal: true, physicalMemoryBytes: 8_000_000_000)
            modelManager = InklingModelManager(storage: .init(baseDirectory: FileManager.default.temporaryDirectory.appending(path: "RegentsShowcase")))
            walletConfig = nil
            walletController = nil
            chatStore = nil
            allowedConnections = .cloudAllowed
            privacyShieldPolicy = PrivacyShieldPolicy(blockSecrets: true, maskEntities: true, privateTerms: [])
            reviewBeforeCloudSend = true
            privateTermsText = ""
            hideBalances = false
            requireBiometricForSigning = true
            requireBiometricAppLock = false
            localMemory = .init()
            veniceAPIKey = ""
            useVeniceWalletX402 = true
            boundlessGatewayURL = ""
            boundlessGatewayKey = ""
            universalPrivacy.attach(to: self)
            preparePreview(previewMode)
            return
        }
        #endif
        modelManager = InklingModelManager()
        hardwareStatus = InklingHardwareGate.current()
        let info = Bundle.main.infoDictionary ?? [:]
        let isPlaceholder: (String) -> Bool = { raw in
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower.isEmpty
                || lower.hasPrefix("$(")
                || lower.contains("your_")
                || lower.contains("your-")
                || lower.contains("placeholder")
                || lower.contains("backend_url")
                || lower.contains("backend_ip")
        }

        let apiURLString = (info["RegentsAPIBaseURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedBase = (!isPlaceholder(apiURLString) ? URL(string: apiURLString) : nil)
            .flatMap { $0.scheme != nil && $0.host != nil ? $0 : nil }
            ?? URL(string: "https://regents-mobile-server.fly.dev")!
        self.apiBaseURL = resolvedBase

        let privyAppID = (info["RegentsPrivyAppID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let privyClientID = (info["RegentsPrivyClientID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cdpProjectID = (info["RegentsCDPProjectID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !isPlaceholder(privyAppID) && !isPlaceholder(privyClientID) && !isPlaceholder(cdpProjectID) {
            let cfg = RegentsWalletConfig(
                apiBaseURL: resolvedBase,
                privyAppID: privyAppID,
                privyClientID: privyClientID,
                cdpProjectID: cdpProjectID
            )
            self.walletConfig = cfg
            self.walletController = RegentsWalletController(config: cfg)
        } else {
            self.walletConfig = nil
            self.walletController = nil
        }

        let defaults = UserDefaults.standard
        let savedPolicy = defaults.string(forKey: "regents.security.allowedConnections")
            .flatMap(AllowedConnectionsPolicy.init(rawValue:)) ?? .cloudAllowed
        self.allowedConnections = savedPolicy

        let blockSecrets = defaults.object(forKey: "regents.shield.blockSecrets") as? Bool ?? true
        let maskEntities = defaults.object(forKey: "regents.shield.maskEntities") as? Bool ?? true
        let savedTerms = defaults.string(forKey: "regents.shield.privateTerms") ?? ""
        self.privateTermsText = savedTerms
        self.privacyShieldPolicy = PrivacyShieldPolicy(
            blockSecrets: blockSecrets,
            maskEntities: maskEntities,
            privateTerms: PrivacyShieldPolicy.parsePrivateTerms(savedTerms)
        )
        self.reviewBeforeCloudSend = defaults.bool(forKey: "regents.cloud.reviewBeforeSend")
        self.hideBalances = defaults.bool(forKey: "regents.privacy.hideBalances")
        self.requireBiometricForSigning = defaults.object(forKey: "regents.security.requireBiometricForSigning") as? Bool ?? true
        self.requireBiometricAppLock = defaults.bool(forKey: "regents.security.requireBiometricAppLock")
        self.localMemory = .init()
        self.veniceAPIKey = ""
        self.useVeniceWalletX402 = defaults.bool(forKey: "regents.venice.useX402")
        self.boundlessGatewayURL = ""
        self.boundlessGatewayKey = ""
        self.universalPrivacy.attach(to: self)

        let savedHistoryID = defaults.string(forKey: Self.historySelectionKey)
        if let saved = savedHistoryID, let id = UUID(uuidString: saved) {
            chatHistoryURL = chatHistoryURL.deletingLastPathComponent().appending(path: "\(id.uuidString).sealed")
        }

        if savedHistoryID == nil {
            let initial = makeDefaultThread()
            threads = [initial]
            selectedThreadID = initial.id
        } else {
            isHydratingHistory = true
        }

        // Kick off off-main hydration immediately without blocking cold launch frame 1.
        let url = chatHistoryURL
        let firstOpen = savedHistoryID == nil
        let memoryStore = localMemoryStore
        hydrationTask = Task(priority: .userInitiated) { [weak self] in
            await self?.hydrateLocalState(historyURL: url, firstOpen: firstOpen, memoryStore: memoryStore)
        }
        startObservingModelState()
        startObservingTelemetry()
    }

    private func makeDefaultThread() -> ChatThread {
        let route: InferenceRoute = hardwareStatus.canRunOnDevice || hardwareStatus.isSimulatorMock
            ? .onDeviceInkling(effort: .medium)
            : .venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B", tier: .private)
        return ChatThread(title: "New Chat", route: route, toolsEnabled: false)
    }

    private static func persistKeychainStringOffMain(_ value: String, for key: PrivateCloudKeychain.SecretKey) {
        Task.detached(priority: .utility) {
            if value.isEmpty {
                PrivateCloudKeychain.delete(key)
            } else {
                PrivateCloudKeychain.saveString(value, for: key)
            }
        }
    }

    private struct LocalHydrationResult: Sendable {
        let localMemory: LocalMemoryStore.Contents
        let veniceAPIKey: String
        let boundlessGatewayURL: String
        let boundlessGatewayKey: String
        let historyResult: Result<(EncryptedChatStore, [ChatThread]), Error>
    }

    @concurrent
    private static func loadLocalStateOffMain(
        historyURL: URL,
        firstOpen: Bool,
        memoryStore: LocalMemoryStore
    ) async -> LocalHydrationResult {
        let memory = memoryStore.load()
        let venice = PrivateCloudKeychain.loadString(for: .veniceAPIKey) ?? ""
        let bURL = PrivateCloudKeychain.loadString(for: .boundlessGatewayURL) ?? ""
        let bKey = PrivateCloudKeychain.loadString(for: .boundlessGatewayKey) ?? ""
        let historyResult: Result<(EncryptedChatStore, [ChatThread]), Error>
        do {
            let key = try PrivateCloudKeychain.loadOrCreateChatKey(forHistoryAt: historyURL, allowCreation: firstOpen)
            let store = EncryptedChatStore(fileURL: historyURL, key: key)
            let loaded = try store.load(allowMissingFile: firstOpen)
            historyResult = .success((store, loaded))
        } catch {
            historyResult = .failure(error)
        }
        return LocalHydrationResult(
            localMemory: memory,
            veniceAPIKey: venice,
            boundlessGatewayURL: bURL,
            boundlessGatewayKey: bKey,
            historyResult: historyResult
        )
    }

    private func hydrateLocalState(historyURL: URL, firstOpen: Bool, memoryStore: LocalMemoryStore) async {
        async let cloakLoad: Void = cloakPeer.hydrateFromKeychain()
        let result = await Self.loadLocalStateOffMain(historyURL: historyURL, firstOpen: firstOpen, memoryStore: memoryStore)
        _ = await cloakLoad
        await cloakCompanion.hydrate(legacyPeer: cloakPeer.connection)

        isHydratingKeychain = true
        if localMemory.isEmpty { localMemory = result.localMemory }
        if veniceAPIKey.isEmpty { veniceAPIKey = result.veniceAPIKey }
        if boundlessGatewayURL.isEmpty { boundlessGatewayURL = result.boundlessGatewayURL }
        if boundlessGatewayKey.isEmpty { boundlessGatewayKey = result.boundlessGatewayKey }
        isHydratingKeychain = false

        defer { isHydratingHistory = false }
        guard chatStore == nil else { return }
        switch result.historyResult {
        case .success(let (store, loaded)):
            let shouldRemember = !firstOpen || !loaded.isEmpty
            let existingUserWork = threads.filter { !$0.messages.isEmpty || !(drafts[$0.id]?.text.isEmpty ?? true) }
            var merged = loaded
            if !existingUserWork.isEmpty {
                for local in existingUserWork where !merged.contains(where: { $0.id == local.id }) {
                    merged.insert(local, at: 0)
                }
            }
            if merged.isEmpty {
                merged = threads.isEmpty ? [makeDefaultThread()] : threads
            }
            if shouldRemember { rememberSavedHistory(at: historyURL) }
            chatStore = store
            chatHistoryURL = historyURL
            let sorted = merged.sorted { $0.updatedAt > $1.updatedAt }
            if threads != sorted {
                threads = sorted
            }
            if selectedThreadID == nil || !threads.contains(where: { $0.id == selectedThreadID }) {
                selectedThreadID = sortedThreads.first?.id
            }
            chatHistoryRecoveryMessage = nil
        case .failure(let error):
            let message = Self.chatHistoryExplanation(for: error)
            if chatHistoryRecoveryMessage != nil { errorMessage = message }
            chatHistoryRecoveryMessage = message
        }
    }

    func openChatHistory() {
        guard chatStore == nil else { return }
        do {
            let firstOpen = UserDefaults.standard.string(forKey: Self.historySelectionKey) == nil
            try openChatHistory(at: chatHistoryURL, mode: firstOpen ? .initial : .existing)
        } catch {
            let message = Self.chatHistoryExplanation(for: error)
            if chatHistoryRecoveryMessage != nil { errorMessage = message }
            chatHistoryRecoveryMessage = message
        }
    }

    func startSeparateChatHistory() {
        guard chatStore == nil else { return }
        let url = chatHistoryURL.deletingLastPathComponent().appending(path: "\(UUID().uuidString).sealed")
        do {
            try openChatHistory(at: url, mode: .separate)
        } catch {
            errorMessage = "The separate history couldn’t be saved. Your previous history is unchanged."
        }
    }

    func otherChatHistoryURLs() -> [URL] {
        guard allowsLiveActions else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: chatHistoryURL.deletingLastPathComponent(),
            includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        return files.filter { url in
            url.lastPathComponent != chatHistoryURL.lastPathComponent && url.pathExtension == "sealed" &&
                (url.lastPathComponent == "threads.sealed" || UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Returns an explanation when the working history must stay open.
    func reopenChatHistory(at url: URL) -> String? {
        if let historySwitchUnavailableReason { return historySwitchUnavailableReason }
        if hasUnsavedHistoryChanges, let chatStore {
            do { try saveCurrentHistory(in: chatStore) }
            catch { return "Your latest chat changes couldn’t be saved. This history stays open." }
        }
        do {
            try openChatHistory(at: url, mode: .existing)
            return nil
        } catch {
            return Self.chatHistoryExplanation(for: error)
        }
    }

    private enum HistoryOpenMode { case initial, existing, separate }

    private func openChatHistory(at url: URL, mode: HistoryOpenMode) throws {
        let key = try PrivateCloudKeychain.loadOrCreateChatKey(forHistoryAt: url, allowCreation: mode != .existing)
        let store = EncryptedChatStore(fileURL: url, key: key)
        var loaded = try store.load(allowMissingFile: mode != .existing)
        let shouldRemember = mode != .initial || !loaded.isEmpty
        if loaded.isEmpty {
            let route: InferenceRoute = hardwareStatus.canRunOnDevice || hardwareStatus.isSimulatorMock
                ? .onDeviceInkling(effort: .medium)
                : .venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B", tier: .private)
            loaded = [ChatThread(title: "New Chat", route: route, toolsEnabled: false)]
        }
        if mode == .separate { try store.save(loaded) }

        // A failed read or first save leaves the active history and its selection intact.
        if shouldRemember { rememberSavedHistory(at: url) }
        draftSaveTask?.cancel()
        drafts.removeAll()
        chatStore = store
        chatHistoryURL = url
        threads = loaded.sorted { $0.updatedAt > $1.updatedAt }
        selectedThreadID = sortedThreads.first?.id
        chatHistoryRecoveryMessage = nil
    }

    private func scheduleDraftSave() {
        guard chatStore != nil else { return }
        hasUnsavedHistoryChanges = true
        draftSaveTask?.cancel()
        draftSaveTask = Task {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            persistThreads()
        }
    }

    private func rememberSavedHistory(at url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        if UserDefaults.standard.string(forKey: Self.historySelectionKey) != name {
            UserDefaults.standard.set(name, forKey: Self.historySelectionKey)
        }
    }

    private static func chatHistoryExplanation(for error: Error) -> String {
        let failure = error as NSError
        switch (failure.domain, failure.code) {
        case (NSOSStatusErrorDomain, Int(errSecInteractionNotAllowed)),
             (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue):
            return "Regents couldn’t access chat storage. If this iPhone just restarted, unlock it and retry. Any saved history is preserved."
        case (NSCocoaErrorDomain, CocoaError.fileReadNoSuchFile.rawValue):
            return "The selected history file is unavailable. Retry when the original file is back on this iPhone."
        case (NSOSStatusErrorDomain, Int(errSecItemNotFound)), (NSOSStatusErrorDomain, Int(errSecDecode)):
            return "The original device key is unavailable. Your encrypted history is preserved and needs that key to open."
        default:
            return "Regents couldn’t read the encrypted history. Any saved file is preserved on this iPhone."
        }
    }

    // MARK: - Startup & Lifecycle

    func bootstrap() async {
        await hydrationTask?.value
        cloakCompanion.startLANDiscovery()
        await restoreSessionIfConfigured()
        if cloakCompanion.isPairedAndConfirmed {
            await cloakCompanion.refreshCompanionState()
        }
        if allowedConnections.allowsRemoteAI {
            await refreshPrivateCloudCatalogs()
        }
    }

    private func startObservingModelState() {
        modelStateTask?.cancel()
        modelStateTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.modelManager.stateStream()
            for await nextState in stream {
                if Task.isCancelled { break }
                self.modelInstallState = nextState
                self.liveActivityCoordinator.syncModelDownloadActivity(state: nextState)
                self.liveActivityCoordinator.syncWidgetSnapshot(from: self)
            }
        }
    }

    private func startObservingTelemetry() {
        telemetryTask?.cancel()
        telemetryTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.inklingEngine.telemetryStream()
            for await nextSnap in stream {
                if Task.isCancelled { break }
                self.engineSnapshot = nextSnap
                if let tps = nextSnap.lastTokensPerSecond, tps > 0.05 {
                    self.telemetryHistory.append(
                        RuntimeTelemetryPoint(
                            timestamp: Date(),
                            tokensPerSecond: tps,
                            footprintGB: nextSnap.footprintCurrentGB
                        )
                    )
                    if self.telemetryHistory.count > 24 {
                        self.telemetryHistory.removeFirst(self.telemetryHistory.count - 24)
                    }
                }
            }
        }
    }

    func handleBackgroundTransition() async {
        backgroundedAt = Date()
        cloakCompanion.stopLANDiscovery()
        stopStreaming(interruption: .background)
        if hasUnsavedHistoryChanges { persistThreads() }
        await persistenceActor.flush()
        speechPlayer.stop()
        liveActivityCoordinator.syncWidgetSnapshot(from: self)
        refreshHomeScreenQuickActions()
        await inklingEngine.unload()
    }

    func evaluateAppLockOnForeground() {
        guard allowsLiveActions else { return }
        if RegentAppLockPolicy.shouldLock(appLockEnabled: requireBiometricAppLock, backgroundedAt: backgroundedAt) {
            isAppLocked = true
            appLockError = nil
            Task { await unlockAppWithBiometrics() }
        }
        backgroundedAt = nil
    }

    func unlockAppWithBiometrics() async {
        guard isAppLocked, !isAuthenticatingUnlock else { return }
        isAuthenticatingUnlock = true
        appLockError = nil
        defer { isAuthenticatingUnlock = false }
        do {
            try await RegentBiometricGate.authorize(
                reason: "Unlock Regents Wallet & Encrypted Chats",
                required: true
            )
            isAppLocked = false
            RegentHapticEngine.shared.playTransactionConfirmed()
        } catch {
            appLockError = error.localizedDescription
        }
    }

    func refreshHomeScreenQuickActions() {
        guard allowsLiveActions else { return }
        let pending = waitingPaymentRequestCount
        UIApplication.shared.shortcutItems = RegentQuickAction.allCases.map { action in
            UIApplicationShortcutItem(
                type: action.rawValue,
                localizedTitle: action.title,
                localizedSubtitle: action.subtitle(pendingRequestCount: pending),
                icon: UIApplicationShortcutIcon(systemImageName: action.systemSymbol),
                userInfo: nil
            )
        }
    }

    func handleQuickAction(type: String) {
        guard let action = RegentQuickAction(rawValue: type) else { return }
        handleDeepLink(action.deepLinkURL)
    }

    func handleMemoryWarning() async {
        Self.logger.warning("Received iOS memory warning — evicting on-device Inkling weights")
        AnswerTextView.clearCache()
        QRCodeView.clearCache()
        if let active = threads.first(where: { $0.id == streamingThreadID }),
           case .onDeviceInkling = active.route {
            stopStreaming(interruption: .memoryPressure)
        }
        await inklingEngine.unload()
    }

    // MARK: - Local Engine & Checkpoint Controls (LM Studio + Cloak Control Deck)

    func warmUpLocalModel() async {
        #if DEBUG
        if previewMode != nil {
            engineSnapshot.phase = .ready
            engineSnapshot.footprintCurrentGB = 4.28
            return
        }
        #endif
        do {
            try await inklingEngine.prepare(modelDirectory: modelManager.storage.modelDirectory)
            statusMessage = "Inkling 2 Mini loaded into RAM."
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }

    func ejectLocalModel() async {
        #if DEBUG
        if previewMode != nil {
            engineSnapshot.phase = .unloaded
            engineSnapshot.footprintCurrentGB = 0.21
            engineSnapshot.kvCacheTokens = 0
            engineSnapshot.lastTokensPerSecond = nil
            engineSnapshot.coldExpertHitRate = nil
            return
        }
        #endif
        stopStreaming()
        await inklingEngine.unload()
        statusMessage = "Ejected Inkling 2 Mini from RAM."
    }

    func clearLocalKVCache() async {
        #if DEBUG
        if previewMode != nil {
            engineSnapshot.kvCacheTokens = 0
            return
        }
        #endif
        await inklingEngine.clearKVCache()
        statusMessage = "Cleared KV prefix cache."
    }

    func importLocalCheckpointFolder(_ folderURL: URL) async {
        do {
            try await modelManager.importLocalDirectory(from: folderURL)
            statusMessage = "Imported Inkling 2 Mini checkpoint folder."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func verifyInstalledCheckpoint() async {
        do {
            let count = try await modelManager.verifyInstalledCheckpoint()
            statusMessage = "Verified SHA-256 across all \(count) checkpoint files."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveLocalMemory(_ updated: LocalMemoryStore.Contents) {
        localMemory = updated
        guard allowsLiveActions else { return }
        do {
            try localMemoryStore.save(updated)
            statusMessage = "Saved local-only USER.md & MEMORY.md."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Privy + CDP Wallet Auth

    func restoreSessionIfConfigured() async {
        guard let walletController else { return }
        isRestoringSession = true
        defer { isRestoringSession = false }
        do {
            session = try await walletController.restoreSession()
            if session != nil {
                await refreshAllRegentsData()
                await flushPendingPushToken()
            }
        } catch {
            Self.logger.error("Session restore failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func sendEmailOTP(to email: String) async throws {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        try await walletController.sendEmailCode(to: email)
    }

    func verifyEmailOTP(_ code: String, email: String) async throws {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        session = try await walletController.verifyEmailCode(code, email: email)
        await finishSignInRefresh()
    }

    func sendSMSOTP(to phone: String) async throws {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        try await walletController.sendSMSCode(to: phone)
    }

    func verifySMSOTP(_ code: String, phone: String) async throws {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        session = try await walletController.verifySMSCode(code, phoneE164: phone)
        await finishSignInRefresh()
    }

    func signInWithApple() async throws {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        session = try await walletController.signInWithApple()
        await finishSignInRefresh()
    }

    func signInWithPasskey(createIfNeeded: Bool = true) async throws {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        session = try await walletController.signInWithPasskey(createIfNeeded: createIfNeeded)
        await finishSignInRefresh()
    }

    private func finishSignInRefresh() async {
        await refreshAllRegentsData()
        await flushPendingPushToken()
    }

    /// True when the signed-in Smart Account has zero USDC and is eligible for express first-dollar onboarding.
    var needsFirstDollarFunding: Bool {
        guard isSignedIn else { return false }
        guard let raw = primaryHoldings?.usdcBalance,
              let parsed = BaseUSDC.parse(raw, allowZero: true)
        else { return true }
        return parsed == .zero
    }

    /// Routes a validated `RegentUniversalQR` scanned anywhere in the app.
    func handleScannedQR(_ qr: RegentUniversalQR) {
        pendingScannedQR = qr
        switch qr {
        case .regentsAuth(let auth):
            guard isSignedIn else {
                showingSignInSheet = true
                statusMessage = "Sign in on iPhone first to approve \(auth.originHost)."
                return
            }
            Task { await loadAndPresentQRAuthChallenge(auth) }
        case .cloakPairing(let cloak):
            selectedTab = .chat
            if let invite = try? CloakPairingInvite(
                version: cloak.version,
                invite: cloak.invite,
                lanOrigin: cloak.lanURL,
                tailscaleOrigin: cloak.tailscaleURL,
                bonjourServiceName: cloak.bonjourServiceName,
                deviceName: cloak.deviceName ?? cloak.preferredURL?.host ?? "Cloak Mac",
                fingerprint: cloak.fingerprint
            ) {
                Task { await pairCloakCompanion(invite: invite, fallbackLegacyURL: cloak.legacyCloakPairURL) }
            } else if let legacy = cloak.legacyCloakPairURL {
                do { try cloakPeer.review(legacy) } catch { cloakPeer.notice = error.localizedDescription }
                showingCloakHandoff = true
            } else {
                showingCloakHandoff = true
            }
        case .agentPairing(let agent):
            selectedTab = .agents
            pendingAgentPairingCodeFromQR = agent.code
            statusMessage = "Agent pairing code ready: \(agent.code)"
        case .basePayment(let payment):
            pendingScannedPaymentQR = payment
            selectedTab = .wallet
            shouldOpenSendSheet = true
        }
    }

    private func loadAndPresentQRAuthChallenge(_ auth: RegentsAuthQR) async {
        let fallbackTarget: RegentQRSignInChallenge.Target = auth.target == .cloakMac ? .cloakMac : .regentsWeb
        let fallbackExpiry = RegentsTimestamp.format(auth.expiresAt ?? Date().addingTimeInterval(300))
        if allowsLiveActions, let api = apiClient {
            do {
                pendingQRSignInChallenge = try await api.fetchQRAuthChallenge(challengeID: auth.challengeID)
                return
            } catch {
                Self.logger.error("Failed to fetch QR auth challenge: \(error.localizedDescription, privacy: .public)")
            }
        }
        pendingQRSignInChallenge = RegentQRSignInChallenge(
            challengeId: auth.challengeID,
            target: fallbackTarget,
            origin: auth.originHost,
            deviceName: auth.deviceName,
            locationHint: auth.locationHint,
            expiresAt: fallbackExpiry,
            status: .pending
        )
    }

    private func pairCloakCompanion(invite: CloakPairingInvite, fallbackLegacyURL: URL?) async {
        do {
            try await cloakCompanion.pair(with: invite)
            await cloakCompanion.refreshCompanionState()
            statusMessage = "Paired \(cloakCompanion.pairedDeviceName) over \(cloakCompanion.activeRoute.label)."
        } catch {
            if let fallbackLegacyURL {
                do { try cloakPeer.review(fallbackLegacyURL) } catch { cloakPeer.notice = error.localizedDescription }
            } else {
                cloakPeer.notice = error.localizedDescription
            }
            showingCloakHandoff = true
        }
    }

    func approveQRSignIn(challenge: RegentQRSignInChallenge, biometricVerified: Bool) async throws -> QRAuthApproveResponse? {
        guard allowsLiveActions else { return nil }
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        let response = try await api.submitQRAuthDecision(
            challengeID: challenge.challengeId,
            decision: .approve,
            deviceName: UIDevice.current.name,
            biometricVerified: biometricVerified
        )
        await refreshAccountSummary()
        statusMessage = "Approved sign-in for \(challenge.origin)."
        return response
    }

    func denyQRSignIn(challenge: RegentQRSignInChallenge) async throws {
        guard allowsLiveActions else { return }
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        _ = try await api.submitQRAuthDecision(
            challengeID: challenge.challengeId,
            decision: .deny,
            deviceName: UIDevice.current.name,
            biometricVerified: false
        )
        statusMessage = "Denied sign-in for \(challenge.origin)."
    }

    func spendPolicy(for agent: MobileAgent) -> RegentSpendPolicy {
        if let existing = spendPolicies.first(where: { $0.subjectId == agent.id }) {
            return existing
        }
        return RegentSpendPolicy(
            subjectId: agent.id,
            subjectName: agent.name,
            subjectKind: .agent,
            dailyAutoApproveLimitUSDC: .zero,
            faceIDThresholdUSDC: .zero,
            spentTodayUSDC: .zero,
            isPaused: false
        )
    }

    func saveSpendPolicy(_ policy: RegentSpendPolicy) async throws -> RegentSpendPolicy {
        if !allowsLiveActions {
            upsertLocalSpendPolicy(policy)
            return policy
        }
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        let saved = try await api.upsertSpendPolicy(policy)
        upsertLocalSpendPolicy(saved)
        statusMessage = saved.isPaused
            ? "Paused spending for \(saved.subjectName)."
            : "Updated spend guardrails for \(saved.subjectName)."
        return saved
    }

    private func upsertLocalSpendPolicy(_ policy: RegentSpendPolicy) {
        if let idx = spendPolicies.firstIndex(where: { $0.subjectId == policy.subjectId }) {
            spendPolicies[idx] = policy
        } else {
            spendPolicies.append(policy)
        }
    }

    func refreshAccountSummary() async {
        guard allowsLiveActions, let api = apiClient else { return }
        isRefreshingAccount = true
        defer { isRefreshingAccount = false }
        do {
            accountSummary = try await api.fetchAccountSummary(walletAddress: session?.smartAccountAddress)
        } catch {
            Self.logger.debug("Account summary unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshSpendPolicies() async {
        guard allowsLiveActions, let api = apiClient else { return }
        do {
            spendPolicies = try await api.listSpendPolicies()
        } catch {
            Self.logger.debug("Spend policies unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshUnifiedActivity(reset: Bool = true) async {
        guard allowsLiveActions else { return }
        guard let api = apiClient else {
            unifiedActivity = UnifiedActivityItem.mergeLocal(ramps: rampActivity, requests: paymentRequests)
            unifiedActivityNextCursor = nil
            return
        }
        let cursor = reset ? nil : unifiedActivityNextCursor
        if !reset && cursor == nil { return }
        isLoadingUnifiedActivity = true
        defer { isLoadingUnifiedActivity = false }
        do {
            let page = try await api.fetchUnifiedActivity(cursor: cursor, limit: 50)
            if reset {
                unifiedActivity = page.items
            } else {
                let existingIDs = Set(unifiedActivity.map(\.id))
                unifiedActivity.append(contentsOf: page.items.filter { !existingIDs.contains($0.id) })
            }
            unifiedActivityNextCursor = page.nextCursor
        } catch {
            if reset && unifiedActivity.isEmpty {
                unifiedActivity = UnifiedActivityItem.mergeLocal(ramps: rampActivity, requests: paymentRequests)
            }
            Self.logger.debug("Unified activity unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    func signOut() async {
        stopStreaming()
        if let walletController {
            await walletController.signOut()
        }
        session = nil
        portfolio = nil
        walletPath = []
        rampActivity = []
        rampActivityError = nil
        rampActivityLoading = false
        rampRefreshID = nil
        activeRampBrowser?.cancel()
        agents = []
        paymentRequests = []
        accountSummary = nil
        spendPolicies = []
        unifiedActivity = []
        unifiedActivityNextCursor = nil
        pendingQRSignInChallenge = nil
        pendingScannedQR = nil
        pendingScannedPaymentQR = nil
        pendingAgentPairingCodeFromQR = nil
        requestsLoadState = .idle
        latestRequestsRefresh = nil
        veniceBalance = nil
        statusMessage = "Signed out."
        liveActivityCoordinator.syncWidgetSnapshot(from: self)
    }

    // MARK: - Regents Backend Sync

    private var apiClient: RegentsAPIClient? {
        walletController?.makeAPIClient()
    }

    func refreshAllRegentsData() async {
        guard isSignedIn else { return }
        async let w: Void = refreshPortfolio()
        async let a: Void = refreshAgents()
        async let r: Void = refreshPaymentRequests()
        async let ramps: Void = refreshRampActivity()
        async let acct: Void = refreshAccountSummary()
        async let policies: Void = refreshSpendPolicies()
        async let activity: Void = refreshUnifiedActivity(reset: true)
        _ = await (w, a, r, ramps, acct, policies, activity)
    }

    func refreshPortfolio() async {
        guard let api = apiClient, let smart = session?.smartAccountAddress else { return }
        isRefreshingWallet = true
        defer { isRefreshingWallet = false }
        do {
            var wallets = [smart]
            if let eoa = session?.ownerEOAAddress, eoa.lowercased != smart.lowercased {
                wallets.append(eoa)
            }
            portfolio = try await api.fetchPortfolio(wallets: wallets)
            liveActivityCoordinator.syncWidgetSnapshot(from: self)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshAgents() async {
        guard let api = apiClient else { return }
        isRefreshingAgents = true
        defer { isRefreshingAgents = false }
        do {
            let response = try await api.listAgents()
            agents = response.agents
            agentBalancesAvailable = response.balancesAvailable
            liveActivityCoordinator.syncWidgetSnapshot(from: self)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshPaymentRequests() async {
        guard let userID = session?.privyUserID, let api = apiClient else { return }
        let refreshID = UUID()
        latestRequestsRefresh = refreshID
        requestsLoadState = .loading
        do {
            let result = try await api.listPaymentRequests()
            guard session?.privyUserID == userID, latestRequestsRefresh == refreshID else { return }
            paymentRequests = result
            requestsLoadState = .loaded
            liveActivityCoordinator.syncWidgetSnapshot(from: self)
            refreshHomeScreenQuickActions()
        } catch {
            guard session?.privyUserID == userID, latestRequestsRefresh == refreshID else { return }
            requestsLoadState = .failed(error.localizedDescription)
        }
    }

    // MARK: - Wallet Actions (Base USDC Send + Hosted Coinbase Onramp)

    func sendBaseUSDC(to recipient: EVMAddress, amount: BaseUSDC) async throws -> TransferExecutionResult {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        let result = try await walletController.sendBaseUSDC(to: recipient, amount: amount)
        statusMessage = "Sent \(amount.formattedUSD) USDC on Base."
        await refreshPortfolio()
        await refreshAgents()
        return result
    }

    func rampOptions(direction: RampDirection, country: String, subdivision: String?) async throws -> RampOptions {
        guard allowsLiveActions, let api = apiClient else { throw RegentsWalletError.notSignedIn }
        return try await api.rampOptions(direction: direction, country: country, subdivision: subdivision)
    }

    func createRampQuote(draft: RampDraft, amount: BaseUSDC) async throws -> RampTransaction {
        guard allowsLiveActions, let session, let smart = session.smartAccountAddress,
              let api = apiClient, let walletController else { throw RegentsWalletError.walletNotReady }
        let token = try await walletController.cdpAccessToken()
        let result = try await api.quoteRamp(id: draft.id, direction: draft.direction, method: draft.method,
                                              amount: amount, amountSide: draft.side, country: draft.country,
                                              subdivision: draft.region, currency: draft.currency,
                                              paymentMethod: draft.method == .coinbase ? draft.paymentMethod : nil, walletAccessToken: token)
        guard result.id == draft.id, result.direction == draft.direction, result.method == draft.method,
              result.amountSide == draft.side, BaseUSDC.parse(result.amount) == amount,
              result.currency == draft.currency, self.session == session,
              result.walletAddress.lowercased == smart.lowercased else { throw RegentsWalletError.invalidPreparedAction }
        storeRamp(result)
        return result
    }

    private func storeRamp(_ receipt: RampTransaction) {
        if let old = rampActivity.first(where: { $0.id == receipt.id }),
           let oldDate = RampTransaction.date(old.updatedAt), let newDate = RampTransaction.date(receipt.updatedAt),
           oldDate > newDate { return }
        rampActivity.removeAll { $0.id == receipt.id }
        rampActivity.append(receipt)
        rampActivity.sort { $0.createdAt > $1.createdAt }
        liveActivityCoordinator.syncRampSettlementActivity(transactions: rampActivity)
    }

    func refreshRampActivity() async {
        guard allowsLiveActions, let api = apiClient, let owner = session, let wallet = owner.smartAccountAddress else { return }
        guard !rampActivityLoading else { return }
        let refresh = UUID()
        rampRefreshID = refresh
        rampActivityLoading = true
        defer { if rampRefreshID == refresh { rampActivityLoading = false } }
        do {
            let results = try await api.rampActivity()
            guard session == owner, refresh == rampRefreshID else { return }
            let owned = results.filter { $0.walletAddress.lowercased == wallet.lowercased }
            for result in owned { storeRamp(result) }
            let pending = owned.filter { [.pending, .transferRequired, .submitted].contains($0.status) }
                .sorted { $0.createdAt > $1.createdAt }.prefix(5)
            let updated = await withTaskGroup(of: Bool.self) { group in
                for result in pending {
                    group.addTask { [weak self] in
                        guard let self else { return false }
                        do { _ = try await self.refreshRamp(id: result.id); return true } catch { return false }
                    }
                }
                var allUpdated = true
                for await success in group where !success { allUpdated = false }
                return allUpdated
            }
            guard session == owner, refresh == rampRefreshID else { return }
            rampActivityError = updated ? nil : "Some receipts couldn’t be updated. Your last known status is shown."
        } catch {
            guard session == owner, refresh == rampRefreshID else { return }
            rampActivityError = "Activity couldn’t be loaded."
        }
    }

    func refreshRamp(id: UUID) async throws -> RampTransaction {
        guard allowsLiveActions, let api = apiClient, let owner = session, let wallet = owner.smartAccountAddress
        else { throw RegentsWalletError.walletNotReady }
        var receipt = try await api.rampTransaction(id: id)
        guard session == owner, receipt.id == id, receipt.walletAddress.lowercased == wallet.lowercased
        else { throw RegentsWalletError.invalidPreparedAction }
        storeRamp(receipt)
        if receipt.direction == .sell, receipt.transfer != nil,
           let walletController, let operation = try localSubmission(receipt)?.operation ?? receipt.userOperationHash {
            if receipt.userOperationHash == nil {
                receipt = try await api.recordRampSubmission(id: id, userOperationHash: operation, transactionHash: nil)
            }
            if receipt.transactionHash == nil && receipt.status != .complete && receipt.status != .failed {
                let state = try await walletController.rampOperation(hash: operation, wallet: wallet)
                if let hash = state.transactionHash, state.status.lowercased() == "complete" {
                    receipt = try await api.recordRampSubmission(id: id, userOperationHash: operation, transactionHash: hash)
                } else if ["failed", "dropped"].contains(state.status.lowercased()) {
                    throw RampFlowError.operationFailed
                }
            }
            guard session == owner, receipt.id == id, receipt.walletAddress.lowercased == wallet.lowercased
            else { throw RegentsWalletError.invalidPreparedAction }
            storeRamp(receipt)
        }
        return receipt
    }

    private func reviewedCheckout(_ reviewed: RampTransaction, fallback: Bool = false) async throws -> RampTransaction {
        let current = try await refreshRamp(id: reviewed.id)
        // A native session can exist even if iOS could not open its universal link.
        let unusedHandoff = fallback && current.direction == .buy && current.method == .coinbase
            && current.status == .pending && current.providerId == nil
        guard current.direction == reviewed.direction, current.amount == reviewed.amount,
              current.amountSide == reviewed.amountSide, current.currency == reviewed.currency,
              current.paymentMethod == reviewed.paymentMethod, current.walletAddress == reviewed.walletAddress,
              current.method == reviewed.method, current.quote == reviewed.quote,
              current.status == .awaitingCheckout || current.canResumeCheckout || unusedHandoff,
              (RampTransaction.date(current.quote?.expiresAt) ?? .distantPast) > .now
        else { throw RampFlowError.changedQuote }
        return current
    }

    /// Launches Coinbase App2App checkout directly from an express onboarding or shortfall sheet,
    /// falling back cleanly to hosted Coinbase checkout when universal link handoff is unavailable.
    func launchExpressCoinbaseAppCheckout(_ reviewed: RampTransaction) async throws {
        guard let api = apiClient, let owner = session, let project = walletConfig?.cdpProjectID else {
            throw RegentsWalletError.walletNotReady
        }
        await inklingEngine.unload()
        if CoinbaseAppCheckout.Installation.detect().supports(reviewed) {
            let handoff = try? await CoinbaseAppCheckout.purchaseURL(receipt: reviewed.id, project: project, api: api)
            guard session == owner, UIApplication.shared.applicationState == .active else { return }
            if let handoff, await UIApplication.shared.open(handoff, options: [.universalLinksOnly: true]) {
                return
            }
        }
        let url = try await startRampCheckout(reviewed, fallback: true)
        guard session == owner, UIApplication.shared.applicationState == .active else { return }
        try await openHostedRamp(url, id: reviewed.id)
    }

    func continueInCoinbase(_ reviewed: RampTransaction) async throws {
        guard let api = apiClient, let owner = session, let project = walletConfig?.cdpProjectID
        else { throw RegentsWalletError.walletNotReady }
        _ = try await reviewedCheckout(reviewed)
        await inklingEngine.unload()
        if CoinbaseAppCheckout.Installation.detect().supports(reviewed) {
            let handoff = try? await CoinbaseAppCheckout.purchaseURL(receipt: reviewed.id, project: project, api: api)
            guard session == owner, selectedTab == .wallet, walletPath.last == reviewed.id,
                  UIApplication.shared.applicationState == .active else { return }
            if let handoff, await UIApplication.shared.open(handoff, options: [.universalLinksOnly: true]) { return }
        }
        // The user is still in Regents. Open the existing hosted checkout for the same reviewed quote.
        let url = try await startRampCheckout(reviewed, fallback: true)
        guard session == owner, selectedTab == .wallet, walletPath.last == reviewed.id,
              UIApplication.shared.applicationState == .active else { return }
        try await openHostedRamp(url, id: reviewed.id)
    }

    func startRampCheckout(_ reviewed: RampTransaction, fallback: Bool = false) async throws -> URL {
        guard let api = apiClient, let owner = session else { throw RegentsWalletError.walletNotReady }
        let current = try await reviewedCheckout(reviewed, fallback: fallback)
        await inklingEngine.unload()
        let receipt: RampTransaction
        do { receipt = try await api.startRampCheckout(id: reviewed.id) }
        catch {
            // When Coinbase adjusts the quote, show the new figures before the next tap.
            _ = try? await refreshRamp(id: reviewed.id)
            throw error
        }
        guard session == owner, receipt.id == reviewed.id, receipt.direction == reviewed.direction,
              receipt.method == reviewed.method, receipt.walletAddress.lowercased == owner.smartAccountAddress?.lowercased,
              let url = receipt.checkoutURL else { throw RampFlowError.checkoutUnavailable }
        storeRamp(receipt)
        guard receipt.quote?.fiatAmount == current.quote?.fiatAmount, receipt.quote?.cryptoAmount == current.quote?.cryptoAmount,
              receipt.quote?.fiatCurrency == current.quote?.fiatCurrency, receipt.quote?.fees == current.quote?.fees
        else { throw RampFlowError.changedQuote }
        return url
    }

    func openHostedRamp(_ url: URL, id: UUID) async throws {
        guard activeRampBrowser == nil else { throw RampFlowError.checkoutUnavailable }
        let browser = RampBrowser()
        activeRampBrowser = browser
        defer { activeRampBrowser = nil }
        do {
            _ = try await browser.present(url)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closing checkout leaves the amount and the receipt available in Wallet.
        }
        _ = try await refreshRamp(id: id)
        await refreshPortfolio()
    }

    private func submissionFile(_ receipt: RampTransaction) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "RegentsRampSubmissions", directoryHint: .isDirectory)
            .appending(path: receipt.walletAddress.lowercased + "-" + receipt.id.uuidString)
    }

    private func localSubmission(_ receipt: RampTransaction) throws -> RampLocalSubmission? {
        do { return try JSONDecoder().decode(RampLocalSubmission.self, from: Data(contentsOf: submissionFile(receipt))) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func needsTransferCheck(_ receipt: RampTransaction) -> Bool {
        do { return try localSubmission(receipt) != nil } catch { return true }
    }

    func reviewRampTransfer(_ reviewed: RampTransaction) async throws -> RampTransaction {
        let current = try await refreshRamp(id: reviewed.id)
        guard let wallet = session?.smartAccountAddress,
              let transfer = current.transferForSigning(wallet: wallet, now: .now),
              reviewed.transfer == transfer else { throw RampFlowError.changedTransfer }
        if let prior = try localSubmission(current), prior.operation != nil || prior.transfer != transfer {
            throw RampFlowError.changedTransfer
        }
        return current
    }

    private func saveSubmission(_ operation: String?, for receipt: RampTransaction) throws {
        let url = submissionFile(receipt)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let transfer = receipt.transfer else { throw RampFlowError.changedTransfer }
        try JSONEncoder().encode(RampLocalSubmission(operation: operation, transfer: transfer)).write(to: url, options: [.atomic, .completeFileProtection])
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        var directory = url.deletingLastPathComponent()
        try directory.setResourceValues(resources)
    }

    func signRampTransfer(_ reviewed: RampTransaction) async throws {
        guard !rampSigningIDs.contains(reviewed.id), let owner = session, let wallet = owner.smartAccountAddress,
              let walletController, let api = apiClient else { throw RegentsWalletError.walletNotReady }
        rampSigningIDs.insert(reviewed.id)
        defer { rampSigningIDs.remove(reviewed.id) }
        let fresh = try await reviewRampTransfer(reviewed)
        guard session == owner, fresh.walletAddress.lowercased == wallet.lowercased else { throw RampFlowError.changedTransfer }
        let previous = try localSubmission(fresh)
        try saveSubmission(nil, for: fresh)
        let hash: String
        do { hash = try await walletController.submitRampTransfer(fresh) }
        catch RegentsWalletError.signatureDeclined {
            if previous == nil { try FileManager.default.removeItem(at: submissionFile(fresh)) }
            throw RegentsWalletError.signatureDeclined
        } catch { throw RampFlowError.unknownSubmission }
        try saveSubmission(hash, for: fresh)
        guard session == owner else { throw RegentsWalletError.notSignedIn }
        _ = try await api.recordRampSubmission(id: fresh.id, userOperationHash: hash, transactionHash: nil)
        _ = try await refreshRamp(id: fresh.id)
        await refreshPortfolio()
    }

    func openRampReceipt(id: UUID) {
        selectedTab = .wallet
        walletPath = [id]
    }

    // MARK: - Agents CRUD & SIWA Pairing

    func addAgent(name: String, kind: AgentKind, address: EVMAddress) async throws -> MobileAgent {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        let added = try await api.addAgent(name: name, kind: kind, walletAddress: address)
        await refreshAgents()
        return added
    }

    func renameAgent(id: String, name: String) async throws {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        _ = try await api.renameAgent(id: id, name: name)
        await refreshAgents()
    }

    func removeAgent(id: String) async throws {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        try await api.removeAgent(id: id)
        await refreshAgents()
    }

    func startAgentPairing(name: String, kind: AgentKind) async throws -> PairingCodeIssued {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        return try await api.createPairingCode(name: name, kind: kind)
    }

    func pollAgentPairing(code: String) async throws -> PairingCodeStatus {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        return try await api.pairingCodeStatus(code: code)
    }

    func confirmAgentPairing(code: String) async throws -> MobileAgent {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        let agent = try await api.confirmPairing(code: code)
        await RegentsAppDelegate.requestPaymentNotifications()
        await refreshAgents()
        return agent
    }

    func discardAgentPairing(code: String) async {
        guard let api = apiClient else { return }
        try? await api.discardPairing(code: code)
    }

    // MARK: - Payment Request Settlement (Human-Signed)

    func payPaymentRequest(_ request: MobilePaymentRequest) async throws -> MobilePaymentRequest {
        guard let api = apiClient,
              let walletController,
              let smartAccount = session?.smartAccountAddress
        else {
            throw RegentsWalletError.walletNotReady
        }

        let prepared = try await api.preparePaymentRequest(id: request.id, walletAddress: smartAccount)
        let execution = try await walletController.executePreparedPaymentRequest(prepared)
        let txHash = execution.transactionHash ?? execution.userOperationHash
        let cdpToken = try await walletController.cdpAccessToken()
        let updated = try await api.confirmPaymentRequestPaid(
            id: request.id,
            txHash: txHash,
            walletAccessToken: cdpToken
        )
        statusMessage = "Paid \(request.amount) USDC to \(request.agentName)."
        await refreshPaymentRequests()
        await refreshPortfolio()
        return updated
    }

    func declinePaymentRequest(id: String) async throws {
        guard let api = apiClient else { throw RegentsWalletError.notSignedIn }
        _ = try await api.declinePaymentRequest(id: id)
        statusMessage = "Payment request declined."
        await refreshPaymentRequests()
    }

    // MARK: - APNs & Deep Links

    func registerDeviceToken(_ tokenData: Data) {
        let hex = tokenData.map { String(format: "%02x", $0) }.joined()
        pendingDeviceTokenHex = hex
        Task { await flushPendingPushToken() }
    }

    private func flushPendingPushToken() async {
        guard let tokenHex = pendingDeviceTokenHex,
              let api = apiClient,
              let userId = session?.privyUserID
        else { return }
        do {
            try await api.registerNativePushToken(userId: userId, deviceTokenHex: tokenHex)
            Self.logger.info("Registered native APNs token")
        } catch {
            Self.logger.error("APNs token registration failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func handleDeepLink(_ url: URL) {
        guard let route = RegentsDeepLinkRoute.parse(url) else { return }
        switch route {
        case .requests(let reqID):
            selectedTab = .requests
            if let reqID {
                deepLinkedPaymentRequestID = reqID
                Task { await refreshPaymentRequests() }
            }
        case .agents(let openScreenshots):
            selectedTab = .agents
            if openScreenshots { shouldOpenScreenshotSearch = true }
        case .wallet(let rampID, let openSend):
            selectedTab = .wallet
            if let rampID { openRampReceipt(id: rampID) }
            if openSend { shouldOpenSendSheet = true }
            Task { await refreshRampActivity() }
        case .cloakPair(let pairURL):
            selectedTab = .chat
            do { try cloakPeer.review(pairURL) } catch { cloakPeer.notice = error.localizedDescription }
            showingCloakHandoff = true
        case .chat(let newThread):
            selectedTab = .chat
            if newThread {
                _ = createNewThread(route: .onDeviceInkling(effort: .medium))
            }
        case .shareInbox(let itemID):
            selectedTab = .chat
            Task { await ingestSharedInbox(specificID: itemID) }
        }
    }

    /// Consumes items handed off by the iOS Share Extension (`RegentsShare`) into a private on-device Inkling thread.
    func ingestSharedInbox(specificID: UUID? = nil) async {
        guard allowsLiveActions else { return }
        let items: [RegentsSharedInboxItem] = await Task.detached(priority: .userInitiated) {
            if let specificID {
                return RegentsSharedInboxItem.load(id: specificID).map { [$0] } ?? []
            }
            return RegentsSharedInboxItem.pendingIDs()
                .compactMap { RegentsSharedInboxItem.load(id: $0) }
                .sorted { $0.createdAt < $1.createdAt }
        }.value

        guard let item = items.last else { return }

        let localRoute: InferenceRoute = .onDeviceInkling(effort: .medium)
        let targetThread: ChatThread
        if let active = activeThread, active.messages.isEmpty, !active.route.privacyBoundary.leavesDevice {
            targetThread = active
        } else {
            targetThread = createNewThread(route: localRoute)
        }
        selectedTab = .chat
        selectedThreadID = targetThread.id

        var textParts: [String] = []
        if !item.promptText.isEmpty { textParts.append(item.promptText) }
        if let sharedURL = item.sharedURL, !sharedURL.isEmpty { textParts.append(sharedURL) }
        if let sharedText = item.sharedText, !sharedText.isEmpty { textParts.append(sharedText) }

        let targetDraft = draft(for: targetThread.id)
        if !textParts.isEmpty {
            let combined = textParts.joined(separator: "\n\n")
            targetDraft.text = targetDraft.text.isEmpty ? combined : "\(targetDraft.text)\n\n\(combined)"
        }

        if let filename = item.attachmentFilename,
           let fileURL = RegentsSharedInboxItem.attachmentURL(filename: filename)
        {
            targetDraft.isImporting = true
            defer { targetDraft.isImporting = false }
            do {
                let extracted: LocalAttachment
                if item.attachmentKind == .image {
                    let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: fileURL) }.value
                    extracted = try await LocalDocumentExtractor.extractFromImageData(
                        data,
                        suggestedName: item.attachmentDisplayName ?? "Shared Photo"
                    )
                } else {
                    extracted = try await LocalDocumentExtractor.extractFromFile(at: fileURL)
                }
                targetDraft.attachments.append(extracted)
            } catch {
                errorMessage = "Shared attachment could not be extracted: \(error.localizedDescription)"
            }
        }

        for processed in items {
            Task.detached(priority: .utility) {
                RegentsSharedInboxItem.remove(item: processed)
            }
        }
        statusMessage = "Loaded shared item into private on-device chat."
    }

    func handleNotificationRoute(requestID: String, declineImmediately: Bool) async {
        selectedTab = .requests
        if declineImmediately {
            try? await declinePaymentRequest(id: requestID)
        } else {
            deepLinkedPaymentRequestID = requestID
            await refreshPaymentRequests()
        }
    }

    // MARK: - Private Cloud (Venice & Boundless)

    func refreshPrivateCloudCatalogs() async {
        guard allowsLiveActions, allowedConnections.allowsRemoteAI else { return }
        isLoadingCloudCatalogs = true
        defer { isLoadingCloudCatalogs = false }

        async let veniceTask: [VeniceModel]? = try? await veniceClient.fetchModels(includeAnonymous: false)
        async let boundlessTask: [BoundlessModel]? = try? await boundlessClient.fetchModels()

        if let fetchedVenice = await veniceTask {
            veniceModels = fetchedVenice
        }
        if let fetchedBoundless = await boundlessTask {
            boundlessModels = fetchedBoundless
        }

        await refreshVeniceBalance()
    }

    func resolveVeniceAuth() async throws -> VeniceAuth {
        let key = veniceAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !useVeniceWalletX402, !key.isEmpty {
            return .apiKey(key)
        }
        if let walletController, isSignedIn {
            let signer = try await walletController.makeVeniceWalletSigner()
            return .wallet(signer)
        }
        if !key.isEmpty {
            return .apiKey(key)
        }
        throw VeniceError.invalidCredentials
    }

    func refreshVeniceBalance() async {
        guard allowedConnections.allowsRemoteAI,
              let auth = try? await resolveVeniceAuth()
        else {
            veniceBalance = nil
            return
        }
        veniceBalance = try? await veniceClient.fetchBalance(auth: auth)
    }

    func topUpVeniceWithBaseUSDC(amount: BaseUSDC) async throws -> VeniceTopUpReceipt {
        guard let walletController else { throw RegentsWalletError.notConfigured }
        let signer = try await walletController.makeVeniceWalletSigner()
        let terms = try await veniceClient.fetchTopUpTerms()
        let receipt = try await veniceClient.topUpWithBaseUSDC(amount: amount, terms: terms, signer: signer)
        await refreshVeniceBalance()
        await refreshPortfolio()
        statusMessage = "Credited \(receipt.creditedUSD.formatted(.currency(code: "USD"))) to Venice via Base USDC x402."
        return receipt
    }

    // MARK: - Dual-Mode Chat, Cloak Provider Lock, & LM Studio Thread Actions

    func createNewThread(route: InferenceRoute? = nil, toolsEnabled: Bool = false) -> ChatThread {
        let fallbackRoute: InferenceRoute = allowedConnections.allowsRemoteAI
            ? (activeThread?.route ?? .onDeviceInkling(effort: .medium))
            : .onDeviceInkling(effort: .medium)
        let chosen = route ?? fallbackRoute
        let thread = ChatThread(
            title: "New Chat",
            route: chosen,
            toolsEnabled: toolsEnabled,
            systemPrompt: "",
            parameters: activeThread?.parameters ?? .balanced
        )
        threads.insert(thread, at: 0)
        selectedThreadID = thread.id
        persistThreads()
        return thread
    }

    func deleteThread(id: UUID) {
        drafts[id] = nil
        if pendingTurn?.proposed.sourceID == id { cancelPendingCloudReview() }
        threads.removeAll { $0.id == id }
        if threads.isEmpty {
            _ = createNewThread()
        } else if selectedThreadID == id {
            selectedThreadID = sortedThreads.first?.id
        }
        persistThreads()
    }

    func togglePinThread(id: UUID) {
        guard let idx = threads.firstIndex(where: { $0.id == id }) else { return }
        threads[idx].isPinned.toggle()
        persistThreads()
    }

    func requestRouteChange(_ newRoute: InferenceRoute, for threadID: UUID) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        if newRoute.privacyBoundary.leavesDevice && !allowedConnections.allowsRemoteAI {
            errorMessage = allowedConnections.refusalMessage(for: newRoute.shortProviderName)
            return
        }

        let current = threads[idx].route
        let crossesPrivacyBoundary = (current.shortProviderName != newRoute.shortProviderName)
            && (!threads[idx].messages.isEmpty || !threads[idx].systemPrompt.isEmpty)
            && newRoute.privacyBoundary.leavesDevice

        if crossesPrivacyBoundary {
            pendingProviderSwitch = PendingProviderSwitch(
                threadID: threadID,
                from: current,
                to: newRoute,
                priorMessageCount: threads[idx].messages.filter { $0.role == .user || $0.role == .assistant }.count
            )
            return
        }

        updateRoute(newRoute, for: threadID)
    }

    func confirmProviderSwitchNewThread(_ pending: PendingProviderSwitch) {
        pendingProviderSwitch = nil
        _ = createNewThread(route: pending.to, toolsEnabled: activeThread?.toolsEnabled ?? false)
    }

    func confirmProviderSwitchSendContext(_ pending: PendingProviderSwitch) {
        pendingProviderSwitch = nil
        updateRoute(pending.to, for: pending.threadID)
    }

    func cancelProviderSwitch() {
        pendingProviderSwitch = nil
    }

    func updateRoute(_ route: InferenceRoute, for threadID: UUID) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        if route.privacyBoundary.leavesDevice && !allowedConnections.allowsRemoteAI {
            errorMessage = allowedConnections.refusalMessage(for: route.shortProviderName)
            return
        }
        threads[idx].route = route
        threads[idx].updatedAt = Date()
        persistThreads()
    }

    func setToolsEnabled(_ enabled: Bool, for threadID: UUID) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        threads[idx].toolsEnabled = enabled
        threads[idx].updatedAt = Date()
        persistThreads()
        Task { await inklingEngine.clearKVCache() }
    }

    func updateThreadParameters(
        _ parameters: InferenceParameters,
        systemPrompt: String,
        effortOverride: ReasoningEffort?,
        for threadID: UUID
    ) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        let promptChanged = threads[idx].systemPrompt != systemPrompt
        threads[idx].parameters = parameters
        threads[idx].systemPrompt = systemPrompt
        if let effortOverride, case .onDeviceInkling = threads[idx].route {
            threads[idx].route = .onDeviceInkling(effort: effortOverride)
        }
        threads[idx].updatedAt = Date()
        persistThreads()
        if promptChanged {
            Task { await inklingEngine.clearKVCache() }
        }
    }

    /// Forks the conversation up to and including `messageID` into a fresh encrypted thread.
    func forkThread(atMessageID messageID: UUID, in threadID: UUID) {
        guard let source = threads.first(where: { $0.id == threadID }),
              let pos = source.messages.firstIndex(where: { $0.id == messageID })
        else { return }
        let forked = branch(of: source, messages: Array(source.messages[...pos]))
        threads.insert(forked, at: 0)
        selectedThreadID = forked.id
        persistThreads()
        statusMessage = "Forked chat at selected message."
    }

    private func branch(of source: ChatThread, messages: [ChatMessage]) -> ChatThread {
        var fork = ChatThread(
            title: "\(source.title) (Fork)",
            route: source.route,
            toolsEnabled: source.toolsEnabled,
            systemPrompt: source.systemPrompt,
            parameters: source.parameters,
            messages: messages
        )
        fork.cloakThreadID = source.cloakThreadID ?? source.id
        return fork
    }

    /// Cloak's "Try a cloud model…" linked continuation: takes the user's question from a local
    /// thread and opens a brand-new cloud thread ready to send (respecting Privacy Shield & review).
    func tryMessageInCloud(promptText: String, route: InferenceRoute) {
        guard allowedConnections.allowsRemoteAI else {
            errorMessage = allowedConnections.refusalMessage(for: route.shortProviderName)
            return
        }
        let fresh = createNewThread(route: route, toolsEnabled: false)
        sendUserMessage(promptText, attachments: [], in: fresh.id)
    }

    func regenerateAssistantMessage(messageID: UUID, in threadID: UUID) {
        guard let source = threads.first(where: { $0.id == threadID }),
              let pos = source.messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant })
        else { return }
        var thread = source
        let preceding = Array(source.messages[..<pos])
        // A stopped cloud turn may already have uploaded its prompt, even before a receipt arrives.
        let keepCloudTurn = source.route.privacyBoundary.leavesDevice || source.messages[pos].cloudReceipt != nil
        if pos + 1 < source.messages.count || keepCloudTurn {
            thread = branch(of: source, messages: preceding)
        } else {
            thread.messages = preceding
        }
        dispatch(ProposedTurn(thread: thread, sourceID: source.id, clearsDraft: false))
    }

    func editAndResendUserMessage(messageID: UUID, newText: String, in threadID: UUID) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let source = threads.first(where: { $0.id == threadID }),
              let pos = source.messages.firstIndex(where: { $0.id == messageID && $0.role == .user })
        else { return }
        var thread = pos + 1 < source.messages.count
            ? branch(of: source, messages: Array(source.messages[...pos]))
            : source
        thread.messages[pos].text = trimmed
        dispatch(ProposedTurn(thread: thread, sourceID: source.id, clearsDraft: false))
    }

    func stopStreaming() {
        stopStreaming(interruption: nil)
    }

    private func stopStreaming(interruption: ChatMessage.Interruption?) {
        streamingTask?.cancel()
        streamingTask = nil
        if let t = threads.firstIndex(where: { $0.id == streamingThreadID }) {
            if let m = threads[t].messages.firstIndex(where: { $0.id == streamingMessageID }) {
                restoreCloudAliases(threadIndex: t, messageIndex: m)
                threads[t].messages[m].wasStopped = true
                threads[t].messages[m].interruption = interruption
            } else if streamingMessageID == nil {
                // Stop can arrive before the generation task creates its first reply.
                var reply = ChatMessage(role: .assistant, text: "")
                reply.wasStopped = true
                reply.interruption = interruption
                threads[t].messages.append(reply)
            }
            persistThreads()
        }
        streamingMessageID = nil
        streamingThreadID = nil
        streamingRedaction = nil
    }

    func sendUserMessage(_ text: String, attachments: [LocalAttachment] = [], in threadID: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty),
              var thread = threads.first(where: { $0.id == threadID })
        else { return }
        if thread.route.privacyBoundary.leavesDevice && !attachments.isEmpty {
            errorMessage = "Attachments stay on this device. Remove them or choose Inkling to send."
            return
        }
        thread.messages.append(ChatMessage(role: .user, text: trimmed, attachments: attachments))
        if thread.title == "New Chat" {
            thread.title = String((trimmed.isEmpty ? attachments.first?.name ?? "Attachment" : trimmed).prefix(42))
        }
        dispatch(ProposedTurn(thread: thread, sourceID: threadID, clearsDraft: true))
    }

    private func dispatch(_ turn: ProposedTurn) {
        let thread = turn.thread
        var prepared: PreparedCloudRequest?
        if thread.route.privacyBoundary.leavesDevice {
            guard allowedConnections.allowsRemoteAI else {
                errorMessage = allowedConnections.refusalMessage(for: thread.route.shortProviderName)
                return
            }
            do {
                prepared = try prepareCloudRequest(for: thread)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            if reviewBeforeCloudSend, let source = threads.first(where: { $0.id == turn.sourceID }) {
                pendingTurn = (turn, source)
                pendingCloudReview = prepared
                return
            }
        }
        commit(turn, cloudPrepared: prepared)
    }

    private func commit(_ turn: ProposedTurn, cloudPrepared: PreparedCloudRequest?) {
        guard let idx = threads.firstIndex(where: { $0.id == turn.sourceID }) else { return }
        if cloudPrepared != nil && !allowedConnections.allowsRemoteAI {
            errorMessage = allowedConnections.refusalMessage(for: turn.thread.route.shortProviderName)
            return
        }
        stopStreaming()
        var thread = turn.thread
        thread.updatedAt = Date()
        if thread.id == turn.sourceID {
            threads[idx].messages = thread.messages
            threads[idx].updatedAt = thread.updatedAt
            if threads[idx].title == "New Chat" { threads[idx].title = thread.title }
        } else {
            threads.insert(thread, at: 0)
            selectedThreadID = thread.id
        }
        if turn.clearsDraft {
            drafts[turn.sourceID]?.text = ""
            drafts[turn.sourceID]?.attachments = []
        }
        persistThreads()
        if allowsLiveActions {
            startAssistantStreaming(threadID: thread.id, cloudPrepared: cloudPrepared)
        }
    }

    func approvePendingCloudReview() {
        guard let prepared = pendingCloudReview, let pending = pendingTurn else { return }
        cancelPendingCloudReview()
        guard let current = threads.first(where: { $0.id == pending.source.id }),
              current.messages == pending.source.messages,
              current.route == pending.source.route,
              current.toolsEnabled == pending.source.toolsEnabled,
              current.systemPrompt == pending.source.systemPrompt,
              current.parameters == pending.source.parameters else {
            errorMessage = "This conversation changed during review. Review your message again before sending."
            return
        }
        commit(pending.proposed, cloudPrepared: prepared)
    }

    func cancelPendingCloudReview() {
        pendingCloudReview = nil
        pendingTurn = nil
    }

    private func prepareCloudRequest(for thread: ChatThread) throws -> PreparedCloudRequest {
        var redaction = RedactionMap()
        var totalReplacements = 0
        var wireMessages: [CloudWireMessage] = []

        func append(_ text: String, role: String) throws {
            var content = text
            if privacyShieldPolicy.blockSecrets {
                let findings = SecretTripwire.scan(content)
                if !findings.isEmpty { throw PrivacyShieldError.secretBlocked(findings) }
            }
            if privacyShieldPolicy.maskEntities {
                let (masked, count) = redaction.mask(content, privateTerms: privacyShieldPolicy.privateTerms)
                content = masked
                totalReplacements += count
            }
            wireMessages.append(CloudWireMessage(index: wireMessages.count, role: role, content: content))
        }

        let system = buildSystemPrompt(for: thread, includeLocalMemory: false)
        if !system.isEmpty { try append(system, role: "system") }
        let turns = thread.messages.filter { $0.role == .user || $0.role == .assistant }
        for (index, msg) in turns.enumerated() {
            // Older builds saved canceled cloud drafts as consecutive user messages.
            // Only the current user turn and user turns with a following reply have send consent.
            if msg.role == .user, index + 1 < turns.count, turns[index + 1].role == .user { continue }
            if msg.wasStopped && msg.text.isEmpty { continue }
            try append(msg.text, role: msg.role.rawValue)
        }

        let outgoingText = wireMessages.last(where: { $0.role == "user" })?.content ?? ""
        let priorTurns = max(0, wireMessages.filter { $0.role == "user" || $0.role == "assistant" }.count - 1)
        return PreparedCloudRequest(
            threadID: thread.id,
            route: thread.route,
            wireMessages: wireMessages,
            outgoingText: outgoingText,
            redactionMap: redaction,
            replacementCount: totalReplacements,
            priorTurnCount: priorTurns
        )
    }

    private func buildSystemPrompt(for thread: ChatThread, includeLocalMemory: Bool) -> String {
        var parts: [String] = []
        let custom = thread.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { parts.append(custom) }
        if thread.toolsEnabled {
            parts.append(RegentsToolSpec.assistantSystemPrompt)
        }
        // Cloak Local Access boundary: USER.md / MEMORY.md ONLY ever enter local on-device mode.
        if includeLocalMemory, let memBlock = localMemory.localPromptBlock {
            parts.append(memBlock)
        }
        return parts.joined(separator: "\n\n")
    }

    private func startAssistantStreaming(threadID: UUID, cloudPrepared: PreparedCloudRequest?) {
        let requestedAt = ProcessInfo.processInfo.systemUptime
        streamingThreadID = threadID
        streamingTask = Task { [weak self] in
            guard let self else { return }
            await self.runAssistantLoop(threadID: threadID, initialCloudPrepared: cloudPrepared, maxToolRounds: 3, requestedAt: requestedAt)
            guard !Task.isCancelled else { return }
            self.streamingMessageID = nil
            self.streamingThreadID = nil
            self.streamingRedaction = nil
            self.streamingTask = nil
        }
    }

    private func runAssistantLoop(
        threadID: UUID,
        initialCloudPrepared: PreparedCloudRequest?,
        maxToolRounds: Int,
        requestedAt: TimeInterval
    ) async {
        var cloudPrepared = initialCloudPrepared

        for round in 0 ..< maxToolRounds {
            guard !Task.isCancelled,
                  let idx = threads.firstIndex(where: { $0.id == threadID })
            else { return }

            let thread = threads[idx]
            let isCloud = thread.route.privacyBoundary.leavesDevice
            let tools = thread.toolsEnabled ? RegentsToolSpec.assistantCatalog : []

            let promptMessages: [ChatMessage]
            let preparedRequest: PreparedCloudRequest?

            if isCloud {
                let prepared: PreparedCloudRequest
                if round == 0, let initial = cloudPrepared {
                    prepared = initial
                    cloudPrepared = nil
                } else {
                    do {
                        prepared = try prepareCloudRequest(for: thread)
                    } catch {
                        errorMessage = error.localizedDescription
                        return
                    }
                }
                streamingRedaction = prepared.redactionMap
                preparedRequest = prepared
                promptMessages = prepared.wireMessages.map { wire in
                    ChatMessage(role: ChatRole(rawValue: wire.role) ?? .user, text: wire.content)
                }
            } else {
                preparedRequest = nil
                var msgs = thread.messages.filter { !$0.wasStopped || !$0.text.isEmpty }
                let sys = buildSystemPrompt(for: thread, includeLocalMemory: true)
                if !sys.isEmpty {
                    msgs.insert(ChatMessage(role: .system, text: sys), at: 0)
                }
                promptMessages = msgs
            }

            let assistantID = UUID()
            streamingMessageID = assistantID
            var reply = ChatMessage(id: assistantID, role: .assistant, text: "")
            reply.answerModel = thread.route.displayTitle
            threads[idx].messages.append(reply)

            var emittedToolCalls: [ChatToolCall] = []

            do {
                let stream = try await makeInferenceStream(
                    threadID: threadID,
                    messageID: assistantID,
                    route: thread.route,
                    messages: promptMessages,
                    tools: tools,
                    parameters: thread.parameters,
                    onRequestSent: { [weak self] in
                        if let preparedRequest {
                            await self?.recordSentRequest(preparedRequest, messageID: assistantID)
                        }
                    }
                )

                var pendingThinking = ""
                var pendingText = ""
                var lastFlushUptime: TimeInterval = 0
                let flushInterval: TimeInterval = 1.0 / 60.0

                func flushBufferedDeltas(force: Bool) {
                    guard !pendingThinking.isEmpty || !pendingText.isEmpty else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    guard force || (now - lastFlushUptime) >= flushInterval else { return }
                    guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
                          let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID })
                    else {
                        pendingThinking.removeAll(keepingCapacity: true)
                        pendingText.removeAll(keepingCapacity: true)
                        return
                    }
                    if !pendingThinking.isEmpty {
                        let existing = threads[tIdx].messages[mIdx].thinking ?? ""
                        threads[tIdx].messages[mIdx].thinking = existing + pendingThinking
                        pendingThinking.removeAll(keepingCapacity: true)
                    }
                    if !pendingText.isEmpty {
                        threads[tIdx].messages[mIdx].text += pendingText
                        pendingText.removeAll(keepingCapacity: true)
                    }
                    lastFlushUptime = now
                }

                for try await event in stream {
                    try Task.checkCancellation()
                    guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
                          let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID })
                    else { break }

                    switch event {
                    case .thinking(let chunk):
                        pendingThinking += chunk
                        flushBufferedDeltas(force: false)
                    case .text(let chunk):
                        let isFirstVisible = !isCloud
                            && threads[tIdx].messages[mIdx].metrics?.timeToFirstVisibleAnswerSeconds == nil
                            && !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if isFirstVisible {
                            var metrics = GenerationMetrics()
                            metrics.timeToFirstVisibleAnswerSeconds = ProcessInfo.processInfo.systemUptime - requestedAt
                            threads[tIdx].messages[mIdx].metrics = metrics
                        }
                        pendingText += chunk
                        flushBufferedDeltas(force: isFirstVisible)
                    case .toolCall(let call):
                        flushBufferedDeltas(force: true)
                        emittedToolCalls.append(call)
                        threads[tIdx].messages[mIdx].toolCalls.append(call)
                    case .completed(var metrics):
                        flushBufferedDeltas(force: true)
                        metrics.timeToFirstVisibleAnswerSeconds = threads[tIdx].messages[mIdx].metrics?.timeToFirstVisibleAnswerSeconds
                        threads[tIdx].messages[mIdx].metrics = metrics
                    }
                }
                flushBufferedDeltas(force: true)

                try Task.checkCancellation()
                // Restore any shielded aliases cleanly in the final cloud reply on-device.
                if isCloud,
                   let tIdx = threads.firstIndex(where: { $0.id == threadID }),
                   let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID })
                {
                    restoreCloudAliases(threadIndex: tIdx, messageIndex: mIdx)
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                if let tIdx = threads.firstIndex(where: { $0.id == threadID }),
                   let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == assistantID })
                {
                    restoreCloudAliases(threadIndex: tIdx, messageIndex: mIdx)
                    if threads[tIdx].messages[mIdx].text.isEmpty {
                        threads[tIdx].messages[mIdx].text = "Unable to complete response: \(error.localizedDescription)"
                    }
                }
                errorMessage = error.localizedDescription
                persistThreads()
                return
            }

            persistThreads()

            guard thread.toolsEnabled, !emittedToolCalls.isEmpty else {
                return
            }

            let toolContext = RegentsToolContext(
                walletAddress: session?.smartAccountAddress?.rawValue,
                usdcBalance: primaryHoldings?.usdcBalance,
                ethBalance: primaryHoldings?.ethBalance,
                agents: agents,
                paymentRequests: paymentRequests
            )

            var needsHumanApproval = false
            for call in emittedToolCalls {
                let result = RegentsToolExecutor.execute(call, context: toolContext)
                if result.walletApproval != nil {
                    needsHumanApproval = true
                }
                if let tIdx = threads.firstIndex(where: { $0.id == threadID }) {
                    threads[tIdx].messages.append(ChatMessage(
                        role: .tool,
                        text: result.outputJSON,
                        toolName: call.name,
                        toolCalls: [call],
                        walletApproval: result.walletApproval
                    ))
                    threads[tIdx].updatedAt = Date()
                }
            }
            persistThreads()

            if needsHumanApproval {
                return
            }
        }
    }

    private func restoreCloudAliases(threadIndex: Int, messageIndex: Int) {
        guard let mapping = streamingRedaction else { return }
        let result = mapping.restore(threads[threadIndex].messages[messageIndex].text)
        threads[threadIndex].messages[messageIndex].text = result.restored
        threads[threadIndex].messages[messageIndex].cloudReceipt?.restoredPlaceholderCount = result.restoredCount
    }

    private func recordSentRequest(_ request: PreparedCloudRequest, messageID: UUID) {
        guard let threadIndex = threads.firstIndex(where: { $0.id == request.threadID }),
              let messageIndex = threads[threadIndex].messages.firstIndex(where: { $0.id == messageID })
        else { return }
        threads[threadIndex].messages[messageIndex].cloudReceipt = SentCloudReceipt(from: request)
        persistThreads()
    }

    private func makeInferenceStream(
        threadID: UUID,
        messageID: UUID,
        route: InferenceRoute,
        messages: [ChatMessage],
        tools: [RegentsToolSpec],
        parameters: InferenceParameters,
        onRequestSent: @escaping @Sendable () async -> Void
    ) async throws -> AsyncThrowingStream<StreamEvent, any Error> {
        switch route {
        case .onDeviceInkling(let effort):
            let modelDir = modelManager.storage.modelDirectory
            #if compiler(>=6.4) && canImport(FoundationModels)
            if #available(iOS 27.0, *), tools.isEmpty {
                let provider = InklingLanguageModel(engine: inklingEngine, modelDirectory: modelDir,
                                                    threadID: threadID, effort: effort, parameters: parameters)
                if let stream = provider.chatStream(messages: messages, generationID: messageID) { return stream }
            }
            #endif
            return inklingEngine.streamChat(
                threadID: threadID,
                generationID: messageID,
                messages: messages,
                effort: effort,
                tools: tools,
                modelDirectory: modelDir,
                parameters: parameters
            )

        case .cloakMac(let modelName):
            let prompt = messages.last(where: { $0.role == .user })?.effectivePromptText ?? ""
            let priorMessages = messages.dropLast().compactMap { msg -> CloakChatHistoryEntry? in
                guard let role = CloakTranscript.Role(rawValue: msg.role.rawValue) else { return nil }
                let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return CloakChatHistoryEntry(role: role, text: trimmed)
            }
            let turnRequest = CloakChatTurnRequest(
                turnID: messageID,
                threadID: threads.first(where: { $0.id == threadID })?.cloakThreadID ?? threadID,
                prompt: prompt,
                history: priorMessages,
                model: modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : modelName,
                maxTokens: parameters.maxTokens
            )
            await onRequestSent()
            return cloakCompanion.streamChatTurn(turnRequest)

        case .venice(let modelID, _, _):
            guard allowedConnections.allowsRemoteAI else {
                throw RegentsAPIError.transport(allowedConnections.refusalMessage(for: "Venice"))
            }
            let auth = try await resolveVeniceAuth()
            try Task.checkCancellation()
            return veniceClient.streamChat(
                modelID: modelID,
                messages: messages,
                tools: tools,
                auth: auth,
                parameters: parameters,
                onRequestSent: onRequestSent
            )

        case .boundless(let modelID, _):
            guard allowedConnections.allowsRemoteAI else {
                throw RegentsAPIError.transport(allowedConnections.refusalMessage(for: "Boundless"))
            }
            let rawURL = boundlessGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = boundlessGatewayKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let endpoint = URL(string: rawURL), !key.isEmpty else {
                throw BoundlessError.notConfigured
            }
            return boundlessClient.streamChat(
                modelID: modelID,
                messages: messages,
                tools: tools,
                auth: .bearerGateway(endpointURL: endpoint, apiKey: key),
                parameters: parameters,
                onRequestSent: onRequestSent
            )
        }
    }

    // MARK: - Human Approval Card Actions (Chat Tool Drafts)

    func approveWalletDraft(threadID: UUID, messageID: UUID) async {
        guard let thread = threads.first(where: { $0.id == threadID }),
              let approval = thread.messages.first(where: { $0.id == messageID })?.walletApproval,
              approval.state == .awaitingUser
        else { return }

        guard let recipient = EVMAddress(approval.recipientAddress),
              let amount = BaseUSDC.parse(approval.amountUSDC)
        else {
            errorMessage = "Draft transfer parameters are invalid."
            return
        }

        pendingChatWalletApprovals += 1
        defer { pendingChatWalletApprovals -= 1 }
        do {
            let result = try await sendBaseUSDC(to: recipient, amount: amount)
            guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
                  let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == messageID }),
                  threads[tIdx].messages[mIdx].walletApproval?.id == approval.id
            else { return }
            threads[tIdx].messages[mIdx].walletApproval?.state = .signed
            threads[tIdx].messages[mIdx].walletApproval?.txHash = result.transactionHash ?? result.userOperationHash
            persistThreads()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissWalletDraft(threadID: UUID, messageID: UUID) {
        guard let tIdx = threads.firstIndex(where: { $0.id == threadID }),
              let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == messageID })
        else { return }
        threads[tIdx].messages[mIdx].walletApproval?.state = .dismissed
        persistThreads()
    }

    func queueCloak(_ snapshot: CloakTranscript, from id: UUID, to peer: UUID) throws {
        guard let store = chatStore, let index = threads.firstIndex(where: { $0.id == id }),
              threads[index].pendingCloakTransfer == nil, cloakPeer.connection?.id == peer,
              cloakPeer.connection?.confirmed == true else {
            throw CloakPeerError("Reopen the chat and review the current desktop before sending.")
        }
        try snapshot.validate()
        let original = threads[index]
        threads[index].pendingCloakPeer = peer
        threads[index].pendingCloakTransfer = snapshot
        do { try saveCurrentHistory(in: store) } catch { threads[index] = original; throw error }
    }

    func removeQueuedCloak(_ id: UUID) throws {
        guard let store = chatStore, let index = threads.firstIndex(where: { $0.id == id }) else { return }
        let original = threads[index]
        threads[index].pendingCloakTransfer = nil
        threads[index].pendingCloakPeer = nil
        do { try saveCurrentHistory(in: store) } catch { threads[index] = original; throw error }
    }

    func syncCloak() async {
        guard !exchangingCloak, let peer = cloakPeer.connection?.id else { return }
        exchangingCloak = true
        defer { exchangingCloak = false }
        do {
            try await cloakPeer.refresh()
            guard cloakPeer.connection?.id == peer, cloakPeer.connection?.confirmed == true else { return }
            for thread in threads where thread.pendingCloakPeer == peer {
                guard let snapshot = thread.pendingCloakTransfer else { continue }
                try await cloakPeer.send(snapshot, to: peer)
                if threads.first(where: { $0.id == thread.id })?.pendingCloakTransfer?.id == snapshot.id {
                    try removeQueuedCloak(thread.id)
                    lastCloakDelivery = "Sent “\(snapshot.title)” to \(cloakPeer.connection?.name ?? "Cloak")."
                }
            }
            cloakPeer.notice = nil
        } catch { cloakPeer.notice = error.localizedDescription }
    }

    func openCloak(_ snapshot: CloakTranscript, from peer: UUID) async throws {
        guard let store = chatStore, cloakPeer.connection?.confirmed == true, cloakPeer.connection?.id == peer,
              cloakPeer.incoming.contains(snapshot) else { throw CloakPeerError("Refresh to review this chat again.") }
        try snapshot.validate()
        let existing = threads.first { $0.cloakReceivedTransferID == snapshot.id && $0.cloakReceivedPeer == peer }
        var thread = existing ?? snapshot.localThread()
        thread.cloakReceivedPeer = peer
        if existing == nil {
            threads.insert(thread, at: 0)
            do { try saveCurrentHistory(in: store) } catch { threads.removeAll { $0.id == thread.id }; throw error }
        }
        selectedThreadID = thread.id
        do { try await cloakPeer.acknowledge(snapshot.id) }
        catch { cloakPeer.notice = "Saved on iPhone. Reopen the delivery to confirm receipt with Cloak." }
    }

    func importCloakCompanionThread(_ thread: ChatThread) {
        if let existing = threads.first(where: {
            $0.cloakReceivedTransferID != nil && $0.cloakReceivedTransferID == thread.cloakReceivedTransferID
        }) {
            selectedThreadID = existing.id
            return
        }
        threads.insert(thread, at: 0)
        selectedThreadID = thread.id
        persistThreads()
    }

    func answerCloakQuestion(_ thread: ChatThread) {
        guard !isStreaming, let current = threads.first(where: { $0.id == thread.id }),
              current.cloakReceivedTransferID != nil, current.messages.last?.role == .user,
              case .onDeviceInkling = current.route else { return }
        dispatch(ProposedTurn(thread: current, sourceID: current.id, clearsDraft: false))
    }

    private func snapshotThreadsForPersistence() -> [ChatThread] {
        threads.map { thread in
            var saved = thread
            if let text = drafts[thread.id]?.text { saved.draftText = text.isEmpty ? nil : text }
            return saved
        }
    }

    private func saveCurrentHistory(in store: EncryptedChatStore) throws {
        let snapshot = snapshotThreadsForPersistence()
        try store.save(snapshot)
        draftSaveTask?.cancel()
        draftSaveTask = nil
        rememberSavedHistory(at: store.fileURL)
        hasUnsavedHistoryChanges = false
    }

    private func persistThreads() {
        guard let chatStore else { return }
        let snapshot = snapshotThreadsForPersistence()
        draftSaveTask?.cancel()
        draftSaveTask = nil
        rememberSavedHistory(at: chatStore.fileURL)
        hasUnsavedHistoryChanges = false
        let actor = persistenceActor
        let logger = Self.logger
        let handleFailure: @Sendable (Error) -> Void = { [weak self] error in
            logger.error("Failed to persist encrypted chat store: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor [weak self] in
                self?.hasUnsavedHistoryChanges = true
            }
        }
        Task {
            await actor.enqueue(store: chatStore, snapshot: snapshot, onFailure: handleFailure)
        }
    }
}

#if DEBUG
extension AppModel {
    private func preparePreview(_ mode: UIPreviewMode) {
        var thread = ChatThread()
        if mode == .chatPopulated {
            thread.title = "A private Swift workspace"
            thread.messages = [
                ChatMessage(role: .user, text: "Where does this conversation run?"),
                ChatMessage(role: .assistant, text: "On this iPhone. Inkling reads the prompt and generates its answer locally."),
                ChatMessage(role: .user, text: "Show me a tiny Swift actor for keeping count."),
                ChatMessage(
                    role: .assistant,
                    text: """
                    ## A counter with isolated state
                    Each call increments the count once, even when several tasks call it at the same time.

                    ```swift
                    actor Counter {
                        private var count = 0

                        func next() -> Int {
                            count += 1
                            return count
                        }
                    }
                    ```
                    """,
                    thinking: "The increment has no suspension point, so the actor can finish it in a single turn.",
                    metrics: GenerationMetrics(tokensPerSecond: 24.8, generatedTokens: 103)
                )
            ]
        }
        threads = [thread]
        selectedThreadID = thread.id

        modelInstallState = .installed(totalBytes: 9_450_000_000, fileCount: 72)
        engineSnapshot.phase = .ready
        engineSnapshot.footprintCurrentGB = 4.28
        engineSnapshot.footprintPeakGB = 4.85
        engineSnapshot.physicalMemoryGB = 8
        engineSnapshot.thermalLabel = "Nominal"
        engineSnapshot.kvCacheTokens = 1_024
        engineSnapshot.coldExpertHitRate = 0.91
        engineSnapshot.lastTokensPerSecond = 24.6

        veniceModels = [
            VeniceModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", tier: .private, offline: false,
                        remapped: false, contextTokens: 131_072, inputUSDPerMillion: 1, outputUSDPerMillion: 3),
            VeniceModel(id: "qwen3-tee", name: "Qwen 3", tier: .tee, offline: false,
                        remapped: false, contextTokens: 32_768, inputUSDPerMillion: 1, outputUSDPerMillion: 2)
        ]
        boundlessModels = [
            BoundlessModel(id: "meta/Llama-3.3-70B", ownedBy: "Meta", inputUSDPerMillion: 1, outputUSDPerMillion: 3)
        ]

        switch mode {
        case .wallet, .agents, .requests:
            selectedTab = AppTab(rawValue: mode.rawValue) ?? .wallet
            prepareAccountPreview()
        case .requestDetail:
            selectedTab = .requests
            prepareAccountPreview()
            deepLinkedPaymentRequestID = paymentRequests.first?.id
        case .writingTraining, .writingTrainingOutsideUS:
            selectedTab = .agents
            prepareAccountPreview()
        case .settings:
            prepareAccountPreview()
            localMemory = .init(userProfile: "Use Swift for code examples.", memoryNotes: "Prefer short explanations.")
            pendingPreviewSheet = mode
        case .controlDeck:
            let sampleRates: [Double] = [18.4, 21.2, 22.8, 24.1, 25.4, 23.9, 26.2, 27.1, 25.8, 24.9, 26.7, 28.0, 27.3, 25.6, 24.8, 24.6]
            let now = Date()
            telemetryHistory = sampleRates.enumerated().map { idx, rate in
                RuntimeTelemetryPoint(
                    timestamp: now.addingTimeInterval(Double(idx - sampleRates.count) * 1.5),
                    tokensPerSecond: rate,
                    footprintGB: 3.1 + Double(idx % 4) * 0.08
                )
            }
            pendingPreviewSheet = mode
        case .inspector, .modelPicker, .signin, .extensionsShowcase, .commandPalette,
             .v3UniversalQR, .v3ExpressFunding, .v3Shortfall, .v3SpendPolicy,
             .v3UnifiedActivity, .v3QRSignIn, .v3CloakApproval, .v3VaultGuardian:
            prepareAccountPreview()
            pendingPreviewSheet = mode
        case .appLock:
            prepareAccountPreview()
            requireBiometricAppLock = true
            isAppLocked = true
        case .chatEmpty, .chatPopulated:
            preparePreviewCloakCompanion()
            break
        }
    }

    func presentInitialPreviewSheet() {
        guard let mode = pendingPreviewSheet else { return }
        pendingPreviewSheet = nil
        switch mode {
        case .controlDeck: showingControlDeckSheet = true
        case .inspector: showingInspector = true
        case .modelPicker: showingModelPicker = true
        case .settings: showingSettingsSheet = true
        case .signin: showingSignInSheet = true
        case .extensionsShowcase: showingExtensionsShowcase = true
        case .commandPalette: showingCommandPalette = true
        case .v3UniversalQR: showingUniversalQRScanner = true
        case .v3ExpressFunding: showingExpressFundingSheet = true
        case .v3Shortfall:
            previewShortfallContext = RegentFundingShortfallContext.veniceTopUp(
                requiredAmount: BaseUSDC(microUnits: 25_000_000),
                signerBalance: BaseUSDC(microUnits: 4_500_000),
                smartAccountBalance: BaseUSDC(microUnits: 1_248_500_000),
                signerAddress: session?.ownerEOAAddress,
                smartAccountAddress: session?.smartAccountAddress
            )
        case .v3SpendPolicy:
            previewSpendPolicy = spendPolicies.first
        case .v3UnifiedActivity: showingUnifiedActivitySheet = true
        case .v3QRSignIn:
            pendingQRSignInChallenge = RegentQRSignInChallenge(
                challengeId: "qr_regents_9f8e7d6c5b4a",
                target: .regentsWeb,
                origin: "regents.sh",
                deviceName: "Safari on Mac Studio",
                locationHint: "San Francisco, CA",
                expiresAt: RegentsTimestamp.format(Date().addingTimeInterval(240)),
                status: .pending
            )
        case .v3CloakApproval:
            pendingCloakApproval = cloakCompanion.pendingApprovals.first
        case .v3VaultGuardian: showingVaultGuardianSheet = true
        case .chatEmpty, .chatPopulated, .wallet, .agents, .requests, .requestDetail, .writingTraining, .writingTrainingOutsideUS, .appLock: break
        }
    }

    private func preparePreviewCloakCompanion() {
        let now = Date()
        let summary = CloakLocalWalletsSummary(
            generatedAt: RegentsTimestamp.format(now),
            deviceName: "Sean’s Mac Studio",
            securityProfile: .privateCloud,
            totalSpendableMicroUSD: 68_400_000,
            formattedTotalUSD: "$68.40",
            isLowBalance: false,
            boundless: CloakBoundlessWalletSummary(
                status: .ready,
                depositAddress: "0xB001000000000000000000000000000000001234",
                walletBalanceMicroUSD: 14_200_000,
                activeDepositMicroUSD: 5_000_000,
                totalMicroUSD: 19_200_000,
                canRefill: true
            ),
            surplus: CloakSurplusWalletSummary(
                status: .ready,
                depositAddress: "0x5002000000000000000000000000000000005678",
                walletBalanceMicroUSD: 28_500_000,
                apiCreditMicroUSD: 0,
                totalMicroUSD: 28_500_000,
                canRefill: true
            ),
            venice: CloakVeniceWalletSummary(
                status: .ready,
                depositAddress: "0x7003000000000000000000000000000000009ABC",
                walletBalanceMicroUSD: 8_200_000,
                usdCreditMicroUSD: 12_500_000,
                diemCreditMicroUSD: 0,
                totalMicroUSD: 20_700_000,
                canRefill: true
            ),
            arc: CloakArcWalletSummary(
                status: .idle,
                depositAddress: "0xA00400000000000000000000000000000000DEF0",
                erc20BalanceMicroUSD: 0,
                gatewayBalanceMicroUSD: 0,
                totalMicroUSD: 0,
                pendingCCTPBurns: 0,
                bridgeAvailable: true,
                canRefill: true
            ),
            shielded: CloakShieldedWalletSummary(
                status: .ready,
                torPosture: .connected,
                noteCount: 3,
                shieldedBalanceText: "0.42 ETH",
                isAvailable: true
            )
        )
        let approval = CloakRemoteApprovalRequest(
            id: UUID(uuidString: "A1100000-0000-0000-0000-000000000001") ?? UUID(),
            kind: .arcBridge,
            title: "Arc Bridge to Base",
            summary: "Bridge 150.00 USDC from Cloak Mac’s Arc Gateway wallet to your Base Smart Account.",
            amountMicroUSD: 150_000_000,
            formattedAmount: "$150.00 USDC",
            sourceRail: "arc",
            destinationRail: "base",
            destinationAddress: "0x71C9000000000000000000000000000000004F2A",
            reason: "Exceeds $50 Mac auto-approve limit",
            deviceName: "Sean’s Mac Studio",
            status: .pending,
            createdAt: RegentsTimestamp.format(now.addingTimeInterval(-30)),
            expiresAt: RegentsTimestamp.format(now.addingTimeInterval(270)),
            challengeNonce: "preview-nonce-9f8e7d6c5b4a"
        )
        cloakCompanion.seedPreviewCompanion(summary: summary, approvals: [approval])
    }

    private func prepareAccountPreview() {
        let address = "0x71C9000000000000000000000000000000004F2A"
        session = SignedInWalletSession(privyUserID: "showcase", linkedEmail: "sean@regents.sh", linkedPhone: nil,
                                        smartAccountAddress: EVMAddress(address),
                                        ownerEOAAddress: EVMAddress("0xB453000000000000000000000000000000001Ac0"))
        portfolio = BasePortfolio(chainId: 8453, blockNumber: 40_000_000, wallets: [
            BaseWalletHoldings(walletAddress: address, ethBalance: "0.0420", usdcBalance: "1248.50"),
            BaseWalletHoldings(walletAddress: "0xB453000000000000000000000000000000001Ac0", ethBalance: "0.0080", usdcBalance: "4.50")
        ])
        let now = Date()
        accountSummary = RegentsAccountSummary(
            handle: "sean",
            displayName: "Sean",
            privyUserId: "did:privy:showcase",
            keyfleetKey: KeyfleetKeyBadge(id: "kf_01", label: "Keyfleet #042", verified: true, fingerprint: "0x9a8b7c6d5e4f3a2b"),
            primarySmartAccount: address,
            linkedWallets: [
                RegentsLinkedWallet(address: address, label: "Base Smart Account", kind: .smartAccount, chainId: 8453, isPrimary: true),
                RegentsLinkedWallet(address: "0xB453000000000000000000000000000000001Ac0", label: "Venice Signer", kind: .embedded, chainId: 8453),
                RegentsLinkedWallet(address: "0x5002000000000000000000000000000000005678", label: "Cloak Mac Surplus", kind: .hardware, chainId: 8453)
            ],
            pairedDevices: [
                RegentsPairedDevice(id: "dev_mac", name: "Sean’s Mac Studio", kind: .cloakMac, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-120)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 7))),
                RegentsPairedDevice(id: "dev_web", name: "regents.sh · Safari", kind: .web, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-900)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 2)))
            ],
            source: .regentsBridge
        )
        func agent(_ id: String, _ name: String, _ kind: AgentKind, _ balance: String) -> MobileAgent {
            MobileAgent(id: id, name: name, kind: kind, walletAddress: "0x" + String(repeating: id, count: 40),
                        trust: .paired, addedAt: now.addingTimeInterval(-86_400).ISO8601Format(), usdcBalance: balance)
        }
        let treasury = agent("1", "Treasury Sentinel", .hermes, "420.00")
        let research = agent("2", "Research Scout", .muse, "85.50")
        let keeper = agent("3", "Onchain Keeper", .other, "150.00")
        agents = [treasury, research, keeper]
        spendPolicies = [
            RegentSpendPolicy(
                subjectId: treasury.id,
                subjectName: treasury.name,
                subjectKind: .agent,
                dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 25_000_000),
                faceIDThresholdUSDC: BaseUSDC(microUnits: 10_000_000),
                spentTodayUSDC: BaseUSDC(microUnits: 7_500_000),
                isPaused: false
            ),
            RegentSpendPolicy(
                subjectId: research.id,
                subjectName: research.name,
                subjectKind: .agent,
                dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 5_000_000),
                faceIDThresholdUSDC: BaseUSDC(microUnits: 5_000_000),
                spentTodayUSDC: BaseUSDC(microUnits: 1_250_000),
                isPaused: false
            )
        ]
        unifiedActivity = [
            UnifiedActivityItem(
                id: "act_1",
                kind: .onramp,
                title: "Coinbase Deposit",
                subtitle: "Apple Pay Guest Checkout",
                status: .complete,
                direction: .in,
                amountUSDC: "250.00",
                amountMicroUSDC: 250_000_000,
                counterparty: "Coinbase",
                txHash: "0x1111111111111111111111111111111111111111111111111111111111111111",
                baseScanUrl: "https://basescan.org/tx/0x1111111111111111111111111111111111111111111111111111111111111111",
                timestamp: RegentsTimestamp.format(now.addingTimeInterval(-1_800))
            ),
            UnifiedActivityItem(
                id: "act_2",
                kind: .paymentRequest,
                title: "Treasury Sentinel",
                subtitle: "Compute refill — Venice TEE batch",
                status: .complete,
                direction: .out,
                amountUSDC: "45.00",
                amountMicroUSDC: 45_000_000,
                counterparty: "0x1111…1111",
                txHash: "0x2222222222222222222222222222222222222222222222222222222222222222",
                baseScanUrl: "https://basescan.org/tx/0x2222222222222222222222222222222222222222222222222222222222222222",
                timestamp: RegentsTimestamp.format(now.addingTimeInterval(-7_200))
            ),
            UnifiedActivityItem(
                id: "act_3",
                kind: .refill,
                title: "Cloak Surplus Refill",
                subtitle: "Sean’s Mac Studio · Base USDC",
                status: .complete,
                direction: .out,
                amountUSDC: "25.00",
                amountMicroUSDC: 25_000_000,
                counterparty: "0x5002…5678",
                txHash: "0x3333333333333333333333333333333333333333333333333333333333333333",
                baseScanUrl: "https://basescan.org/tx/0x3333333333333333333333333333333333333333333333333333333333333333",
                timestamp: RegentsTimestamp.format(now.addingTimeInterval(-28_800))
            ),
            UnifiedActivityItem(
                id: "act_4",
                kind: .refill,
                title: "Venice x402 Credit",
                subtitle: "Private TEE inference balance",
                status: .pending,
                direction: .out,
                amountUSDC: "10.00",
                amountMicroUSDC: 10_000_000,
                counterparty: "Venice AI",
                timestamp: RegentsTimestamp.format(now.addingTimeInterval(-86_400))
            )
        ]
        preparePreviewCloakCompanion()
        func request(_ sender: MobileAgent, dollars: Int, note: String, status: PaymentRequestStatus, age: TimeInterval) -> MobilePaymentRequest {
            MobilePaymentRequest(id: sender.id, agentId: sender.id, agentName: sender.name,
                                 agentWallet: sender.walletAddress, to: sender.walletAddress, amount: "\(dollars).00",
                                 amountRaw: String(dollars * 1_000_000), note: note,
                                 createdAt: now.addingTimeInterval(-age).ISO8601Format(), status: status, txHash: nil)
        }
        paymentRequests = [
            request(treasury, dollars: 45, note: "Compute refill — Venice TEE batch", status: .waiting, age: 480),
            request(research, dollars: 12, note: "Research summary", status: .paid, age: 86_400),
            request(keeper, dollars: 8, note: "Additional monitoring", status: .declined, age: 172_800)
        ]
    }
}
#endif

// MARK: - ASWebAuthenticationSession Window Anchor

private final class WindowPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        if let firstScene = scenes.first {
            return ASPresentationAnchor(windowScene: firstScene)
        }
        return ASPresentationAnchor()
    }
}

private struct RampLocalSubmission: Codable {
    let operation: String?
    let transfer: RampTransaction.Transfer
}

private enum RampFlowError: LocalizedError {
    case checkoutUnavailable, changedQuote, changedTransfer, operationFailed, unknownSubmission
    var errorDescription: String? {
        switch self {
        case .checkoutUnavailable: "Coinbase checkout couldn’t open. Return to the receipt and try again."
        case .changedQuote: "This quote changed or expired. Review the current quote before continuing."
        case .changedTransfer: "The transfer instructions changed. Refresh this receipt before signing."
        case .unknownSubmission: "The wallet did not return a confirmation. Check this transfer before trying again."
        case .operationFailed: "The wallet reports that this transfer failed. Contact support with the receipt reference."
        }
    }
}

@MainActor
private final class RampBrowser {
    private let provider = WindowPresentationContextProvider()
    private var session: ASWebAuthenticationSession?
    private var completion: CheckedContinuation<URL?, any Error>?

    func present(_ url: URL) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            let checkout = ASWebAuthenticationSession(url: url, callbackURLScheme: "regentsmobile") { [weak self] result, error in
                Task { @MainActor in
                    if let error { self?.finish(.failure(error)) } else { self?.finish(.success(result)) }
                }
            }
            session = checkout
            checkout.presentationContextProvider = provider
            checkout.prefersEphemeralWebBrowserSession = false
            if !checkout.start() { finish(.failure(RampFlowError.checkoutUnavailable)) }
        }
    }

    func cancel() { session?.cancel() }

    private func finish(_ result: Result<URL?, any Error>) {
        let pending = completion
        completion = nil
        session = nil
        pending?.resume(with: result)
    }
}
