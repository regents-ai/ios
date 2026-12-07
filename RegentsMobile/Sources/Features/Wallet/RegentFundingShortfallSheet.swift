import PassKit
import RegentsCore
import RegentsWallet
import SwiftUI

// MARK: - Reusable Context

/// Describes any USDC-funded action (Send USDC, Venice x402 Top-Up, Agent Payment Request, or Cloak/Agent Refill)
/// so `RegentFundingShortfallBanner` and `RegentFundingShortfallSheet` can resolve funding inline.
struct RegentFundingShortfallContext: Identifiable, Equatable, Sendable {
    let id = UUID()
    let actionTitle: String
    let targetRail: RegentFundingRail
    let requiredAmount: BaseUSDC
    let targetRailBalance: BaseUSDC
    let smartAccountBalance: BaseUSDC
    let targetRailSharesSmartAccount: Bool
    let destinationAddress: EVMAddress?

    init(
        actionTitle: String,
        targetRail: RegentFundingRail,
        requiredAmount: BaseUSDC,
        targetRailBalance: BaseUSDC,
        smartAccountBalance: BaseUSDC,
        targetRailSharesSmartAccount: Bool = false,
        destinationAddress: EVMAddress? = nil
    ) {
        self.actionTitle = actionTitle
        self.targetRail = targetRail
        self.requiredAmount = requiredAmount
        self.targetRailBalance = targetRailBalance
        self.smartAccountBalance = smartAccountBalance
        self.targetRailSharesSmartAccount = targetRailSharesSmartAccount || targetRail == .baseSmartAccount
        self.destinationAddress = destinationAddress
    }

    /// Convenience builder for Send Base USDC & Agent Payment Requests debited from Base Smart Account.
    static func smartAccountAction(
        title: String,
        requiredAmount: BaseUSDC,
        smartAccountBalance: BaseUSDC
    ) -> Self {
        Self(
            actionTitle: title,
            targetRail: .baseSmartAccount,
            requiredAmount: requiredAmount,
            targetRailBalance: smartAccountBalance,
            smartAccountBalance: smartAccountBalance,
            targetRailSharesSmartAccount: true,
            destinationAddress: nil
        )
    }

    /// Convenience builder for Venice x402 Top-Ups signed by the owner EOA with optional atomic Smart Account refill.
    static func veniceTopUp(
        requiredAmount: BaseUSDC,
        signerBalance: BaseUSDC,
        smartAccountBalance: BaseUSDC,
        signerAddress: EVMAddress?,
        smartAccountAddress: EVMAddress?
    ) -> Self {
        let sameWallet = if let signerAddress, let smartAccountAddress {
            signerAddress.lowercased == smartAccountAddress.lowercased
        } else {
            false
        }
        return Self(
            actionTitle: "Top Up Venice",
            targetRail: .veniceSignerEOA,
            requiredAmount: requiredAmount,
            targetRailBalance: signerBalance,
            smartAccountBalance: smartAccountBalance,
            targetRailSharesSmartAccount: sameWallet,
            destinationAddress: signerAddress
        )
    }

    func plan(
        coinbaseAppInstalled: Bool,
        applePayAvailable: Bool,
        minimumExternalTopUp: BaseUSDC = RegentFundingSnapshot.defaultMinimumExternalTopUp
    ) -> RegentFundingPlan {
        RegentFundingWaterfallPolicy.plan(
            RegentFundingSnapshot(
                targetRail: targetRail,
                requiredAmount: requiredAmount,
                targetRailBalance: targetRailBalance,
                smartAccountBalance: smartAccountBalance,
                targetRailSharesSmartAccount: targetRailSharesSmartAccount,
                coinbaseAppInstalled: coinbaseAppInstalled,
                applePayAvailable: applePayAvailable,
                minimumExternalTopUp: minimumExternalTopUp
            )
        )
    }
}

// MARK: - Inline Shortfall Banner (Drop-in for Send USDC, Venice Top-Up & Payment Requests)

/// Compact inline notice shown inside a payment form whenever the target rail is short,
/// opening `RegentFundingShortfallSheet` in one tap without abandoning the user's draft.
struct RegentFundingShortfallBanner: View {
    let plan: RegentFundingPlan
    let onResolve: () -> Void

