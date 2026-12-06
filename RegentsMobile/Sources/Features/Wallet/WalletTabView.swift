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
    @State private var copiedAddress = false
    @State private var addressCopies = 0

    var body: some View {
        NavigationStack(path: $model.walletPath) {
            ScrollView {
                VStack(spacing: 18) {
                    if !model.isSignedIn {
                        signedOutCard
                    } else {
                        balanceHero
                        actionButtonsRow
                        walletFacts
                        RampActivitySection(model: model)
                        veniceCredit
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .defaultScrollAnchor(model.isSignedIn ? .top : .center, for: .alignment)
            .regentBackdrop(.glows)
            .refreshable {
                guard model.allowsLiveActions else { return }
                await model.refreshPortfolio()
                await model.refreshRampActivity()
                await model.refreshVeniceBalance()
            }
            .navigationTitle("Base Wallet")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: model.session?.smartAccountAddress) {
                if model.isSignedIn { await model.refreshRampActivity() }
            }
            .toolbar {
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
                if model.isSignedIn { RampReceiptView(model: model, id: id) } else { signedOutCard.padding() }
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
            .sheet(isPresented: $showingSendSheet) {
                SendUSDCSheet(model: model, initialRecipient: nil)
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
                if let raw = model.primaryHoldings?.usdcBalance {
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
            .foregroundStyle(Color.regentAccent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.primaryHoldings.map { "\($0.usdcBalance) USDC" } ?? "Balance unavailable")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, RegentSpacing.sm)
        .background { BalanceGlow() }
        .staggeredEntrance(0)
    }

    private var actionButtonsRow: some View {
        let columns = Array(repeating: GridItem(.flexible(), alignment: .top), count: typeSize.isAccessibilitySize ? 2 : 4)
        return LazyVGrid(columns: columns, spacing: RegentSpacing.md) {
            Button { rampDirection = .buy } label: { walletAction("Add money", symbol: "plus") }
            Button { rampDirection = .sell } label: { walletAction("Cash out", symbol: "arrow.down.left") }
            Button { showingSendSheet = true } label: {
                walletAction("Send", symbol: "arrow.up.right")
            }
            .accessibilityHint("Enter a recipient and amount in Base USDC.")

            Button { showingReceiveSheet = true } label: {
                walletAction("Receive", symbol: "qrcode")
            }
            .accessibilityHint("Shows your Base address and QR code.")
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .disabled(model.session?.smartAccountAddress == nil)
        .staggeredEntrance(1)
    }

    private func walletAction(_ title: String, symbol: String) -> some View {
        VStack(spacing: 8) {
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
                HStack(spacing: RegentSpacing.md) {
                    Text("Address")
                        .font(.regentBody(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer(minLength: 0)
                    Button {
                        UIPasteboard.general.string = address.rawValue
                        copiedAddress = true
                        addressCopies += 1
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Text(copiedAddress ? "Copied" : address.shortDisplay)
                                .font(.regentMono(13, relativeTo: .footnote))
                            Image(systemName: copiedAddress ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.medium))
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        }
                        .foregroundStyle(copiedAddress ? Color.regentSuccess : Color.regentChrome)
                        .frame(minHeight: 44)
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
                RegentFactRow("ETH", value: eth, mono: true)
            }
        }
        .staggeredEntrance(2)
    }

    private var veniceCredit: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Venice credit")
                .regentEyebrowStyle(14)
                .accessibilityAddTraits(.isHeader)
            if let usd = model.veniceCreditUSD {
                Text(usd.formatted(.currency(code: "USD")))
                    .font(.regentNumeral(36, relativeTo: .title))
                    .foregroundStyle(Color.regentAccent)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : RegentMotion.snappy, value: usd)
                    .accessibilityLabel("Available credit, \(usd.formatted(.currency(code: "USD")))")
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

/// A soft glow behind the balance, breathing on the same 3.8 s cycle as the page's corner glows.
private struct BalanceGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let glow = EllipticalGradient(colors: [Color.regentGlow.opacity(0.3), .clear])
        Group {
            if reduceMotion {
                glow.opacity(0.8)
            } else {
                glow.phaseAnimator([0.6, 1.0]) { content, intensity in
                    content.opacity(intensity)
                } animation: { _ in
                    .easeInOut(duration: 1.9)
                }
            }
        }
        .frame(width: 360, height: 200)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Send Base USDC Sheet

struct SendUSDCSheet: View {
    @Bindable var model: AppModel
    let initialRecipient: MobileAgent?

    @Environment(\.dismiss) private var dismiss
    @State private var recipientAddress: String
    @Environment(\.locale) private var locale
    private var enteredAmount: BaseUSDC? { BaseUSDC.parseUserAmount(amountText, locale: locale) }
    @State private var amountText = ""
    @State private var isSending = false
    @State private var localError: String?

    init(model: AppModel, initialRecipient: MobileAgent?) {
        self.model = model
        self.initialRecipient = initialRecipient
        _recipientAddress = State(initialValue: initialRecipient?.walletAddress ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if !model.agents.isEmpty {
                    RegentSection("Quick Pick · My Agents") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(model.agents) { agent in
                                    Button {
                                        recipientAddress = agent.walletAddress
                                    } label: {
                                        Label(agent.name, systemImage: agent.kind.systemSymbol)
                                            .font(.regentSemiBold(13))
                                            .foregroundStyle(Color.regentChrome)
                                            .padding(.horizontal, 12)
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
                    if !amountText.isEmpty && enteredAmount == nil {
                        Text("Enter a positive amount with up to six decimal places. Use \(locale.decimalSeparator ?? ".") for decimals and omit thousands separators.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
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
                    Button {
                        Task { await submitTransfer() }
                    } label: {
                        if isSending {
                            ProgressView()
                        } else {
                            Text(enteredAmount.map { "Sign & Send \($0.description)" } ?? "Sign & Send Base USDC")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!model.allowsLiveActions || isSending || EVMAddress(recipientAddress) == nil || enteredAmount == nil)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Send Base USDC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .regentSheet()
    }

    private func submitTransfer() async {
        guard let to = EVMAddress(recipientAddress),
              let amount = enteredAmount
        else {
            localError = "Enter a valid Base 0x address and positive USDC amount (up to 6 decimals)."
            return
        }
        localError = nil
        isSending = true
        defer { isSending = false }
        do {
            _ = try await model.sendBaseUSDC(to: to, amount: amount)
            dismiss()
        } catch {
            localError = error.localizedDescription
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
                VStack(spacing: 20) {
                    Text("Send USDC or ETH on Base Mainnet only.")
                        .font(.regentBody(16))
                        .foregroundStyle(Color.regentText)
                        .multilineTextAlignment(.center)

                    QRCodeView(payload: address)
                        .frame(width: 220, height: 220)
                        .accessibilityLabel("QR code for your Base wallet address")

                    Text(address)
                        .font(.regentMono(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentText)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16)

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
                    .padding(.horizontal, 20)
                }
                .padding(.top, 24)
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
    @State private var isSubmitting = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                RegentSection("Base USDC x402 Top-Up") {
                    TextField("Amount (USDC)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentMono(16))
                    if !amountText.isEmpty && enteredAmount == nil {
                        Text("Enter a positive amount with up to six decimal places. Use \(locale.decimalSeparator ?? ".") for decimals and omit thousands separators.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    Text("Signs an EIP-3009 USDC authorization on Base mainnet (chain 8453) with your CDP wallet so Venice credits your accountless balance immediately.")
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)
                }

                if let localError {
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                RegentSection {
                    Button {
                        Task { await topUp() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text(enteredAmount.map { "Sign \($0.description) Top-Up" } ?? "Sign USDC Top-Up")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!model.allowsLiveActions || isSubmitting || enteredAmount == nil)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Top Up Venice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
    }

    private func topUp() async {
        guard let amount = enteredAmount else { return }
        localError = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            _ = try await model.topUpVeniceWithBaseUSDC(amount: amount)
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}
