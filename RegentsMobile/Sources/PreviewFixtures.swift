#if DEBUG
import Foundation
import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import RegentsWallet
import SwiftUI
import UIKit

enum PreviewDataPreset: String, CaseIterable, Identifiable, Sendable {
    case demo
    case worstCase = "worst"
    case empty
    case one
    case huge

    static let defaultsKey = "regents.debug.previewDataPreset"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .demo: "Demo"
        case .worstCase: "Worst"
        case .empty: "Empty"
        case .one: "One"
        case .huge: "1,000"
        }
    }

    static var initial: Self {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ui-data"), args.indices.contains(i + 1),
           let parsed = Self(rawValue: args[i + 1]) {
            return parsed
        }
        if let saved = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = Self(rawValue: saved) {
            return parsed
        }
        return .demo
    }
}

enum UIPreviewMode: String {
    case chatEmpty = "chat-empty", chatPopulated = "chat-populated", wallet, agents, requests, work, inspector, settings, signin
    case workComingSoon = "work-coming-soon", darkbloomMonitor = "darkbloom-monitor"
    case requestDetail = "request-detail", controlDeck = "control-deck", extensionsShowcase = "extensions-showcase"
    case commandPalette = "command-palette", appLock = "app-lock", modelPicker = "model-picker"
    case threadList = "thread-list", accountCard = "account-card"
    case writingTraining = "writing-training", writingTrainingOutsideUS = "writing-training-outside-us"
    case v3UniversalQR = "v3-universal-qr", v3ExpressFunding = "v3-express-funding", v3Shortfall = "v3-shortfall"
    case v3SpendPolicy = "v3-spend-policy", v3UnifiedActivity = "v3-unified-activity", v3QRSignIn = "v3-qr-signin"
    case v3CloakApproval = "v3-cloak-approval", v3VaultGuardian = "v3-vault-guardian"

    static let current: Self? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-ui-preview"), args.indices.contains(i + 1) else { return nil }
        return Self(rawValue: args[i + 1])
    }()

    static var launchAppearance: RegentAppearanceMode? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-ui-appearance"), args.indices.contains(i + 1) else { return nil }
        return RegentAppearanceMode(rawValue: args[i + 1])
    }

    static var hideBreakToggle: Bool {
        ProcessInfo.processInfo.arguments.contains("-ui-hide-toggle")
    }
}

@MainActor
enum PreviewDebugSnapshotter {
    static var outputPath: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-ui-snapshot"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    static func captureAfterDelay() async {
        guard let path = outputPath else { return }
        try? await Task.sleep(for: .milliseconds(950))
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let visibleWindows = scenes.flatMap(\.windows).filter { !$0.isHidden && $0.bounds.width > 1 && $0.bounds.height > 1 }
        guard let rootWindow = visibleWindows.first else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: rootWindow.bounds, format: format)
        let image = renderer.image { _ in
            for win in visibleWindows {
                win.drawHierarchy(in: win.bounds, afterScreenUpdates: true)
            }
        }
        if let data = image.pngData() {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}

/// Dev-only segmented control (bottom-center, plain neutral chrome) to flip Demo / Worst / Empty / One / 1,000 live.
struct PreviewBreakToggleBar: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PreviewDataPreset.allCases) { preset in
                let active = router.previewDataPreset == preset
                Button {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        router.previewDataPreset = preset
                        if let mode = router.previewMode {
                            PreviewFixtures.populate(
                                mode: mode, preset: preset, router: router, preferences: model.preferences,
                                wallet: model.wallet, chat: model.chat, agents: model.agentsStore, cloak: model.cloak,
                                applyNavigation: false
                            ) { model.isAppLocked = true }
                        }
                    }
                } label: {
                    Text(preset.label)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.black : Color(white: 0.25))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(active ? Color.white : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color(white: 0.88).opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.black.opacity(0.14), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)
        .environment(\.colorScheme, .light)
        .accessibilityLabel("Preview data preset")
    }
}

@MainActor
enum PreviewFixtures {
    static func populate(
        mode: UIPreviewMode,
        preset: PreviewDataPreset? = nil,
        router: NavigationRouter,
        preferences: RegentPreferences,
        wallet: WalletStore,
        chat: ChatStore,
        agents: AgentsStore,
        cloak: CloakCompanionStore,
        applyNavigation: Bool = true,
        onAppLock: () -> Void
    ) {
        if let overrideAppearance = UIPreviewMode.launchAppearance {
            preferences.appearanceMode = overrideAppearance
        }
        let activePreset = preset ?? router.previewDataPreset
        let now = Date()

        switch activePreset {
        case .demo:
            populateDemo(mode: mode, router: router, preferences: preferences, wallet: wallet, chat: chat, agents: agents, cloak: cloak, now: now, applyNavigation: applyNavigation, onAppLock: onAppLock)
        case .worstCase:
            populateWorstCase(mode: mode, router: router, preferences: preferences, wallet: wallet, chat: chat, agents: agents, cloak: cloak, now: now, applyNavigation: applyNavigation, onAppLock: onAppLock)
        case .empty:
            populateEmpty(mode: mode, router: router, preferences: preferences, wallet: wallet, chat: chat, agents: agents, cloak: cloak, now: now, applyNavigation: applyNavigation, onAppLock: onAppLock)
        case .one:
            populateOne(mode: mode, router: router, preferences: preferences, wallet: wallet, chat: chat, agents: agents, cloak: cloak, now: now, applyNavigation: applyNavigation, onAppLock: onAppLock)
        case .huge:
            populateHuge(mode: mode, router: router, preferences: preferences, wallet: wallet, chat: chat, agents: agents, cloak: cloak, now: now, applyNavigation: applyNavigation, onAppLock: onAppLock)
        }
    }

    static func presentInitialPreviewSheet(router: NavigationRouter, wallet: WalletStore, cloak: CloakCompanionStore) {
        guard let mode = router.pendingPreviewSheet else { return }; router.pendingPreviewSheet = nil
        switch mode {
        case .controlDeck: router.present(.controlDeck)
        case .inspector: router.present(.inferenceInspector)
        case .modelPicker: router.present(.modelPicker)
        case .settings: router.present(.settings)
        case .signin: router.present(.signIn)
        case .extensionsShowcase: router.present(.extensionsShowcase)
        case .commandPalette: router.present(.commandPalette)
        case .threadList: router.present(.threadList)
        case .accountCard: router.present(.accountCard)
        case .v3UniversalQR: router.present(.qrScanner)
        case .v3ExpressFunding: router.present(.expressFunding)
        case .v3UnifiedActivity: router.present(.unifiedActivity)
        case .v3VaultGuardian: router.present(.vaultGuardian)
        case .v3Shortfall:
            router.present(.fundingShortfall(.veniceTopUp(
                requiredAmount: BaseUSDC(microUnits: 25_000_000), signerBalance: BaseUSDC(microUnits: 4_500_000),
                smartAccountBalance: BaseUSDC(microUnits: 1_248_500_000), signerAddress: wallet.session?.ownerEOAAddress,
                smartAccountAddress: wallet.session?.smartAccountAddress)))
        case .v3SpendPolicy:
            if let p = wallet.spendPolicies.first { router.present(.spendPolicy(p)) }
        case .v3QRSignIn:
            let origin = router.previewDataPreset == .worstCase
                ? "auth.northwind-industries-holdings.example.com"
                : "regents.sh"
            let dev = router.previewDataPreset == .worstCase
                ? "Safari on Aleksandra Wiśniewska-Kowalczyk’s MacBook Pro (Engineering Lab 04)"
                : "Safari on Mac Studio"
            let loc = router.previewDataPreset == .worstCase
                ? "Ho Chi Minh City · Đặng Thị Ngọc Hân — Paramètres de confidentialité"
                : "San Francisco, CA"
            router.present(.qrSignInApproval(RegentQRSignInChallenge(
                challengeId: "qr_regents_9f8e7d6c5b4a4c3d8e2f1a0b", target: .regentsWeb, origin: origin,
                deviceName: dev, locationHint: loc, expiresAt: RegentsTimestamp.format(Date().addingTimeInterval(240)), status: .pending)))
        case .v3CloakApproval:
            if let a = cloak.pendingApprovals.first { router.present(.cloakRemoteApproval(a)) }
        default: break
        }
    }

    // MARK: - Demo Preset (Baseline)