    @Environment(\.regentChapter) private var chapter

    var body: some View {
        switch plan {
        case .alreadyFunded:
            EmptyView()
        case .atomicSmartAccountTopUp(let rail, _, _, let transfer, _):
            bannerCard(
                symbol: "arrow.left.arrow.right.circle.fill",
                tone: chapter.key,
                headline: "Move \(transfer.formattedUSD) from Smart Account",
                detail: "\(rail.displayName) is short by \(transfer.formattedUSD). Cover it in one Slide-to-Sign.",
                ctaTitle: "Top Up & Continue"
            )
        case .externalShortfallTopUp(_, _, _, let exactShortfall, let recommended, _, let preferred, _):
            bannerCard(
                symbol: "plus.circle.fill",
                tone: Color.regentWarning,
                headline: "\(exactShortfall.formattedUSD) USDC short",
                detail: "Add \(recommended.formattedUSD) with \(preferred.displayName) to finish without leaving this flow.",
                ctaTitle: preferred.buttonTitle(for: recommended)
            )
        }
    }

    private func bannerCard(
        symbol: String,
        tone: Color,
        headline: String,
        detail: String,
        ctaTitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                Image(systemName: symbol)
                    .font(.regentIconMedium)
                    .foregroundStyle(tone)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(headline)
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                    Text(detail)
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(ctaTitle, action: onResolve)
                .buttonStyle(RegentSecondaryButtonStyle())
        }
        .regentCard(padding: RegentSpacing.cardInset)
    }
}

// MARK: - Just-in-Time Funding Waterfall Sheet

/// Reusable modal sheet implementing the Just-in-Time Funding Waterfall:
/// - Already funded -> 1-tap Continue
/// - Covered by Base Smart Account -> 1 Slide-to-Sign atomic internal transfer
/// - External shortfall -> Exact/recommended top-up via Coinbase App2App or Apple Pay Guest Checkout
struct RegentFundingShortfallSheet: View {
    @Bindable var model: AppModel
    let context: RegentFundingShortfallContext
    var onAtomicTransfer: ((BaseUSDC) async throws -> Void)?
    let onFunded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var coinbaseApp: CoinbaseAppCheckout.Installation = .unavailable
    @State private var applePayAvailable = false
    @State private var selectedTopUpAmount: BaseUSDC?
    @State private var countryCode = Locale.current.region?.identifier ?? "US"
    @State private var subdivision: String = UserDefaults.standard.string(forKey: "regents.ramp.lastSubdivision") ?? ""
    @State private var options: RampOptions?
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var isLaunchingCheckout = false
    @State private var localError: String?
    @State private var guestCheckoutURL: ShortfallCheckoutURL?
    @State private var selectionTicks = 0
    @Namespace private var shortfallPresetIndicator

    private var plan: RegentFundingPlan {
        context.plan(
            coinbaseAppInstalled: coinbaseApp == .current,
            applePayAvailable: applePayAvailable
        )
    }

