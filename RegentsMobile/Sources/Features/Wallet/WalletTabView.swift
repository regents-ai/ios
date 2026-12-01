import RegentsCore
import RegentsPrivateCloud
import SwiftUI
import UIKit

struct WalletTabView: View {
    @Bindable var model: AppModel
    @State private var showingSendSheet = false
    @State private var showingReceiveSheet = false
    @State private var showingVeniceTopUpSheet = false
    @State private var copiedAddress = false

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
        VStack(alignment: .leading, spacing: 14) {
            Text("Base Smart Account")
                .font(.regentDisplay(24, relativeTo: .title2))
                .foregroundStyle(Color.regentText)
            Text("Sign in with Privy to open your gasless Coinbase CDP Smart Account on Base. Fund with Coinbase Onramp, send USDC to agents, or top up Venice x402.")
                .font(.regentBody(14))
                .foregroundStyle(Color.regentTextMuted)
            Button("Sign In") {
                model.showingSignInSheet = true
            }
            .buttonStyle(RegentPrimaryButtonStyle())
        }
        .regentCard()
    }

    private var baseWalletHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("BASE MAINNET", systemImage: "checkmark.shield.fill")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentAccent)
                Spacer()
                if model.isRefreshingWallet {
                    ProgressView().controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("$\(model.primaryHoldings?.usdcBalance ?? "0.00")")
                    .font(.regentDisplay(40, relativeTo: .largeTitle))
                    .foregroundStyle(Color.regentText)
                Text("USDC · \(model.primaryHoldings?.ethBalance ?? "0.0000") ETH")
                    .font(.regentMono(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
            }

            if let addr = model.session?.smartAccountAddress {
                Button {
                    UIPasteboard.general.string = addr.rawValue
                    copiedAddress = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedAddress = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(addr.shortDisplay)
                            .font(.regentMono(13, relativeTo: .footnote))
                        Image(systemName: copiedAddress ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .foregroundStyle(copiedAddress ? Color.regentSuccess : Color.regentTextMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.regentSurfaceElevated)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy Base Smart Account address")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard()
    }

    private var actionButtonsRow: some View {
        VStack(spacing: 10) {
            Button {
                Task { await model.openHostedOnramp() }
            } label: {
                if model.isOpeningOnramp {
                    ProgressView().tint(Color.regentOnAccent)
                } else {
                    Label("Add USDC via Coinbase", systemImage: "plus.circle.fill")
                }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(model.isOpeningOnramp || model.session?.smartAccountAddress == nil)

            HStack(spacing: 10) {
                Button {
                    showingSendSheet = true
                } label: {
                    Label("Send", systemImage: "arrow.up.right")
                }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(model.session?.smartAccountAddress == nil)

                Button {
                    showingReceiveSheet = true
                } label: {
                    Label("Receive", systemImage: "qrcode")
                }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(model.session?.smartAccountAddress == nil)
            }
        }
    }

    private var veniceX402Card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Venice Private Cloud (x402)", systemImage: "lock.icloud")
                    .font(.regentSemiBold(15))
                    .foregroundStyle(Color.regentText)
                Spacer()
                if let usd = model.veniceBalance?.usd {
                    Text(usd.formatted(.currency(code: "USD")))
                        .font(.regentMono(13))
                        .foregroundStyle(Color.regentSuccess)
                }
            }

            Text("Fund accountless Venice Private & TEE inference directly from Base USDC using EIP-3009 x402 authorization.")
                .font(.regentBody(13))
                .foregroundStyle(Color.regentTextMuted)

            Button("Top Up Venice with Base USDC") {
                showingVeniceTopUpSheet = true
            }
            .buttonStyle(RegentSecondaryButtonStyle())
            .disabled(model.session?.ownerEOAAddress == nil)
        }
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
                    .disabled(isSending || EVMAddress(recipientAddress) == nil || BaseUSDC.parse(amountText) == nil)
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
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Send USDC or ETH on Base Mainnet only.")
                    .font(.regentBody(14))
                    .foregroundStyle(Color.regentTextMuted)
                    .multilineTextAlignment(.center)

                QRCodeView(payload: address)
                    .frame(width: 220, height: 220)

                Text(address)
                    .font(.regentMono(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentText)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)

                Button {
                    UIPasteboard.general.string = address
                    copied = true
                } label: {
                    Label(copied ? "Copied!" : "Copy Base Address", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(RegentPrimaryButtonStyle())
                .padding(.horizontal, 20)

                Spacer()
            }
            .padding(.top, 24)
            .background(Color.regentBg)
            .navigationTitle("Receive on Base")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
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
                    .disabled(isSubmitting || BaseUSDC.parse(amountText) == nil)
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
