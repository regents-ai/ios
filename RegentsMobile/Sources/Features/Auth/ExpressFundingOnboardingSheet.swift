import PassKit
import RegentsCore
import SwiftUI

/// Zero-friction "First Dollar" onboarding sheet presented right after sign-in when the Smart Account starts at $0.
/// Auto-detects `CoinbaseAppCheckout.Installation.detect()` and adapts the primary CTA:
/// - Coinbase App installed -> "Add $25 via Coinbase App" (App2App)
/// - Otherwise -> "Add $25 with Apple Pay" (Guest Checkout)
/// Always skippable in a single tap.
struct ExpressFundingOnboardingSheet: View {
    @Bindable var model: AppModel
    var onFinished: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedAmount = "25"
    @State private var coinbaseApp: CoinbaseAppCheckout.Installation = .unavailable
    @State private var applePayAvailable = false
    @State private var countryCode = Locale.current.region?.identifier ?? "US"
    @State private var subdivision: String = UserDefaults.standard.string(forKey: "regents.ramp.lastSubdivision") ?? ""
    @State private var options: RampOptions?
    @State private var isLaunching = false
    @State private var localError: String?
    @State private var guestCheckoutURL: IdentifiableCheckoutURL?
    @State private var selectionTicks = 0
    @State private var celebratedFunding = false
    @Namespace private var presetIndicator

    private let presets = ["10", "25", "50", "100"]

    private var prefersCoinbaseApp: Bool {
        coinbaseApp == .current
    }

    private var primaryCTATitle: String {
        if prefersCoinbaseApp {
            return "Add $\(selectedAmount) via Coinbase App"
        }
        return "Add $\(selectedAmount) with Apple Pay"
    }

    private var primaryCTASymbol: String {
        prefersCoinbaseApp ? "arrow.up.right.square.fill" : "apple.logo"
    }

    private var secondaryCTATitle: String? {
        if prefersCoinbaseApp {
            return applePayAvailable ? "Add $\(selectedAmount) with Apple Pay" : nil
        }
        return "Add $\(selectedAmount) via Coinbase"
    }

