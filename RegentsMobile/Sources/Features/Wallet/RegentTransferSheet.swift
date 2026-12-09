import RegentsCore
import RegentsWallet
import SwiftUI

enum RegentTransferMode: Equatable, Hashable {
    case directSend(initialRecipient: MobileAgent? = nil, initialPaymentQR: BasePaymentQR? = nil)
    case veniceTopUp, cloakRefill(CloakRefillTarget), paymentRequest(MobilePaymentRequest)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.directSend(let a1, let q1), .directSend(let a2, let q2)): a1 == a2 && q1 == q2
        case (.veniceTopUp, .veniceTopUp): true
        case (.cloakRefill(let a), .cloakRefill(let b)): a == b
        case (.paymentRequest(let a), .paymentRequest(let b)): a == b
        default: false
        }
    }
    func hash(into hasher: inout Hasher) {
        switch self {
        case .directSend(let a, let q): hasher.combine(0); hasher.combine(a?.id); hasher.combine(q?.recipient.lowercased)
        case .veniceTopUp: hasher.combine(1); case .cloakRefill(let t): hasher.combine(2); hasher.combine(t.id); case .paymentRequest(let r): hasher.combine(3); hasher.combine(r.id)
        }
    }
}

struct RegentTransferSheet: View {
    let mode: RegentTransferMode; var onCompleted: (() -> Void)?

