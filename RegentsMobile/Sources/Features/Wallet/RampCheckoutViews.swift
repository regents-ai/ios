import PassKit
import RegentsCore
import SwiftUI
import UserNotifications

struct RampDraft: Equatable {
    var id = UUID()
    let direction: RampDirection
    var amount = ""
    var country = Locale.current.region?.identifier ?? ""
    var subdivision = ""
    var method = RampMethod.coinbase
    var side: RampAmountSide
    var currency = ""
    var paymentMethod: String?
    var region: String? { subdivision.isEmpty ? nil : subdivision }

    init(direction: RampDirection) {
        self.direction = direction
        side = direction == .buy ? .fiat : .crypto
    }

    init(receipt: RampTransaction, locale: Locale) {
        direction = receipt.direction
        amount = receipt.amount.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
        country = receipt.country
        subdivision = receipt.subdivision ?? ""
        method = receipt.method
        side = receipt.amountSide
        currency = receipt.currency
        paymentMethod = receipt.paymentMethod
    }
}

private extension RampDirection {
    var title: String { self == .buy ? "Add money" : "Cash out" }
    var icon: String { self == .buy ? "plus" : "arrow.down.left" }
}

private extension RampTransaction {
    var displayAmount: String { "\(amount) \(amountSide == .crypto ? "USDC" : currency)" }
    var statusTitle: String {
        switch status {
        case .awaitingCheckout: "Quote ready"
        case .pending: "Waiting for Coinbase"
        case .transferRequired: "Transfer required"
        case .submitted: direction == .buy ? "Processing purchase" : "Processing payout"
        case .complete: direction == .buy ? "Purchase complete" : "Payout complete"
        case .failed: direction == .buy ? "Purchase failed" : "Payout failed"
        case .expired: "Expired"
        }
    }
}

