#if DEBUG
import Foundation
import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import RegentsWallet

enum UIPreviewMode: String {
    case chatEmpty = "chat-empty", chatPopulated = "chat-populated", wallet, agents, requests, inspector, settings, signin
    case requestDetail = "request-detail", controlDeck = "control-deck", extensionsShowcase = "extensions-showcase"
    case commandPalette = "command-palette", appLock = "app-lock", modelPicker = "model-picker"
    case writingTraining = "writing-training", writingTrainingOutsideUS = "writing-training-outside-us"
    case v3UniversalQR = "v3-universal-qr", v3ExpressFunding = "v3-express-funding", v3Shortfall = "v3-shortfall"
    case v3SpendPolicy = "v3-spend-policy", v3UnifiedActivity = "v3-unified-activity", v3QRSignIn = "v3-qr-signin"
    case v3CloakApproval = "v3-cloak-approval", v3VaultGuardian = "v3-vault-guardian"

    static let current: Self? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-ui-preview"), args.indices.contains(i + 1) else { return nil }
        return Self(rawValue: args[i + 1])
    }()
}

@MainActor
enum PreviewFixtures {
    static func populate(
        mode: UIPreviewMode, router: NavigationRouter, preferences: RegentPreferences,
        wallet: WalletStore, chat: ChatStore, agents: AgentsStore, cloak: CloakCompanionStore, onAppLock: () -> Void
    ) {
        var thread = ChatThread()
        if mode == .chatPopulated {
            thread.title = "A private Swift workspace"
            thread.messages = [ChatMessage(role: .user, text: "Where does this conversation run?"),
                ChatMessage(role: .assistant, text: "On this iPhone. Inkling reads the prompt and generates its answer locally."),
                ChatMessage(role: .user, text: "Show me a tiny Swift actor for keeping count."),
                ChatMessage(role: .assistant, text: "## A counter with isolated state\nEach call increments the count once, even when several tasks call it at the same time.\n\n```swift\nactor Counter {\n    private var count = 0\n\n    func next() -> Int {\n        count += 1\n        return count\n    }\n}\n```",
                    thinking: "The increment has no suspension point, so the actor can finish it in a single turn.", metrics: GenerationMetrics(tokensPerSecond: 24.8, generatedTokens: 103))]
        }
        var snapshot = InklingRuntimeSnapshot.initial()
        snapshot.phase = .ready; snapshot.footprintCurrentGB = 4.28; snapshot.footprintPeakGB = 4.85
        snapshot.physicalMemoryGB = 8; snapshot.thermalLabel = "Nominal"; snapshot.kvCacheTokens = 1_024
        snapshot.coldExpertHitRate = 0.91; snapshot.lastTokensPerSecond = 24.6
        let now = Date()
        let telemetry: [ChatStore.RuntimeTelemetryPoint] = mode == .controlDeck
            ? [18.4, 21.2, 22.8, 24.1, 25.4, 23.9, 26.2, 27.1, 25.8, 24.9, 26.7, 28.0, 27.3, 25.6, 24.8, 24.6]
                .enumerated().map { .init(timestamp: now.addingTimeInterval(Double($0 - 16) * 1.5), tokensPerSecond: $1, footprintGB: 3.1 + Double($0 % 4) * 0.08) } : []

        chat.seedPreviewChat(threads: [thread], selectedThreadID: thread.id, modelInstallState: .installed(totalBytes: 9_450_000_000, fileCount: 72),
            engineSnapshot: snapshot, telemetryHistory: telemetry,
            veniceModels: [VeniceModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", tier: .private, offline: false, remapped: false, contextTokens: 131_072, inputUSDPerMillion: 1, outputUSDPerMillion: 3),
                           VeniceModel(id: "qwen3-tee", name: "Qwen 3", tier: .tee, offline: false, remapped: false, contextTokens: 32_768, inputUSDPerMillion: 1, outputUSDPerMillion: 2)],
            boundlessModels: [BoundlessModel(id: "meta/Llama-3.3-70B", ownedBy: "Meta", inputUSDPerMillion: 1, outputUSDPerMillion: 3)],
            localMemory: mode == .settings ? .init(userProfile: "Use Swift for code examples.", memoryNotes: "Prefer short explanations.") : nil)

        switch mode {
        case .wallet, .agents, .requests: router.selectedTab = AppTab(rawValue: mode.rawValue) ?? .wallet; seedAccount(wallet: wallet, agents: agents, cloak: cloak, now: now)
        case .requestDetail: router.selectedTab = .requests; seedAccount(wallet: wallet, agents: agents, cloak: cloak, now: now); router.deepLinkedPaymentRequestID = wallet.paymentRequests.first?.id
        case .writingTraining, .writingTrainingOutsideUS: router.selectedTab = .agents; seedAccount(wallet: wallet, agents: agents, cloak: cloak, now: now)
        case .settings, .inspector, .modelPicker, .signin, .extensionsShowcase, .commandPalette, .v3UniversalQR, .v3ExpressFunding, .v3Shortfall, .v3SpendPolicy, .v3UnifiedActivity, .v3QRSignIn, .v3CloakApproval, .v3VaultGuardian:
            seedAccount(wallet: wallet, agents: agents, cloak: cloak, now: now); router.pendingPreviewSheet = mode
        case .controlDeck: seedCompanion(cloak: cloak, now: now); router.pendingPreviewSheet = mode
        case .appLock: seedAccount(wallet: wallet, agents: agents, cloak: cloak, now: now); preferences.requireBiometricAppLock = true; onAppLock()
        case .chatEmpty, .chatPopulated: seedCompanion(cloak: cloak, now: now)
        }
    }