    @Environment(NavigationRouter.self) private var router; @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat; @Environment(AgentsStore.self) private var agentsStore; @Environment(RegentPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss; @Environment(\.locale) private var locale; @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var recipientAddress: String; @State private var amountText: String
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready; @State private var isWorking = false
    @State private var localError: String?; @State private var shortfallContext: RegentFundingShortfallContext?
    @State private var transferAttemptID = UUID(); @State private var pendingSubmissionHash: String?

    init(mode: RegentTransferMode, onCompleted: (() -> Void)? = nil) {
        self.mode = mode; self.onCompleted = onCompleted
        switch mode {
        case .directSend(let agent, let qr): _recipientAddress = State(initialValue: qr?.recipient.rawValue ?? agent?.walletAddress ?? ""); _amountText = State(initialValue: qr?.amountUSDC?.formattedUserInput(locale: .current) ?? "")
        case .veniceTopUp: _recipientAddress = State(initialValue: ""); _amountText = State(initialValue: "5")
        case .cloakRefill: _recipientAddress = State(initialValue: ""); _amountText = State(initialValue: "10")
        case .paymentRequest: _recipientAddress = State(initialValue: ""); _amountText = State(initialValue: "")
        }
    }

    private var enteredAmount: BaseUSDC? { BaseUSDC.parseUserAmount(amountText, locale: locale) }
    private var recipientValidationError: String? {
        let trimmed = recipientAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let addr = EVMAddress(trimmed) else {
            return "A Base address starts with 0x followed by 40 hexadecimal characters."
        }
        if addr.isZeroAddress {
            return "Cannot send USDC to the zero/burn address (0x000…000)."
        }
        if addr.isUSDCContract {
            return "That is the Base USDC token contract address. Sending USDC there permanently loses funds."
        }
        if !addr.hasValidEIP55Checksum {
            return "This mixed-case address failed its EIP-55 checksum. Double-check for a typo before sending."
        }
        return nil
    }
    private var smartUSDC: BaseUSDC { BaseUSDC.parse(wallet.primaryHoldings?.usdcBalance ?? "0", allowZero: true) ?? .zero }
    private var ownerEOA: EVMAddress? { wallet.session?.ownerEOAAddress }
    private var smartAccount: EVMAddress? { wallet.session?.smartAccountAddress }
    private var ownerUSDC: BaseUSDC { BaseUSDC.parse(wallet.ownerEOAHoldings?.usdcBalance ?? "0", allowZero: true) ?? .zero }
    private var separateSigner: Bool { ownerEOA != nil && smartAccount != nil && ownerEOA?.lowercased != smartAccount?.lowercased }
    private var veniceShortfall: BaseUSDC? { enteredAmount.flatMap { $0.microUnits > ownerUSDC.microUnits ? BaseUSDC(microUnits: $0.microUnits - ownerUSDC.microUnits) : nil } }
    private var availableMaxText: String? {
        let sep = locale.decimalSeparator ?? "."
        if case .veniceTopUp = mode { return ownerUSDC > .zero ? ownerUSDC.decimalString.replacingOccurrences(of: ".", with: sep) : nil }
        return wallet.primaryHoldings.flatMap { BaseUSDC.parse($0.usdcBalance, allowZero: false)?.decimalString.replacingOccurrences(of: ".", with: sep) }
    }
    private var isPaymentRequest: Bool { if case .paymentRequest = mode { return true }; return false }
    private var sheetTitle: String { switch mode { case .directSend: "Send Base USDC"; case .veniceTopUp: "Top Up Venice"; case .cloakRefill(let t): "Refill \(t.title)"; case .paymentRequest: "Payment Request" } }

    var body: some View {
        NavigationStack {
            Group {
                if let pendingHash = pendingSubmissionHash {
                    pendingSubmissionBody(userOpHash: pendingHash)
                } else if case .paymentRequest(let r) = mode {
                    paymentRequestBody(wallet.paymentRequests.first(where: { $0.id == r.id }) ?? r)
                } else {
                    formBody
                }
            }
                .navigationTitle(sheetTitle).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button(isPaymentRequest || pendingSubmissionHash != nil ? "Close" : "Cancel") { dismiss() }.disabled(slidePhase == .signing || isWorking)
                        RegentHelpButton(topic: .transfer).disabled(slidePhase == .signing || isWorking)
                    }
                }
        }.interactiveDismissDisabled(slidePhase == .signing || isWorking)
        .regentFastSheet(item: $shortfallContext) { RegentFundingSheet(mode: .shortfall($0)) { Task { await wallet.refreshPortfolio() } } }
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }.regentSheet(detents: isPaymentRequest ? [.large] : [.medium, .large])
        .onChange(of: recipientAddress) { _, _ in transferAttemptID = UUID() }
        .onChange(of: amountText) { _, _ in transferAttemptID = UUID() }
        .onDisappear { if case .directSend = mode { router.pendingScannedPaymentQR = nil } }
    }

    private func pendingSubmissionBody(userOpHash: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    Label("Submitted on Base", systemImage: "clock.badge.checkmark")
                        .font(.regentDisplay(22, relativeTo: .title2))
                        .foregroundStyle(Color.regentChrome)
                    Text("Your transfer has been broadcast to Base mainnet and is awaiting final confirmation. Check Wallet Activity shortly — do not resend.")
                        .font(.regentBody(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                RegentHairlines {
                    RegentFactRow("Status", value: "Awaiting confirmation")
                    RegentFactRow("UserOp Hash", value: userOpHash, mono: true)
                }
                Button("Done") { onCompleted?(); dismiss() }.buttonStyle(RegentPrimaryButtonStyle())
            }
            .padding(RegentSpacing.stack)
        }
        .regentBackdrop(.plain)
    }

    private var formBody: some View {
        Form {
            switch mode { case .directSend: directSendSections; case .veniceTopUp: veniceSections; case .cloakRefill(let target): cloakRefillSections(target); case .paymentRequest: EmptyView() }
            if let localError { RegentSection { Text(localError).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError) } }
            RegentSection {
                RegentSlideToSignControl(label: slideLabel, biometricEnabled: preferences.requireBiometricForSigning, isDisabled: slideDisabled, phase: slidePhase) {
                    guard !isWorking, slidePhase == .ready else { return }
                    slidePhase = .signing; isWorking = true
                    Task { await submitFormTransfer() }
                }
                    .listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
            }
        }.regentGroupedList(.plain).disabled(slidePhase == .signing || isWorking)
    }

    @ViewBuilder private var directSendSections: some View {
        if !agentsStore.agents.isEmpty {
            RegentSection("Quick Pick · My Agents") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RegentSpacing.compact) {
                        ForEach(agentsStore.agents) { agent in
                            Button { recipientAddress = agent.walletAddress } label: {
                                Label(agent.name, systemImage: agent.kind.systemSymbol).font(.regentSemiBold(13)).foregroundStyle(Color.regentChrome)
                                    .padding(.horizontal, RegentSpacing.cardInset).frame(minHeight: 36).background(Color.regentTrack, in: Capsule())
                            }.buttonStyle(RegentPressScaleButtonStyle())
                        }
                    }
                }
            }
        }
        RegentSection("Base USDC Transfer (Gasless Paymaster)") {
            HStack {
                TextField("0x… recipient on Base", text: $recipientAddress).font(.regentMono(13)).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("Recipient address")
                PasteButton(payloadType: String.self) { if let a = $0.first { recipientAddress = a.trimmingCharacters(in: .whitespacesAndNewlines); localError = nil } }.accessibilityHint("Fills in the recipient address.")
            }
            if let recipientValidationError {
                Text(recipientValidationError)
                    .font(.regentBody(12))
                    .foregroundStyle(EVMAddress(recipientAddress) == nil ? Color.regentTextMuted : Color.regentError)
            }
            amountEntryRow
        }
        if let target = enteredAmount, target.microUnits > smartUSDC.microUnits {
            RegentSection { shortfallBanner(.smartAccountAction(title: "Send Base USDC", requiredAmount: target, smartAccountBalance: smartUSDC)).listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear) }
        }
    }

    @ViewBuilder private var veniceSections: some View {
        RegentSection("Base USDC x402 Top-Up") {
            amountEntryRow
            Text("Signs an EIP-3009 USDC authorization on Base mainnet (chain 8453) from your Venice signing wallet so credit appears immediately.").font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
        }
        if let ownerEOA {
            RegentSection("Funding wallets") {
                LabeledContent("Venice signer") { Text("\(ownerUSDC.formattedUSD) USDC").font(.regentMono(13, relativeTo: .footnote)).monospacedDigit().foregroundStyle(veniceShortfall == nil ? Color.regentSuccess : Color.regentWarning) }
                if separateSigner { LabeledContent("Smart Account") { Text("\(smartUSDC.formattedUSD) USDC").font(.regentMono(13, relativeTo: .footnote)).monospacedDigit().foregroundStyle(Color.regentChrome) } }
                HStack { RegentCopyButton(ownerEOA.rawValue, style: .labeled("Copy signer \(ownerEOA.shortDisplay)")); Spacer() }
                if let needed = veniceShortfall, let target = enteredAmount {
                    shortfallBanner(.veniceTopUp(requiredAmount: target, signerBalance: ownerUSDC, smartAccountBalance: smartUSDC, signerAddress: ownerEOA, smartAccountAddress: smartAccount)).listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
                    if separateSigner && smartUSDC.microUnits >= needed.microUnits {
                        Button {
                            guard !isWorking, slidePhase == .ready else { return }
                            isWorking = true
                            let key = transferAttemptID.uuidString
                            Task {
                                await runBiometric("Move \(needed.description) to your Venice signing wallet", alreadyLatched: true) { _ in
                                    let res = try await wallet.sendBaseUSDC(to: ownerEOA, amount: needed, idempotencyKey: key)
                                    if res.status.lowercased() != "complete" { pendingSubmissionHash = res.userOperationHash }
                                    transferAttemptID = UUID()
                                }
                            }
                        } label: {
                            if isWorking { ProgressView() } else { Text("Move \(needed.formattedUSD) USDC from Smart Account").frame(maxWidth: .infinity) }
                        }.disabled(!router.allowsLiveActions || isWorking || slidePhase == .signing)
                    }
                }
            }
        }
    }

    @ViewBuilder private func cloakRefillSections(_ target: CloakRefillTarget) -> some View {
        RegentSection("Destination") {
            RegentFactRow("Vault", value: "\(target.title) (\(target.deviceName))"); RegentFactRow("Network", value: "\(target.network) · \(target.asset)")
            RegentFactRow("Deposit address", value: target.depositAddress.shortDisplay, mono: true); RegentFactRow("Current balance", value: preferences.hideBalances ? "••••" : target.currentBalance.formattedUSD, mono: true)
        }
        RegentSection("Refill amount (Base USDC)") { amountEntryRow }
    }

    @ViewBuilder private var amountEntryRow: some View {
        TextField("Amount (USDC)", text: $amountText).keyboardType(.decimalPad).font(.regentMono(16))
        RegentQuickAmountBar(presets: ["5", "10", "25", "50"], maxAmountText: availableMaxText, amountText: $amountText)
        if !amountText.isEmpty && enteredAmount == nil { Text("Enter a positive amount with up to six decimal places. Use \(locale.decimalSeparator ?? ".") for decimals and omit thousands separators.").font(.regentBody(12)).foregroundStyle(Color.regentTextMuted) }
    }

    private func shortfallBanner(_ context: RegentFundingShortfallContext) -> some View {
        RegentFundingShortfallBanner(plan: context.plan(coinbaseAppInstalled: CapabilityCache.shared.canUseCoinbaseApp, applePayAvailable: CapabilityCache.shared.canMakeApplePayPayments)) { shortfallContext = context }
    }

    private func paymentRequestBody(_ request: MobilePaymentRequest) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    HStack(alignment: .center) {
                        Text("Base Mainnet · Agent Request")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineralMuted)
                        Spacer(minLength: RegentSpacing.xs)
                        YukonTelemetryGraphic(motif: .signalBars([0.92, 0.70, 0.44]), size: CGSize(width: 28, height: 22))
                    }
                    let formattedAmount = BaseUSDC.formatUSD(request.amount)
                    HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                        Text(formattedAmount)
                            .font(.regentNumeral(44, relativeTo: .largeTitle))
                            .tracking(-0.8)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.32)
                        Text("USDC")
                            .font(.regentMono(14, relativeTo: .subheadline))
                            .foregroundStyle(Color.yukonOnMineralMuted)
                            .fixedSize()
                    }
                    .foregroundStyle(Color.yukonOnMineral)
                    .accessibilityElement(children: .combine)
                    Rectangle().fill(Color.yukonMineralRule).frame(height: 1)
                    Text("Requested by \(request.agentName)")
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .yukonMineralCard(request.status == .paid ? .forest : (request.status == .waiting ? .ochre : .carbon), padding: RegentSpacing.md)
                RegentHairlines {
                    RegentFactRow("Status", value: request.status.label); RegentFactRow("Recipient", value: request.to, mono: true); RegentFactRow("Agent Wallet", value: request.agentWallet, mono: true)
                    if !request.note.isEmpty { RegentFactRow("Note", value: request.note) }; if let txHash = request.txHash { RegentFactRow("Transaction", value: txHash, mono: true) }
                }
                if request.status == .waiting, let needed = BaseUSDC.parse(request.amount), needed.microUnits > smartUSDC.microUnits {
                    shortfallBanner(.smartAccountAction(title: "Pay \(request.agentName)", requiredAmount: needed, smartAccountBalance: smartUSDC))
                }
                if let localError { Text(localError).font(.regentBody(13)).foregroundStyle(Color.regentError) }
                if request.status == .waiting {
                    if let submittedHash = wallet.pendingPaymentRequestHash(for: request.id) {
                        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                            Label("Submitted on Base · Confirming", systemImage: "clock.badge.checkmark")
                                .font(.regentSemiBold(15, relativeTo: .headline))
                                .foregroundStyle(Color.regentChrome)
                            Text("This request was already broadcast to Base mainnet and is awaiting final confirmation. Do not pay again.")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentTextMuted)
                                .fixedSize(horizontal: false, vertical: true)
                            RegentFactRow("UserOp Hash", value: submittedHash, mono: true)
                            Button {
                                guard !isWorking else { return }
                                Task {
                                    isWorking = true; defer { isWorking = false }
                                    await wallet.refreshPaymentRequests()
                                }
                            } label: {
                                if isWorking { ProgressView() } else { Text("Check Confirmation Status").frame(maxWidth: .infinity) }
                            }
                            .buttonStyle(RegentSecondaryButtonStyle())
                            .disabled(isWorking)
                        }
                        .regentCard(padding: RegentSpacing.md)
                    } else {
                        let localPolicy = wallet.spendPolicies.first(where: { $0.subjectId == request.agentId })
                        let policyDecision = localPolicy?.evaluate(amountString: request.amount)
                        let isPolicyBlocked = policyDecision?.isDenied == true
                        if isPolicyBlocked {
                            Text(localPolicy?.isPaused == true ? "Spending for \(request.agentName) is paused by your spend policy." : "Blocked by your spend policy.")
                                .font(.regentBody(13)).foregroundStyle(Color.regentError)
                        }
                        VStack(spacing: RegentSpacing.sm) {
                            RegentSlideToSignControl(
                                label: "Slide to Pay \(BaseUSDC.formatUSD(request.amount)) USDC",
                                biometricEnabled: preferences.requireBiometricForSigning || (policyDecision?.requiresFaceID ?? false),
                                isDisabled: isWorking || isPolicyBlocked || !router.allowsLiveActions || wallet.payingRequestIDs.contains(request.id),
                                phase: slidePhase
                            ) {
                                guard !isWorking, slidePhase == .ready else { return }
                                slidePhase = .signing; isWorking = true
                                Task {
                                    await executeAuthorizedTransfer(reason: "Sign and pay \(BaseUSDC.formatUSD(request.amount)) USDC to \(request.agentName)", alreadyLatched: true) { verified in
                                        _ = try await wallet.payPaymentRequest(
                                            request,
                                            biometricAlreadyVerified: verified,
                                            authorizeBiometric: { reason in try await RegentBiometricGate.authorize(reason: reason, required: true) }
                                        )
                                        return wallet.pendingPaymentRequestHash(for: request.id)
                                    }
                                }
                            }
                            Button("Decline Request") {
                                guard !isWorking, slidePhase == .ready else { return }
                                isWorking = true
                                Task { await runAction(alreadyLatched: true) { try await wallet.declinePaymentRequest(id: request.id); onCompleted?(); dismiss() } }
                            }.buttonStyle(RegentSecondaryButtonStyle()).disabled(isWorking || slidePhase != .ready || !router.allowsLiveActions)
                        }
                    }
                }
            }.padding(RegentSpacing.stack)
        }.regentBackdrop(.glows)
    }

    private var slideLabel: String {
        switch mode {
        case .directSend: enteredAmount.map { "Slide to send \($0.formattedUSD)" } ?? "Slide to send USDC"
        case .veniceTopUp: enteredAmount.map { "Slide to sign \($0.formattedUSD)" } ?? "Slide to sign top-up"
        case .cloakRefill: enteredAmount.map { "Slide to refill \($0.formattedUSD)" } ?? "Slide to refill"
        case .paymentRequest(let r): "Slide to Pay \(BaseUSDC.formatUSD(r.amount)) USDC"
        }
    }
    private var slideDisabled: Bool {
        guard router.allowsLiveActions, !isWorking else { return true }
        switch mode { case .directSend: return EVMAddress(recipientAddress) == nil || recipientValidationError != nil || enteredAmount == nil; case .veniceTopUp: return enteredAmount == nil; case .cloakRefill(let t): return enteredAmount == nil || !t.supportsDirectBaseUSDCRefill; case .paymentRequest: return false }
    }
    private func submitFormTransfer() async {
        guard let amount = enteredAmount else {
            localError = "Enter a valid positive USDC amount (up to 6 decimals)."; slidePhase = .ready; isWorking = false; return
        }
        let key = transferAttemptID.uuidString
        switch mode {
        case .directSend:
            if let recipientValidationError {
                localError = recipientValidationError; slidePhase = .ready; isWorking = false; return
            }
            guard let to = EVMAddress(recipientAddress) else {
                localError = "Enter a valid Base 0x address."; slidePhase = .ready; isWorking = false; return
            }
            await executeAuthorizedTransfer(reason: "Sign \(amount.description) transfer on Base Mainnet", alreadyLatched: true) { _ in
                let res = try await wallet.sendBaseUSDC(to: to, amount: amount, idempotencyKey: key)
                return res.status.lowercased() == "complete" ? nil : res.userOperationHash
            }
        case .veniceTopUp:
            await executeAuthorizedTransfer(reason: "Sign \(amount.description) Venice x402 top-up", alreadyLatched: true) { _ in
                _ = try await chat.topUpVeniceWithBaseUSDC(amount: amount)
                return nil
            }
        case .cloakRefill(let t):
            guard t.supportsDirectBaseUSDCRefill else { slidePhase = .ready; isWorking = false; return }
            await executeAuthorizedTransfer(reason: "Refill \(t.title) with \(amount.description) on Base", alreadyLatched: true) { _ in
                let res = try await wallet.sendBaseUSDC(to: t.depositAddress, amount: amount, idempotencyKey: key)
                return res.status.lowercased() == "complete" ? nil : res.userOperationHash
            }
        case .paymentRequest:
            slidePhase = .ready; isWorking = false
        }
    }
    private func executeAuthorizedTransfer(reason: String, alreadyLatched: Bool = false, action: (Bool) async throws -> String?) async {
        if !alreadyLatched {
            guard !isWorking, slidePhase == .ready else { return }
            slidePhase = .signing; isWorking = true
        }
        let ok = await runBiometric(reason, alreadyLatched: true) { verified in
            let pendingHash = try await action(verified)
            transferAttemptID = UUID()
            if let pendingHash {
                // Decision 4 & W1: Show neutral submitted/pending state instead of celebrating Confirmed on Base.
                slidePhase = .ready
                pendingSubmissionHash = pendingHash
                return
            }
            slidePhase = .confirmed
            try? await Task.sleep(for: .milliseconds(550))
            onCompleted?(); dismiss()
        }
        if !ok { slidePhase = .ready }
    }
    @discardableResult private func runBiometric(_ reason: String, alreadyLatched: Bool = false, action: (Bool) async throws -> Void) async -> Bool {
        await runAction(alreadyLatched: alreadyLatched) {
            let verified = try await RegentBiometricGate.authorize(reason: reason, required: preferences.requireBiometricForSigning)
            try await action(verified)
        }
    }
    @discardableResult private func runAction(alreadyLatched: Bool = false, _ action: () async throws -> Void) async -> Bool {
        if !alreadyLatched {
            guard !isWorking else { return false }
            isWorking = true
        }
        localError = nil; defer { isWorking = false }
        do { try await action(); return true } catch { localError = error.localizedDescription; return false }
    }
}