private func methodName(_ raw: String) -> String {
    switch raw.uppercased() {
    case "ACH_BANK_ACCOUNT": "Bank account (ACH)"
    case "APPLE_PAY", "GUEST_CHECKOUT_APPLE_PAY": "Apple Pay"
    case "PAYPAL": "PayPal"
    case "DEBIT_CARD", "CARD": "Debit card"
    case "FIAT_WALLET": "Coinbase cash balance"
    default: raw.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct RampAmountSheet: View {
    @Bindable var model: AppModel
    @Binding var draft: RampDraft
    let onQuote: (RampTransaction) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @FocusState private var enteringAmount: Bool
    @State private var options: RampOptions?
    @State private var loadingOptions = false
    @State private var optionsError: String?
    @State private var error: String?
    @State private var busy = false
    @State private var optionsRetry = 0

    private var parsed: BaseUSDC? { BaseUSDC.parseUserAmount(draft.amount, locale: locale) }
    private var available: BaseUSDC? {
        guard let holdings = model.primaryHoldings,
              holdings.walletAddress.lowercased() == model.session?.smartAccountAddress?.lowercased else { return nil }
        return BaseUSDC.parse(holdings.usdcBalance, allowZero: true)
    }
    private var exceedsBalance: Bool {
        guard draft.direction == .sell, let parsed, let available else { return false }
        return parsed > available
    }
    private var methods: [String] {
        options?.paymentMethodsByCurrency?[draft.currency] ?? options?.paymentMethods ?? []
    }
    private var offersGuest: Bool { options?.guestApplePay == true && draft.direction == .buy && draft.currency == "USD" && PKPaymentAuthorizationController.canMakePayments() }
    private var eligible: Bool {
        options?.currencies.contains(draft.currency) == true &&
        (draft.method == .applePay ? offersGuest : draft.paymentMethod.map(methods.contains) == true)
    }
    private var unit: String { draft.side == .crypto ? "USDC" : draft.currency }
    private var optionsKey: String { [draft.country, draft.subdivision, String(optionsRetry)].joined(separator: "/") }
    private var amountTitle: String { draft.direction == .sell ? "USDC to sell" : draft.side == .crypto ? "You receive" : "You pay" }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection {
                    Picker("Country", selection: $draft.country) {
                        Text("Select a country").tag("")
                        ForEach(Self.countries, id: \.identifier) { region in
                            Text(countryName(region.identifier)).tag(region.identifier)
                        }
                    }
                    if draft.country == "US" || draft.country == "CA" {
                        TextField(draft.country == "US" ? "State code (e.g. CA)" : "Province code (e.g. ON)", text: $draft.subdivision)
                            .accessibilityLabel(draft.country == "US" ? "State code" : "Province code")
                            .submitLabel(.done)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onChange(of: draft.subdivision) { _, value in draft.subdivision = String(value.uppercased().prefix(2)) }
                    }
                    if loadingOptions { ProgressView("Checking available methods") }
                    if let optionsError {
                        Text(optionsError)
                        Button("Retry available methods") { optionsRetry += 1 }
                    } else if let options {
                        if options.currencies.isEmpty {
                            Text("Coinbase has no available method for this region.")
                        } else {
                            Picker("Currency", selection: $draft.currency) {
                                ForEach(options.currencies, id: \.self) { Text($0) }
                            }
                            if offersGuest {
                                Picker("Checkout", selection: $draft.method) {
                                    Text("Coinbase account").tag(RampMethod.coinbase)
                                    Text("Guest Apple Pay").tag(RampMethod.applePay)
                                }
                            }
                            if draft.method == .coinbase {
                                if methods.isEmpty { Text("No eligible payment method for this currency.") }
                                else {
                                    Picker(draft.direction == .sell ? "Payout method" : "Payment method", selection: $draft.paymentMethod) {
                                        ForEach(methods, id: \.self) { Text(methodName($0)).tag(Optional($0)) }
                                    }
                                }
                            }
                        }
                    }
                }
                RegentSection {
                    if let method = draft.paymentMethod, draft.method == .coinbase,
                       let limits = options?.limitsByCurrency?[draft.currency]?[method] {
                        if let min = limits.min { LabeledContent("Minimum", value: min + " " + draft.currency) }
                        if let max = limits.max { LabeledContent("Maximum", value: max + " " + draft.currency) }
                    }
                    if draft.direction == .buy {
                        Picker("Enter an amount", selection: $draft.side) {
                            Text("You pay").tag(RampAmountSide.fiat)
                            Text("You receive").tag(RampAmountSide.crypto)
                        }
                        .pickerStyle(.segmented)
                    }
                    LabeledContent(amountTitle) {
                        HStack {
                            TextField("0", text: $draft.amount)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                                .focused($enteringAmount)
                                .accessibilityLabel("\(amountTitle) in \(unit)")
                            Text(unit).foregroundStyle(Color.regentTextMuted)
                        }
                    }
                    if draft.direction == .buy {
                        ViewThatFits(in: .horizontal) {
                            HStack { presets }
                            VStack { presets }
                        }
                    } else if let available {
                        Button("Use max · \(available.decimalString) USDC") {
                            draft.amount = available.decimalString.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
                        }
                        .disabled(available == .zero)
                        if exceedsBalance { Text("This amount exceeds your available USDC.").foregroundStyle(Color.regentError) }
                    } else {
                        Button("Refresh available balance") { Task { await model.refreshPortfolio() } }
                    }
                    if !draft.amount.isEmpty && parsed == nil { Text("Enter a positive amount with a decimal separator and no grouping.") }
                    if let error { Label(error, systemImage: "exclamationmark.circle") }
                }
            }
            .regentGroupedList(.plain)
            .disabled(busy)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard let parsed, !busy else { return }
                    busy = true
                    enteringAmount = false
                    error = nil
                    let reviewed = draft
                    Task {
                        defer { busy = false }
                        do {
                            let receipt = try await model.createRampQuote(draft: reviewed, amount: parsed)
                            draft.id = UUID()
                            onQuote(receipt)
                        } catch { self.error = error.localizedDescription }
                    }
                } label: {
                    if busy { ProgressView("Getting quote") } else { Text("Review quote") }
                }
                .buttonStyle(RegentPrimaryButtonStyle())
                .disabled(!eligible || parsed == nil || exceedsBalance || busy || (draft.direction == .sell && available == nil))
                .padding().background(Color.regentBg)
            }
            .navigationTitle(draft.direction.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
            .task(id: optionsKey) { await loadOptions() }
            .onChange(of: draft.country) { _, _ in draft.subdivision = "" }
            .onChange(of: draft.currency) { _, _ in selectMethod() }
            .onChange(of: draft) { old, new in
                if old.id == new.id { draft.id = UUID() }
                error = nil
            }
        }
        .interactiveDismissDisabled(busy)
        .regentSheet()
    }

    private var presets: some View {
        ForEach(["25", "50", "100"], id: \.self) { preset in
            Button("\(preset) \(unit)") { draft.amount = preset }
                .buttonStyle(.bordered)
        }
    }

    private func countryName(_ id: String) -> String { locale.localizedString(forRegionCode: id) ?? id }

    private static let countries = Locale.Region.isoRegions.filter { $0.identifier.count == 2 }.sorted {
        let locale = Locale.current
        return (locale.localizedString(forRegionCode: $0.identifier) ?? $0.identifier)
            < (locale.localizedString(forRegionCode: $1.identifier) ?? $1.identifier)
    }

    private func selectMethod() {
        if !offersGuest { draft.method = .coinbase }
        if !methods.contains(draft.paymentMethod ?? "") { draft.paymentMethod = methods.first }
    }

    private func loadOptions() async {
        let key = optionsKey
        options = nil
        optionsError = nil
        loadingOptions = false
        guard !draft.country.isEmpty else { return }
        if draft.country == "US" && draft.subdivision.count != 2 { return }
        if draft.country == "CA" && !draft.subdivision.isEmpty && draft.subdivision.count != 2 { return }
        guard model.allowsLiveActions else { optionsError = "Live quotes are unavailable in this preview."; return }
        loadingOptions = true
        defer { if key == optionsKey { loadingOptions = false } }
        do {
            let result = try await model.rampOptions(direction: draft.direction, country: draft.country, subdivision: draft.region)
            guard !Task.isCancelled, key == optionsKey else { return }
            options = result
            if !result.currencies.contains(draft.currency) {
                draft.currency = result.currencies.contains("USD") ? "USD" : result.currencies.first ?? ""
            }
            selectMethod()
        } catch {
            guard !Task.isCancelled, key == optionsKey else { return }
            optionsError = error.localizedDescription
        }
    }
}

