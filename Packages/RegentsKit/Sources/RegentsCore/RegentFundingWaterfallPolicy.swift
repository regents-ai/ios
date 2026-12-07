import Foundation

public enum RegentFundingRail: String, Codable, Hashable, Sendable, CaseIterable {
    case baseSmartAccount = "base_smart_account", veniceSignerEOA = "venice_signer_eoa"
    case cloakLocalVault = "cloak_local_vault", agentWallet = "agent_wallet"

    public var displayName: String {
        switch self {
        case .baseSmartAccount: "Base Smart Account"; case .veniceSignerEOA: "Venice Signer"
        case .cloakLocalVault: "Cloak Desktop"; case .agentWallet: "Agent Wallet"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .baseSmartAccount: "creditcard.fill"; case .veniceSignerEOA: "network.badge.shield.half.filled"
        case .cloakLocalVault: "desktopcomputer"; case .agentWallet: "cpu"
        }
    }
}

public enum RegentExpressFundingMethod: String, Codable, Hashable, Sendable {
    case coinbaseApp = "coinbase_app", applePay = "apple_pay", coinbaseHosted = "coinbase_hosted"

    public var displayName: String {
        switch self { case .coinbaseApp: "Coinbase App"; case .applePay: "Apple Pay"; case .coinbaseHosted: "Coinbase" }
    }

    public func buttonTitle(for amount: BaseUSDC) -> String {
        switch self {
        case .coinbaseApp: "Add \(amount.formattedUSD) via Coinbase App"
        case .applePay: "Add \(amount.formattedUSD) with Apple Pay"
        case .coinbaseHosted: "Add \(amount.formattedUSD) via Coinbase"
        }
    }

    public var systemSymbol: String {
        switch self { case .coinbaseApp: "arrow.up.right.square.fill"; case .applePay: "apple.logo"; case .coinbaseHosted: "creditcard" }
    }
}

public struct RegentFundingSnapshot: Equatable, Hashable, Sendable {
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
        targetRail: RegentFundingRail, requiredAmount: BaseUSDC, targetRailBalance: BaseUSDC,
        smartAccountBalance: BaseUSDC, targetRailSharesSmartAccount: Bool = false,
        coinbaseAppInstalled: Bool, applePayAvailable: Bool,
        minimumExternalTopUp: BaseUSDC = Self.defaultMinimumExternalTopUp
    ) {
        self.targetRail = targetRail; self.requiredAmount = requiredAmount
        self.targetRailBalance = targetRailBalance; self.smartAccountBalance = smartAccountBalance
        self.targetRailSharesSmartAccount = targetRailSharesSmartAccount || targetRail == .baseSmartAccount
        self.coinbaseAppInstalled = coinbaseAppInstalled; self.applePayAvailable = applePayAvailable
        self.minimumExternalTopUp = minimumExternalTopUp
    }
}

public enum RegentFundingPlan: Equatable, Hashable, Sendable {
    case alreadyFunded(rail: RegentFundingRail, required: BaseUSDC, available: BaseUSDC)
    case atomicSmartAccountTopUp(
        targetRail: RegentFundingRail, required: BaseUSDC, targetRailBalance: BaseUSDC,
        transferFromSmartAccount: BaseUSDC, remainingSmartAccountBalance: BaseUSDC
    )
    case externalShortfallTopUp(
        targetRail: RegentFundingRail, required: BaseUSDC, availableAcrossRails: BaseUSDC,
        exactShortfall: BaseUSDC, recommendedTopUp: BaseUSDC, transferFromSmartAccountAfterTopUp: BaseUSDC,
        preferredMethod: RegentExpressFundingMethod, fallbackMethod: RegentExpressFundingMethod?
    )

    public var isReadyWithoutFunding: Bool { if case .alreadyFunded = self { true } else { false } }
    public var requiresExternalCheckout: Bool { if case .externalShortfallTopUp = self { true } else { false } }

    public var shortfallAmount: BaseUSDC {
        switch self {
        case .alreadyFunded: .zero
        case .atomicSmartAccountTopUp(_, _, _, let transfer, _): transfer
        case .externalShortfallTopUp(_, _, _, let exactShortfall, _, _, _, _): exactShortfall
        }
    }
}

public enum RegentFundingWaterfallPolicy {
    public static func plan(_ snapshot: RegentFundingSnapshot) -> RegentFundingPlan {
        if snapshot.targetRailBalance >= snapshot.requiredAmount {
            return .alreadyFunded(rail: snapshot.targetRail, required: snapshot.requiredAmount, available: snapshot.targetRailBalance)
        }
        let targetShortfall = snapshot.requiredAmount.subtractingClamped(snapshot.targetRailBalance)
        if !snapshot.targetRailSharesSmartAccount, snapshot.smartAccountBalance >= targetShortfall {
            return .atomicSmartAccountTopUp(
                targetRail: snapshot.targetRail, required: snapshot.requiredAmount,
                targetRailBalance: snapshot.targetRailBalance, transferFromSmartAccount: targetShortfall,
                remainingSmartAccountBalance: snapshot.smartAccountBalance.subtractingClamped(targetShortfall)
            )
        }
        let availableAcrossRails = snapshot.targetRailSharesSmartAccount
            ? snapshot.targetRailBalance : BaseUSDC.sum([snapshot.targetRailBalance, snapshot.smartAccountBalance])
        let exactShortfall = snapshot.requiredAmount.subtractingClamped(availableAcrossRails)
        let recommendedTopUp = max(ceilingToCents(exactShortfall), snapshot.minimumExternalTopUp)
        let (preferred, fallback) = selectCheckoutMethods(coinbaseAppInstalled: snapshot.coinbaseAppInstalled, applePayAvailable: snapshot.applePayAvailable)
        return .externalShortfallTopUp(
            targetRail: snapshot.targetRail, required: snapshot.requiredAmount,
            availableAcrossRails: availableAcrossRails, exactShortfall: exactShortfall,
            recommendedTopUp: recommendedTopUp,
            transferFromSmartAccountAfterTopUp: snapshot.targetRailSharesSmartAccount ? .zero : targetShortfall,
            preferredMethod: preferred, fallbackMethod: fallback
        )
    }

    public static func selectCheckoutMethods(coinbaseAppInstalled: Bool, applePayAvailable: Bool) -> (preferred: RegentExpressFundingMethod, fallback: RegentExpressFundingMethod?) {
        if coinbaseAppInstalled { return (.coinbaseApp, applePayAvailable ? .applePay : .coinbaseHosted) }
        return applePayAvailable ? (.applePay, .coinbaseHosted) : (.coinbaseHosted, nil)
    }

    public static func ceilingToCents(_ amount: BaseUSDC) -> BaseUSDC {
        let centUnits: UInt64 = 10_000, remainder = amount.microUnits % centUnits
        guard remainder > 0 else { return amount }
        let (rounded, overflow) = amount.microUnits.addingReportingOverflow(centUnits - remainder)
        return BaseUSDC(microUnits: overflow ? UInt64.max : rounded)
    }

    public static func suggestedTopUpPresets(for exactShortfall: BaseUSDC, minimum: BaseUSDC = RegentFundingSnapshot.defaultMinimumExternalTopUp) -> [BaseUSDC] {
        let baseline = max(ceilingToCents(exactShortfall), minimum)
        var result = [baseline]
        for candidate in [10_000_000, 25_000_000, 50_000_000, 100_000_000].map({ BaseUSDC(microUnits: UInt64($0)) }) where candidate > baseline {
            result.append(candidate)
            if result.count == 4 { break }
        }
        return result
    }
}
