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
                VStack(spacing: 16) {
                    if !model.isSignedIn {
                        signedOutCard
                    } else {
                        baseWalletHeroCard
                        actionButtonsRow
                        RampActivitySection(model: model)
                        veniceX402Card
                    }
                }
                .padding(16)
            }
            .background(Color.regentBg)
            .refreshable {
                guard model.allowsLiveActions else { return }
                await model.refreshPortfolio()
                await model.refreshRampActivity()
                await model.refreshVeniceBalance()
            }
            .navigationTitle("Base Wallet")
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
            symbol: "wallet.bifold",
            title: "Your Base wallet",
            detail: "Sign in to fund your smart account, send USDC, and review requests from your agents.",
            actionTitle: "Sign In"
        ) { model.showingSignInSheet = true }
    }

    private var baseWalletHeroCard: some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.outer, style: .continuous)
        return VStack(alignment: .leading, spacing: RegentSpacing.lg) {
            HStack(spacing: RegentSpacing.sm) {
                Label("BASE MAINNET", systemImage: "checkmark.shield.fill")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentAccent)
                Spacer()
                if model.isRefreshingWallet { ProgressView().controlSize(.small) }
            }

            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text("Smart Account")
                    .font(.regentMedium(14, relativeTo: .subheadline))
                Text(displayBalance)
                    .font(.regentDisplay(40, relativeTo: .largeTitle))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : RegentMotion.snappy, value: displayBalance)
                    .accessibilityLabel(model.primaryHoldings.map { "\($0.usdcBalance) USDC" } ?? "Balance unavailable")
                if let eth = model.primaryHoldings?.ethBalance {
                    Text("\(eth) ETH")
                        .font(.regentMono(14))
                        .foregroundStyle(Color.regentTextMuted)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : RegentMotion.snappy, value: eth)
                }
            }

            if let address = model.session?.smartAccountAddress {
                Button {
                    UIPasteboard.general.string = address.rawValue
                    copiedAddress = true
                    addressCopies += 1
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(copiedAddress ? "Copied" : address.shortDisplay)
                            .font(.regentMono(12, relativeTo: .caption))
                        Image(systemName: copiedAddress ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .symbolEffect(.bounce, value: reduceMotion ? 0 : addressCopies)
                    }
                    .foregroundStyle(copiedAddress ? Color.regentSuccess : Color.regentText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.thinMaterial, in: Capsule())
                    .frame(minHeight: 44)
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .accessibilityLabel("Copy Base Smart Account address")
                .accessibilityHint("Copies the full wallet address.")
                .sensoryFeedback(.success, trigger: addressCopies)
                .task(id: addressCopies) {
                    guard copiedAddress else { return }
                    do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                    copiedAddress = false
                }
            }
        }
        .padding(RegentSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color.regentText)
        .background(RadialGradient(colors: [Color.regentAccent.opacity(0.24), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: 220), in: shape)
        .background(LinearGradient(colors: [.regentSurfaceElevated, .regentSurface, .regentBg],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
        .overlay(alignment: .bottomTrailing) {
            RegentEmblem()
                .fill(Color.regentAccent.opacity(0.42))
                .frame(width: 36, height: 22)
                .padding(RegentSpacing.md)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [.regentAccent.opacity(0.6), .regentBorder, .regentTextMuted.opacity(0.5)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .staggeredEntrance(0)
    }

    private var displayBalance: String {
        guard let raw = model.primaryHoldings?.usdcBalance else { return "—" }
        guard let usdc = BaseUSDC.parse(raw, allowZero: true) else { return raw + " USDC" }
        return usdc.decimalValue.formatted(.number.precision(.fractionLength(2...6))) + " USDC"
    }

    private var actionButtonsRow: some View {
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 6) {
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
        .padding(6)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: RegentRadius.outer, style: .continuous))
    }

    private func walletAction(_ title: String, symbol: String, busy: Bool = false) -> some View {
        VStack(spacing: 8) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: symbol)
                    .font(.headline)
                    .foregroundStyle(Color.regentAccent)
            }
            Text(title)
                .font(.regentMedium(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentText)
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .contentShape(Rectangle())
    }

    private var veniceX402Card: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            Label("Venice credit", systemImage: "lock.icloud")
                .font(.regentSemiBold(17))
                .foregroundStyle(Color.regentText)
            if let usd = model.veniceCreditUSD {
                Text(usd.formatted(.currency(code: "USD")))
                    .font(.regentSemiBold(28, relativeTo: .title))
                    .foregroundStyle(Color.regentText)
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard()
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
                    Section("Quick Pick · My Agents") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(model.agents) { agent in
                                    Button {
                                        recipientAddress = agent.walletAddress
                                    } label: {
                                        Label(agent.name, systemImage: agent.kind.systemSymbol)
                                            .font(.regentMedium(13))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Section("Base USDC Transfer (Gasless Paymaster)") {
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
                    Section {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                Section {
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
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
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
                        .font(.regentBody(14))
                        .foregroundStyle(Color.regentTextMuted)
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
            .background(Color.regentBg)
            .navigationTitle("Receive on Base")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(490), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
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
                Section("Base USDC x402 Top-Up") {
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
                    Section {
                        Text(localError)
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentError)
                    }
                }

                Section {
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
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
            .navigationTitle("Top Up Venice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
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
