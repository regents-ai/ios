import RegentsCore
import RegentsPrivateCloud
import SwiftUI
import UIKit

struct WalletTabView: View {
    @Bindable var model: AppModel
    @State private var showingSendSheet = false
    @State private var showingReceiveSheet = false
    @State private var showingVeniceTopUpSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedAddress = false
    @State private var addressCopies = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !model.isSignedIn {
                        signedOutCard
                    } else {
                        baseWalletHeroCard
                        actionButtonsRow
                        veniceX402Card
                    }
                }
                .padding(16)
            }
            .background(Color.regentBg)
            .refreshable {
                guard model.allowsLiveActions else { return }
                await model.refreshPortfolio()
                await model.refreshVeniceBalance()
            }
            .navigationTitle("Base Wallet")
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
                Image(systemName: "wallet.bifold.fill")
                    .foregroundStyle(Color.regentAccent)
                    .accessibilityHidden(true)
                Text("Base Smart Account")
                    .font(.regentSemiBold(15))
                Spacer()
                if model.isRefreshingWallet { ProgressView().controlSize(.small) }
            }

            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text("USDC balance")
                    .font(.regentMedium(13, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                Text(displayBalance)
                    .font(.regentSemiBold(44, relativeTo: .largeTitle))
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
        .background {
            shape.fill(Color.regentSurface)
            shape.fill(LinearGradient(
                colors: [Color.regentAccent.opacity(0.17), Color.regentAccent.opacity(0.05), .clear],
                startPoint: .topTrailing, endPoint: .bottomLeading
            ))
        }
        .overlay { shape.strokeBorder(Color.regentAccent.opacity(0.26), lineWidth: 1) }
        .staggeredEntrance(0)
    }

    private var displayBalance: String {
        guard let raw = model.primaryHoldings?.usdcBalance else { return "—" }
        guard let usdc = BaseUSDC.parse(raw, allowZero: true) else { return "$" + raw }
        return usdc.decimalValue.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
    }

    private var actionButtonsRow: some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Button {
                Task { await model.openHostedOnramp() }
            } label: {
                walletAction("Fund", symbol: "plus", busy: model.isOpeningOnramp)
            }
            .disabled(model.isOpeningOnramp || !model.allowsLiveActions)
            .accessibilityHint("Opens Coinbase to add funds to your wallet.")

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
        .frame(maxWidth: .infinity)
        .regentCard(padding: 12)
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
                    TextField("0x… recipient on Base", text: $recipientAddress)
                        .font(.regentMono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Amount (USDC, e.g. 5.00)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentMono(16))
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
                            Text("Sign & Send Base USDC")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!model.allowsLiveActions || isSending || EVMAddress(recipientAddress) == nil || BaseUSDC.parse(amountText) == nil)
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
              let amount = BaseUSDC.parse(amountText)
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
        .regentSheet()
    }
}

// MARK: - Venice x402 Top-Up Sheet

private struct VeniceX402TopUpSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = "5.00"
    @State private var isSubmitting = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Base USDC x402 Top-Up") {
                    TextField("Amount (USDC, e.g. 5.00)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentMono(16))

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
                            Text("Sign EIP-3009 Top-Up")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!model.allowsLiveActions || isSubmitting || BaseUSDC.parse(amountText) == nil)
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
        .regentSheet()
    }

    private func topUp() async {
        guard let amount = BaseUSDC.parse(amountText) else { return }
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
