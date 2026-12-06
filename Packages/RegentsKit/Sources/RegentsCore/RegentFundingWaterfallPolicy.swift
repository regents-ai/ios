import Foundation

// MARK: - Funding Rail & Express Method

/// Payment or inference rail that needs USDC funding before an action can execute.
public enum RegentFundingRail: String, Codable, Hashable, Sendable, CaseIterable {
    case baseSmartAccount = "base_smart_account"
    case veniceSignerEOA = "venice_signer_eoa"
    case cloakLocalVault = "cloak_local_vault"
    case agentWallet = "agent_wallet"

    public var displayName: String {
        switch self {
        case .baseSmartAccount: "Base Smart Account"
        case .veniceSignerEOA: "Venice Signer"
        case .cloakLocalVault: "Cloak on Mac"
        case .agentWallet: "Agent Wallet"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .baseSmartAccount: "creditcard.fill"
        case .veniceSignerEOA: "network.badge.shield.half.filled"
        case .cloakLocalVault: "desktopcomputer"
        case .agentWallet: "cpu"
        }
    }
}

/// Recommended external funding channel selected from device capabilities.
public enum RegentExpressFundingMethod: String, Codable, Hashable, Sendable {
    case coinbaseApp = "coinbase_app"
    case applePay = "apple_pay"
    case coinbaseHosted = "coinbase_hosted"

    public var displayName: String {
        switch self {
        case .coinbaseApp: "Coinbase App"
        case .applePay: "Apple Pay"
        case .coinbaseHosted: "Coinbase"
        }
    }

    public func buttonTitle(for amount: BaseUSDC) -> String {
        switch self {
        case .coinbaseApp: "Add \(amount.formattedUSD) via Coinbase App"
        case .applePay: "Add \(amount.formattedUSD) with Apple Pay"
        case .coinbaseHosted: "Add \(amount.formattedUSD) via Coinbase"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .coinbaseApp: "arrow.up.right.square.fill"
        case .applePay: "apple.logo"
        case .coinbaseHosted: "creditcard"
        }
    }
}

// MARK: - Funding Snapshot & Plan

/// Immutable inputs for the pure Just-in-Time Funding Waterfall planner.
public struct RegentFundingSnapshot: Equatable, Hashable, Sendable {
    /// Default Coinbase/Apple Pay minimum top-up ($5.00 USDC).
    public static let defaultMinimumExternalTopUp = BaseUSDC(microUnits: 5_000_000)

    public let targetRail: RegentFundingRail
    public let requiredAmount: BaseUSDC
    public let targetRailBalance: BaseUSDC
    public let smartAccountBalance: BaseUSDC
    public let targetRailSharesSmartAccount: Bool
    public let coinbaseAppInstalled: Bool
    public let applePayAvailable: Bool
    public let minimumExternalTopUp: BaseUSDC

    public init(
        targetRail: RegentFundingRail,
        requiredAmount: BaseUSDC,
        targetRailBalance: BaseUSDC,
        smartAccountBalance: BaseUSDC,
        targetRailSharesSmartAccount: Bool = false,
        coinbaseAppInstalled: Bool,
        applePayAvailable: Bool,
        minimumExternalTopUp: BaseUSDC = Self.defaultMinimumExternalTopUp
    ) {
        self.targetRail = targetRail
        self.requiredAmount = requiredAmount
        self.targetRailBalance = targetRailBalance
        self.smartAccountBalance = smartAccountBalance
        self.targetRailSharesSmartAccount = targetRailSharesSmartAccount || targetRail == .baseSmartAccount
        self.coinbaseAppInstalled = coinbaseAppInstalled
        self.applePayAvailable = applePayAvailable
        self.minimumExternalTopUp = minimumExternalTopUp
    }
}

/// Deterministic decision produced by `RegentFundingWaterfallPolicy.plan(_:)`.
public enum RegentFundingPlan: Equatable, Hashable, Sendable {
    /// Target rail already holds enough USDC — proceed directly to signing.
    case alreadyFunded(
        rail: RegentFundingRail,
        required: BaseUSDC,
        available: BaseUSDC
    )

    /// Target rail is short, but Base Smart Account holds enough to top it up atomically in one Slide-to-Sign.
    case atomicSmartAccountTopUp(
        targetRail: RegentFundingRail,
        required: BaseUSDC,
        targetRailBalance: BaseUSDC,
        transferFromSmartAccount: BaseUSDC,
        remainingSmartAccountBalance: BaseUSDC
    )

    /// Combined available liquidity is insufficient — user needs an exact shortfall top-up via Coinbase App2App or Apple Pay.
    case externalShortfallTopUp(
        targetRail: RegentFundingRail,
        required: BaseUSDC,
        availableAcrossRails: BaseUSDC,
        exactShortfall: BaseUSDC,
        recommendedTopUp: BaseUSDC,
        transferFromSmartAccountAfterTopUp: BaseUSDC,
        preferredMethod: RegentExpressFundingMethod,
        fallbackMethod: RegentExpressFundingMethod?
    )

    public var isReadyWithoutFunding: Bool {
        if case .alreadyFunded = self { return true }
        return false
    }

    public var requiresExternalCheckout: Bool {
        if case .externalShortfallTopUp = self { return true }
        return false
    }