    private static func populateDemo(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore,
        now: Date, applyNavigation: Bool, onAppLock: () -> Void
    ) {
        var thread = ChatThread()
        if mode == .chatPopulated {
            thread.title = "A private Swift workspace"
            thread.messages = [
                ChatMessage(role: .user, text: "Where does this conversation run?"),
                ChatMessage(role: .assistant, text: "On this iPhone. Inkling reads the prompt and generates its answer locally."),
                ChatMessage(role: .user, text: "Show me a tiny Swift actor for keeping count."),
                ChatMessage(role: .assistant, text: "## A counter with isolated state\nEach call increments the count once, even when several tasks call it at the same time.\n\n```swift\nactor Counter {\n    private var count = 0\n\n    func next() -> Int {\n        count += 1\n        return count\n    }\n}\n```",
                    thinking: "The increment has no suspension point, so the actor can finish it in a single turn.", metrics: GenerationMetrics(tokensPerSecond: 24.8, generatedTokens: 103))
            ]
        }
        var snapshot = InklingRuntimeSnapshot.initial()
        snapshot.phase = .ready; snapshot.loadedModelID = .inkling2Mini; snapshot.activeModelID = .inkling2Mini
        snapshot.footprintCurrentGB = 4.28; snapshot.footprintPeakGB = 4.85
        snapshot.physicalMemoryGB = 8; snapshot.thermalLabel = "Nominal"; snapshot.kvCacheTokens = 1_024
        snapshot.coldExpertHitRate = 0.91; snapshot.lastTokensPerSecond = 24.6
        let telemetry: [ChatStore.RuntimeTelemetryPoint] = mode == .controlDeck
            ? [18.4, 21.2, 22.8, 24.1, 25.4, 23.9, 26.2, 27.1, 25.8, 24.9, 26.7, 28.0, 27.3, 25.6, 24.8, 24.6]
                .enumerated().map { .init(timestamp: now.addingTimeInterval(Double($0 - 16) * 1.5), tokensPerSecond: $1, footprintGB: 3.1 + Double($0 % 4) * 0.08) } : []

        chat.seedPreviewChat(
            threads: [thread], selectedThreadID: thread.id,
            modelInstallState: .installed(totalBytes: 9_450_000_000, fileCount: 72),
            engineSnapshot: snapshot, telemetryHistory: telemetry,
            veniceModels: [
                VeniceModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", tier: .private, offline: false, remapped: false, contextTokens: 131_072, inputUSDPerMillion: 1, outputUSDPerMillion: 3),
                VeniceModel(id: "qwen3-tee", name: "Qwen 3", tier: .tee, offline: false, remapped: false, contextTokens: 32_768, inputUSDPerMillion: 1, outputUSDPerMillion: 2)
            ],
            boundlessModels: [BoundlessModel(id: "meta/Llama-3.3-70B", ownedBy: "Meta", inputUSDPerMillion: 1, outputUSDPerMillion: 3)],
            localMemory: mode == .settings ? .init(userProfile: "Use Swift for code examples.", memoryNotes: "Prefer short explanations.") : nil,
            veniceCreditOverride: nil
        )

        let addr = "0x71C9000000000000000000000000000000004F2A", eoa = "0xB453000000000000000000000000000000001Ac0"
        let agent: (String, String, AgentKind, String) -> MobileAgent = {
            MobileAgent(id: $0, name: $1, kind: $2, walletAddress: "0x" + String(repeating: $0, count: 40), trust: .paired, addedAt: now.addingTimeInterval(-86_400).ISO8601Format(), usdcBalance: $3)
        }
        let treasury = agent("1", "Treasury Sentinel", .hermes, "420.00")
        let research = agent("2", "Research Scout", .muse, "85.50")
        let keeper = agent("3", "Onchain Keeper", .other, "150.00")
        agents.seedPreviewAgents([treasury, research, keeper])

        let req: (MobileAgent, Int, String, PaymentRequestStatus, TimeInterval) -> MobilePaymentRequest = {
            MobilePaymentRequest(id: $0.id, agentId: $0.id, agentName: $0.name, agentWallet: $0.walletAddress, to: $0.walletAddress, amount: "\($1).00", amountRaw: String($1 * 1_000_000), note: $2, createdAt: now.addingTimeInterval(-$4).ISO8601Format(), status: $3, txHash: nil)
        }
        let tx: (String) -> String = { "0x" + String(repeating: $0, count: 64) }
        wallet.seedPreviewWallet(
            session: SignedInWalletSession(privyUserID: "showcase", linkedEmail: "sean@regents.sh", linkedPhone: nil, smartAccountAddress: EVMAddress(addr), ownerEOAAddress: EVMAddress(eoa)),
            portfolio: BasePortfolio(chainId: 8453, blockNumber: 40_000_000, wallets: [BaseWalletHoldings(walletAddress: addr, ethBalance: "0.0420", usdcBalance: "1248.50"), BaseWalletHoldings(walletAddress: eoa, ethBalance: "0.0080", usdcBalance: "4.50")]),
            accountSummary: RegentsAccountSummary(handle: "sean", displayName: "Sean", privyUserId: "did:privy:showcase",
                keyfleetKey: KeyfleetKeyBadge(id: "kf_01", label: "Keyfleet #042", verified: true, fingerprint: "0x9a8b7c6d5e4f3a2b"), primarySmartAccount: addr,
                linkedWallets: [
                    RegentsLinkedWallet(address: addr, label: "Base Smart Account", kind: .smartAccount, chainId: 8453, isPrimary: true),
                    RegentsLinkedWallet(address: eoa, label: "Venice Signer", kind: .embedded, chainId: 8453),
                    RegentsLinkedWallet(address: "0x5002000000000000000000000000000000005678", label: "Cloak Desktop Surplus", kind: .hardware, chainId: 8453)
                ],
                pairedDevices: [
                    RegentsPairedDevice(id: "dev_mac", name: "Sean’s Mac Studio", kind: .cloakMac, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-120)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 7))),
                    RegentsPairedDevice(id: "dev_web", name: "regents.sh · Safari", kind: .web, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-900)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 2)))
                ], source: .regentsBridge),
            spendPolicies: [
                RegentSpendPolicy(subjectId: treasury.id, subjectName: treasury.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 25_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 10_000_000), spentTodayUSDC: BaseUSDC(microUnits: 7_500_000)),
                RegentSpendPolicy(subjectId: research.id, subjectName: research.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 5_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 5_000_000), spentTodayUSDC: BaseUSDC(microUnits: 1_250_000))
            ],
            unifiedActivity: [
                UnifiedActivityItem(id: "act_1", kind: .onramp, title: "Coinbase Deposit", subtitle: "Apple Pay Guest Checkout", status: .complete, direction: .in, amountUSDC: "250.00", amountMicroUSDC: 250_000_000, counterparty: "Coinbase", txHash: tx("1"), baseScanUrl: "https://basescan.org/tx/\(tx("1"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-1_800))),
                UnifiedActivityItem(id: "act_2", kind: .paymentRequest, title: "Treasury Sentinel", subtitle: "Compute refill — Venice TEE batch", status: .complete, direction: .out, amountUSDC: "45.00", amountMicroUSDC: 45_000_000, counterparty: "0x1111…1111", txHash: tx("2"), baseScanUrl: "https://basescan.org/tx/\(tx("2"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-7_200))),
                UnifiedActivityItem(id: "act_3", kind: .refill, title: "Cloak Surplus Refill", subtitle: "Sean’s Mac Studio · Base USDC", status: .complete, direction: .out, amountUSDC: "25.00", amountMicroUSDC: 25_000_000, counterparty: "0x5002…5678", txHash: tx("3"), baseScanUrl: "https://basescan.org/tx/\(tx("3"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-28_800))),
                UnifiedActivityItem(id: "act_4", kind: .refill, title: "Venice x402 Credit", subtitle: "Private TEE inference balance", status: .pending, direction: .out, amountUSDC: "10.00", amountMicroUSDC: 10_000_000, counterparty: "Venice AI", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-86_400)))
            ],
            paymentRequests: [req(treasury, 45, "Compute refill — Venice TEE batch", .waiting, 480), req(research, 12, "Research summary", .paid, 86_400), req(keeper, 8, "Additional monitoring", .declined, 172_800)]
        )
        seedDemoCompanion(cloak: cloak, now: now, includeTaskmarket: mode != .workComingSoon)
        if applyNavigation { routeForPreview(mode: mode, router: router, preferences: preferences, wallet: wallet, onAppLock: onAppLock) }
    }

    // MARK: - Worst-Case Preset (CATALOG.md + OpenAPI max limits)

    private static func populateWorstCase(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore,
        now: Date, applyNavigation: Bool, onAppLock: () -> Void
    ) {
        let longDevice = "Aleksandra Wiśniewska-Kowalczyk’s MacBook Pro (Engineering Lab 04)"
        let longModelID = "mlx-community/Qwen3-235B-A22B-Instruct-2507-LookAtMyQuant-4bit-DWQ"
        let addr = "0x71C9000000000000000000000000000000004F2A", eoa = "0xB453000000000000000000000000000000001Ac0"

        var mainThread = ChatThread(title: "Konstantin Oberhauser-Wettstein · Q3 Board Deck — FINAL (revised) v12 [approved by legal].pdf", route: .cloakMac(modelName: longModelID))
        mainThread.toolsEnabled = true
        mainThread.isPinned = true
        if mode != .chatEmpty {
            let attachments = [
                LocalAttachment(name: "Q3 Board Deck — FINAL (revised) v12 [approved by legal].pdf", kind: .pdf, extractedText: "Draft", byteCount: 4_820_000, coverageNotice: "Read 14 of 220 pages (first 24,000 chars included)."),
                LocalAttachment(name: "IMG_20250914_183022_HDR_portrait_edited_edited.HEIC", kind: .imageOCR, extractedText: "OCR", byteCount: 3_110_000)
            ]
            var reply = ChatMessage(
                role: .assistant,
                text: "## Benachrichtigungseinstellungen & Đặng Thị Ngọc Hân\nForward invoices to bartholomew.fitzgerald@northwind-industries-holdings.example.com and audit https://example.com/workspaces/acme/projects/q3-launch/docs/9f8e7d6c5b4a?tab=comments&filter=unresolved.\n\nنور الهدى عبد الرحمن · 👩🏽‍💻 Priya · `<b>Literal</b> &amp; **raw**`",
                thinking: "Validating 140-character memo limits and unbreakable URLs for Aleksandra Wiśniewska-Kowalczyk before proposing a Base USDC transfer.",
                metrics: GenerationMetrics(tokensPerSecond: 1284.5, timeToFirstTokenSeconds: 0.42, generatedTokens: 131_072, cachedPrefixTokens: 65_536, peakMemoryGB: 14.25, costUSD: Decimal(string: "1284.50"))
            )
            reply.answerModel = longModelID
            reply.darkbloomYielded = true
            let toolApproval = ChatMessage(
                role: .tool,
                text: "",
                walletApproval: PendingWalletApproval(
                    recipientName: "Aleksandra Wiśniewska-Kowalczyk · Treasury Ops Sentinel #001",
                    recipientAddress: "0x111122223333444455556666777788889999AAAA",
                    amountUSDC: "12345678.901234",
                    note: "Reimburse bartholomew.fitzgerald@northwind-industries-holdings.example.com for Đặng Thị Ngọc Hân — Paramètres de confidentialité et de sécurité"
                )
            )
            mainThread.messages = [
                ChatMessage(role: .user, text: "Audit bartholomew.fitzgerald@northwind-industries-holdings.example.com and https://example.com/workspaces/acme/projects/q3-launch/docs/9f8e7d6c5b4a?tab=comments&filter=unresolved for Aleksandra Wiśniewska-Kowalczyk.", attachments: attachments),
                reply,
                toolApproval
            ]
        }
        var oneMsgThread = ChatThread(title: "J", route: .onDeviceInkling(effort: .high))
        oneMsgThread.messages = [ChatMessage(role: .user, text: "Ping")]
        var rtlThread = ChatThread(title: "نور الهدى عبد الرحمن · مراجعة الحسابات", route: .venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B", tier: .private))
        rtlThread.messages = []
        var vietThread = ChatThread(title: "Đặng Thị Ngọc Hân — Benachrichtigungseinstellungen", route: .boundless(modelID: "meta/Llama-3.3-70B", modelName: "meta/Llama-3.3-70B"))
        vietThread.toolsEnabled = true

        var snapshot = InklingRuntimeSnapshot.initial()
        snapshot.phase = .ready; snapshot.loadedModelID = .inkling2Mini; snapshot.activeModelID = .inkling2Mini
        snapshot.footprintCurrentGB = 14.20; snapshot.footprintPeakGB = 15.85
        snapshot.physicalMemoryGB = 8.0; snapshot.thermalLabel = "Critical"; snapshot.kvCacheTokens = 131_072
        snapshot.coldExpertHitRate = 1.42; snapshot.lastTokensPerSecond = 1284.5
        let telemetry: [ChatStore.RuntimeTelemetryPoint] = [0.4, 18.2, 410.5, 920.0, 1284.5, 1102.3, 1284.5]
            .enumerated().map { .init(timestamp: now.addingTimeInterval(Double($0 - 7) * 1.5), tokensPerSecond: $1, footprintGB: 14.2) }

        chat.seedPreviewChat(
            threads: [mainThread, oneMsgThread, rtlThread, vietThread], selectedThreadID: mainThread.id,
            modelInstallState: .installed(totalBytes: 9_450_000_000, fileCount: 1),
            engineSnapshot: snapshot, telemetryHistory: telemetry,
            veniceModels: [VeniceModel(id: "llama-3.3-70b", name: "Llama 3.3 70B · Enterprise TEE Long Identifier", tier: .tee, offline: false, remapped: false, contextTokens: 131_072, inputUSDPerMillion: 1, outputUSDPerMillion: 3)],
            boundlessModels: [BoundlessModel(id: "meta/Llama-3.3-70B-Instruct-Turbo-Enterprise", ownedBy: "Meta", inputUSDPerMillion: 1, outputUSDPerMillion: 3)],
            localMemory: .init(userProfile: "Aleksandra Wiśniewska-Kowalczyk — bartholomew.fitzgerald@northwind-industries-holdings.example.com", memoryNotes: "Benachrichtigungseinstellungen · Đặng Thị Ngọc Hân"),
            veniceCreditOverride: .some(Decimal(string: "123456.78"))
        )

        // Agents hitting OpenAPI maxLength: 60 + mixed catalog failures across rows
        let a1 = MobileAgent(id: "w1", name: "Aleksandra Wiśniewska-Kowalczyk · Treasury Ops Sentinel #001", kind: .hermes, walletAddress: "0x1111111111111111111111111111111111111111", trust: .paired, addedAt: now.addingTimeInterval(-86_400 * 400).ISO8601Format(), usdcBalance: "12345678.901234")
        let a2 = MobileAgent(id: "w2", name: "bartholomew.fitzgerald@northwind-industries-holdings.example", kind: .muse, walletAddress: "0x2222222222222222222222222222222222222222", trust: .addressOnly, addedAt: now.addingTimeInterval(-3600).ISO8601Format(), usdcBalance: "0.000001")
        let a3 = MobileAgent(id: "w3", name: "Đặng Thị Ngọc Hân — Benachrichtigungseinstellungen", kind: .other, walletAddress: "0x3333333333333333333333333333333333333333", trust: .paired, addedAt: now.addingTimeInterval(-120).ISO8601Format(), usdcBalance: nil)
        let a4 = MobileAgent(id: "w4", name: "J", kind: .hermes, walletAddress: "0x4444444444444444444444444444444444444444", trust: .paired, addedAt: now.ISO8601Format(), usdcBalance: "0.00")
        let a5 = MobileAgent(id: "w5", name: "نور الهدى عبد الرحمن", kind: .muse, walletAddress: "0x5555555555555555555555555555555555555555", trust: .paired, addedAt: now.addingTimeInterval(-86_400 * 12).ISO8601Format(), usdcBalance: "999999.99")
        let a6 = MobileAgent(id: "w6", name: "👩🏽‍💻 Priya · <b>Literal</b> &amp; **md**", kind: .other, walletAddress: "0x6666666666666666666666666666666666666666", trust: .addressOnly, addedAt: now.addingTimeInterval(-86_400 * 2).ISO8601Format(), usdcBalance: "1284.50")
        agents.seedPreviewAgents([a1, a2, a3, a4, a5, a6])

        let tx: (String) -> String = { "0x" + String(repeating: $0, count: 64) }
        wallet.seedPreviewWallet(
            session: SignedInWalletSession(
                privyUserID: "worst-case",
                linkedEmail: "bartholomew.fitzgerald@northwind-industries-holdings.example.com",
                linkedPhone: "+48 22 555 0199 ext. 42891",
                smartAccountAddress: EVMAddress(addr), ownerEOAAddress: EVMAddress(eoa)
            ),
            portfolio: BasePortfolio(chainId: 8453, blockNumber: 40_000_000, wallets: [
                BaseWalletHoldings(walletAddress: addr, ethBalance: "1284.00000018", usdcBalance: "12345678.901234"),
                BaseWalletHoldings(walletAddress: eoa, ethBalance: "0.00000001", usdcBalance: "0.000001")
            ]),
            accountSummary: RegentsAccountSummary(
                handle: "thisisaverylongusernamethatisallowed",
                displayName: "Aleksandra Wiśniewska-Kowalczyk · Senior Product Design Engineer, Platform Infrastructure",
                privyUserId: "did:privy:9f8e7d6c-5b4a-4c3d-8e2f-1a0b9c8d7e6f",
                keyfleetKey: KeyfleetKeyBadge(id: "kf_ent", label: "Keyfleet Enterprise Hardware #0042891", verified: true, fingerprint: "0x9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d"),
                primarySmartAccount: addr,
                linkedWallets: [
                    RegentsLinkedWallet(address: addr, label: "Primary Base Smart Account · Northwind Holdings Treasury", kind: .smartAccount, chainId: 8453, isPrimary: true),
                    RegentsLinkedWallet(address: eoa, label: "Venice Signer · bartholomew.fitzgerald@northwind-industries-holdings.example.com", kind: .embedded, chainId: 8453)
                ],
                pairedDevices: [
                    RegentsPairedDevice(id: "dev_mac", name: longDevice, kind: .cloakMac, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-4)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 400))),
                    RegentsPairedDevice(id: "dev_web", name: "https://example.com/workspaces/acme/projects/q3-launch/docs/9f8e7d6c5b4a", kind: .web, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(86_400 * 3)), pairedAt: "1970-01-01T00:00:00Z")
                ],
                source: .regentsBridge
            ),
            spendPolicies: [
                RegentSpendPolicy(subjectId: a1.id, subjectName: a1.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 125_000_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 50_000_000_000), spentTodayUSDC: BaseUSDC(microUnits: 142_500_000_000)),
                RegentSpendPolicy(subjectId: a2.id, subjectName: a2.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 1_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 500_000), spentTodayUSDC: .zero, isPaused: true)
            ],
            unifiedActivity: [
                UnifiedActivityItem(id: "wa_1", kind: .onramp, title: "Konstantin Oberhauser-Wettstein · Treasury Settlement", subtitle: "bartholomew.fitzgerald@northwind-industries-holdings.example.com", status: .complete, direction: .in, amountUSDC: "12345678.90", amountMicroUSDC: 12_345_678_900_000, counterparty: "Coinbase Enterprise", txHash: tx("a"), baseScanUrl: "https://basescan.org/tx/\(tx("a"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-10))),
                UnifiedActivityItem(id: "wa_2", kind: .paymentRequest, title: "Đặng Thị Ngọc Hân — Benachrichtigungseinstellungen", subtitle: nil, status: .pending, direction: .out, amountUSDC: "999999.99", amountMicroUSDC: 999_999_990_000, counterparty: "https://example.com/workspaces/acme/projects/q3-launch/docs/9f8e7d6c5b4a", txHash: nil, baseScanUrl: nil, timestamp: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 12))),
                UnifiedActivityItem(id: "wa_3", kind: .refill, title: "J", subtitle: "<b>Literal HTML</b> &amp; **markdown**", status: .failed, direction: .out, amountUSDC: "0.000001", amountMicroUSDC: 1, counterparty: "a@b.test", txHash: tx("b"), baseScanUrl: "https://basescan.org/tx/\(tx("b"))", timestamp: "1970-01-01T00:00:00Z"),
                UnifiedActivityItem(id: "wa_4", kind: .offramp, title: "نور الهدى عبد الرحمن", subtitle: "Paramètres de confidentialité et de sécurité", status: .declined, direction: .out, amountUSDC: "1284.50", amountMicroUSDC: 1_284_500_000, counterparty: "Bank", txHash: nil, baseScanUrl: nil, timestamp: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 340))),
                UnifiedActivityItem(id: "wa_5", kind: .refill, title: "🦊 Fox · 👩🏽‍💻 Priya", subtitle: "Line one\nLine two", status: .expired, direction: .out, amountUSDC: "42.00", amountMicroUSDC: 42_000_000, counterparty: "Venice AI", txHash: nil, baseScanUrl: nil, timestamp: RegentsTimestamp.format(now.addingTimeInterval(86_400 * 3)))
            ],
            paymentRequests: [
                MobilePaymentRequest(id: "wr_1", agentId: a1.id, agentName: a1.name, agentWallet: a1.walletAddress, to: a1.walletAddress, amount: "12345678.901234", amountRaw: "12345678901234", note: "Invoice for bartholomew.fitzgerald@northwind-industries-holdings.example.com · Đặng Thị Ngọc Hân — Paramètres de confidentialité et de sécur", createdAt: now.addingTimeInterval(-15).ISO8601Format(), status: .waiting, txHash: nil),
                MobilePaymentRequest(id: "wr_2", agentId: a2.id, agentName: a2.name, agentWallet: a2.walletAddress, to: a2.walletAddress, amount: "0.000001", amountRaw: "1", note: "", createdAt: now.addingTimeInterval(-900).ISO8601Format(), status: .waiting, txHash: nil),
                MobilePaymentRequest(id: "wr_3", agentId: a4.id, agentName: a4.name, agentWallet: a4.walletAddress, to: a4.walletAddress, amount: "1284.50", amountRaw: "1284500000", note: "<script>alert(1)</script> &amp; **bold**\nSecond line after newline", createdAt: now.addingTimeInterval(-86_400 * 14).ISO8601Format(), status: .paid, txHash: tx("c")),
                MobilePaymentRequest(id: "wr_4", agentId: a5.id, agentName: a5.name, agentWallet: a5.walletAddress, to: a5.walletAddress, amount: "99999.99", amountRaw: "99999990000", note: "Benachrichtigungseinstellungen · Paramètres de confidentialité et de sécurité", createdAt: now.addingTimeInterval(-86_400 * 400).ISO8601Format(), status: .declined, txHash: nil)
            ]
        )

        let summary = CloakLocalWalletsSummary(
            generatedAt: RegentsTimestamp.format(now), deviceName: longDevice, securityProfile: .privateCloud,
            totalSpendableMicroUSD: 12_345_678_900_000, formattedTotalUSD: "$12,345,678.90", isLowBalance: false,
            boundless: .init(status: .ready, depositAddress: "0xB001000000000000000000000000000000001234", walletBalanceMicroUSD: 987_654_321_000, activeDepositMicroUSD: 100_000_000_000, totalMicroUSD: 1_087_654_321_000, canRefill: true),
            surplus: .init(status: .ready, depositAddress: "0x5002000000000000000000000000000000005678", walletBalanceMicroUSD: 4_567_890_120_000, apiCreditMicroUSD: 0, totalMicroUSD: 4_567_890_120_000, canRefill: true),
            venice: .init(status: .ready, depositAddress: "0x7003000000000000000000000000000000009ABC", walletBalanceMicroUSD: 1_234_567_890_000, usdCreditMicroUSD: 123_456_780_000, diemCreditMicroUSD: 0, totalMicroUSD: 1_358_024_670_000, canRefill: true),
            arc: .init(status: .ready, depositAddress: "0xA00400000000000000000000000000000000DEF0", erc20BalanceMicroUSD: 5_000_000_000_000, gatewayBalanceMicroUSD: 332_109_790_000, totalMicroUSD: 5_332_109_790_000, pendingCCTPBurns: 1, bridgeAvailable: true, canRefill: true),
            shielded: .init(status: .ready, torPosture: .connected, noteCount: 1, shieldedBalanceText: "1,284.500000 ETH", isAvailable: true),
            aztec: .init(status: .ready, network: "aztec-sandbox", isPreviewNetwork: true, pxeReady: true, torPosture: .connected, noteCount: 4, shieldedBalanceText: "250.00 OXDAI", assetSymbol: "OXDAI", aztecAddressShort: "0x1a2b..fe01", revolutRailEnabled: true, pendingHandoffCount: 1)
        )
        let approval = CloakRemoteApprovalRequest(
            id: UUID(uuidString: "A1100000-0000-0000-0000-000000000099") ?? UUID(), kind: .arcBridge,
            title: "Shielded Cross-Rail Treasury Rebalance & Governance Execution (Đặng Thị Ngọc Hân)",
            summary: "Bridge 12,345,678.90 USDC from bartholomew.fitzgerald@northwind-industries-holdings.example.com’s Arc Gateway vault to Base Smart Account · Paramètres de confidentialité et de sécurité.",
            amountMicroUSD: 12_345_678_900_000, formattedAmount: "$12,345,678.90 USDC",
            sourceRail: "arc-gateway-enterprise-multisig", destinationRail: "base-mainnet-smart-account",
            destinationAddress: addr,
            reason: "Exceeds $50.00 daily autonomous desktop approval limit · Benachrichtigungseinstellungen",
            deviceName: longDevice, status: .pending,
            createdAt: RegentsTimestamp.format(now.addingTimeInterval(-30)),
            expiresAt: RegentsTimestamp.format(now.addingTimeInterval(270)),
            challengeNonce: "9f8e7d6c-5b4a-4c3d-8e2f-1a0b9c8d7e6f"
        )
        let worstTM = CloakTaskmarketStatus(
            status: "running", canControl: true, workerEnabled: true, autoAccept: false, pausedByQoS: false,
            activeTaskCount: 1, queuedTaskCount: 4, completedTaskCount: 1_284,
            totalEarnedMicroUSD: 12_345_678_901_234, formattedEarnedUSD: "$12,345,678.901234",
            pendingEscrowMicroUSD: 999_999_990_000, formattedPendingUSD: "$999,999.99",
            settlement: "Base USDC · x402 · Enterprise Escrow", activeModel: longModelID,
            detail: "Listening for Base USDC tasks · Paramètres de confidentialité et de sécurité",
            activeTasks: [
                CloakTaskmarketTask(
                    id: "tm_w1", title: "Audit bartholomew.fitzgerald@northwind-industries-holdings.example.com benchmark proofs for Đặng Thị Ngọc Hân",
                    requester: "konstantin-oberhauser-wettstein-labs", status: "running",
                    rewardMicroUSD: 12_345_678_901_234, formattedRewardUSD: "$12,345,678.901234",
                    progress: 1.42, canCancel: true, canAccept: false,
                    createdAt: "1970-01-01T00:00:00Z", expiresAt: RegentsTimestamp.format(now.addingTimeInterval(1800)),
                    detail: "Running locally on Apple Silicon MLX · Benachrichtigungseinstellungen"
                ),
                CloakTaskmarketTask(
                    id: "tm_w2", title: "نور الهدى عبد الرحمن · Verify zero-knowledge proof transcript & sign attestation",
                    requester: "daydreams-treasury", status: "offered",
                    rewardMicroUSD: 1, formattedRewardUSD: "$0.000001",
                    progress: nil, canCancel: false, canAccept: true,
                    createdAt: RegentsTimestamp.format(now.addingTimeInterval(-60)), expiresAt: RegentsTimestamp.format(now.addingTimeInterval(600)),
                    detail: "<b>Literal</b> &amp; **md** · Awaiting human approval"
                )
            ]
        )
        let worstDarkbloom = CloakDarkbloomMonitor(
            state: "running", servingMode: "network", providerStatus: "online",
            routableModelCount: 2, linked: true,
            providerName: "aleksandra-northwind-m4max-lab-04", version: "0.9.14-rc2",
            memoryUsedGB: 94.6, memoryBudgetGB: 100.0, cloakMemoryGB: 23.8,
            totalRAMGB: 128.0, idleMaxRAMGB: 100,
            localBurstYielded: true,
            handoffNote: "Yielded momentarily for Aleksandra’s local 235B MLX chat burst · auto-resuming in 12s",
            tokensPerSecond: 142.8, activeRequests: 7, requestsServed: 1_048_576, outputTokens: 92_450_000,
            uptimeSeconds: 438_200,
            sessionStartedAt: RegentsTimestamp.format(now.addingTimeInterval(-438_200)),
            lastHeartbeatAt: RegentsTimestamp.format(now.addingTimeInterval(-3)),
            sessionEarnedMicroUSD: 123_456_780_000, todayEarnedMicroUSD: 18_920_000_000,
            weekEarnedMicroUSD: 94_500_000_000, lifetimeEarnedMicroUSD: 1_234_567_890_000,
            payoutBalanceMicroUSD: 45_678_900_000, settledRecords: 14_820,
            pausedByQoS: false, qosReason: nil,
            pauseOnBattery: true, pauseOnHighThermal: true, quietHoursEnabled: true,
            models: [
                .init(id: longModelID, displayName: longModelID, quantization: "4bit-DWQ", memoryGB: 68.4, sizeGB: 71.2, downloaded: true, serving: true, loaded: true, registration: "routable", compactRate: "$0.18 / $0.54 /M"),
                .init(id: "qwen3-32b-enterprise", displayName: "Đặng Thị Ngọc Hân · Qwen 3 32B Instruct (Benachrichtigungseinstellungen)", quantization: "Q4_K_M", memoryGB: 26.2, sizeGB: 24.8, downloaded: true, serving: true, loaded: true, registration: "routable", compactRate: "$0.09 / $0.27 /M"),
                .init(id: "llama3.3-70b", displayName: "نور الهدى عبد الرحمن · Llama 3.3 70B", quantization: "Q4_K_M", memoryGB: 42.5, sizeGB: 41.0, downloaded: true, serving: true, loaded: false, registration: "joining", compactRate: "$0.12 / $0.36 /M")
            ],
            activeOperation: .init(id: "op_dl_worst", action: "download", state: "running", model: longModelID, message: "Verifying shard 14 of 18 (9.8 GB/s)", progress: 0.78)
        )
        let worstDarkbloomHistory: [DarkbloomTelemetrySample] = [88.4, 96.2, 110.5, 118.0, 129.4, 134.2, 121.0, 138.6, 145.1, 139.8, 141.2, 142.8].enumerated().map { idx, tps in
            DarkbloomTelemetrySample(
                timestamp: now.addingTimeInterval(Double(idx - 11) * 5),
                tokensPerSecond: tps,
                memoryUsedGB: 94.6,
                requestsServed: 1_048_500 + idx * 7,
                activeRequests: idx % 3 + 5,
                isServing: true
            )
        }
        let control = CloakRemoteControlStatus(
            platform: .macos, deviceName: longDevice, securityProfile: .privateCloud, appsPaused: false, connectedAppCount: 1,
            earn: .init(providers: [
                .init(id: "darkbloom", name: "Darkbloom Enterprise Compute Pool · Northwind", status: "serving", canControl: true, activeModel: longModelID, requestsServed: 1_048_576, earnedMicroUSD: 123_456_780_000, formattedEarnedUSD: "$123,456.78", settlement: "0% Regents cut · EigenLayer AVS Settlement", detail: "Serving idle compute"),
                .init(id: "antseed", name: "Antseed · Benachrichtigungseinstellungen", status: "coming_soon", canControl: false, settlement: "P2P USDC on Base Mainnet", detail: "Peer-to-peer AI inference marketplace")
            ]),
            taskmarket: mode == .workComingSoon ? nil : worstTM,
            darkbloom: worstDarkbloom,
            updatedAt: summary.generatedAt
        )
        let models = [
            CloakMeshModel(
                id: longModelID,
                name: longModelID,
                family: "qwen",
                sizeBytes: 142_800_000_000,
                loaded: true,
                pinned: true,
                capabilities: ["tools", "reasoning"],
                quant: "Q4_K_M_XL",
                contextWindow: 262_144,
                commitSha: "11223344556677889900aabbccddeeff00112233",
                verifiedChecks: ["ed25519_v2"],
                measuredTokPerSec: 142.8,
                sourceKind: "openface",
                openface: CloakOpenFaceProvenance(
                    mirrorHost: "openface.co",
                    repoId: "mlx-community/Qwen3-235B-A22B-Instruct-2507-LookAtMyQuant-4bit-DWQ",
                    revision: "11223344556677889900aabbccddeeff00112233",
                    trustState: .verifiedWitness,
                    verifiedWitnessCount: 3,
                    validSignatureCount: 3,
                    signatureVersion: "v2",
                    transport: "p2p_hybrid",
                    swarmHealth: "endangered",
                    seedCount: 2,
                    securityAuditStatus: "caution_pickle_and_code",
                    licenseSpdx: "Apache-2.0",
                    sharingState: "active",
                    artifactId: "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    infohashV2: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
                ),
                hardwareFit: CloakDesktopHardwareFit(
                    status: .tight,
                    recommendedQuant: "Q4_K_M_XL",
                    estimatedMemoryBytes: 120_000_000_000,
                    desktopHardwareLabel: "Apple Silicon M4 Max · 128 GB",
                    selectiveQuantInclude: "weights/*Q4_K_M_XL*.safetensors"
                )
            ),
            CloakMeshModel(
                id: "community-custom-checkpoint",
                name: "Đặng Thị Ngọc Hân · Community Checkpoint (Benachrichtigungseinstellungen)",
                family: "mistral",
                sizeBytes: 14_200_000_000,
                loaded: true,
                pinned: false,
                capabilities: ["tools"],
                quant: "Q5_K_M",
                sourceKind: "openface",
                openface: CloakOpenFaceProvenance(
                    mirrorHost: "mirror.community.example",
                    repoId: "community/custom-checkpoint-gguf",
                    revision: "aabbccddeeff00112233445566778899aabbccdd",
                    trustState: .validUnapprovedSigner,
                    verifiedWitnessCount: 0,
                    validSignatureCount: 1,
                    signatureVersion: "v2",
                    transport: "https",
                    securityAuditStatus: "safe",
                    sharingState: "pausedByPolicy"
                ),
                hardwareFit: CloakDesktopHardwareFit(
                    status: .tooLarge,
                    desktopHardwareLabel: "RTX 4060 · 8 GB"
                )
            ),
        ]
        cloak.transport.seedPreviewCompanion(deviceName: longDevice, platform: .macos, summary: summary, approvals: [approval], control: control, remoteModels: models, darkbloomHistory: worstDarkbloomHistory)
        if applyNavigation { routeForPreview(mode: mode, router: router, preferences: preferences, wallet: wallet, onAppLock: onAppLock) }
    }

    // MARK: - Empty Preset (Zero items, missing optionals)

    private static func populateEmpty(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore,
        now: Date, applyNavigation: Bool, onAppLock: () -> Void
    ) {
        let emptyThread = ChatThread(title: "")
        var snapshot = InklingRuntimeSnapshot.initial()
        snapshot.phase = .unloaded; snapshot.footprintCurrentGB = 0; snapshot.footprintPeakGB = 0
        snapshot.physicalMemoryGB = 8; snapshot.thermalLabel = "Nominal"; snapshot.kvCacheTokens = 0
        chat.seedPreviewChat(
            threads: [emptyThread], selectedThreadID: emptyThread.id,
            modelInstallState: .notInstalled, engineSnapshot: snapshot, telemetryHistory: [],
            veniceModels: [], boundlessModels: [], localMemory: nil, veniceCreditOverride: .some(nil)
        )
        agents.seedPreviewAgents([])
        let addr = "0x71C9000000000000000000000000000000004F2A"
        wallet.seedPreviewWallet(
            session: SignedInWalletSession(privyUserID: "empty", linkedEmail: nil, linkedPhone: nil, smartAccountAddress: EVMAddress(addr), ownerEOAAddress: nil),
            portfolio: nil,
            accountSummary: RegentsAccountSummary(handle: "a", displayName: nil, privyUserId: "did:privy:empty", keyfleetKey: nil, primarySmartAccount: addr, linkedWallets: [], pairedDevices: [], source: .localFallback),
            spendPolicies: [], unifiedActivity: [], paymentRequests: [], requestsLoadState: .loaded
        )
        cloak.transport.seedPreviewUnpaired()
        if applyNavigation { routeForPreview(mode: mode, router: router, preferences: preferences, wallet: wallet, onAppLock: onAppLock) }
    }

    // MARK: - One Preset (Pluralization & single-item boundaries)

    private static func populateOne(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore,
        now: Date, applyNavigation: Bool, onAppLock: () -> Void
    ) {
        var thread = ChatThread(title: "Single message check")
        thread.messages = [ChatMessage(role: .user, text: "Hello")]
        var snapshot = InklingRuntimeSnapshot.initial()
        snapshot.phase = .ready; snapshot.loadedModelID = .inkling2Mini; snapshot.activeModelID = .inkling2Mini
        snapshot.footprintCurrentGB = 1.0; snapshot.footprintPeakGB = 1.0
        snapshot.physicalMemoryGB = 8; snapshot.thermalLabel = "Nominal"; snapshot.kvCacheTokens = 1; snapshot.lastTokensPerSecond = 1.0
        chat.seedPreviewChat(
            threads: [thread], selectedThreadID: thread.id,
            modelInstallState: .installed(totalBytes: 1_000_000, fileCount: 1),
            engineSnapshot: snapshot, telemetryHistory: [],
            veniceModels: [VeniceModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", tier: .private, offline: false, remapped: false, contextTokens: 131_072, inputUSDPerMillion: 1, outputUSDPerMillion: 3)],
            boundlessModels: [], localMemory: nil, veniceCreditOverride: .some(Decimal(1))
        )
        let addr = "0x71C9000000000000000000000000000000004F2A", eoa = "0xB453000000000000000000000000000000001Ac0"
        let solo = MobileAgent(id: "one_1", name: "Jo", kind: .hermes, walletAddress: "0x1111111111111111111111111111111111111111", trust: .paired, addedAt: now.addingTimeInterval(-60).ISO8601Format(), usdcBalance: "1.00")
        agents.seedPreviewAgents([solo])
        wallet.seedPreviewWallet(
            session: SignedInWalletSession(privyUserID: "one", linkedEmail: "a@b.test", linkedPhone: nil, smartAccountAddress: EVMAddress(addr), ownerEOAAddress: EVMAddress(eoa)),
            portfolio: BasePortfolio(chainId: 8453, blockNumber: 40_000_000, wallets: [BaseWalletHoldings(walletAddress: addr, ethBalance: "1.0", usdcBalance: "1.00")]),
            accountSummary: RegentsAccountSummary(handle: "a", displayName: "Jo", privyUserId: "did:privy:one",
                keyfleetKey: KeyfleetKeyBadge(id: "kf_1", label: "Key #1", verified: true, fingerprint: "0x1111222233334444"),
                primarySmartAccount: addr,
                linkedWallets: [RegentsLinkedWallet(address: addr, label: "Base Smart Account", kind: .smartAccount, chainId: 8453, isPrimary: true)],
                pairedDevices: [RegentsPairedDevice(id: "d1", name: "Mac", kind: .cloakMac, lastSeenAt: RegentsTimestamp.format(now), pairedAt: RegentsTimestamp.format(now))],
                source: .regentsBridge),
            spendPolicies: [RegentSpendPolicy(subjectId: solo.id, subjectName: solo.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 1_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 1_000_000), spentTodayUSDC: .zero)],
            unifiedActivity: [UnifiedActivityItem(id: "one_a1", kind: .onramp, title: "Deposit", subtitle: "Apple Pay", status: .complete, direction: .in, amountUSDC: "1.00", amountMicroUSDC: 1_000_000, counterparty: "Coinbase", timestamp: RegentsTimestamp.format(now))],
            paymentRequests: [MobilePaymentRequest(id: "one_r1", agentId: solo.id, agentName: solo.name, agentWallet: solo.walletAddress, to: solo.walletAddress, amount: "1.00", amountRaw: "1000000", note: "1 item refill", createdAt: now.ISO8601Format(), status: .waiting, txHash: nil)]
        )
        let summary = CloakLocalWalletsSummary(
            generatedAt: RegentsTimestamp.format(now), deviceName: "Mac", securityProfile: .privateCloud,
            totalSpendableMicroUSD: 1_000_000, formattedTotalUSD: "$1.00", isLowBalance: false,
            boundless: .init(status: .ready, depositAddress: "0xB001000000000000000000000000000000001234", walletBalanceMicroUSD: 1_000_000, activeDepositMicroUSD: 0, totalMicroUSD: 1_000_000, canRefill: true),
            surplus: .init(status: .idle, depositAddress: "0x5002000000000000000000000000000000005678", walletBalanceMicroUSD: 0, apiCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: true),
            venice: .init(status: .idle, depositAddress: "0x7003000000000000000000000000000000009ABC", walletBalanceMicroUSD: 0, usdCreditMicroUSD: 0, diemCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: true),
            arc: .init(status: .idle, depositAddress: "0xA00400000000000000000000000000000000DEF0", erc20BalanceMicroUSD: 0, gatewayBalanceMicroUSD: 0, totalMicroUSD: 0, pendingCCTPBurns: 1, bridgeAvailable: true, canRefill: true),
            shielded: .init(status: .ready, torPosture: .connected, noteCount: 1, shieldedBalanceText: "1 ETH", isAvailable: true)
        )
        let oneDarkbloom = CloakDarkbloomMonitor(
            state: "running", servingMode: "network", providerStatus: "online",
            routableModelCount: 1, linked: true, providerName: "mac-solo", version: "0.9.14",
            memoryUsedGB: 8.0, memoryBudgetGB: 16.0, cloakMemoryGB: 2.0, totalRAMGB: 24.0, idleMaxRAMGB: 16,
            tokensPerSecond: 31.2, activeRequests: 1, requestsServed: 1, outputTokens: 512,
            uptimeSeconds: 3600,
            sessionStartedAt: RegentsTimestamp.format(now.addingTimeInterval(-3600)),
            lastHeartbeatAt: RegentsTimestamp.format(now.addingTimeInterval(-2)),
            sessionEarnedMicroUSD: 1_000_000, todayEarnedMicroUSD: 1_000_000,
            weekEarnedMicroUSD: 1_000_000, lifetimeEarnedMicroUSD: 1_000_000,
            payoutBalanceMicroUSD: 1_000_000, settledRecords: 1,
            pauseOnBattery: true, pauseOnHighThermal: true, quietHoursEnabled: false,
            models: [.init(id: "qwen", displayName: "Qwen", quantization: "Q4", memoryGB: 8.0, sizeGB: 7.5, downloaded: true, serving: true, loaded: true, registration: "routable", compactRate: "$0.05 / $0.15 /M")]
        )
        let control = CloakRemoteControlStatus(
            platform: .macos, deviceName: "Mac", securityProfile: .privateCloud, appsPaused: false, connectedAppCount: 1,
            earn: .init(providers: [.init(id: "darkbloom", name: "Darkbloom", status: "serving", canControl: true, activeModel: "Qwen", requestsServed: 1, formattedEarnedUSD: "$1.00", settlement: "EigenLayer", detail: "Serving")]),
            darkbloom: oneDarkbloom,
            updatedAt: summary.generatedAt
        )
        let oneModel = CloakMeshModel(
            id: "qwen-solo",
            name: "Qwen Solo",
            family: "qwen",
            sizeBytes: 7_500_000_000,
            loaded: true,
            pinned: true,
            capabilities: ["tools"],
            quant: "Q4_K_M",
            contextWindow: 32_768,
            measuredTokPerSec: 31.2,
            sourceKind: "openface",
            openface: CloakOpenFaceProvenance(
                mirrorHost: "openface.co",
                repoId: "Qwen/Qwen-Solo-GGUF",
                revision: "0123456789abcdef0123456789abcdef01234567",
                trustState: .verifiedWitness,
                verifiedWitnessCount: 1,
                validSignatureCount: 1,
                signatureVersion: "v2",
                transport: "p2p_hybrid",
                swarmHealth: "endangered",
                seedCount: 1,
                securityAuditStatus: "safe",
                licenseSpdx: "MIT",
                sharingState: "active"
            ),
            hardwareFit: CloakDesktopHardwareFit(
                status: .optimal,
                recommendedQuant: "Q4_K_M",
                estimatedMemoryBytes: 8_000_000_000,
                desktopHardwareLabel: "Apple Silicon · 24 GB"
            )
        )
        cloak.transport.seedPreviewCompanion(deviceName: "Mac", platform: .macos, summary: summary, approvals: [], control: control, remoteModels: [oneModel])
        if applyNavigation { routeForPreview(mode: mode, router: router, preferences: preferences, wallet: wallet, onAppLock: onAppLock) }
    }

    // MARK: - Huge Preset (1,000 rows — scroll perf, rank width, badge overflow)

    private static func populateHuge(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore,
        now: Date, applyNavigation: Bool, onAppLock: () -> Void
    ) {
        let addr = "0x71C9000000000000000000000000000000004F2A", eoa = "0xB453000000000000000000000000000000001Ac0"
        let threads: [ChatThread] = (1...1_000).map { i in
            var t = ChatThread(title: "Thread #\(i) — Encrypted workspace audit")
            t.messages = [ChatMessage(role: .user, text: "Prompt \(i)"), ChatMessage(role: .assistant, text: "Reply \(i)")]
            return t
        }
        var snapshot = InklingRuntimeSnapshot.initial()
        snapshot.phase = .ready; snapshot.loadedModelID = .inkling2Mini; snapshot.activeModelID = .inkling2Mini
        snapshot.footprintCurrentGB = 5.4; snapshot.footprintPeakGB = 6.1; snapshot.physicalMemoryGB = 8
        chat.seedPreviewChat(
            threads: threads, selectedThreadID: threads[0].id,
            modelInstallState: .installed(totalBytes: 9_450_000_000, fileCount: 72),
            engineSnapshot: snapshot, telemetryHistory: [], veniceModels: [], boundlessModels: [], localMemory: nil,
            veniceCreditOverride: .some(Decimal(string: "1000000.00"))
        )
        let hugeAgents: [MobileAgent] = (1...1_000).map { i in
            let hex = String(format: "%040x", i)
            return MobileAgent(id: "h_\(i)", name: "Fleet Agent #\(i)", kind: i % 3 == 0 ? .hermes : (i % 3 == 1 ? .muse : .other), walletAddress: "0x\(hex)", trust: i % 5 == 0 ? .addressOnly : .paired, addedAt: now.addingTimeInterval(Double(-i * 3600)).ISO8601Format(), usdcBalance: "\(i).50")
        }
        agents.seedPreviewAgents(hugeAgents)
        let hugeRequests: [MobilePaymentRequest] = (1...1_000).map { i in
            let a = hugeAgents[i - 1]
            let status: PaymentRequestStatus = i <= 1_000 && i % 4 != 0 ? .waiting : (i % 8 == 0 ? .declined : .paid)
            return MobilePaymentRequest(id: "hr_\(i)", agentId: a.id, agentName: a.name, agentWallet: a.walletAddress, to: a.walletAddress, amount: "12.50", amountRaw: "12500000", note: "Scheduled refill #\(i)", createdAt: now.addingTimeInterval(Double(-i * 60)).ISO8601Format(), status: status, txHash: nil)
        }
        let hugeActivity: [UnifiedActivityItem] = (1...1_000).map { i in
            let isEven = i.isMultiple(of: 2)
            let kind: UnifiedActivityItem.Kind = isEven ? .paymentRequest : .refill
            let dir: UnifiedActivityItem.Direction = isEven ? .out : .in
            let ts = RegentsTimestamp.format(now.addingTimeInterval(Double(-i * 300)))
            return UnifiedActivityItem(id: "ha_\(i)", kind: kind, title: "Settlement #\(i)", subtitle: "Batch \(i)", status: .complete, direction: dir, amountUSDC: "25.00", amountMicroUSDC: 25_000_000, counterparty: "Agent #\(i)", timestamp: ts)
        }
        wallet.seedPreviewWallet(
            session: SignedInWalletSession(privyUserID: "huge", linkedEmail: "ops@example.com", linkedPhone: nil, smartAccountAddress: EVMAddress(addr), ownerEOAAddress: EVMAddress(eoa)),
            portfolio: BasePortfolio(chainId: 8453, blockNumber: 40_000_000, wallets: [BaseWalletHoldings(walletAddress: addr, ethBalance: "10.00", usdcBalance: "1000000.00")]),
            accountSummary: RegentsAccountSummary(handle: "ops", displayName: "Operations", privyUserId: "did:privy:huge", keyfleetKey: KeyfleetKeyBadge(id: "kf_h", label: "Keyfleet #1000", verified: true, fingerprint: "0x9a8b7c6d"), primarySmartAccount: addr, linkedWallets: [], pairedDevices: [], source: .regentsBridge),
            spendPolicies: [], unifiedActivity: hugeActivity, paymentRequests: hugeRequests
        )
        seedDemoCompanion(cloak: cloak, now: now, includeTaskmarket: mode != .workComingSoon)
        if applyNavigation { routeForPreview(mode: mode, router: router, preferences: preferences, wallet: wallet, onAppLock: onAppLock) }
    }

    // MARK: - Helpers

    private static func seedDemoCompanion(cloak: CloakCompanionStore, now: Date, includeTaskmarket: Bool = true) {
        let summary = CloakLocalWalletsSummary(generatedAt: RegentsTimestamp.format(now), deviceName: "Sean’s Mac Studio", securityProfile: .privateCloud, totalSpendableMicroUSD: 68_400_000, formattedTotalUSD: "$68.40", isLowBalance: false,
            boundless: .init(status: .ready, depositAddress: "0xB001000000000000000000000000000000001234", walletBalanceMicroUSD: 14_200_000, activeDepositMicroUSD: 5_000_000, totalMicroUSD: 19_200_000, canRefill: true),
            surplus: .init(status: .ready, depositAddress: "0x5002000000000000000000000000000000005678", walletBalanceMicroUSD: 28_500_000, apiCreditMicroUSD: 0, totalMicroUSD: 28_500_000, canRefill: true),
            venice: .init(status: .ready, depositAddress: "0x7003000000000000000000000000000000009ABC", walletBalanceMicroUSD: 8_200_000, usdCreditMicroUSD: 12_500_000, diemCreditMicroUSD: 0, totalMicroUSD: 20_700_000, canRefill: true),
            arc: .init(status: .idle, depositAddress: "0xA00400000000000000000000000000000000DEF0", erc20BalanceMicroUSD: 0, gatewayBalanceMicroUSD: 0, totalMicroUSD: 0, pendingCCTPBurns: 0, bridgeAvailable: true, canRefill: true),
            shielded: .init(status: .ready, torPosture: .connected, noteCount: 3, shieldedBalanceText: "0.42 ETH", isAvailable: true),
            aztec: .init(status: .ready, network: "aztec-sandbox", isPreviewNetwork: true, pxeReady: true, torPosture: .connected, noteCount: 2, shieldedBalanceText: "25.00 OXDAI", assetSymbol: "OXDAI", aztecAddressShort: "0x1a2b..fe01", revolutRailEnabled: true, pendingHandoffCount: 0))
        let approval = CloakRemoteApprovalRequest(id: UUID(uuidString: "A1100000-0000-0000-0000-000000000001") ?? UUID(), kind: .arcBridge, title: "Arc Bridge to Base",
            summary: "Bridge 150.00 USDC from Cloak Desktop’s Arc Gateway wallet to your Base Smart Account.", amountMicroUSD: 150_000_000, formattedAmount: "$150.00 USDC",
            sourceRail: "arc", destinationRail: "base", destinationAddress: "0x71C9000000000000000000000000000000004F2A", reason: "Exceeds $50 desktop auto-approve limit",
            deviceName: "Sean’s Mac Studio", status: .pending, createdAt: RegentsTimestamp.format(now.addingTimeInterval(-30)), expiresAt: RegentsTimestamp.format(now.addingTimeInterval(270)), challengeNonce: "preview-nonce-9f8e7d6c5b4a")
        let taskmarket: CloakTaskmarketStatus? = includeTaskmarket ? CloakTaskmarketStatus(
            status: "running", canControl: true, workerEnabled: true, autoAccept: false, pausedByQoS: false,
            activeTaskCount: 1, queuedTaskCount: 2, completedTaskCount: 14,
            totalEarnedMicroUSD: 42_500_000, formattedEarnedUSD: "$42.50",
            pendingEscrowMicroUSD: 12_000_000, formattedPendingUSD: "$12.00",
            settlement: "Base USDC · x402", activeModel: "Qwen 3.8 27B",
            detail: "Listening for Base USDC jobs on paired laptop",
            activeTasks: [
                CloakTaskmarketTask(
                    id: "6f9619ff-8b86-d011-b42d-00cf4fc96401", title: "Summarize benchmark logs & verify SHA-256 checksums",
                    requester: "daydreams-ops", status: "running",
                    rewardMicroUSD: 2_500_000, formattedRewardUSD: "$2.50",
                    progress: 0.65, canCancel: true, canAccept: false,
                    createdAt: RegentsTimestamp.format(now.addingTimeInterval(-420)),
                    expiresAt: RegentsTimestamp.format(now.addingTimeInterval(1_380)),
                    detail: "Running locally via Cloak worker",
                    opKind: "submitWork"
                ),
                CloakTaskmarketTask(
                    id: "6f9619ff-8b86-d011-b42d-00cf4fc96402", title: "Verify ERC-20 calldata & generate unit test patch",
                    requester: "base-bounties", status: "offered",
                    rewardMicroUSD: 9_500_000, formattedRewardUSD: "$9.50",
                    progress: nil, canCancel: true, canAccept: true,
                    createdAt: RegentsTimestamp.format(now.addingTimeInterval(-120)),
                    expiresAt: RegentsTimestamp.format(now.addingTimeInterval(900)),
                    detail: "Awaiting approval · fee cap $0.05",
                    opKind: "claimTask"
                )
            ]
        ) : nil
        let demoDarkbloom = CloakDarkbloomMonitor(
            state: "running", servingMode: "network", providerStatus: "online",
            routableModelCount: 2, linked: true,
            providerName: "sean-mac-studio", version: "0.9.14",
            memoryUsedGB: 21.4, memoryBudgetGB: 44.0, cloakMemoryGB: 8.2,
            totalRAMGB: 64.0, idleMaxRAMGB: 40,
            localBurstYielded: false, handoffNote: nil,
            tokensPerSecond: 46.8, activeRequests: 2, requestsServed: 48, outputTokens: 184_200,
            uptimeSeconds: 16_920,
            sessionStartedAt: RegentsTimestamp.format(now.addingTimeInterval(-16_920)),
            lastHeartbeatAt: RegentsTimestamp.format(now.addingTimeInterval(-2)),
            sessionEarnedMicroUSD: 3_400_000, todayEarnedMicroUSD: 6_850_000,
            weekEarnedMicroUSD: 28_400_000, lifetimeEarnedMicroUSD: 142_900_000,
            payoutBalanceMicroUSD: 19_250_000, settledRecords: 312,
            pausedByQoS: false, qosReason: nil,
            pauseOnBattery: true, pauseOnHighThermal: true, quietHoursEnabled: false,
            models: [
                .init(id: "qwen3.8-27b-q4", displayName: "Qwen 3.8 27B", quantization: "Q4_K_M", memoryGB: 17.2, sizeGB: 16.4, downloaded: true, serving: true, loaded: true, registration: "routable", compactRate: "$0.08 / $0.24 /M"),
                .init(id: "qwen3-8b-q4", displayName: "Qwen 3 8B Fast", quantization: "Q4_K_M", memoryGB: 4.2, sizeGB: 4.6, downloaded: true, serving: true, loaded: true, registration: "routable", compactRate: "$0.03 / $0.09 /M"),
                .init(id: "llama3.3-70b", displayName: "Llama 3.3 70B", quantization: "Q4_K_M", memoryGB: 42.5, sizeGB: 41.0, downloaded: true, serving: false, loaded: false, registration: nil, compactRate: "$0.14 / $0.40 /M")
            ],
            activeOperation: nil
        )
        let demoDarkbloomHistory: [DarkbloomTelemetrySample] = [31.2, 34.8, 36.1, 41.5, 44.0, 42.3, 45.9, 48.2, 46.4, 44.7, 47.1, 46.8].enumerated().map { idx, tps in
            DarkbloomTelemetrySample(
                timestamp: now.addingTimeInterval(Double(idx - 11) * 5),
                tokensPerSecond: tps,
                memoryUsedGB: 21.4,
                requestsServed: 37 + idx,
                activeRequests: idx.isMultiple(of: 2) ? 2 : 1,
                isServing: true
            )
        }
        let control = CloakRemoteControlStatus(
            platform: .macos, deviceName: "Sean’s Mac Studio", securityProfile: .privateCloud, appsPaused: false, connectedAppCount: 2,
            earn: .init(providers: [
                .init(id: "darkbloom", name: "Darkbloom", status: "serving", canControl: true, activeModel: "Qwen 3.8 27B", requestsServed: 48, earnedMicroUSD: 3_400_000, formattedEarnedUSD: "$3.40", settlement: "0% Regents cut · EigenLayer", detail: "Serving idle compute"),
                .init(id: "antseed", name: "Antseed", status: "coming_soon", canControl: false, settlement: "P2P USDC on Base", detail: "Peer-to-peer AI inference marketplace")
            ]),
            taskmarket: taskmarket,
            darkbloom: demoDarkbloom,
            updatedAt: summary.generatedAt
        )
        cloak.transport.seedPreviewCompanion(summary: summary, approvals: [approval], control: control, darkbloomHistory: demoDarkbloomHistory)
    }

    private static func routeForPreview(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, onAppLock: () -> Void
    ) {
        switch mode {
        case .wallet:
            router.selectedTab = .wallet
        case .work, .workComingSoon, .darkbloomMonitor:
            router.selectedTab = .work
        case .agents:
            router.selectedTab = .agents
            router.selectedAgentsSection = .agents
        case .requests:
            router.selectedTab = .agents
            router.selectedAgentsSection = .requests
        case .requestDetail:
            router.selectedTab = .agents
            router.selectedAgentsSection = .requests
            router.deepLinkedPaymentRequestID = wallet.paymentRequests.first?.id
        case .writingTraining, .writingTrainingOutsideUS:
            router.selectedTab = .agents
            router.selectedAgentsSection = .agents
        case .settings, .inspector, .modelPicker, .signin, .extensionsShowcase, .commandPalette, .threadList, .accountCard,
             .v3UniversalQR, .v3ExpressFunding, .v3Shortfall, .v3SpendPolicy, .v3UnifiedActivity, .v3QRSignIn, .v3CloakApproval, .v3VaultGuardian, .controlDeck:
            router.pendingPreviewSheet = mode
        case .appLock:
            preferences.requireBiometricAppLock = true; onAppLock()
        case .chatEmpty, .chatPopulated:
            router.selectedTab = .chat
        }
    }
}
#endif
