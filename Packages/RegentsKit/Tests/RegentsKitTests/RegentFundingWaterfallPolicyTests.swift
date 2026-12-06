import Foundation
import RegentsCore
import Testing

@Suite("RegentFundingWaterfallPolicy")
struct RegentFundingWaterfallPolicyTests {
    private func usdc(_ raw: String) -> BaseUSDC {
        BaseUSDC.parse(raw, allowZero: true) ?? .zero
    }

    @Test("Target rail already funded proceeds directly without top-up")
    func alreadyFundedOnTargetRail() {
        let smartExact = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .baseSmartAccount,
                requiredAmount: usdc("25.00"),
                targetRailBalance: usdc("25.00"),
                smartAccountBalance: usdc("25.00"),
                coinbaseAppInstalled: true,
                applePayAvailable: true
            )
        )
        #expect(smartExact == .alreadyFunded(rail: .baseSmartAccount, required: usdc("25.00"), available: usdc("25.00")))
        #expect(smartExact.isReadyWithoutFunding)
        #expect(smartExact.shortfallAmount == .zero)

        let veniceSurplus = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .veniceSignerEOA,
                requiredAmount: usdc("5.00"),
                targetRailBalance: usdc("12.50"),
                smartAccountBalance: usdc("0.00"),
                coinbaseAppInstalled: false,
                applePayAvailable: true
            )
        )
        #expect(veniceSurplus == .alreadyFunded(rail: .veniceSignerEOA, required: usdc("5.00"), available: usdc("12.50")))
    }

    @Test("Secondary rail shortfall covered by Base Smart Account plans atomic Slide-to-Sign transfer")
    func atomicSmartAccountTopUpForVeniceAndCloak() {
        let venicePlan = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .veniceSignerEOA,
                requiredAmount: usdc("10.00"),
                targetRailBalance: usdc("2.50"),
                smartAccountBalance: usdc("40.00"),
                coinbaseAppInstalled: true,
                applePayAvailable: true
            )
        )
        #expect(
            venicePlan == .atomicSmartAccountTopUp(
                targetRail: .veniceSignerEOA,
                required: usdc("10.00"),
                targetRailBalance: usdc("2.50"),
                transferFromSmartAccount: usdc("7.50"),
                remainingSmartAccountBalance: usdc("32.50")
            )
        )
        #expect(!venicePlan.requiresExternalCheckout)
        #expect(venicePlan.shortfallAmount == usdc("7.50"))

        let cloakPlan = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .cloakLocalVault,
                requiredAmount: usdc("15.00"),
                targetRailBalance: usdc("0.00"),
                smartAccountBalance: usdc("15.00"),
                coinbaseAppInstalled: false,
                applePayAvailable: true
            )
        )
        #expect(
            cloakPlan == .atomicSmartAccountTopUp(
                targetRail: .cloakLocalVault,
                required: usdc("15.00"),
                targetRailBalance: .zero,
                transferFromSmartAccount: usdc("15.00"),
                remainingSmartAccountBalance: .zero
            )
        )
    }

    @Test("Smart Account target rail never double-counts its own balance")
    func neverDoubleCountsSmartAccountBalance() {
        let plan = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .baseSmartAccount,
                requiredAmount: usdc("30.00"),
                targetRailBalance: usdc("20.00"),
                smartAccountBalance: usdc("20.00"),
                coinbaseAppInstalled: true,
                applePayAvailable: true
            )
        )
        #expect(
            plan == .externalShortfallTopUp(
                targetRail: .baseSmartAccount,
                required: usdc("30.00"),
                availableAcrossRails: usdc("20.00"),
                exactShortfall: usdc("10.00"),
                recommendedTopUp: usdc("10.00"),
                transferFromSmartAccountAfterTopUp: .zero,
                preferredMethod: .coinbaseApp,
                fallbackMethod: .applePay
            )
        )
        #expect(plan.requiresExternalCheckout)
    }

    @Test("Partial secondary rail + partial Smart Account computes exact external shortfall and post-topup transfer")
    func combinedSecondaryAndSmartAccountShortfall() {
        let plan = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .veniceSignerEOA,
                requiredAmount: usdc("20.00"),
                targetRailBalance: usdc("3.00"),
                smartAccountBalance: usdc("9.00"),
                coinbaseAppInstalled: false,
                applePayAvailable: true
            )
        )
        #expect(
            plan == .externalShortfallTopUp(
                targetRail: .veniceSignerEOA,
                required: usdc("20.00"),
                availableAcrossRails: usdc("12.00"),
                exactShortfall: usdc("8.00"),
                recommendedTopUp: usdc("8.00"),
                transferFromSmartAccountAfterTopUp: usdc("17.00"),
                preferredMethod: .applePay,
                fallbackMethod: .coinbaseHosted
            )
        )
    }

    @Test("Sub-cent shortfall rounds up to cents and respects minimum external checkout amount")
    func subCentCeilingAndMinimumClamp() {
        #expect(RegentFundingWaterfallPolicy.ceilingToCents(usdc("1.000001")) == usdc("1.01"))
        #expect(RegentFundingWaterfallPolicy.ceilingToCents(usdc("7.25")) == usdc("7.25"))
        #expect(RegentFundingWaterfallPolicy.ceilingToCents(.zero) == .zero)

        let tinyShortfallPlan = RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: .baseSmartAccount,
                requiredAmount: usdc("10.50"),
                targetRailBalance: usdc("9.25"),
                smartAccountBalance: usdc("9.25"),
                coinbaseAppInstalled: false,
                applePayAvailable: false,
                minimumExternalTopUp: usdc("5.00")
            )
        )
        #expect(
            tinyShortfallPlan == .externalShortfallTopUp(
                targetRail: .baseSmartAccount,
                required: usdc("10.50"),
                availableAcrossRails: usdc("9.25"),
                exactShortfall: usdc("1.25"),
                recommendedTopUp: usdc("5.00"),
                transferFromSmartAccountAfterTopUp: .zero,
                preferredMethod: .coinbaseHosted,
                fallbackMethod: nil
            )
        )
    }

    @Test("Suggested top-up presets start at exact/minimum shortfall and stay sorted and deduplicated")
    func suggestedTopUpPresets() {
        let small = RegentFundingWaterfallPolicy.suggestedTopUpPresets(for: usdc("2.40"))
        #expect(small == [usdc("5.00"), usdc("10.00"), usdc("25.00"), usdc("50.00")])

        let mid = RegentFundingWaterfallPolicy.suggestedTopUpPresets(for: usdc("14.351"))
        #expect(mid == [usdc("14.36"), usdc("25.00"), usdc("50.00"), usdc("100.00")])

        let large = RegentFundingWaterfallPolicy.suggestedTopUpPresets(for: usdc("120.00"))
        #expect(large == [usdc("120.00")])
    }
}