    public var shortfallAmount: BaseUSDC {
        switch self {
        case .alreadyFunded:
            return .zero
        case .atomicSmartAccountTopUp(_, _, _, let transfer, _):
            return transfer
        case .externalShortfallTopUp(_, _, _, let exactShortfall, _, _, _, _):
            return exactShortfall
        }
    }
}

// MARK: - Pure Funding Waterfall Planner

/// Pure, side-effect-free planner that resolves how to fund any Base USDC action in the fewest steps:
/// 1. Already funded on the target rail -> sign immediately.
/// 2. Short on a secondary rail (e.g. Venice signer, Cloak Mac, Agent) with enough in Base Smart Account -> 1 Slide-to-Sign internal transfer.
/// 3. Short across all rails -> exact shortfall top-up via Coinbase App2App (when installed) or Apple Pay Guest Checkout.
public enum RegentFundingWaterfallPolicy {
    /// Computes the optimal funding plan from exact micro-USDC balances and device checkout capabilities.
    public static func plan(_ snapshot: RegentFundingSnapshot) -> RegentFundingPlan {
        // Step 1: Check target rail directly.
        if snapshot.targetRailBalance >= snapshot.requiredAmount {
            return .alreadyFunded(
                rail: snapshot.targetRail,
                required: snapshot.requiredAmount,
                available: snapshot.targetRailBalance
            )
        }

        let targetShortfall = snapshot.requiredAmount.subtractingClamped(snapshot.targetRailBalance)

        // Step 2: Check whether Base Smart Account can cover a separate rail's shortfall atomically.
        if !snapshot.targetRailSharesSmartAccount,
           snapshot.smartAccountBalance >= targetShortfall
        {
            return .atomicSmartAccountTopUp(
                targetRail: snapshot.targetRail,
                required: snapshot.requiredAmount,
                targetRailBalance: snapshot.targetRailBalance,
                transferFromSmartAccount: targetShortfall,
                remainingSmartAccountBalance: snapshot.smartAccountBalance.subtractingClamped(targetShortfall)
            )
        }

        // Step 3: Compute combined available liquidity without double-counting when target IS the Smart Account.
        let availableAcrossRails: BaseUSDC = if snapshot.targetRailSharesSmartAccount {
            snapshot.targetRailBalance
        } else {
            BaseUSDC.sum([snapshot.targetRailBalance, snapshot.smartAccountBalance])
        }

        let exactShortfall = snapshot.requiredAmount.subtractingClamped(availableAcrossRails)
        let roundedShortfall = ceilingToCents(exactShortfall)
        let recommendedTopUp = max(roundedShortfall, snapshot.minimumExternalTopUp)
        let transferAfterTopUp: BaseUSDC = snapshot.targetRailSharesSmartAccount ? .zero : targetShortfall

        let (preferred, fallback) = selectCheckoutMethods(
            coinbaseAppInstalled: snapshot.coinbaseAppInstalled,
            applePayAvailable: snapshot.applePayAvailable
        )

        return .externalShortfallTopUp(
            targetRail: snapshot.targetRail,
            required: snapshot.requiredAmount,
            availableAcrossRails: availableAcrossRails,
            exactShortfall: exactShortfall,
            recommendedTopUp: recommendedTopUp,
            transferFromSmartAccountAfterTopUp: transferAfterTopUp,
            preferredMethod: preferred,
            fallbackMethod: fallback
        )
    }

    /// Selects preferred and fallback express funding methods based on device capabilities.
    public static func selectCheckoutMethods(
        coinbaseAppInstalled: Bool,
        applePayAvailable: Bool
    ) -> (preferred: RegentExpressFundingMethod, fallback: RegentExpressFundingMethod?) {
        if coinbaseAppInstalled {
            return (.coinbaseApp, applePayAvailable ? .applePay : .coinbaseHosted)
        }
        if applePayAvailable {
            return (.applePay, .coinbaseHosted)
        }
        return (.coinbaseHosted, nil)
    }

    /// Rounds any sub-cent micro-USDC dust UP to the next whole cent (`10_000` micro-units = `$0.01`)
    /// so fiat checkout never underfunds an on-chain action by a fraction of a cent.
    public static func ceilingToCents(_ amount: BaseUSDC) -> BaseUSDC {
        let centUnits: UInt64 = 10_000
        let remainder = amount.microUnits % centUnits
        guard remainder > 0 else { return amount }
        let delta = centUnits - remainder
        let (rounded, overflow) = amount.microUnits.addingReportingOverflow(delta)
        return BaseUSDC(microUnits: overflow ? UInt64.max : rounded)
    }

    /// Produces up to 4 ascending top-up options starting with the exact/recommended shortfall,
    /// followed by convenient round USD milestones (`$10`, `$25`, `$50`, `$100`).
    public static func suggestedTopUpPresets(
        for exactShortfall: BaseUSDC,
        minimum: BaseUSDC = RegentFundingSnapshot.defaultMinimumExternalTopUp
    ) -> [BaseUSDC] {
        let baseline = max(ceilingToCents(exactShortfall), minimum)
        let milestones: [BaseUSDC] = [
            BaseUSDC(microUnits: 10_000_000),
            BaseUSDC(microUnits: 25_000_000),
            BaseUSDC(microUnits: 50_000_000),
            BaseUSDC(microUnits: 100_000_000),
        ]

        var result: [BaseUSDC] = [baseline]
        for candidate in milestones where candidate > baseline {
            result.append(candidate)
            if result.count == 4 { break }
        }
        return result
    }
}
