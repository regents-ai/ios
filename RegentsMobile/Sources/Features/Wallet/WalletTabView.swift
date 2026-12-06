import PassKit
import RegentsCore
import RegentsPrivateCloud
import SwiftUI
import UIKit

struct WalletTabView: View {
    @Bindable var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var rampDirection: RampDirection?
    @State private var buyDraft = RampDraft(direction: .buy)
    @State private var sellDraft = RampDraft(direction: .sell)
    @State private var showingSendSheet = false
    @State private var showingReceiveSheet = false
    @State private var showingVeniceTopUpSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var walletZoom
    @State private var copiedAddress = false
    @State private var addressCopies = 0

    var body: some View {
        NavigationStack(path: $model.walletPath) {
            ScrollView {
                VStack(spacing: RegentSpacing.section) {
                    if !model.isSignedIn {
                        signedOutCard
                    } else {
                        balanceHero
                        actionButtonsRow
                        ConnectedVaultsDrawer(
                            model: model,
                            transport: model.cloakCompanion,
                            onOpenVeniceTopUp: { showingVeniceTopUpSheet = true },
                            onOpenCloakHandoff: {
                                model.selectedTab = .chat
                                model.showingCloakHandoff = true
                            }
                        )
                        walletFacts
                        RampActivitySection(model: model, zoomNamespace: walletZoom)
                        unifiedActivityLink
                        veniceCredit
                    }
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.top, RegentSpacing.xxs)
                .padding(.bottom, RegentSpacing.bottomClearance)
            }
            .defaultScrollAnchor(model.isSignedIn ? .top : .center, for: .alignment)
            .regentBackdrop(.glows)
            .refreshable {
                guard model.allowsLiveActions else { return }
                await model.refreshPortfolio()
                await model.refreshRampActivity()
                await model.refreshUnifiedActivity(reset: true)
                await model.refreshVeniceBalance()
                if model.cloakCompanion.isPairedAndConfirmed {
                    await model.cloakCompanion.refreshCompanionState()
                }
            }
            .navigationTitle("Base Wallet")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: model.session?.smartAccountAddress) {
                if model.isSignedIn { await model.refreshRampActivity() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.showingUniversalQRScanner = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                    .accessibilityLabel("Scan QR Code")
                    .accessibilityHint("Sign in to regents.sh, pair Cloak on Mac, connect an agent, or send Base USDC.")
                }
                if model.isSignedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                                model.universalPrivacy.setSubsystem(.balanceShield, enabled: !model.hideBalances)
                            }
                        } label: {
                            Image(systemName: model.hideBalances ? "eye.slash" : "eye")
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        }
                        .accessibilityLabel(model.hideBalances ? "Show balances" : "Hide balances")
                        .accessibilityHint("Masks USDC, ETH, and credit totals across Wallet and Agents.")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.showingSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if model.isSignedIn {
                    RampReceiptView(model: model, id: id)
                        .navigationTransition(.zoom(sourceID: id, in: walletZoom))
                } else {
                    signedOutCard.padding()
                }
            }
            .sheet(item: $rampDirection) { direction in
                RampAmountSheet(model: model, draft: direction == .buy ? $buyDraft : $sellDraft) { receipt in
                    rampDirection = nil
                    model.openRampReceipt(id: receipt.id)
                }
            }
            .onChange(of: model.session?.privyUserID) { _, _ in
                buyDraft = RampDraft(direction: .buy)
                sellDraft = RampDraft(direction: .sell)
                rampDirection = nil
            }
            .onChange(of: model.walletPath) { _, path in
                if !path.isEmpty {
                    rampDirection = nil
                    showingReceiveSheet = false
                    showingSendSheet = false
                    showingVeniceTopUpSheet = false
                }
            }
            .sheet(isPresented: $showingSendSheet, onDismiss: {
                model.pendingScannedPaymentQR = nil
            }) {
                SendUSDCSheet(
                    model: model,
                    initialRecipient: nil,
                    initialPaymentQR: model.pendingScannedPaymentQR
                )
            }
            .onChange(of: model.shouldOpenSendSheet, initial: true) { _, shouldOpen in
                guard shouldOpen else { return }
                model.shouldOpenSendSheet = false
                if model.isSignedIn {
                    showingSendSheet = true
                } else {
                    model.showingSignInSheet = true
                }
            }
            .sheet(isPresented: $showingReceiveSheet) {
                if let address = model.session?.smartAccountAddress?.rawValue {
                    ReceiveUSDCSheet(address: address)
                }
            }
            .sheet(isPresented: $showingVeniceTopUpSheet) {
                VeniceX402TopUpSheet(model: model)
            }
        }
    }

    private var signedOutCard: some View {
        RegentEmptyState(
            title: "Your Base wallet",
            detail: "Sign in to fund your smart account, send USDC, and review requests from your agents.",
            actionTitle: "Sign In"
        ) { model.showingSignInSheet = true }
    }

    private var balanceHero: some View {
        VStack(spacing: RegentSpacing.sm) {
            Text("Smart Account")
                .regentEyebrowStyle(14)
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                if model.hideBalances {
                    Text("••••")
                        .font(.regentNumeral(72, relativeTo: .largeTitle))
                        .lineLimit(1)
                    Text("USDC")
                        .font(.regentNumeral(20, relativeTo: .title3))
                        .fixedSize()
                } else if let raw = model.primaryHoldings?.usdcBalance {
                    Group {
                        if let usdc = BaseUSDC.parse(raw, allowZero: true) {
                            BalanceCountUp(
                                target: NSDecimalNumber(decimal: usdc.decimalValue).doubleValue,
                                final: usdc.decimalValue.formatted(.number.precision(.fractionLength(2...6)))
                            )
                        } else {
                            Text(raw)
                        }
                    }
                    .font(.regentNumeral(72, relativeTo: .largeTitle))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    Text("USDC")
                        .font(.regentNumeral(20, relativeTo: .title3))
                        .fixedSize()
                } else {
                    Text("—")
                        .font(.regentNumeral(72, relativeTo: .largeTitle))
                }
            }
            .foregroundStyle(.regentAccent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                model.hideBalances
                    ? "Balance hidden"
                    : (model.primaryHoldings.map { "\($0.usdcBalance) USDC" } ?? "Balance unavailable")
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, RegentSpacing.sm)
        .background { RegentBalanceGlow() }
        .staggeredEntrance(0)
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        let addBtn = Button { rampDirection = .buy } label: { walletAction("Add money", symbol: "plus") }
        let cashOutBtn = Button { rampDirection = .sell } label: { walletAction("Cash out", symbol: "arrow.down.left") }
        let sendBtn = Button { showingSendSheet = true } label: {
            walletAction("Send", symbol: "arrow.up.right")
        }
        .accessibilityHint("Enter a recipient and amount in Base USDC.")
        let receiveBtn = Button { showingReceiveSheet = true } label: {
            walletAction("Receive", symbol: "qrcode")
        }
        .accessibilityHint("Shows your Base address and QR code.")

        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: RegentSpacing.md) {
                    HStack(alignment: .top, spacing: RegentSpacing.md) {
                        addBtn
                        cashOutBtn
                    }
                    HStack(alignment: .top, spacing: RegentSpacing.md) {
                        sendBtn
                        receiveBtn
                    }
                }
            } else {
                HStack(alignment: .top, spacing: RegentSpacing.md) {
                    addBtn
                    cashOutBtn
                    sendBtn
                    receiveBtn
                }
            }
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .disabled(model.session?.smartAccountAddress == nil)
        .staggeredEntrance(1)
    }

    private func walletAction(_ title: String, symbol: String) -> some View {
        VStack(spacing: RegentSpacing.compact) {
            Image(systemName: symbol)
                .regentDisc(48)
            Text(title)
                .font(.regentMedium(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentChrome)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var walletFacts: some View {
        RegentHairlines {
            RegentFactRow(label: "Network") {
                HStack(spacing: RegentSpacing.xs) {
                    if model.isRefreshingWallet { ProgressView().controlSize(.small) }
                    RegentFactValue(text: "Base Mainnet", mono: false)
                }
            }
            if let address = model.session?.smartAccountAddress {
                RegentFactRow(label: "Address") {
                    Button {
                        UIPasteboard.general.string = address.rawValue
                        copiedAddress = true
                        addressCopies += 1
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Text(copiedAddress ? "Copied" : address.shortDisplay)
                                .font(.regentMono(13, relativeTo: .footnote))
                                .lineLimit(1)
                            Image(systemName: copiedAddress ? "checkmark" : "doc.on.doc")
                                .font(.regentIconSmallMedium)
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        }
                        .foregroundStyle(copiedAddress ? Color.regentSuccess : Color.regentChrome)
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityLabel("Copy Base Smart Account address")
                    .accessibilityValue(copiedAddress ? "Copied" : address.shortDisplay)
                    .accessibilityHint("Copies the full wallet address.")
                    .sensoryFeedback(.success, trigger: addressCopies)
                    .task(id: addressCopies) {
                        guard copiedAddress else { return }
                        do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                        copiedAddress = false
                    }
                }
            }
            if let eth = model.primaryHoldings?.ethBalance {
                RegentFactRow("ETH", value: model.hideBalances ? "••••" : eth, mono: true)
            }
            if let total = model.totalEcosystemUSDC,
               let primary = model.primaryHoldings.flatMap({ BaseUSDC.parse($0.usdcBalance, allowZero: true) }),
               total != primary {
                RegentFactRow(
                    "Total (with Agents)",
                    value: model.hideBalances ? "••••" : "\(total.decimalValue.formatted(.currency(code: "USD"))) USDC",
                    mono: true
                )
            }
        }
        .staggeredEntrance(2)
    }

    private var unifiedActivityLink: some View {
        NavigationLink {
            UnifiedActivityView(
                items: model.unifiedActivity.isEmpty
                    ? UnifiedActivityItem.mergeLocal(ramps: model.rampActivity, requests: model.paymentRequests)
                    : model.unifiedActivity,
                isLoading: model.isLoadingUnifiedActivity,
                hideBalances: model.hideBalances,
                hasMore: model.unifiedActivityNextCursor != nil,
                onRefresh: { await model.refreshUnifiedActivity(reset: true) },
                onLoadMore: { await model.refreshUnifiedActivity(reset: false) }
            )
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.regentIconMedium)
                    .foregroundStyle(.regentAccent)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Unified Activity & Exports")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                    Text("Coinbase deposits, agent approvals & refills · CSV / JSON")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: RegentSpacing.xs)
                Image(systemName: "chevron.right")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
            }
            .frame(minHeight: 44)
            .regentCard(padding: RegentSpacing.cardInset)
        }
        .buttonStyle(RegentPressScaleButtonStyle())
    }

    private var veniceCredit: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Venice credit")
                .regentEyebrowStyle(14)
                .accessibilityAddTraits(.isHeader)
            if let usd = model.veniceCreditUSD {
                Text(model.hideBalances ? "••••" : usd.formatted(.currency(code: "USD")))
                    .font(.regentNumeral(36, relativeTo: .title))
                    .foregroundStyle(.regentAccent)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : RegentMotion.snappy, value: usd)
                    .accessibilityLabel(
                        model.hideBalances
                            ? "Available credit hidden"
                            : "Available credit, \(usd.formatted(.currency(code: "USD")))"
                    )
            }
            Text("Pay for private cloud inference with Base USDC using x402.")
                .font(.regentBody(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentTextMuted)
            Button("Top Up Credit") { showingVeniceTopUpSheet = true }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(model.session?.ownerEOAAddress == nil)
                .padding(.top, RegentSpacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The balance counts up from zero once, on its first appearance; Reduce Motion and later changes show it at once.
private struct BalanceCountUp: View {
    let target: Double
    let final: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var counted = false

    var body: some View {
        CountingText(shown: counted ? target : 0, target: target, final: final)
            .onAppear {
                guard !counted else { return }
                withAnimation(reduceMotion ? nil : RegentMotion.count) { counted = true }
            }
    }
}

/// Draws the number in flight, and the exact formatted balance once it lands.
private struct CountingText: View, Animatable {
    var shown: Double
    let target: Double
    let final: String

    nonisolated var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    var body: some View {
        Text(shown == target ? final : shown.formatted(.number.precision(.fractionLength(2))))
    }
}

// MARK: - Send Base USDC Sheet

struct SendUSDCSheet: View {
    @Bindable var model: AppModel
    let initialRecipient: MobileAgent?
    let initialPaymentQR: BasePaymentQR?

    @Environment(\.dismiss) private var dismiss
    @State private var recipientAddress: String
    @Environment(\.locale) private var locale
    private var enteredAmount: BaseUSDC? { BaseUSDC.parseUserAmount(amountText, locale: locale) }
    @State private var amountText: String
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var localError: String?
    @State private var shortfallContext: RegentFundingShortfallContext?

    private var smartUSDC: BaseUSDC {
        BaseUSDC.parse(model.primaryHoldings?.usdcBalance ?? "0", allowZero: true) ?? .zero
    }

    private var shortfallPlan: RegentFundingPlan? {
        guard let target = enteredAmount, target.microUnits > smartUSDC.microUnits else { return nil }
        let context = RegentFundingShortfallContext.smartAccountAction(
            title: "Send Base USDC",
            requiredAmount: target,
            smartAccountBalance: smartUSDC
        )
        return context.plan(
            coinbaseAppInstalled: CoinbaseAppCheckout.Installation.detect() == .current,
            applePayAvailable: PKPaymentAuthorizationController.canMakePayments()
        )
    }

    private var availableMaxText: String? {
        guard let raw = model.primaryHoldings?.usdcBalance,
              let parsed = BaseUSDC.parse(raw, allowZero: false) else { return nil }
        return parsed.decimalString.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    init(model: AppModel, initialRecipient: MobileAgent?, initialPaymentQR: BasePaymentQR? = nil) {
        self.model = model
        self.initialRecipient = initialRecipient
        self.initialPaymentQR = initialPaymentQR
        _recipientAddress = State(initialValue: initialPaymentQR?.recipient.rawValue ?? initialRecipient?.walletAddress ?? "")
        _amountText = State(initialValue: initialPaymentQR?.amountUSDC?.decimalString ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if !model.agents.isEmpty {
                    RegentSection("Quick Pick · My Agents") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: RegentSpacing.compact) {
                                ForEach(model.agents) { agent in
                                    Button {
                                        recipientAddress = agent.walletAddress
                                    } label: {
                                        Label(agent.name, systemImage: agent.kind.systemSymbol)
                                            .font(.regentSemiBold(13))
                                            .foregroundStyle(Color.regentChrome)
                                            .padding(.horizontal, RegentSpacing.cardInset)
                                            .frame(minHeight: 36)
                                            .background(Color.regentTrack, in: Capsule())
                                    }
                                    .buttonStyle(RegentPressScaleButtonStyle())
                                }
                            }
                        }
                    }
                }

                RegentSection("Base USDC Transfer (Gasless Paymaster)") {
                    HStack {
                        TextField("0x… recipient on Base", text: $recipientAddress)
                            .font(.regentMono(13))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Recipient address")

                        PasteButton(payloadType: String.self) { values in
                            guard let address = values.first else { return }
                            recipientAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
                            localError = nil
                        }
                        .accessibilityHint("Fills in the recipient address.")
                    }
                    if !recipientAddress.isEmpty && EVMAddress(recipientAddress) == nil {
                        Text("A Base address starts with 0x followed by 40 hexadecimal characters.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    TextField("Amount (USDC)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentMono(16))
                    RegentQuickAmountBar(
                        presets: ["5", "10", "25", "50"],
                        maxAmountText: availableMaxText,
                        amountText: $amountText
                    )
                    if !amountText.isEmpty && enteredAmount == nil {
                        Text("Enter a positive amount with up to six decimal places. Use \(locale.decimalSeparator ?? ".") for decimals and omit thousands separators.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }

                if let plan = shortfallPlan, let target = enteredAmount {
                    RegentSection {
                        RegentFundingShortfallBanner(plan: plan) {
                            shortfallContext = RegentFundingShortfallContext.smartAccountAction(
                                title: "Send Base USDC",
                                requiredAmount: target,
                                smartAccountBalance: smartUSDC
                            )
                        }
                        .listRowInsets(RegentListInsets.buttonRow)
                        .listRowBackground(Color.clear)
                    }
                }

                if let localError {
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                RegentSection {
                    RegentSlideToSignControl(
                        label: enteredAmount.map { "Slide to send \($0.formattedUSD)" } ?? "Slide to send USDC",
                        biometricEnabled: model.requireBiometricForSigning,
                        isDisabled: !model.allowsLiveActions || EVMAddress(recipientAddress) == nil || enteredAmount == nil,
                        phase: slidePhase
                    ) {
                        Task { await submitTransfer() }
                    }
                    .listRowInsets(RegentListInsets.buttonRow)
                    .listRowBackground(Color.clear)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Send Base USDC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(slidePhase == .signing)
                }
            }
        }
        .interactiveDismissDisabled(slidePhase == .signing)
        .sheet(item: $shortfallContext) { context in
            RegentFundingShortfallSheet(model: model, context: context) {
                Task { await model.refreshPortfolio() }
            }
        }
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }
        .regentSheet()
    }

    private func submitTransfer() async {
        guard let to = EVMAddress(recipientAddress),
              let amount = enteredAmount
        else {
            localError = "Enter a valid Base 0x address and positive USDC amount (up to 6 decimals)."
            slidePhase = .ready
            return
        }
        localError = nil
        slidePhase = .signing
        do {
            try await RegentBiometricGate.authorize(
                reason: "Sign \(amount.description) transfer on Base Mainnet",
                required: model.requireBiometricForSigning
            )
            _ = try await model.sendBaseUSDC(to: to, amount: amount)
            slidePhase = .confirmed
            try? await Task.sleep(for: .milliseconds(650))
            dismiss()
        } catch {
            localError = error.localizedDescription
            slidePhase = .ready
        }
    }
}

// MARK: - Receive QR Sheet

struct ReceiveUSDCSheet: View {
    let address: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.stack) {
                    Text("Send USDC or ETH on Base Mainnet only.")
                        .font(.regentBody(16))
                        .foregroundStyle(.regentText)
                        .multilineTextAlignment(.center)

                    QRCodeView(payload: address)
                        .frame(width: 220, height: 220)
                        .accessibilityLabel("QR code for your Base wallet address")

                    Text(address)
                        .font(.regentMono(13, relativeTo: .footnote))
                        .foregroundStyle(.regentText)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .padding(.horizontal, RegentSpacing.md)

                    Button {
                        UIPasteboard.general.string = address
                        copied = true
                        copies += 1
                    } label: {
                        Label(copied ? "Copied!" : "Copy Base Address", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .sensoryFeedback(.success, trigger: copies)
                    .task(id: copies) {
                        guard copied else { return }
                        do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                        copied = false
                    }
                    .padding(.horizontal, RegentSpacing.stack)

                    ShareLink(item: address) {
                        Label("Share Base Address", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                    .padding(.horizontal, RegentSpacing.stack)
                }
                .padding(.top, RegentSpacing.lg)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Receive on Base")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .regentSheet(detents: [.height(490), .large])
    }
}

// MARK: - Venice x402 Top-Up Sheet

private struct VeniceX402TopUpSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    private var enteredAmount: BaseUSDC? { BaseUSDC.parseUserAmount(amountText, locale: locale) }
    @State private var amountText = "5"
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var isFundingSigner = false
    @State private var copiedSigner = false
    @State private var signerCopies = 0
    @State private var localError: String?
    @State private var shortfallContext: RegentFundingShortfallContext?

    private var availableSignerMaxText: String? {
        guard ownerUSDC > .zero else { return nil }
        return ownerUSDC.decimalString.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    private var ownerEOA: EVMAddress? { model.session?.ownerEOAAddress }
    private var smartAccount: EVMAddress? { model.session?.smartAccountAddress }

    private var ownerUSDC: BaseUSDC {
        BaseUSDC.parse(model.ownerEOAHoldings?.usdcBalance ?? "0", allowZero: true) ?? .zero
    }

    private var smartUSDC: BaseUSDC {
        BaseUSDC.parse(model.primaryHoldings?.usdcBalance ?? "0", allowZero: true) ?? .zero
    }

    private var separateSigner: Bool {
        guard let owner = ownerEOA, let smart = smartAccount else { return false }
        return owner.lowercased != smart.lowercased
    }

    private var shortfall: BaseUSDC? {
        guard let target = enteredAmount, target.microUnits > ownerUSDC.microUnits else { return nil }
        return BaseUSDC(microUnits: target.microUnits - ownerUSDC.microUnits)
    }

    private var canTransferFromSmartAccount: Bool {
        guard separateSigner, ownerEOA != nil, let needed = shortfall else { return false }
        return smartUSDC.microUnits >= needed.microUnits
    }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection("Base USDC x402 Top-Up") {
                    TextField("Amount (USDC)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentMono(16))
                    RegentQuickAmountBar(
                        presets: ["5", "10", "25", "50"],
                        maxAmountText: availableSignerMaxText,
                        amountText: $amountText
                    )
                    if !amountText.isEmpty && enteredAmount == nil {
                        Text("Enter a positive amount with up to six decimal places. Use \(locale.decimalSeparator ?? ".") for decimals and omit thousands separators.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    Text("Signs an EIP-3009 USDC authorization on Base mainnet (chain 8453) from your Venice signing wallet so credit appears immediately.")
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)
                }

                if let ownerEOA {
                    RegentSection("Funding wallets") {
                        LabeledContent("Venice signer") {
                            Text("\(ownerUSDC.formattedUSD) USDC")
                                .font(.regentMono(13, relativeTo: .footnote))
                                .monospacedDigit()
                                .foregroundStyle(shortfall == nil ? Color.regentSuccess : Color.regentWarning)
                        }
                        if separateSigner {
                            LabeledContent("Smart Account") {
                                Text("\(smartUSDC.formattedUSD) USDC")
                                    .font(.regentMono(13, relativeTo: .footnote))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.regentChrome)
                            }
                        }
                        Button {
                            UIPasteboard.general.string = ownerEOA.rawValue
                            copiedSigner = true
                            signerCopies += 1
                        } label: {
                            HStack(spacing: RegentSpacing.xs) {
                                Text(copiedSigner ? "Copied Venice signer address" : "Copy signer \(ownerEOA.shortDisplay)")
                                    .font(.regentMono(13, relativeTo: .footnote))
                                Spacer()
                                Image(systemName: copiedSigner ? "checkmark" : "doc.on.doc")
                                    .font(.regentIconSmallMedium)
                            }
                            .foregroundStyle(copiedSigner ? Color.regentSuccess : Color.regentChrome)
                        }
                        .sensoryFeedback(.success, trigger: signerCopies)
                        .task(id: signerCopies) {
                            guard copiedSigner else { return }
                            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                            copiedSigner = false
                        }

                        if let needed = shortfall, let target = enteredAmount {
                            let context = RegentFundingShortfallContext.veniceTopUp(
                                requiredAmount: target,
                                signerBalance: ownerUSDC,
                                smartAccountBalance: smartUSDC,
                                signerAddress: ownerEOA,
                                smartAccountAddress: smartAccount
                            )
                            let plan = context.plan(
                                coinbaseAppInstalled: CoinbaseAppCheckout.Installation.detect() == .current,
                                applePayAvailable: PKPaymentAuthorizationController.canMakePayments()
                            )
                            RegentFundingShortfallBanner(plan: plan) {
                                shortfallContext = context
                            }
                            .listRowInsets(RegentListInsets.buttonRow)
                            .listRowBackground(Color.clear)
                            if canTransferFromSmartAccount {
                                Button {
                                    Task { await moveFromSmartAccount(amount: needed, to: ownerEOA) }
                                } label: {
                                    if isFundingSigner {
                                        ProgressView()
                                    } else {
                                        Text("Move \(needed.formattedUSD) USDC from Smart Account")
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                .disabled(!model.allowsLiveActions || isFundingSigner || slidePhase == .signing)
                            }
                        }
                    }
                }

                if let localError {
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                RegentSection {
                    RegentSlideToSignControl(
                        label: enteredAmount.map { "Slide to sign \($0.formattedUSD)" } ?? "Slide to sign top-up",
                        biometricEnabled: model.requireBiometricForSigning,
                        isDisabled: !model.allowsLiveActions || isFundingSigner || enteredAmount == nil,
                        phase: slidePhase
                    ) {
                        Task { await topUp() }
                    }
                    .listRowInsets(RegentListInsets.buttonRow)
                    .listRowBackground(Color.clear)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Top Up Venice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(slidePhase == .signing)
                }
            }
        }
        .interactiveDismissDisabled(slidePhase == .signing)
        .sheet(item: $shortfallContext) { context in
            RegentFundingShortfallSheet(model: model, context: context) {
                Task { await model.refreshPortfolio() }
            }
        }
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }
        .regentSheet(detents: [.medium, .large])
    }

    private func moveFromSmartAccount(amount: BaseUSDC, to signer: EVMAddress) async {
        localError = nil
        isFundingSigner = true
        defer { isFundingSigner = false }
        do {
            try await RegentBiometricGate.authorize(
                reason: "Move \(amount.description) to your Venice signing wallet",
                required: model.requireBiometricForSigning
            )
            _ = try await model.sendBaseUSDC(to: signer, amount: amount)
        } catch {
            localError = error.localizedDescription
        }
    }

    private func topUp() async {
        guard let amount = enteredAmount else {
            slidePhase = .ready
            return
        }
        localError = nil
        slidePhase = .signing
        do {
            try await RegentBiometricGate.authorize(
                reason: "Sign \(amount.description) Venice x402 top-up",
                required: model.requireBiometricForSigning
            )
            _ = try await model.topUpVeniceWithBaseUSDC(amount: amount)
            slidePhase = .confirmed
            try? await Task.sleep(for: .milliseconds(650))
            dismiss()
        } catch {
            localError = error.localizedDescription
            slidePhase = .ready
        }
    }
}