    static func presentInitialPreviewSheet(router: NavigationRouter, wallet: WalletStore, cloak: CloakCompanionStore) {
        guard let mode = router.pendingPreviewSheet else { return }; router.pendingPreviewSheet = nil
        switch mode {
        case .controlDeck: router.present(.controlDeck); case .inspector: router.present(.inferenceInspector); case .modelPicker: router.present(.modelPicker)
        case .settings: router.present(.settings); case .signin: router.present(.signIn); case .extensionsShowcase: router.present(.extensionsShowcase)
        case .commandPalette: router.present(.commandPalette); case .v3UniversalQR: router.present(.qrScanner); case .v3ExpressFunding: router.present(.expressFunding)
        case .v3UnifiedActivity: router.present(.unifiedActivity); case .v3VaultGuardian: router.present(.vaultGuardian)
        case .v3Shortfall: router.present(.fundingShortfall(.veniceTopUp(requiredAmount: BaseUSDC(microUnits: 25_000_000), signerBalance: BaseUSDC(microUnits: 4_500_000), smartAccountBalance: BaseUSDC(microUnits: 1_248_500_000), signerAddress: wallet.session?.ownerEOAAddress, smartAccountAddress: wallet.session?.smartAccountAddress)))
        case .v3SpendPolicy: if let p = wallet.spendPolicies.first { router.present(.spendPolicy(p)) }
        case .v3QRSignIn: router.present(.qrSignInApproval(RegentQRSignInChallenge(challengeId: "qr_regents_9f8e7d6c5b4a", target: .regentsWeb, origin: "regents.sh", deviceName: "Safari on Mac Studio", locationHint: "San Francisco, CA", expiresAt: RegentsTimestamp.format(Date().addingTimeInterval(240)), status: .pending)))
        case .v3CloakApproval: if let a = cloak.pendingApprovals.first { router.present(.cloakRemoteApproval(a)) }
        default: break
        }
    }

    private static func seedCompanion(cloak: CloakCompanionStore, now: Date) {
        let summary = CloakLocalWalletsSummary(generatedAt: RegentsTimestamp.format(now), deviceName: "Sean’s Mac Studio", securityProfile: .privateCloud, totalSpendableMicroUSD: 68_400_000, formattedTotalUSD: "$68.40", isLowBalance: false,
            boundless: .init(status: .ready, depositAddress: "0xB001000000000000000000000000000000001234", walletBalanceMicroUSD: 14_200_000, activeDepositMicroUSD: 5_000_000, totalMicroUSD: 19_200_000, canRefill: true),
            surplus: .init(status: .ready, depositAddress: "0x5002000000000000000000000000000000005678", walletBalanceMicroUSD: 28_500_000, apiCreditMicroUSD: 0, totalMicroUSD: 28_500_000, canRefill: true),
            venice: .init(status: .ready, depositAddress: "0x7003000000000000000000000000000000009ABC", walletBalanceMicroUSD: 8_200_000, usdCreditMicroUSD: 12_500_000, diemCreditMicroUSD: 0, totalMicroUSD: 20_700_000, canRefill: true),
            arc: .init(status: .idle, depositAddress: "0xA00400000000000000000000000000000000DEF0", erc20BalanceMicroUSD: 0, gatewayBalanceMicroUSD: 0, totalMicroUSD: 0, pendingCCTPBurns: 0, bridgeAvailable: true, canRefill: true),
            shielded: .init(status: .ready, torPosture: .connected, noteCount: 3, shieldedBalanceText: "0.42 ETH", isAvailable: true))
        let approval = CloakRemoteApprovalRequest(id: UUID(uuidString: "A1100000-0000-0000-0000-000000000001") ?? UUID(), kind: .arcBridge, title: "Arc Bridge to Base",
            summary: "Bridge 150.00 USDC from Cloak Desktop’s Arc Gateway wallet to your Base Smart Account.", amountMicroUSD: 150_000_000, formattedAmount: "$150.00 USDC",
            sourceRail: "arc", destinationRail: "base", destinationAddress: "0x71C9000000000000000000000000000000004F2A", reason: "Exceeds $50 desktop auto-approve limit",
            deviceName: "Sean’s Mac Studio", status: .pending, createdAt: RegentsTimestamp.format(now.addingTimeInterval(-30)), expiresAt: RegentsTimestamp.format(now.addingTimeInterval(270)), challengeNonce: "preview-nonce-9f8e7d6c5b4a")
        cloak.transport.seedPreviewCompanion(summary: summary, approvals: [approval])
    }