    private var needsStateCode: Bool {
        countryCode == "US" && subdivision.trimmingCharacters(in: .whitespacesAndNewlines).count != 2
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                    heroHeader
                        .staggeredEntrance(0)
                    amountSelectorCard
                        .staggeredEntrance(1)
                    railSummaryCard

                    if countryCode == "US" {
                        stateCodeField
                    }

                    if !prefersCoinbaseApp {
                        GuestApplePayTerms()
                    }

                    if let localError {
                        Text(localError)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    actionStack
                        .controlEntrance(delay: 0.07)
                }
                .padding(RegentSpacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .regentBackdrop(.glows)
            .foregroundStyle(.regentText)
            .navigationTitle("Add your first dollars")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { finish() }
                        .disabled(isLaunching)
                }
            }
            .task {
                detectCheckoutCapabilities()
                await preloadOptionsIfPossible()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    detectCheckoutCapabilities()
                }
            }
            .sheet(item: $guestCheckoutURL, onDismiss: {
                Task {
                    await model.refreshPortfolio()
                    await model.refreshRampActivity()
                    if !model.needsFirstDollarFunding {
                        celebratedFunding = true
                        RegentHapticEngine.shared.playTransactionConfirmed()
                        try? await Task.sleep(for: .milliseconds(700))
                    }
                    finish()
                }
            }) { link in
                GuestApplePayCheckout(url: link.url) {
                    guestCheckoutURL = nil
                }
            }
            .overlay { RegentSettlementBurstView(active: celebratedFunding) }
            .sensoryFeedback(.selection, trigger: selectionTicks)
        }
        .interactiveDismissDisabled(isLaunching)
        .regentSheet()
    }

    private var heroHeader: some View {
        VStack(spacing: RegentSpacing.sm) {
            Image(systemName: "bolt.shield.fill")
                .font(.regentIconLarge)
                .foregroundStyle(chapter.key)
                .frame(width: 56, height: 56)
                .background(Color.regentTintFill(chapter.key), in: Circle())
                .accessibilityHidden(true)

            Text("Fund your Base wallet")
                .font(.regentDisplay(24, relativeTo: .title2))
                .foregroundStyle(.regentText)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            Text(
                prefersCoinbaseApp
                    ? "Coinbase is installed on this iPhone. Top up USDC on Base in seconds with zero gas fees."
                    : "Start with USDC on Base using Apple Pay Guest Checkout — no separate Coinbase account required."
            )
            .font(.regentBody(15, relativeTo: .body))
            .foregroundStyle(Color.regentTextMuted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var amountSelectorCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                Text("$\(selectedAmount)")
                    .font(.regentNumeral(48, relativeTo: .largeTitle))
                    .foregroundStyle(.regentAccent)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: selectedAmount)
                Text("USDC")
                    .font(.regentNumeral(18, relativeTo: .title3))
                    .foregroundStyle(.regentKeyMuted)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Selected amount, \(selectedAmount) dollars in USDC")

            HStack(spacing: RegentSpacing.compact) {
                ForEach(presets, id: \.self) { value in
                    let isSelected = selectedAmount == value
                    Button {
                        withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) {
                            selectedAmount = value
                        }
                        selectionTicks += 1
                    } label: {
                        Text("$\(value)")
                            .font(.regentMono(14, relativeTo: .callout))
                            .foregroundStyle(isSelected ? Color.regentOnChrome : Color.regentChrome)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(chapter.key)
                                        .matchedGeometryEffect(id: "express-preset", in: presetIndicator)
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
        }
        .regentCard()
    }

    private var railSummaryCard: some View {
        RegentHairlines {
            RegentFactRow("Destination", value: model.session?.smartAccountAddress?.shortDisplay ?? "Base Smart Account", mono: true)
            RegentFactRow("Network", value: "Base Mainnet · Gasless")
            RegentFactRow("Recommended", value: prefersCoinbaseApp ? "Coinbase App (App2App)" : "Apple Pay Guest Checkout")
        }
    }

    private var stateCodeField: some View {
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
                        Task { await preloadOptionsIfPossible() }
                    }
                }
        }
        .regentCard()
    }

    private var actionStack: some View {
        VStack(spacing: RegentSpacing.sm) {
            Button {
                Task { await launchExpressFunding(useCoinbaseApp: prefersCoinbaseApp) }
            } label: {
                HStack(spacing: RegentSpacing.compact) {
                    if isLaunching {
                        ProgressView()
                            .tint(Color.regentOnChrome)
                    } else {
                        Image(systemName: primaryCTASymbol)
                            .font(.regentIconAction)
                    }
                    Text(isLaunching ? "Opening checkout…" : primaryCTATitle)
                }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(isLaunching || (model.allowsLiveActions && needsStateCode))

            if let secondaryCTATitle {
                Button {
                    Task { await launchExpressFunding(useCoinbaseApp: false, preferApplePay: prefersCoinbaseApp) }
                } label: {
                    Text(secondaryCTATitle)
                }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(isLaunching || (model.allowsLiveActions && needsStateCode))
            }

            Button {
                finish()
            } label: {
                Text("Skip for now")
                    .font(.regentMedium(15, relativeTo: .callout))
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .disabled(isLaunching)
            .accessibilityHint("Closes funding and opens your wallet immediately.")
        }
    }

    // MARK: - Checkout Execution

    private func detectCheckoutCapabilities() {
        coinbaseApp = CoinbaseAppCheckout.Installation.detect()
        applePayAvailable = PKPaymentAuthorizationController.canMakePayments()
    }

    private func preloadOptionsIfPossible() async {
        guard model.allowsLiveActions, !needsStateCode else { return }
        let region = subdivision.count == 2 ? subdivision : nil
        options = try? await model.rampOptions(direction: .buy, country: countryCode, subdivision: region)
    }

    private func launchExpressFunding(useCoinbaseApp: Bool, preferApplePay: Bool = true) async {
        #if DEBUG
        if !model.allowsLiveActions {
            finish()
            return
        }
        #endif
        guard let amount = BaseUSDC.parse(selectedAmount) else {
            localError = "Choose a valid dollar amount."
            return
        }
        if needsStateCode {
            localError = "Enter your two-letter US state code above (for example, CA or NY)."
            return
        }

        localError = nil
        isLaunching = true
        defer { isLaunching = false }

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
            draft.amount = selectedAmount
            draft.country = countryCode
            draft.subdivision = region ?? ""
            draft.currency = currency
            draft.side = .fiat

            if useCoinbaseApp {
                draft.method = .coinbase
                draft.paymentMethod = preferredCoinbasePaymentMethod(from: availableMethods)
            } else if preferApplePay && canGuestApplePay {
                draft.method = .applePay
                draft.paymentMethod = nil
            } else {
                draft.method = .coinbase
                draft.paymentMethod = preferredCoinbasePaymentMethod(from: availableMethods)
            }

            let receipt = try await model.createRampQuote(draft: draft, amount: amount)
            if useCoinbaseApp && coinbaseApp.supports(receipt) {
                try await model.launchExpressCoinbaseAppCheckout(receipt)
                finish()
            } else if draft.method == .applePay {
                let checkoutURL = try await model.startRampCheckout(receipt)
                guestCheckoutURL = IdentifiableCheckoutURL(url: checkoutURL)
            } else {
                let checkoutURL = try await model.startRampCheckout(receipt)
                try await model.openHostedRamp(checkoutURL, id: receipt.id)
                finish()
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

    private func finish() {
        onFinished()
        dismiss()
    }
}

private struct IdentifiableCheckoutURL: Identifiable {
    let id = UUID()
    let url: URL
}
