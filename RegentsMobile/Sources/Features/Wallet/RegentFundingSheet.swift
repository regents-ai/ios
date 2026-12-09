import RegentsCore
import RegentsWallet
import SwiftUI

struct RegentFundingShortfallContext: Identifiable, Equatable, Sendable {
    let id = UUID(), actionTitle: String, targetRail: RegentFundingRail
    let requiredAmount: BaseUSDC, targetRailBalance: BaseUSDC, smartAccountBalance: BaseUSDC
    let targetRailSharesSmartAccount: Bool, destinationAddress: EVMAddress?

    init(actionTitle: String, targetRail: RegentFundingRail, requiredAmount: BaseUSDC, targetRailBalance: BaseUSDC, smartAccountBalance: BaseUSDC, targetRailSharesSmartAccount: Bool = false, destinationAddress: EVMAddress? = nil) {
        self.actionTitle = actionTitle; self.targetRail = targetRail; self.requiredAmount = requiredAmount; self.targetRailBalance = targetRailBalance
        self.smartAccountBalance = smartAccountBalance; self.targetRailSharesSmartAccount = targetRailSharesSmartAccount || targetRail == .baseSmartAccount; self.destinationAddress = destinationAddress
    }
    static func smartAccountAction(title: String, requiredAmount: BaseUSDC, smartAccountBalance: BaseUSDC) -> Self { Self(actionTitle: title, targetRail: .baseSmartAccount, requiredAmount: requiredAmount, targetRailBalance: smartAccountBalance, smartAccountBalance: smartAccountBalance, targetRailSharesSmartAccount: true) }
    static func veniceTopUp(requiredAmount: BaseUSDC, signerBalance: BaseUSDC, smartAccountBalance: BaseUSDC, signerAddress: EVMAddress?, smartAccountAddress: EVMAddress?) -> Self {
        Self(actionTitle: "Top Up Venice", targetRail: .veniceSignerEOA, requiredAmount: requiredAmount, targetRailBalance: signerBalance, smartAccountBalance: smartAccountBalance, targetRailSharesSmartAccount: signerAddress != nil && signerAddress?.lowercased == smartAccountAddress?.lowercased, destinationAddress: signerAddress)
    }
    func plan(coinbaseAppInstalled: Bool, applePayAvailable: Bool, minimumExternalTopUp: BaseUSDC = RegentFundingSnapshot.defaultMinimumExternalTopUp) -> RegentFundingPlan {
        RegentFundingWaterfallPolicy.plan(RegentFundingSnapshot(targetRail: targetRail, requiredAmount: requiredAmount, targetRailBalance: targetRailBalance, smartAccountBalance: smartAccountBalance, targetRailSharesSmartAccount: targetRailSharesSmartAccount, coinbaseAppInstalled: coinbaseAppInstalled, applePayAvailable: applePayAvailable, minimumExternalTopUp: minimumExternalTopUp))
    }
}

struct RegentFundingShortfallBanner: View {
    let plan: RegentFundingPlan; let onResolve: () -> Void
    @Environment(\.regentChapter) private var chapter
    var body: some View {
        switch plan {
        case .alreadyFunded: EmptyView()
        case .atomicSmartAccountTopUp(let r, _, _, let t, _): card("arrow.left.arrow.right.circle.fill", chapter.key, "Move \(t.formattedUSD) from Smart Account", "\(r.displayName) is short by \(t.formattedUSD). Cover it in one Slide-to-Sign.", "Top Up & Continue")
        case .externalShortfallTopUp(_, _, _, let s, let rec, _, let p, _): card("plus.circle.fill", .regentWarning, "\(s.formattedUSD) USDC short", "Add \(rec.formattedUSD) with \(p.displayName) to finish without leaving this flow.", p.buttonTitle(for: rec))
        }
    }
    private func card(_ symbol: String, _ tone: Color, _ headline: String, _ detail: String, _ cta: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                Image(systemName: symbol).font(.regentIconMedium).foregroundStyle(tone).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) { Text(headline).font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome); Text(detail).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(cta, action: onResolve).buttonStyle(RegentSecondaryButtonStyle())
        }.regentCard(padding: RegentSpacing.cardInset)
    }
}