    private var needsStateCode: Bool {
        countryCode == "US" && subdivision.trimmingCharacters(in: .whitespacesAndNewlines).count != 2
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                    switch plan {
                    case .alreadyFunded(let rail, let required, let available):
                        alreadyFundedContent(rail: rail, required: required, available: available)
                    case .atomicSmartAccountTopUp(let rail, let required, let railBal, let transfer, let remaining):
                        atomicTransferContent(
                            rail: rail,
                            required: required,
                            railBalance: railBal,
                            transferAmount: transfer,
                            remainingSmartAccount: remaining
                        )
                    case .externalShortfallTopUp(
                        let rail,
                        let required,
                        let availableAcross,
                        let exactShortfall,
                        let recommendedTopUp,
                        let transferAfter,
                        let preferred,
                        let fallback
                    ):
                        externalTopUpContent(
                            rail: rail,
                            required: required,
                            availableAcross: availableAcross,
                            exactShortfall: exactShortfall,
                            recommendedTopUp: recommendedTopUp,
                            transferAfter: transferAfter,
                            preferred: preferred,
                            fallback: fallback
                        )
                    }

                    if let localError {
                        Text(localError)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(RegentSpacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .regentBackdrop(.glows)
            .foregroundStyle(.regentText)
            .navigationTitle("Cover Shortfall")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(slidePhase == .signing || isLaunchingCheckout)
                }
            }
            .task {
                detectCapabilities()
                await preloadOptionsIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    detectCapabilities()
                }
            }
            .sheet(item: $guestCheckoutURL, onDismiss: {
                Task {
                    await model.refreshPortfolio()
                    await model.refreshRampActivity()
                    onFunded()
                    dismiss()
                }
            }) { link in
                GuestApplePayCheckout(url: link.url) {
                    guestCheckoutURL = nil
                }
            }
            .sensoryFeedback(.selection, trigger: selectionTicks)
        }
        .interactiveDismissDisabled(slidePhase == .signing || isLaunchingCheckout)
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }
        .regentSheet(detents: [.medium, .large])
    }

    // MARK: - Case 1: Already Funded

    private func alreadyFundedContent(rail: RegentFundingRail, required: BaseUSDC, available: BaseUSDC) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.lg) {
            VStack(spacing: RegentSpacing.sm) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.regentIconLarge)
                    .foregroundStyle(Color.regentSuccess)
                    .accessibilityHidden(true)
                Text("Ready for \(context.actionTitle)")
                    .font(.regentDisplay(22, relativeTo: .title2))
                    .foregroundStyle(.regentText)
                    .multilineTextAlignment(.center)
                Text("\(rail.displayName) already covers \(required.formattedUSD) USDC.")
                    .font(.regentBody(15, relativeTo: .body))
                    .foregroundStyle(Color.regentTextMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)

            RegentHairlines {
                RegentFactRow("Required", value: "\(required.formattedUSD) USDC", mono: true)
                RegentFactRow("Available", value: "\(available.formattedUSD) USDC", mono: true)
            }

            Button("Continue") {
                onFunded()
                dismiss()
            }
            .buttonStyle(RegentPrimaryButtonStyle())
        }
    }

    // MARK: - Case 2: Atomic Smart Account Top-Up (1 Slide-to-Sign)

    private func atomicTransferContent(
        rail: RegentFundingRail,
        required: BaseUSDC,
        railBalance: BaseUSDC,
        transferAmount: BaseUSDC,
        remainingSmartAccount: BaseUSDC
    ) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.lg) {
            VStack(spacing: RegentSpacing.sm) {
                Text("One-step funding")
                    .regentEyebrowStyle(13)
                Text(transferAmount.formattedUSD)
                    .font(.regentNumeral(52, relativeTo: .largeTitle))
                    .foregroundStyle(.regentAccent)
                    .monospacedDigit()
                Text("Move from your Base Smart Account to \(rail.displayName) with zero gas fees.")
                    .font(.regentBody(15, relativeTo: .body))
                    .foregroundStyle(Color.regentTextMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            RegentHairlines {
                RegentFactRow("Action", value: context.actionTitle)
                RegentFactRow("Total needed", value: "\(required.formattedUSD) USDC", mono: true)
                RegentFactRow("On \(rail.displayName)", value: "\(railBalance.formattedUSD) USDC", mono: true)
                RegentFactRow("Move from Smart Account", value: "\(transferAmount.formattedUSD) USDC", mono: true)
                RegentFactRow("Smart Account after", value: "\(remainingSmartAccount.formattedUSD) USDC", mono: true)
            }

            RegentSlideToSignControl(
                label: "Slide to move \(transferAmount.formattedUSD)",
                biometricEnabled: model.requireBiometricForSigning,
                isDisabled: !model.allowsLiveActions || (onAtomicTransfer == nil && context.destinationAddress == nil),
                phase: slidePhase
            ) {
                Task { await executeAtomicTransfer(transferAmount) }
            }
        }
    }

    // MARK: - Case 3: External Shortfall Top-Up (Coinbase App2App / Apple Pay)

    private func externalTopUpContent(
        rail: RegentFundingRail,
        required: BaseUSDC,
        availableAcross: BaseUSDC,
        exactShortfall: BaseUSDC,
        recommendedTopUp: BaseUSDC,
        transferAfter: BaseUSDC,
        preferred: RegentExpressFundingMethod,
        fallback: RegentExpressFundingMethod?
    ) -> some View {
        let activeAmount = selectedTopUpAmount ?? recommendedTopUp
        let presets = RegentFundingWaterfallPolicy.suggestedTopUpPresets(for: exactShortfall)

        return VStack(alignment: .leading, spacing: RegentSpacing.lg) {
            VStack(spacing: RegentSpacing.sm) {
                Text("Exact shortfall")
                    .regentEyebrowStyle(13)
                HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                    Text(activeAmount.formattedUSD)
                        .font(.regentNumeral(48, relativeTo: .largeTitle))
                        .foregroundStyle(.regentAccent)
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: activeAmount)
                    Text("USDC")
                        .font(.regentNumeral(18, relativeTo: .title3))
                        .foregroundStyle(.regentKeyMuted)
                }
                Text("Add USDC to your Base Smart Account so \(context.actionTitle) can complete right away.")
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentTextMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: RegentSpacing.compact) {
                ForEach(presets, id: \.microUnits) { preset in
                    let isSelected = activeAmount == preset
                    Button {
                        withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) {
                            selectedTopUpAmount = preset
                        }
                        selectionTicks += 1
                    } label: {
                        Text(preset.formattedUSD)
                            .font(.regentMono(13, relativeTo: .footnote))
                            .foregroundStyle(isSelected ? Color.regentOnChrome : Color.regentChrome)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(chapter.key)
                                        .matchedGeometryEffect(id: "shortfall-preset", in: shortfallPresetIndicator)
                                } else {
                                    Capsule()
                                        .fill(Color.regentTrack)
                                }
                            }
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            RegentHairlines {
                RegentFactRow("Action", value: context.actionTitle)
                RegentFactRow("Needed", value: "\(required.formattedUSD) USDC", mono: true)
                RegentFactRow("Available now", value: "\(availableAcross.formattedUSD) USDC", mono: true)
                RegentFactRow("Shortfall", value: "\(exactShortfall.formattedUSD) USDC", mono: true)
                if transferAfter > .zero {
                    RegentFactRow("Next step", value: "Move \(transferAfter.formattedUSD) to \(rail.displayName)")
                }
            }

            if countryCode == "US" {
                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    Text("US state code (required by Coinbase)")
                        .font(.regentMedium(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                    TextField("e.g. CA, NY, TX", text: $subdivision)
                        .font(.regentMono(15, relativeTo: .body))
                        .foregroundStyle(Color.regentProse)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .accessibilityLabel("Two-letter US state code")
                        .onChange(of: subdivision) { _, next in
                            let cleaned = String(next.uppercased().filter(\.isLetter).prefix(2))
                            if cleaned != next { subdivision = cleaned }
                            if cleaned.count == 2 {
                                UserDefaults.standard.set(cleaned, forKey: "regents.ramp.lastSubdivision")
                                Task { await preloadOptionsIfNeeded() }
                            }
                        }
                }
                .regentCard()
            }

            if preferred == .applePay {
                GuestApplePayTerms()
            }

            VStack(spacing: RegentSpacing.sm) {
                Button {
                    Task { await launchExternalCheckout(amount: activeAmount, method: preferred) }
                } label: {
                    HStack(spacing: RegentSpacing.compact) {
                        if isLaunchingCheckout {
                            ProgressView()
                                .tint(Color.regentOnChrome)
                        } else {
                            Image(systemName: preferred.systemSymbol)
                                .font(.regentIconAction)
                        }
                        Text(isLaunchingCheckout ? "Opening checkout…" : preferred.buttonTitle(for: activeAmount))
                    }
                }
                .buttonStyle(RegentPrimaryButtonStyle())
                .disabled(isLaunchingCheckout || (model.allowsLiveActions && needsStateCode))

                if let fallback {
                    Button(fallback.buttonTitle(for: activeAmount)) {
                        Task { await launchExternalCheckout(amount: activeAmount, method: fallback) }
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                    .disabled(isLaunchingCheckout || (model.allowsLiveActions && needsStateCode))
                }
            }
        }
    }

    // MARK: - Execution Helpers

    private func detectCapabilities() {
        coinbaseApp = CoinbaseAppCheckout.Installation.detect()
        applePayAvailable = PKPaymentAuthorizationController.canMakePayments()
    }

    private func preloadOptionsIfNeeded() async {
        guard model.allowsLiveActions, !needsStateCode else { return }
        let region = subdivision.count == 2 ? subdivision : nil
        options = try? await model.rampOptions(direction: .buy, country: countryCode, subdivision: region)
    }

    private func executeAtomicTransfer(_ amount: BaseUSDC) async {
        localError = nil
        slidePhase = .signing
        do {
            try await RegentBiometricGate.authorize(
                reason: "Move \(amount.description) to \(context.targetRail.displayName)",
                required: model.requireBiometricForSigning
            )
            if let onAtomicTransfer {
                try await onAtomicTransfer(amount)
            } else if let destination = context.destinationAddress {
                _ = try await model.sendBaseUSDC(to: destination, amount: amount)
            } else {
                throw RegentsWalletError.walletNotReady
            }
            slidePhase = .confirmed
            try? await Task.sleep(for: .milliseconds(550))
            onFunded()
            dismiss()
        } catch {
            localError = error.localizedDescription
            slidePhase = .ready
        }
    }

    private func launchExternalCheckout(amount: BaseUSDC, method: RegentExpressFundingMethod) async {
        #if DEBUG
        if !model.allowsLiveActions {
            onFunded()
            dismiss()
            return
        }
        #endif
        if needsStateCode {
            localError = "Enter your two-letter US state code above (for example, CA or NY)."
            return
        }

        localError = nil
        isLaunchingCheckout = true
        defer { isLaunchingCheckout = false }

        let region = subdivision.count == 2 ? subdivision : nil
        do {
            let loadedOptions: RampOptions
            if let existing = options {
                loadedOptions = existing
            } else {
                loadedOptions = try await model.rampOptions(direction: .buy, country: countryCode, subdivision: region)
                options = loadedOptions
            }

            let currency = loadedOptions.currencies.contains("USD")
                ? "USD"
                : (loadedOptions.currencies.first ?? "USD")
            let availableMethods = loadedOptions.paymentMethodsByCurrency?[currency] ?? loadedOptions.paymentMethods
            let canGuestApplePay = loadedOptions.guestApplePay && currency == "USD" && applePayAvailable

            var draft = RampDraft(direction: .buy)
            draft.amount = amount.decimalString
            draft.country = countryCode
            draft.subdivision = region ?? ""
            draft.currency = currency
            draft.side = .crypto

            switch method {
            case .coinbaseApp:
                draft.method = .coinbase
                draft.paymentMethod = preferredCoinbasePaymentMethod(from: availableMethods)
            case .applePay:
                if canGuestApplePay {
                    draft.method = .applePay
                    draft.paymentMethod = nil
                } else {
                    draft.method = .coinbase
                    draft.paymentMethod = preferredCoinbasePaymentMethod(from: availableMethods)
                }
            case .coinbaseHosted:
                draft.method = .coinbase
                draft.paymentMethod = preferredCoinbasePaymentMethod(from: availableMethods)
            }

            let receipt = try await model.createRampQuote(draft: draft, amount: amount)
            if method == .coinbaseApp && coinbaseApp.supports(receipt) {
                try await model.launchExpressCoinbaseAppCheckout(receipt)
                onFunded()
                dismiss()
            } else if draft.method == .applePay {
                let url = try await model.startRampCheckout(receipt)
                guestCheckoutURL = ShortfallCheckoutURL(url: url)
            } else {
                let url = try await model.startRampCheckout(receipt)
                try await model.openHostedRamp(url, id: receipt.id)
                onFunded()
                dismiss()
            }
        } catch {
            localError = error.localizedDescription
        }
    }

    private func preferredCoinbasePaymentMethod(from methods: [String]) -> String? {
        let priority = ["APPLE_PAY", "DEBIT_CARD", "CARD", "FIAT_WALLET", "ACH_BANK_ACCOUNT", "ACH"]
        for candidate in priority where methods.contains(candidate) {
            return candidate
        }
        return methods.first
    }
}

private struct ShortfallCheckoutURL: Identifiable {
    let id = UUID()
    let url: URL
}