struct RampActivitySection: View {
    @Bindable var model: AppModel
    var zoomNamespace: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Wallet Activity").regentEyebrowStyle(14).accessibilityAddTraits(.isHeader)
            if let error = model.rampActivityError {
                Text(error)
                Button("Retry Activity") { Task { await model.refreshRampActivity() } }
            } else if model.rampActivityLoading && model.rampActivity.isEmpty {
                ProgressView("Loading Activity")
            } else if model.rampActivity.isEmpty {
                Text("Your Coinbase purchases and cash outs appear here.").font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted)
            }
            RegentHairlines {
                ForEach(model.rampActivity) { transaction in
                    NavigationLink(value: transaction.id) {
                        HStack(spacing: RegentSpacing.sm) {
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text(transaction.direction.title)
                                    .font(.regentDisplay(16, relativeTo: .headline))
                                    .foregroundStyle(.regentText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(([transaction.statusTitle] + [RampTransaction.date(transaction.createdAt)?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }).joined(separator: " · "))
                                    .font(.regentBody(13, relativeTo: .footnote))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                            Spacer(minLength: RegentSpacing.sm)
                            Text(model.hideBalances ? "••••" : transaction.displayAmount)
                                .font(.regentNumeral(17, relativeTo: .headline))
                                .foregroundStyle(.regentText)
                                .monospacedDigit()
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(Color.regentChrome)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, RegentSpacing.cardInset)
                        .frame(minHeight: 44)
                    }
                    .matchedTransitionSource(id: transaction.id, in: zoomNamespace)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .font(.regentBody(16))
        .foregroundStyle(.regentText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RampReceiptView: View {
    @Bindable var model: AppModel
    let id: UUID
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var busy = false
    @State private var loading = false
    @State private var error: String?
    @State private var guest: RampGuestLink?
    @State private var signing: RampTransaction?
    @State private var replacement = RampDraft(direction: .buy)
    @State private var requoting = false
    @State private var canRequestAlerts = false
    @State private var coinbaseApp = CoinbaseAppCheckout.Installation.unavailable
    private var receipt: RampTransaction? { model.rampActivity.first { $0.id == id } }

    var body: some View {
        Group {
            if let receipt {
                ScrollView {
                    VStack(alignment: .leading, spacing: RegentSpacing.stack) {
                        Text(receipt.displayAmount)
                            .foregroundStyle(.regentText)
                            .font(.regentNumeral(40, relativeTo: .largeTitle)).monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .accessibilityLabel("\(receipt.direction.title), \(receipt.displayAmount)")
                        Label(receipt.statusTitle, systemImage: statusIcon(receipt.status))
                            .font(.regentDisplay(17, relativeTo: .headline))
                            .contentTransition(reduceMotion ? .identity : .opacity)
                            .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: receipt.status)
                        if let settled = receipt.settlement, receipt.status == .complete {
                            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                                Text("Completed payment").regentEyebrowStyle(14)
                                RegentHairlines {
                                    if let fiat = settled.fiatAmount { RegentFactRow(receipt.direction == .buy ? "You paid" : "Paid out", value: fiat + " " + settled.fiatCurrency) }
                                    if let crypto = settled.cryptoAmount { RegentFactRow(receipt.direction == .buy ? "USDC received" : "USDC sold", value: crypto + " USDC") }
                                    if let fee = settled.fees { RegentFactRow("Fees paid", value: fee + " " + settled.fiatCurrency) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } else if let quote = receipt.quote {
                            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                                Text(receipt.status == .awaitingCheckout ? "Coinbase quote" : "Original quote").regentEyebrowStyle(14)
                                RegentHairlines {
                                    if let fiat = quote.fiatAmount {
                                        RegentFactRow(receipt.direction == .buy ? "You pay" : "Estimated payout", value: fiat + " " + quote.fiatCurrency)
                                    }
                                    if let crypto = quote.cryptoAmount { RegentFactRow(receipt.direction == .buy ? "You receive" : "You sell", value: crypto + " USDC") }
                                    if let fees = quote.fees { RegentFactRow("Fees", value: fees + " " + quote.fiatCurrency) }
                                    if let expiry = RampTransaction.date(quote.expiresAt) { RegentFactRow("Refresh quote by", value: expiry.formatted()) }
                                    if let arrival = quote.estimatedArrival { RegentFactRow("Estimated arrival", value: RampTransaction.date(arrival)?.formatted() ?? arrival) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if receipt.method == .applePay && receipt.status == .awaitingCheckout { GuestApplePayTerms() }
                        if receipt.direction == .sell, let transfer = receipt.transfer {
                            RegentHairlines {
                                RegentFactRow("Transfer", value: transfer.amount + " " + transfer.currency)
                                RegentFactRow("From", value: receipt.walletAddress.rawValue, mono: true)
                                RegentFactRow("Coinbase deposit address", value: transfer.address.rawValue, mono: true)
                                if let date = RampTransaction.date(transfer.expiresAt) { RegentFactRow("Send before", value: date.formatted()) }
                            }
                        }
                        if let reason = receipt.failureReason { Label(reason, systemImage: "exclamationmark.circle") }
                        if let address = receipt.refundAddress { RegentFactRow("Refund address", value: address, mono: true) }
                        if receipt.status == .transferRequired, model.needsTransferCheck(receipt) {
                            Text("Your wallet may have submitted this transfer. Refresh to check its status before taking further action.")
                        }
                        if let error { Label(error, systemImage: "exclamationmark.circle") }
                        let deadlines = [receipt.createdAt, receipt.quote?.expiresAt, receipt.transfer?.expiresAt]
                            .compactMap(RampTransaction.date).sorted()
                        TimelineView(.explicit(deadlines)) { _ in
                            actions(receipt, now: .now)
                        }
                        .disabled(busy || loading)
                        if busy || loading { ProgressView(busy ? "Contacting Coinbase" : "Updating receipt") }
                        RegentHairlines {
                            RegentFactRow("Network", value: "Base · USDC")
                            RegentFactRow("Method", value: receipt.method == .applePay ? "Guest Apple Pay" : receipt.paymentMethod.map(methodName) ?? "Coinbase")
                            if let date = RampTransaction.date(receipt.createdAt) { RegentFactRow("Created", value: date.formatted()) }
                            if let provider = receipt.providerId { RegentFactRow("Coinbase reference", value: provider, mono: true) }
                            RegentFactRow("Support reference", value: receipt.id.uuidString.lowercased(), mono: true)
                            if canRequestAlerts, [.pending, .submitted, .transferRequired].contains(receipt.status) {
                                Button("Notify me about wallet updates") {
                                    canRequestAlerts = false
                                    Task { await RegentsAppDelegate.requestPaymentNotifications() }
                                }
                                .frame(minHeight: 44)
                            }
                            if let url = receipt.explorerURL { Link("View transaction on BaseScan", destination: url).frame(minHeight: 44) }
                            ShareLink(item: receipt.id.uuidString.lowercased()) { Label("Share support reference", systemImage: "square.and.arrow.up") }
                                .frame(minHeight: 44)
                        }
                    }
                    .font(.regentBody(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .refreshable { await refresh() }
            } else if loading {
                ProgressView("Opening receipt")
            } else {
                ContentUnavailableView {
                    Label("Receipt unavailable", systemImage: "receipt")
                } description: { Text(error ?? "Refresh to load this transaction for your wallet.") }
                    actions: { Button("Refresh receipt") { Task { await refresh() } } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .regentBackdrop(.glows)
        .navigationTitle(receipt?.direction.title ?? "Wallet receipt")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) {
            coinbaseApp = .detect()
            if model.allowsLiveActions {
                canRequestAlerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined
            }
            await refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                coinbaseApp = .detect()
                Task { await refresh() }
            }
        }
        .onChange(of: receipt?.status) { old, new in
            if old != nil, old != new, let receipt { AccessibilityNotification.Announcement(receipt.statusTitle).post() }
        }
        .sheet(item: $guest, onDismiss: { Task { await refresh() } }) { link in
            GuestApplePayCheckout(url: link.url) { guest = nil }
        }
        .sheet(item: $signing) { reviewed in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: RegentSpacing.md) {
                        if let transfer = reviewed.transfer {
                            Text("Send \(transfer.amount) USDC on Base?").font(.regentDisplay(24, relativeTo: .title2))
                            Text("Coinbase pays out after it receives this transfer.")
                            RegentHairlines {
                                RegentFactRow("From your smart account", value: reviewed.walletAddress.rawValue, mono: true)
                                RegentFactRow("To Coinbase", value: transfer.address.rawValue, mono: true)
                                if let date = RampTransaction.date(transfer.expiresAt) { RegentFactRow("Deadline", value: date.formatted()) }
                            }
                        }
                    }
                    .font(.regentBody(16))
                    .foregroundStyle(.regentText)
                    .padding()
                }
                .regentBackdrop(.plain)
                .safeAreaInset(edge: .bottom) {
                    if let transfer = reviewed.transfer {
                        Button("Confirm and send \(transfer.amount) USDC") {
                            signing = nil
                            run { try await model.signRampTransfer(reviewed) }
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                        .padding().background(Color.regentBg)
                    }
                }
                .navigationTitle("Review transfer")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { signing = nil } } }
            }
            .regentSheet(detents: typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        }
        .sheet(isPresented: $requoting) {
            RampAmountSheet(model: model, draft: $replacement) { fresh in
                requoting = false
                model.openRampReceipt(id: fresh.id)
            }
        }
    }

    @ViewBuilder
    private func actions(_ receipt: RampTransaction, now: Date) -> some View {
        let currentQuote = (RampTransaction.date(receipt.quote?.expiresAt) ?? .distantPast) > now
        if (receipt.status == .awaitingCheckout || receipt.canResumeCheckout) && currentQuote {
            if coinbaseApp.supports(receipt) {
                Button("Continue in Coinbase") {
                    run { try await model.continueInCoinbase(receipt) }
                }
                .buttonStyle(RegentPrimaryButtonStyle())
                .accessibilityHint("Opens the Coinbase app, or the browser if the app is unavailable.")
                Button("Continue in browser") { hostedCheckout(receipt) }
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Button(receipt.status == .pending ? "Resume Coinbase checkout" :
                        receipt.method == .applePay ? "Continue to Apple Pay" : "Continue to Coinbase") {
                    hostedCheckout(receipt)
                }.buttonStyle(RegentPrimaryButtonStyle())
            }
        } else if receipt.status == .pending && receipt.method == .coinbase && receipt.providerId == nil {
            Text("Coinbase hasn’t confirmed this checkout. You can leave it in Activity and review a new quote.")
                .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
            Button("Check status and review a new quote") {
                run {
                    let latest = try await model.refreshRamp(id: receipt.id)
                    if latest.status == .expired || (latest.status == .pending && latest.providerId == nil) {
                        replacement = RampDraft(receipt: latest, locale: locale)
                        requoting = true
                    }
                }
            }.buttonStyle(RegentPrimaryButtonStyle())
        } else if receipt.status == .awaitingCheckout || receipt.status == .expired {
            Button("Get a new quote") {
                replacement = RampDraft(receipt: receipt, locale: locale)
                requoting = true
            }.buttonStyle(RegentPrimaryButtonStyle())
        } else if let wallet = model.session?.smartAccountAddress,
                  receipt.transferForSigning(wallet: wallet, now: now) != nil {
            Button(model.needsTransferCheck(receipt) ? "Check transfer before retrying" : "Review USDC transfer") {
                run { signing = try await model.reviewRampTransfer(receipt) }
            }.buttonStyle(RegentPrimaryButtonStyle())
        } else if receipt.status == .failed {
            Link("Get help from Coinbase", destination: URL(string: "https://help.coinbase.com/en/contact-us")!)
                .buttonStyle(RegentPrimaryButtonStyle())
        } else if receipt.status != .complete {
            Button("Refresh status") { Task { await refresh() } }.buttonStyle(RegentPrimaryButtonStyle())
        }
    }

    private func hostedCheckout(_ receipt: RampTransaction) {
        run {
            let url = try await model.startRampCheckout(receipt)
            if receipt.method == .applePay { guest = RampGuestLink(url: url) }
            else { try await model.openHostedRamp(url, id: id) }
        }
    }

    private func statusIcon(_ status: RampTransaction.Status) -> String {
        switch status {
        case .awaitingCheckout: "receipt"
        case .transferRequired: "arrow.up.right.circle"
        case .complete: "checkmark.circle.fill"
        case .failed, .expired: "exclamationmark.circle"
        case .pending, .submitted: "clock"
        }
    }

    private func refresh() async {
        guard !loading, !busy else { return }
        loading = true
        defer { loading = false }
        do { _ = try await model.refreshRamp(id: id); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RampGuestLink: Identifiable {
    let id = UUID()
    let url: URL
}