enum RegentFundingMode: Equatable, Hashable {
    case onboarding, shortfall(RegentFundingShortfallContext), ramp(RampDirection)
    static func == (lhs: Self, rhs: Self) -> Bool { switch (lhs, rhs) { case (.onboarding, .onboarding): true; case (.shortfall(let a), .shortfall(let b)): a == b; case (.ramp(let a), .ramp(let b)): a == b; default: false } }
    func hash(into hasher: inout Hasher) { switch self { case .onboarding: hasher.combine(0); case .shortfall(let c): hasher.combine(1); hasher.combine(c.id); case .ramp(let d): hasher.combine(2); hasher.combine(d.rawValue) } }
}

struct RegentFundingSheet: View {
    private struct AmountChoice<V: Hashable>: Identifiable, Hashable { let id: V; let label: String }
    private struct CheckoutURL: Identifiable { let id = UUID(); let url: URL }

    let mode: RegentFundingMode; let onFunded: (() -> Void)?
    private let initialDraft: RampDraft?; private let onQuote: ((RampTransaction) -> Void)?

    @Environment(NavigationRouter.self) private var router; @Environment(WalletStore.self) private var wallet; @Environment(RegentPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss; @Environment(\.regentChapter) private var chapter; @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion; @FocusState private var enteringAmount: Bool

    @State private var onboardingAmount = "25"; @State private var selectedShortfallAmount: BaseUSDC?; @State private var draft: RampDraft
    @State private var countryCode = Locale.current.region?.identifier ?? "US"; @State private var subdivision = ""
    @State private var options: RampOptions?; @State private var optionsLoadedKey: String?; @State private var optionsError: String?; @State private var optionsRetry = 0; @State private var loadingOptions = false
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready; @State private var isBusy = false; @State private var celebratedFunding = false
    @State private var localError: String?; @State private var guestCheckoutURL: CheckoutURL?; @State private var lastGuestOutcome: GuestCheckoutOutcome = .cancelled
    @State private var hydratedDraft = false; @State private var isHydratingDraft = false; @State private var didFinish = false
    @State private var atomicAttemptID = UUID()

    init(mode: RegentFundingMode, onFunded: (() -> Void)? = nil) { self.mode = mode; self.onFunded = onFunded; self.initialDraft = nil; self.onQuote = nil; _draft = State(initialValue: RampDraft(direction: { if case .ramp(let d) = mode { return d }; return .buy }())) }
    init(mode: RegentFundingMode, initialDraft: RampDraft, onQuote: @escaping (RampTransaction) -> Void) { self.mode = mode; self.onFunded = nil; self.initialDraft = initialDraft; self.onQuote = onQuote; _draft = State(initialValue: initialDraft) }

    private var prefersCoinbaseApp: Bool { CapabilityCache.shared.canUseCoinbaseApp }
    private var needsStateCode: Bool { countryCode == "US" && subdivision.trimmingCharacters(in: .whitespacesAndNewlines).count != 2 }
    private var isRamp: Bool { if case .ramp = mode { return true }; return false }
    private var sheetTitle: String { switch mode { case .onboarding: "Add your first dollars"; case .shortfall: "Cover Shortfall"; case .ramp(let d): d == .buy ? "Add money" : "Cash out" } }

    private var effectiveSubdivision: String? {
        guard countryCode == "US" else { return nil }
        let clean = subdivision.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count == 2 ? clean : nil
    }
    private var expressOptionsKey: String { "\(countryCode)/\(effectiveSubdivision ?? "")" }
    private var isInteractionLocked: Bool { slidePhase != .ready || isBusy }

    var body: some View {
        NavigationStack {
            Group { if isRamp { rampForm } else { scrollFlow } }.navigationTitle(sheetTitle).navigationBarTitleDisplayMode(.inline)
                .onAppear {
                    if !hydratedDraft, initialDraft == nil, case .ramp(let d) = mode {
                        hydratedDraft = true
                        isHydratingDraft = true
                        draft = d == .buy ? wallet.rampBuyDraft : wallet.rampSellDraft
                        isHydratingDraft = false
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button(mode == .onboarding ? "Skip" : (isRamp ? "Close" : "Cancel")) { finish() }.disabled(isInteractionLocked)
                        RegentHelpButton(topic: .funding).disabled(isInteractionLocked)
                    }
                }
                .task {
                    CapabilityCache.shared.warmUp()
                    if countryCode == "US", subdivision.isEmpty { subdivision = preferences.lastRampSubdivision }
                    if !isRamp { await preloadOptions() }
                }
                .regentFastSheet(item: $guestCheckoutURL, onDismiss: { Task { await handleGuestDismiss() } }) {
                    GuestApplePayCheckout(url: $0.url) { outcome in
                        lastGuestOutcome = outcome
                        guestCheckoutURL = nil
                    }
                }
        }.interactiveDismissDisabled(isInteractionLocked).overlay { RegentSettlementBurstView(active: slidePhase == .confirmed || celebratedFunding) }
            .regentSheet(detents: isRamp ? [.medium, .large] : [.large])
    }

    private var scrollFlow: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                switch mode { case .onboarding: onboardingContent; case .shortfall(let ctx): shortfallContent(ctx); case .ramp: EmptyView() }
                if let localError { Text(localError).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError).fixedSize(horizontal: false, vertical: true) }
            }.padding(RegentSpacing.lg).frame(maxWidth: .infinity, alignment: .leading)
        }.regentBackdrop(.glows).foregroundStyle(.regentText)
    }

    private func heroHeader(badgeSymbol: String? = nil, symbol: String? = nil, eyebrow: String? = nil, numeral: String? = nil, title: String? = nil, detail: String) -> some View {
        VStack(spacing: RegentSpacing.sm) {
            if let badgeSymbol { Image(systemName: badgeSymbol).font(.regentIconLarge).foregroundStyle(chapter.key).frame(width: 56, height: 56).background(Color.regentTintFill(chapter.key), in: Circle()).accessibilityHidden(true) }
            if let symbol { Image(systemName: symbol).font(.regentIconLarge).foregroundStyle(Color.regentSuccess).accessibilityHidden(true) }
            if let eyebrow { Text(eyebrow).regentEyebrowStyle(13) }
            if let numeral { Text(numeral).font(.regentNumeral(52, relativeTo: .largeTitle)).foregroundStyle(.regentAccent).monospacedDigit() }
            if let title { Text(title).font(.regentDisplay(22, relativeTo: .title2)).foregroundStyle(.regentText).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader) }
            Text(detail).font(.regentBody(15, relativeTo: .body)).foregroundStyle(Color.regentTextMuted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity)
    }

    private var onboardingContent: some View {
        let choices = ["10", "25", "50", "100"].map { AmountChoice(id: $0, label: "$\($0)") }
        let pTitle = prefersCoinbaseApp ? "Add $\(onboardingAmount) via Coinbase App" : "Add $\(onboardingAmount) with Apple Pay"
        let sTitle: String? = prefersCoinbaseApp ? (CapabilityCache.shared.canMakeApplePayPayments ? "Add $\(onboardingAmount) with Apple Pay" : nil) : "Add $\(onboardingAmount) via Coinbase"
        let pMethod: RegentExpressFundingMethod = prefersCoinbaseApp ? .coinbaseApp : .applePay, sMethod: RegentExpressFundingMethod = prefersCoinbaseApp ? .applePay : .coinbaseHosted
        return VStack(alignment: .leading, spacing: RegentSpacing.lg) {
            heroHeader(badgeSymbol: "bolt.shield.fill", title: "Fund your Base wallet", detail: prefersCoinbaseApp ? "Coinbase is installed on this iPhone. Top up USDC on Base in seconds with zero gas fees." : "Start with USDC on Base using Apple Pay Guest Checkout — no separate Coinbase account required.")
            amountPickerCard(display: "$\(onboardingAmount)", a11y: "Selected amount, \(onboardingAmount) dollars in USDC", choices: choices, selection: Binding(get: { choices.first { $0.id == onboardingAmount } ?? choices[1] }, set: { onboardingAmount = $0.id }))
            RegentHairlines { RegentFactRow("Destination", value: wallet.session?.smartAccountAddress?.shortDisplay ?? "Base Smart Account", mono: true); RegentFactRow("Network", value: "Base Mainnet · Gasless"); RegentFactRow("Recommended", value: prefersCoinbaseApp ? "Coinbase App (App2App)" : "Apple Pay Guest Checkout") }
            if countryCode == "US" { stateCodeField }; if !prefersCoinbaseApp { GuestApplePayTerms() }
            VStack(spacing: RegentSpacing.sm) {
                checkoutButtons(primaryTitle: pTitle, primarySymbol: prefersCoinbaseApp ? "arrow.up.right.square.fill" : "apple.logo", primaryAction: { launchOnboarding(pMethod) }, secondaryTitle: sTitle, secondaryAction: { launchOnboarding(sMethod) })
                Button { finish() } label: { Text("Skip for now").font(.regentMedium(15, relativeTo: .callout)).foregroundStyle(Color.regentTextMuted).frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(RegentPressScaleButtonStyle()).disabled(isBusy).accessibilityHint("Closes funding and opens your wallet immediately.")
            }.controlEntrance(delay: 0.07)
        }
    }

    @ViewBuilder private func shortfallContent(_ context: RegentFundingShortfallContext) -> some View {
        switch context.plan(coinbaseAppInstalled: CapabilityCache.shared.canUseCoinbaseApp, applePayAvailable: CapabilityCache.shared.canMakeApplePayPayments) {
        case .alreadyFunded(let rail, let required, let available):
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                heroHeader(symbol: "checkmark.seal.fill", title: "Ready for \(context.actionTitle)", detail: "\(rail.displayName) already covers \(required.formattedUSD) USDC.")
                RegentHairlines { RegentFactRow("Required", value: "\(required.formattedUSD) USDC", mono: true); RegentFactRow("Available", value: "\(available.formattedUSD) USDC", mono: true) }
                Button("Continue") { finish() }.buttonStyle(RegentPrimaryButtonStyle())
            }
        case .atomicSmartAccountTopUp(let rail, let required, let railBal, let transfer, let remaining):
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                heroHeader(eyebrow: "One-step funding", numeral: transfer.formattedUSD, detail: "Move from your Base Smart Account to \(rail.displayName) with zero gas fees.")
                RegentHairlines {
                    RegentFactRow("Action", value: context.actionTitle); RegentFactRow("Total needed", value: "\(required.formattedUSD) USDC", mono: true); RegentFactRow("On \(rail.displayName)", value: "\(railBal.formattedUSD) USDC", mono: true)
                    RegentFactRow("Move from Smart Account", value: "\(transfer.formattedUSD) USDC", mono: true); RegentFactRow("Smart Account after", value: "\(remaining.formattedUSD) USDC", mono: true)
                }
                RegentSlideToSignControl(label: "Slide to move \(transfer.formattedUSD)", biometricEnabled: preferences.requireBiometricForSigning,
                    isDisabled: !router.allowsLiveActions || isInteractionLocked || context.destinationAddress == nil, phase: slidePhase) {
                    guard !isBusy, slidePhase == .ready else { return }
                    isBusy = true; slidePhase = .signing
                    Task { await executeAtomicTransfer(transfer, context: context) }
                }
            }
        case .externalShortfallTopUp(let rail, let required, let availableAcross, let exactShortfall, let recommended, let transferAfter, let preferred, let fallback):
            let active = selectedShortfallAmount ?? recommended, choices = RegentFundingWaterfallPolicy.suggestedTopUpPresets(for: exactShortfall).map { AmountChoice(id: $0, label: $0.formattedUSD) }
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                heroHeader(eyebrow: "Exact shortfall", detail: "Add USDC to your Base Smart Account so \(context.actionTitle) can complete right away.")
                amountPickerCard(display: active.formattedUSD, a11y: "\(active.formattedUSD) USDC", choices: choices, selection: Binding(get: { choices.first { $0.id == active } ?? choices[0] }, set: { selectedShortfallAmount = $0.id }))
                RegentHairlines {
                    RegentFactRow("Action", value: context.actionTitle); RegentFactRow("Needed", value: "\(required.formattedUSD) USDC", mono: true); RegentFactRow("Available now", value: "\(availableAcross.formattedUSD) USDC", mono: true)
                    RegentFactRow("Shortfall", value: "\(exactShortfall.formattedUSD) USDC", mono: true); if transferAfter > .zero { RegentFactRow("Next step", value: "Move \(transferAfter.formattedUSD) to \(rail.displayName)") }
                }
                if countryCode == "US" { stateCodeField }; if preferred == .applePay { GuestApplePayTerms() }
                checkoutButtons(primaryTitle: preferred.buttonTitle(for: active), primarySymbol: preferred.systemSymbol,
                    primaryAction: {
                        guard !isBusy else { return }
                        isBusy = true
                        Task { await launchExternalCheckout(amount: active, method: preferred, side: .crypto, markOnboarding: false, alreadyLatched: true) }
                    },
                    secondaryTitle: fallback?.buttonTitle(for: active), secondaryAction: {
                        if let fallback {
                            guard !isBusy else { return }
                            isBusy = true
                            Task { await launchExternalCheckout(amount: active, method: fallback, side: .crypto, markOnboarding: false, alreadyLatched: true) }
                        }
                    })
            }
        }
    }

    private func launchOnboarding(_ method: RegentExpressFundingMethod) {
        guard !isBusy else { return }
        guard let amount = BaseUSDC.parse(onboardingAmount) else { localError = "Choose a valid dollar amount."; return }
        isBusy = true
        Task { await launchExternalCheckout(amount: amount, method: method, side: .fiat, markOnboarding: true, alreadyLatched: true) }
    }
    private func amountPickerCard<V: Hashable>(display: String, a11y: String, choices: [AmountChoice<V>], selection: Binding<AmountChoice<V>>) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                Text(display).font(.regentNumeral(48, relativeTo: .largeTitle)).foregroundStyle(.regentAccent).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText()).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: display)
                Text("USDC").font(.regentNumeral(18, relativeTo: .title3)).foregroundStyle(.regentKeyMuted)
            }.accessibilityElement(children: .combine).accessibilityLabel(a11y)
            if !choices.isEmpty { RegentPillPicker(choices, selection: selection) { $0.label } }
        }.regentCard()
    }
    private func checkoutButtons(primaryTitle: String, primarySymbol: String, primaryAction: @escaping () -> Void, secondaryTitle: String?, secondaryAction: @escaping () -> Void) -> some View {
        VStack(spacing: RegentSpacing.sm) {
            Button(action: primaryAction) { HStack(spacing: RegentSpacing.compact) { if isBusy { ProgressView().tint(Color.regentOnChrome) } else { Image(systemName: primarySymbol).font(.regentIconAction) }; Text(isBusy ? "Opening checkout…" : primaryTitle) } }
                .buttonStyle(RegentPrimaryButtonStyle()).disabled(isBusy || (router.allowsLiveActions && needsStateCode))
            if let secondaryTitle { Button(secondaryTitle, action: secondaryAction).buttonStyle(RegentSecondaryButtonStyle()).disabled(isBusy || (router.allowsLiveActions && needsStateCode)) }
        }
    }
    private var stateCodeField: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("US state code (required by Coinbase)").font(.regentMedium(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
            TextField("e.g. CA, NY, TX", text: $subdivision).font(.regentMono(15, relativeTo: .body)).foregroundStyle(Color.regentProse).textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.done).accessibilityLabel("Two-letter US state code")
                .onChange(of: subdivision) { _, next in
                    let c = String(next.uppercased().filter(\.isLetter).prefix(2))
                    if c != next { subdivision = c }
                    options = nil; optionsLoadedKey = nil
                    if c.count == 2 { preferences.lastRampSubdivision = c; Task { await preloadOptions() } }
                }
        }.regentCard()
    }

    private var rampParsed: BaseUSDC? { BaseUSDC.parseUserAmount(draft.amount, locale: locale) }
    private var rampAvailable: BaseUSDC? { wallet.primaryHoldings.flatMap { $0.walletAddress.lowercased() == wallet.session?.smartAccountAddress?.lowercased ? BaseUSDC.parse($0.usdcBalance, allowZero: true) : nil } }
    private var rampExceeds: Bool { draft.direction == .sell && (rampParsed.flatMap { p in rampAvailable.map { p > $0 } } ?? false) }
    private var rampMethods: [String] { options?.paymentMethodsByCurrency?[draft.currency] ?? options?.paymentMethods ?? [] }
    private var rampOffersGuest: Bool { options?.guestApplePay == true && draft.direction == .buy && draft.currency == "USD" && CapabilityCache.shared.canMakeApplePayPayments }
    private var rampEligible: Bool { options?.currencies.contains(draft.currency) == true && (draft.method == .applePay ? rampOffersGuest : draft.paymentMethod.map(rampMethods.contains) == true) }
    private var rampUnit: String { draft.side == .crypto ? "USDC" : draft.currency }
    private var rampOptionsKey: String { [draft.country, draft.subdivision, String(optionsRetry)].joined(separator: "/") }
    private var rampAmountTitle: String { draft.direction == .sell ? "USDC to sell" : (draft.side == .crypto ? "You receive" : "You pay") }
    private var countries: [(code: String, name: String)] {
        if !CapabilityCache.shared.isoCountries.isEmpty { return CapabilityCache.shared.isoCountries }
        var seen = Set<String>(); let codes = ["US", "GB", "CA", "AU", "DE", "FR", "JP", "SG"] + (draft.country.isEmpty ? [] : [draft.country])
        return codes.filter { seen.insert($0).inserted }.map { ($0, locale.localizedString(forRegionCode: $0) ?? $0) }
    }

    private var rampForm: some View {
        Form {
            RegentSection {
                Picker("Country", selection: $draft.country) { Text("Select a country").tag(""); ForEach(countries, id: \.code) { Text($0.name).tag($0.code) } }.pickerStyle(.navigationLink)
                if draft.country == "US" || draft.country == "CA" {
                    TextField(draft.country == "US" ? "State code (e.g. CA)" : "Province code (e.g. ON)", text: $draft.subdivision).accessibilityLabel(draft.country == "US" ? "State code" : "Province code").submitLabel(.done).textInputAutocapitalization(.characters).autocorrectionDisabled().onChange(of: draft.subdivision) { _, v in draft.subdivision = String(v.uppercased().prefix(2)) }
                }
                if loadingOptions { ProgressView("Checking available methods") }
                if let optionsError { Text(optionsError); Button("Retry available methods") { optionsRetry += 1 } } else if let options {
                    if options.currencies.isEmpty { Text("Coinbase has no available method for this region.") } else {
                        Picker("Currency", selection: $draft.currency) { ForEach(options.currencies, id: \.self) { Text($0) } }
                        if rampOffersGuest { Picker("Checkout", selection: $draft.method) { Text("Coinbase account").tag(RampMethod.coinbase); Text("Guest Apple Pay").tag(RampMethod.applePay) } }
                        if draft.method == .coinbase {
                            if rampMethods.isEmpty { Text("No eligible payment method for this currency.") } else { Picker(draft.direction == .sell ? "Payout method" : "Payment method", selection: $draft.paymentMethod) { ForEach(rampMethods, id: \.self) { Text(rampMethodDisplayName($0)).tag(Optional($0)) } } }
                        }
                    }
                }
            }
            RegentSection {
                if let m = draft.paymentMethod, draft.method == .coinbase, let l = options?.limitsByCurrency?[draft.currency]?[m] { if let min = l.min { LabeledContent("Minimum", value: "\(min) \(draft.currency)") }; if let max = l.max { LabeledContent("Maximum", value: "\(max) \(draft.currency)") } }
                if draft.direction == .buy { Picker("Enter an amount", selection: $draft.side) { Text("You pay").tag(RampAmountSide.fiat); Text("You receive").tag(RampAmountSide.crypto) }.pickerStyle(.segmented) }
                LabeledContent(rampAmountTitle) { HStack { TextField("0", text: $draft.amount).multilineTextAlignment(.trailing).keyboardType(.decimalPad).focused($enteringAmount).accessibilityLabel("\(rampAmountTitle) in \(rampUnit)"); Text(rampUnit).foregroundStyle(Color.regentTextMuted) } }
                if draft.direction == .buy { RegentQuickAmountBar(presets: ["25", "50", "100"], maxAmountText: nil, amountText: $draft.amount) }
                else if let avail = rampAvailable { Button("Use max · \(avail.decimalString) USDC") { draft.amount = avail.decimalString.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".") }.disabled(avail == .zero); if rampExceeds { Text("This amount exceeds your available USDC.").foregroundStyle(Color.regentError) } }
                else { Button("Refresh available balance") { Task { await wallet.refreshPortfolio() } } }
                if !draft.amount.isEmpty && rampParsed == nil { Text("Enter a positive amount with a decimal separator and no grouping.") }
                if let localError { Label(localError, systemImage: "exclamationmark.circle") }
            }
        }.regentGroupedList(.plain).disabled(isBusy).scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Button { submitRampQuote() } label: { if isBusy { ProgressView("Getting quote") } else { Text("Review quote") } }.buttonStyle(RegentPrimaryButtonStyle())
                .disabled(!rampEligible || rampParsed == nil || rampExceeds || isBusy || (draft.direction == .sell && rampAvailable == nil)).padding().background(Color.regentBg)
        }.task(id: rampOptionsKey) { await loadRampOptions() }.onChange(of: draft.country) { _, _ in if !isHydratingDraft { draft.subdivision = "" } }.onChange(of: draft.currency) { _, _ in selectRampMethod() }
        .onChange(of: draft) { old, new in if old.id == new.id { draft.id = UUID() }; if initialDraft == nil { if draft.direction == .buy { wallet.rampBuyDraft = new } else { wallet.rampSellDraft = new } }; localError = nil }
    }

    private func preloadOptions() async {
        guard router.allowsLiveActions, !needsStateCode else { return }
        let key = expressOptionsKey
        let fetched = try? await wallet.rampOptions(direction: .buy, country: countryCode, subdivision: effectiveSubdivision)
        guard expressOptionsKey == key else { return }
        options = fetched
        optionsLoadedKey = fetched != nil ? key : nil
    }
    private func selectRampMethod() { if !rampOffersGuest { draft.method = .coinbase }; if !rampMethods.contains(draft.paymentMethod ?? "") { draft.paymentMethod = rampMethods.first } }
    private func loadRampOptions() async {
        let key = rampOptionsKey; options = nil; optionsLoadedKey = nil; optionsError = nil; loadingOptions = false
        guard !draft.country.isEmpty, !(draft.country == "US" && draft.subdivision.count != 2), !(draft.country == "CA" && !draft.subdivision.isEmpty && draft.subdivision.count != 2) else { return }
        guard router.allowsLiveActions else { optionsError = "Live quotes are unavailable in this preview."; return }
        loadingOptions = true; defer { if key == rampOptionsKey { loadingOptions = false } }
        do {
            let res = try await wallet.rampOptions(direction: draft.direction, country: draft.country, subdivision: draft.region); guard !Task.isCancelled, key == rampOptionsKey else { return }
            options = res; optionsLoadedKey = key; if !res.currencies.contains(draft.currency) { draft.currency = res.currencies.contains("USD") ? "USD" : res.currencies.first ?? "" }; selectRampMethod()
        } catch { guard !Task.isCancelled, key == rampOptionsKey else { return }; optionsError = error.localizedDescription }
    }
    private func submitRampQuote() {
        guard let parsed = rampParsed, !isBusy else { return }; isBusy = true; enteringAmount = false; localError = nil; let reviewed = draft
        Task { defer { isBusy = false }; do { let r = try await wallet.createRampQuote(draft: reviewed, amount: parsed); draft.id = UUID(); if let onQuote { onQuote(r) } else { finish(); router.openRampReceipt(id: r.id) } } catch { localError = error.localizedDescription } }
    }
    private func executeAtomicTransfer(_ amount: BaseUSDC, context: RegentFundingShortfallContext) async {
        localError = nil; isBusy = true; slidePhase = .signing
        defer { isBusy = false }
        let key = atomicAttemptID.uuidString
        do {
            try await RegentBiometricGate.authorize(reason: "Move \(amount.description) to \(context.targetRail.displayName)", required: preferences.requireBiometricForSigning)
            guard let dst = context.destinationAddress else { throw RegentsWalletError.walletNotReady }
            let result = try await wallet.sendBaseUSDC(to: dst, amount: amount, idempotencyKey: key)
            atomicAttemptID = UUID()
            if result.status.lowercased() == "complete" {
                slidePhase = .confirmed
                try? await Task.sleep(for: .milliseconds(550))
            } else {
                slidePhase = .ready
            }
            finish()
        } catch {
            localError = error.localizedDescription; slidePhase = .ready
        }
    }
    private func launchExternalCheckout(amount: BaseUSDC, method: RegentExpressFundingMethod, side: RampAmountSide, markOnboarding: Bool, alreadyLatched: Bool = false) async {
        if !alreadyLatched {
            guard !isBusy else { return }
            isBusy = true
        }
        defer { isBusy = false }
        #if DEBUG
        if !router.allowsLiveActions { finish(); return }
        #endif
        if needsStateCode { localError = "Enter your two-letter US state code above (for example, CA or NY)."; return }
        localError = nil
        let region = effectiveSubdivision
        let key = expressOptionsKey
        do {
            let loaded: RampOptions = try await {
                if let e = options, optionsLoadedKey == key { return e }
                let f = try await wallet.rampOptions(direction: .buy, country: countryCode, subdivision: region)
                if expressOptionsKey == key { options = f; optionsLoadedKey = key }
                return f
            }()
            let currency = loaded.currencies.contains("USD") ? "USD" : (loaded.currencies.first ?? "USD"), methods = loaded.paymentMethodsByCurrency?[currency] ?? loaded.paymentMethods
            var d = RampDraft(direction: .buy); d.amount = amount.decimalString; d.country = countryCode; d.subdivision = region ?? ""; d.currency = currency; d.side = side
            if method == .applePay && loaded.guestApplePay && currency == "USD" && CapabilityCache.shared.canMakeApplePayPayments { d.method = .applePay }
            else { d.method = .coinbase; d.paymentMethod = ["APPLE_PAY", "DEBIT_CARD", "CARD", "FIAT_WALLET", "ACH_BANK_ACCOUNT", "ACH"].first(where: methods.contains) ?? methods.first }
            let receipt = try await wallet.createRampQuote(draft: d, amount: amount)
            if method == .coinbaseApp && CapabilityCache.shared.coinbaseInstallation.supports(receipt) {
                let outcome = try await wallet.launchExpressCoinbaseAppCheckout(receipt)
                if outcome == .completed {
                    if markOnboarding { preferences.hasCompletedExpressFunding = true }
                    finish()
                }
            } else if d.method == .applePay {
                lastGuestOutcome = .cancelled
                guestCheckoutURL = CheckoutURL(url: try await wallet.startRampCheckout(receipt))
            } else {
                let outcome = try await wallet.openHostedRamp(try await wallet.startRampCheckout(receipt), id: receipt.id)
                if outcome == .completed || (markOnboarding && !wallet.needsFirstDollarFunding) {
                    if markOnboarding { preferences.hasCompletedExpressFunding = true }
                    finish()
                }
            }
        } catch { localError = error.localizedDescription }
    }
    private func handleGuestDismiss() async {
        isBusy = true
        defer { isBusy = false }
        await wallet.refreshPortfolio()
        await wallet.refreshRampActivity()
        let funded = lastGuestOutcome == .completed || (mode == .onboarding && !wallet.needsFirstDollarFunding)
        guard funded else { return }
        if mode == .onboarding {
            preferences.hasCompletedExpressFunding = true
            celebratedFunding = true
            RegentHapticEngine.shared.playTransactionConfirmed()
            try? await Task.sleep(for: .milliseconds(700))
        }
        finish()
    }
    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        onFunded?()
        dismiss()
    }
}