    private static func seedAccount(wallet: WalletStore, agents: AgentsStore, cloak: CloakCompanionStore, now: Date) {
        let addr = "0x71C9000000000000000000000000000000004F2A", eoa = "0xB453000000000000000000000000000000001Ac0"
        let agent: (String, String, AgentKind, String) -> MobileAgent = {
            MobileAgent(id: $0, name: $1, kind: $2, walletAddress: "0x" + String(repeating: $0, count: 40), trust: .paired, addedAt: now.addingTimeInterval(-86_400).ISO8601Format(), usdcBalance: $3)
        }
        let treasury = agent("1", "Treasury Sentinel", .hermes, "420.00"), research = agent("2", "Research Scout", .muse, "85.50"), keeper = agent("3", "Onchain Keeper", .other, "150.00")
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
                linkedWallets: [RegentsLinkedWallet(address: addr, label: "Base Smart Account", kind: .smartAccount, chainId: 8453, isPrimary: true), RegentsLinkedWallet(address: eoa, label: "Venice Signer", kind: .embedded, chainId: 8453), RegentsLinkedWallet(address: "0x5002000000000000000000000000000000005678", label: "Cloak Desktop Surplus", kind: .hardware, chainId: 8453)],
                pairedDevices: [RegentsPairedDevice(id: "dev_mac", name: "Sean’s Mac Studio", kind: .cloakMac, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-120)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 7))), RegentsPairedDevice(id: "dev_web", name: "regents.sh · Safari", kind: .web, lastSeenAt: RegentsTimestamp.format(now.addingTimeInterval(-900)), pairedAt: RegentsTimestamp.format(now.addingTimeInterval(-86_400 * 2)))], source: .regentsBridge),
            spendPolicies: [RegentSpendPolicy(subjectId: treasury.id, subjectName: treasury.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 25_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 10_000_000), spentTodayUSDC: BaseUSDC(microUnits: 7_500_000)), RegentSpendPolicy(subjectId: research.id, subjectName: research.name, dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 5_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 5_000_000), spentTodayUSDC: BaseUSDC(microUnits: 1_250_000))],
            unifiedActivity: [
                UnifiedActivityItem(id: "act_1", kind: .onramp, title: "Coinbase Deposit", subtitle: "Apple Pay Guest Checkout", status: .complete, direction: .in, amountUSDC: "250.00", amountMicroUSDC: 250_000_000, counterparty: "Coinbase", txHash: tx("1"), baseScanUrl: "https://basescan.org/tx/\(tx("1"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-1_800))),
                UnifiedActivityItem(id: "act_2", kind: .paymentRequest, title: "Treasury Sentinel", subtitle: "Compute refill — Venice TEE batch", status: .complete, direction: .out, amountUSDC: "45.00", amountMicroUSDC: 45_000_000, counterparty: "0x1111…1111", txHash: tx("2"), baseScanUrl: "https://basescan.org/tx/\(tx("2"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-7_200))),
                UnifiedActivityItem(id: "act_3", kind: .refill, title: "Cloak Surplus Refill", subtitle: "Sean’s Mac Studio · Base USDC", status: .complete, direction: .out, amountUSDC: "25.00", amountMicroUSDC: 25_000_000, counterparty: "0x5002…5678", txHash: tx("3"), baseScanUrl: "https://basescan.org/tx/\(tx("3"))", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-28_800))),
                UnifiedActivityItem(id: "act_4", kind: .refill, title: "Venice x402 Credit", subtitle: "Private TEE inference balance", status: .pending, direction: .out, amountUSDC: "10.00", amountMicroUSDC: 10_000_000, counterparty: "Venice AI", timestamp: RegentsTimestamp.format(now.addingTimeInterval(-86_400)))
            ],
            paymentRequests: [req(treasury, 45, "Compute refill — Venice TEE batch", .waiting, 480), req(research, 12, "Research summary", .paid, 86_400), req(keeper, 8, "Additional monitoring", .declined, 172_800)])
        seedCompanion(cloak: cloak, now: now)
    }
}
#endif
