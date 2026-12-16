import RegentsCore
import RegentsPrivateCloud
import RegentsWallet
import SwiftUI
import UIKit
import UserNotifications

struct WalletTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat
    @Environment(AgentsStore.self) private var agentsStore
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingReceiveSheet = false

    var body: some View {
        @Bindable var routerBindable = router
        NavigationStack(path: $routerBindable.walletPath) {
            ScrollView {
                VStack(spacing: RegentSpacing.section) {
                    if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                        RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: wallet.lastSyncedAt)
                    }
                    if !wallet.isSignedIn { signedOutCard } else {
                        balanceHero; actionButtonsRow
                        ConnectedVaultsDrawer(onOpenVeniceTopUp: { router.present(.veniceTopUp) }, onOpenCloakHandoff: { router.selectedTab = .chat; router.present(.controlDeck) })
                        aztecPrivateRailCard
                        walletFacts; RampActivitySection(); unifiedActivityLink; veniceCredit
                    }
                }.padding(.horizontal, RegentSpacing.md).padding(.top, RegentSpacing.xxs).padding(.bottom, RegentSpacing.bottomClearance)
            }
            .defaultScrollAnchor(wallet.isSignedIn ? .top : .center, for: .alignment).regentBackdrop(.glows).regentFastNavigation()
            .refreshable {
                guard router.allowsLiveActions else { return }
                guard model.networkMonitor.posture.isOnline else {
                    router.showToast("You’re offline. Showing saved wallet data.")
                    return
                }
                if wallet.needsLiveSessionRestore {
                    await wallet.restoreSessionIfConfigured()
                } else {
                    await wallet.refreshPortfolio(); await wallet.refreshRampActivity(); await wallet.refreshUnifiedActivity(reset: true)
                }
                await chat.refreshVeniceBalance(); if cloak.isPairedAndConfirmed { await cloak.refreshCompanionState(force: true) }
            }
            .navigationTitle("Base Wallet").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button { router.present(.qrScanner) } label: { Image(systemName: "qrcode.viewfinder") }
                        .accessibilityLabel("Scan QR Code").accessibilityHint("Sign in to regents.sh, pair Cloak Desktop, connect an agent, or send Base USDC.")
                    RegentHelpButton(topic: .wallet)
                }
                if wallet.isSignedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                                model.universalPrivacy.setSubsystem(.balanceShield, enabled: !preferences.hideBalances)
                            }
                        } label: { Image(systemName: preferences.hideBalances ? "eye.slash" : "eye").contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)) }
                        .accessibilityLabel(preferences.hideBalances ? "Show balances" : "Hide balances")
                        .accessibilityHint("Masks USDC, ETH, and credit totals across Wallet and Agents.")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.present(.settings) } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: UUID.self) { id in Group { if wallet.isSignedIn { RampReceiptView(id: id) } else { signedOutCard.padding() } }.regentFastNavigation() }
            .onChange(of: wallet.session?.privyUserID) { _, _ in wallet.rampBuyDraft = RampDraft(direction: .buy); wallet.rampSellDraft = RampDraft(direction: .sell) }
            .onChange(of: router.walletPath) { _, path in if !path.isEmpty { showingReceiveSheet = false; router.activeModal = nil } }
            .regentFastSheet(isPresented: $showingReceiveSheet, heightFraction: 0.65) { if let address = wallet.session?.smartAccountAddress?.rawValue { ReceiveUSDCSheet(address: address) } }
        }
    }

    private var signedOutCard: some View {
        RegentEmptyState(title: "Your Base wallet", detail: "Sign in to fund your smart account, send USDC, and review requests from your agents.", actionTitle: "Sign In") {
            router.present(.signIn)
        }
    }

    private var balanceHero: some View {
        let balanceText: String = {
            if preferences.hideBalances { return "••••" }
            if let raw = wallet.primaryHoldings?.usdcBalance {
                return BaseUSDC.parse(raw, allowZero: true)?.decimalValue.formatted(.number.precision(.fractionLength(2...6))) ?? raw
            }
            return "—"
        }()
        let curveSeries: [Double] = {
            let count = wallet.unifiedActivity.count + wallet.rampActivity.count
            return count > 0 ? [0.24, 0.24, 0.42, 0.42, 0.56, 0.72, 0.72, 0.90] : [0.20, 0.28, 0.34, 0.46, 0.58, 0.70, 0.84]
        }()

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .center) {
                Text("Base Smart Account")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                Spacer(minLength: RegentSpacing.xs)
                YukonTelemetryGraphic(motif: .radarRing, size: CGSize(width: 28, height: 28))
            }

            YukonTelemetryGraphic(motif: .steppedCurve(curveSeries), height: 34)

            VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                let balanceLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xxxs))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: RegentSpacing.xs))
                balanceLayout {
                    Text(balanceText)
                        .font(.regentNumeral(44, relativeTo: .largeTitle))
                        .tracking(-1.0)
                        .monospacedDigit()
                        .foregroundStyle(Color.yukonOnMineral)
                        .lineLimit(1)
                        .minimumScaleFactor(0.28)
                    Text("USDC")
                        .font(.regentMono(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                        .fixedSize()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(preferences.hideBalances ? "Balance hidden" : (wallet.primaryHoldings.map { "\($0.usdcBalance) USDC" } ?? "Balance unavailable"))

                Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline).padding(.top, RegentSpacing.xxs)

                RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                    Text("Gasless paymaster · owner-signed")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                } trailing: {
                    Text(wallet.session?.smartAccountAddress?.shortDisplay ?? "base.org")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.yukonOnMineralSubtle)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.forest, padding: RegentSpacing.md)
    }

    @ViewBuilder private var actionButtonsRow: some View {
        let add = Button { router.present(.ramp(.buy)) } label: { walletAction("Add money", symbol: "plus") }
        let out = Button { router.present(.ramp(.sell)) } label: { walletAction("Cash out", symbol: "arrow.down.left") }
        let send = Button { router.present(.sendUSDC(initialRecipient: nil, initialPaymentQR: router.pendingScannedPaymentQR)) } label: { walletAction("Send", symbol: "arrow.up.right") }
            .accessibilityHint("Enter a recipient and amount in Base USDC.")
        let recv = Button { showingReceiveSheet = true } label: { walletAction("Receive", symbol: "qrcode") }.accessibilityHint("Shows your Base address and QR code.")
        Group {
            if typeSize.isAccessibilitySize { VStack(spacing: RegentSpacing.sm) { HStack(alignment: .top, spacing: RegentSpacing.sm) { add; out }; HStack(alignment: .top, spacing: RegentSpacing.sm) { send; recv } } }
            else { HStack(alignment: .top, spacing: RegentSpacing.compact) { add; out; send; recv } }
        }.buttonStyle(RegentPressScaleButtonStyle()).disabled(wallet.session?.smartAccountAddress == nil)
    }

    private func walletAction(_ title: String, symbol: String) -> some View {
        VStack(spacing: RegentSpacing.compact) {
            Image(systemName: symbol)
                .font(.regentIconAction)
                .foregroundStyle(Color.regentChrome)
                .frame(width: 36, height: 36)
                .background(Color.regentBg, in: Circle())
            Text(title)
                .font(.regentMedium(12, relativeTo: .caption))
                .foregroundStyle(Color.regentChrome)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 78)
        .regentCard(padding: RegentSpacing.sm)
        .contentShape(Rectangle())
    }

    private var aztecPrivateRailCard: some View {
        let aztec = cloak.walletsSummary?.aztec
        let rightDetail: String = {
            if preferences.hideBalances, aztec?.shieldedBalanceText != nil { return "••••" }
            if let text = aztec?.shieldedBalanceText, !text.isEmpty { return text }
            return aztec?.parsedNetwork.shortLabel ?? "Sandbox"
        }()
        let subtitle: String = {
            if let aztec {
                let notes = aztec.noteCount == 1 ? "1 note" : "\(aztec.noteCount) notes"
                return "Revolut → zkTLS · \(aztec.parsedNetwork.label) · \(notes)"
            }
            if cloak.isPairedAndConfirmed && cloak.supportsAztecZkTls {
                return "Revolut → zkTLS → Aztec on \(cloak.pairedDeviceName)"
            }
            return "Revolut → zkTLS → Aztec Sandbox preview · zero bank credentials shared"
        }()

        return Button {
            router.present(.aztecPrivateRamp(initialHandoff: nil))
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "lock.shield.fill")
                    .font(.regentIconMedium)
                    .foregroundStyle(.regentAccent)
                    .frame(width: 34, height: 34)
                    .background(Color.regentTintFill(chapter.key), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                        Text("Aztec · zk.money")
                            .font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                    } trailing: {
                        Text(rightDetail)
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .monospacedDigit()
                    }
                    Text(subtitle)
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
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
        .accessibilityLabel("Aztec and zk.money private Revolut deposit rail")
    }

    private var walletFacts: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Account details").regentEyebrowStyle(12)
            RegentHairlines {
                RegentFactRow(label: "Network") { HStack(spacing: RegentSpacing.xs) { if wallet.isRefreshingWallet { ProgressView().controlSize(.small) }; RegentFactValue(text: "Base Mainnet", mono: false) } }
                if let address = wallet.session?.smartAccountAddress {
                    RegentFactRow(label: "Address") {
                        RegentCopyButton(address.rawValue, style: .labeled(address.shortDisplay))
                            .accessibilityLabel("Copy Base Smart Account address").accessibilityHint("Copies the full wallet address.")
                    }
                }
                if let eth = wallet.primaryHoldings?.ethBalance { RegentFactRow("ETH", value: preferences.hideBalances ? "••••" : eth, mono: true) }
                if let total = wallet.totalEcosystemUSDC(agents: agentsStore.agents),
                   let primary = wallet.primaryHoldings.flatMap({ BaseUSDC.parse($0.usdcBalance, allowZero: true) }), total != primary {
                    RegentFactRow("Total (with Agents)", value: preferences.hideBalances ? "••••" : "\(total.decimalValue.formatted(.currency(code: "USD"))) USDC", mono: true)
                }
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private var unifiedActivityLink: some View {
        NavigationLink {
            UnifiedActivityView(
                items: wallet.unifiedActivity.isEmpty ? UnifiedActivityItem.mergeLocal(ramps: wallet.rampActivity, requests: wallet.paymentRequests) : wallet.unifiedActivity,
                isLoading: wallet.isLoadingUnifiedActivity, hideBalances: preferences.hideBalances, hasMore: wallet.unifiedActivityNextCursor != nil,
                onRefresh: { await wallet.refreshUnifiedActivity(reset: true) }, onLoadMore: { await wallet.refreshUnifiedActivity(reset: false) }
            ).regentFastNavigation()
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "list.bullet.rectangle").font(.regentIconMedium).foregroundStyle(.regentAccent)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Unified Activity & Exports").font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                    Text("Coinbase deposits, agent approvals & refills · CSV / JSON").font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).lineLimit(2)
                }
                Spacer(minLength: RegentSpacing.xs); Image(systemName: "chevron.right").font(.regentIconSmallBold).foregroundStyle(Color.regentTextMuted)
            }.frame(minHeight: 44).regentCard(padding: RegentSpacing.cardInset)
        }.buttonStyle(RegentPressScaleButtonStyle())
    }

    private var veniceCredit: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .center) {
                Text("Venice Private & TEE")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: RegentSpacing.xs)
                YukonTelemetryGraphic(motif: .signalBars([0.92, 0.68, 0.48]), size: CGSize(width: 30, height: 22))
            }
            if let usd = chat.veniceCreditUSD {
                Text(preferences.hideBalances ? "••••" : usd.formatted(.currency(code: "USD")))
                    .font(.regentNumeral(32, relativeTo: .title))
                    .tracking(-0.6)
                    .foregroundStyle(Color.yukonOnMineral)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: usd)
                    .accessibilityLabel(preferences.hideBalances ? "Available credit hidden" : "Available credit, \(usd.formatted(.currency(code: "USD")))")
            } else {
                Text("Pay-per-token cloud AI")
                    .font(.regentDisplay(20, relativeTo: .title3))
                    .foregroundStyle(Color.yukonOnMineral)
            }
            Text("Fund private zero-retention cloud inference directly with Base USDC using x402.")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.yukonOnMineralMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: RegentSpacing.sm) {
                Button {
                    router.present(.veniceTopUp)
                } label: {
                    Text("Top Up Credit")
                        .font(.regentSemiBold(13, relativeTo: .footnote))
                        .foregroundStyle(YukonTileTone.cobalt.bottomColor)
                        .padding(.horizontal, RegentSpacing.md)
                        .frame(minHeight: 38)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .disabled(wallet.session?.ownerEOAAddress == nil)
                .opacity(wallet.session?.ownerEOAAddress == nil ? RegentOpacity.disabledControl : 1)
                Spacer(minLength: 0)
                Text("x402 · base")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralSubtle)
            }
            .padding(.top, RegentSpacing.xxs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.cobalt, padding: RegentSpacing.md)
    }
}

struct ReceiveUSDCSheet: View {
    let address: String
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.stack) {
                    Text("Send USDC or ETH on Base Mainnet only.").font(.regentBody(16)).foregroundStyle(.regentText).multilineTextAlignment(.center)
                    QRCodeView(payload: address).frame(width: 220, height: 220).accessibilityLabel("QR code for your Base wallet address")
                    Text(address).font(.regentMono(13, relativeTo: .footnote)).foregroundStyle(.regentText).multilineTextAlignment(.center).textSelection(.enabled).padding(.horizontal, RegentSpacing.md)
                    Button { UIPasteboard.general.string = address; copied = true; copies += 1 } label: {
                        Label(copied ? "Copied!" : "Copy Base Address", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(RegentPrimaryButtonStyle()).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)).sensoryFeedback(.success, trigger: copies)
                        .task(id: copies) {
                            guard copied else { return }
                            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                            copied = false
                        }.padding(.horizontal, RegentSpacing.stack)
                    ShareLink(item: address) { Label("Share Base Address", systemImage: "square.and.arrow.up") }.buttonStyle(RegentSecondaryButtonStyle()).padding(.horizontal, RegentSpacing.stack)
                }.padding(.top, RegentSpacing.lg)
            }.regentBackdrop(.plain).navigationTitle("Receive on Base").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                    RegentHelpButton(topic: .wallet)
                }
            }
            .onChange(of: wallet.isSignedIn) { _, signedIn in if !signedIn { dismiss() } }
        }.regentSheet(detents: [.height(490), .large])
    }
}

struct RampDraft: Equatable {
    var id = UUID(); let direction: RampDirection
    var amount = "", country = Locale.current.region?.identifier ?? "", subdivision = "", method = RampMethod.coinbase, side: RampAmountSide, currency = "", paymentMethod: String?
    var region: String? { subdivision.isEmpty ? nil : subdivision }
    init(direction: RampDirection) { self.direction = direction; self.side = direction == .buy ? .fiat : .crypto }
    init(receipt: RampTransaction, locale: Locale) {
        direction = receipt.direction; amount = receipt.amount.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? "."); country = receipt.country
        subdivision = receipt.subdivision ?? ""; method = receipt.method; side = receipt.amountSide; currency = receipt.currency; paymentMethod = receipt.paymentMethod
    }
}

func rampMethodDisplayName(_ raw: String) -> String {
    switch raw.uppercased() {
    case "ACH_BANK_ACCOUNT": "Bank account (ACH)"; case "APPLE_PAY", "GUEST_CHECKOUT_APPLE_PAY": "Apple Pay"; case "PAYPAL": "PayPal"
    case "DEBIT_CARD", "CARD": "Debit card"; case "FIAT_WALLET": "Coinbase cash balance"; default: raw.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private extension RampDirection { var rampTitle: String { self == .buy ? "Add money" : "Cash out" } }
private extension RampTransaction {
    var displayAmount: String { "\(amount) \(amountSide == .crypto ? "USDC" : currency)" }
    var statusTitle: String {
        switch status {
        case .awaitingCheckout: "Quote ready"; case .pending: "Waiting for Coinbase"; case .transferRequired: "Transfer required"
        case .submitted: direction == .buy ? "Processing purchase" : "Processing payout"; case .complete: direction == .buy ? "Purchase complete" : "Payout complete"
        case .failed: direction == .buy ? "Purchase failed" : "Payout failed"; case .expired: "Expired"
        }
    }
}

struct RampActivitySection: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(RegentPreferences.self) private var preferences

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Wallet Activity").regentEyebrowStyle(12).accessibilityAddTraits(.isHeader)
            if let error = wallet.rampActivityError { Text(error); Button("Retry Activity") { Task { await wallet.refreshRampActivity() } } }
            else if wallet.rampActivityLoading && wallet.rampActivity.isEmpty { ProgressView("Loading Activity") }
            else if wallet.rampActivity.isEmpty { Text("Your Coinbase purchases and cash outs appear here.").font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted) }
            if !wallet.rampActivity.isEmpty {
                RegentHairlines {
                    ForEach(wallet.rampActivity) { tx in
                        NavigationLink(value: tx.id) {
                            HStack(spacing: RegentSpacing.sm) {
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(tx.direction.rampTitle).font(.regentSemiBold(15, relativeTo: .headline)).foregroundStyle(Color.regentChrome).lineLimit(1)
                                    Text(([tx.statusTitle] + [RampTransaction.date(tx.createdAt)?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }).joined(separator: " · "))
                                        .font(.regentBody(12, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                                }
                                Spacer(minLength: RegentSpacing.sm)
                                Text(preferences.hideBalances ? "••••" : tx.displayAmount).font(.regentNumeral(16, relativeTo: .headline)).foregroundStyle(Color.regentChrome).monospacedDigit().lineLimit(1)
                                Image(systemName: "chevron.right").font(.regentIconSmallBold).foregroundStyle(Color.regentTextMuted).accessibilityHidden(true)
                            }.padding(.vertical, RegentSpacing.cardInset).frame(minHeight: 44)
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .font(.regentBody(15)).foregroundStyle(Color.regentChrome).frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.md)
    }
}

struct RampReceiptView: View {
    private enum ReceiptSheet: Identifiable {
        case guest(URL)
        case signing(RampTransaction)
        case requote(RampDraft)
        var id: String {
            switch self {
            case .guest(let url): "guest-\(url.absoluteString)"
            case .signing(let tx): "signing-\(tx.id.uuidString)"
            case .requote(let draft): "requote-\(draft.id.uuidString)"
            }
        }
    }
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(RegentPreferences.self) private var preferences
    let id: UUID
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var busy = false; @State private var loading = false; @State private var error: String?
    @State private var activeReceiptSheet: ReceiptSheet?
    @State private var canRequestAlerts = false
    private var receipt: RampTransaction? { wallet.rampActivity.first { $0.id == id } }

    var body: some View {
        Group {
            if let receipt {
                ScrollView {
                    VStack(alignment: .leading, spacing: RegentSpacing.stack) {
                        Text(receipt.displayAmount).foregroundStyle(.regentText).font(.regentNumeral(40, relativeTo: .largeTitle)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5).accessibilityLabel("\(receipt.direction.rampTitle), \(receipt.displayAmount)")
                        Label(receipt.statusTitle, systemImage: statusIcon(receipt.status)).font(.regentDisplay(17, relativeTo: .headline))
                            .contentTransition(reduceMotion ? .identity : .opacity).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: receipt.status)
                        receiptSummarySection(receipt)
                        if receipt.method == .applePay && receipt.status == .awaitingCheckout { GuestApplePayTerms() }
                        if receipt.direction == .sell, let transfer = receipt.transfer {
                            RegentHairlines {
                                RegentFactRow("Transfer", value: transfer.amount + " " + transfer.currency)
                                RegentFactRow("From", value: receipt.walletAddress.rawValue, mono: true); RegentFactRow("Coinbase deposit address", value: transfer.address.rawValue, mono: true)
                                if let date = RampTransaction.date(transfer.expiresAt) { RegentFactRow("Send before", value: date.formatted()) }
                            }
                        }
                        if let reason = receipt.failureReason { Label(reason, systemImage: "exclamationmark.circle") }
                        if let address = receipt.refundAddress { RegentFactRow("Refund address", value: address, mono: true) }
                        if receipt.status == .transferRequired, wallet.needsTransferCheck(receipt) {
                            Text("Your wallet may have submitted this transfer. Refresh to check its status before taking further action.")
                        }
                        if let error { Label(error, systemImage: "exclamationmark.circle") }
                        let deadlines = ([Date.distantPast] + [receipt.createdAt, receipt.quote?.expiresAt, receipt.transfer?.expiresAt]
                            .compactMap(RampTransaction.date)
                            .map { $0.addingTimeInterval(0.05) })
                            .sorted()
                        TimelineView(.explicit(deadlines)) { ctx in actions(receipt, now: ctx.date) }.disabled(busy || loading)
                        if busy || loading { ProgressView(busy ? "Contacting Coinbase" : "Updating receipt") }
                        RegentHairlines {
                            RegentFactRow("Network", value: "Base · USDC")
                            RegentFactRow("Method", value: receipt.method == .applePay ? "Guest Apple Pay" : receipt.paymentMethod.map(rampMethodDisplayName) ?? "Coinbase")
                            if let date = RampTransaction.date(receipt.createdAt) { RegentFactRow("Created", value: date.formatted()) }
                            if let provider = receipt.providerId { RegentFactRow("Coinbase reference", value: provider, mono: true) }
                            RegentFactRow("Support reference", value: receipt.id.uuidString.lowercased(), mono: true)
                            if canRequestAlerts, [.pending, .submitted, .transferRequired].contains(receipt.status) {
                                Button("Notify me about wallet updates") { canRequestAlerts = false; Task { await RegentsAppDelegate.requestPaymentNotifications() } }.frame(minHeight: 44)
                            }
                            if let url = receipt.explorerURL { Link("View transaction on BaseScan", destination: url).frame(minHeight: 44) }
                            ShareLink(item: receipt.id.uuidString.lowercased()) { Label("Share support reference", systemImage: "square.and.arrow.up") }.frame(minHeight: 44)
                        }
                    }.font(.regentBody(16)).frame(maxWidth: .infinity, alignment: .leading).padding()
                }.refreshable { await refresh() }
            } else if loading { ProgressView("Opening receipt") } else {
                ContentUnavailableView { Label("Receipt unavailable", systemImage: "receipt") }
                    description: { Text(error ?? "Refresh to load this transaction for your wallet.") }
                    actions: { Button("Refresh receipt") { Task { await refresh() } } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).regentBackdrop(.glows)
        .navigationTitle(receipt?.direction.rampTitle ?? "Wallet receipt").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(false)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .activity) }
        }
        .task(id: id) {
            CapabilityCache.shared.warmUp()
            if router.allowsLiveActions { canRequestAlerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined }
            await refresh()
        }
        .onChange(of: scenePhase) { _, p in if p == .active { Task { await refresh() } } }
        .onChange(of: receipt?.status) { old, new in if old != nil, old != new, let receipt { AccessibilityNotification.Announcement(receipt.statusTitle).post() } }
        .regentFastSheet(item: $activeReceiptSheet, onDismiss: { Task { await refresh() } }) { sheet in
            switch sheet {
            case .guest(let url):
                GuestApplePayCheckout(url: url) { _ in activeReceiptSheet = nil }
            case .signing(let tx):
                RampSellTransferSignSheet(
                    reviewed: tx,
                    requireBiometric: preferences.requireBiometricForSigning,
                    allowsLiveActions: router.allowsLiveActions,
                    onSign: { try await wallet.signRampTransfer(tx) },
                    onDismiss: { activeReceiptSheet = nil }
                )
            case .requote(let draft):
                RegentFundingSheet(mode: .ramp(draft.direction), initialDraft: draft) {
                    activeReceiptSheet = nil
                    router.openRampReceipt(id: $0.id)
                }
            }
        }
    }

    @ViewBuilder private func receiptSummarySection(_ receipt: RampTransaction) -> some View {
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
                    if let fiat = quote.fiatAmount { RegentFactRow(receipt.direction == .buy ? "You pay" : "Estimated payout", value: fiat + " " + quote.fiatCurrency) }
                    if let crypto = quote.cryptoAmount { RegentFactRow(receipt.direction == .buy ? "You receive" : "You sell", value: crypto + " USDC") }
                    if let fees = quote.fees { RegentFactRow("Fees", value: fees + " " + quote.fiatCurrency) }
                    if let expiry = RampTransaction.date(quote.expiresAt) { RegentFactRow("Refresh quote by", value: expiry.formatted()) }
                    if let arrival = quote.estimatedArrival { RegentFactRow("Estimated arrival", value: RampTransaction.date(arrival)?.formatted() ?? arrival) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func actions(_ receipt: RampTransaction, now: Date) -> some View {
        let currentQuote = (RampTransaction.date(receipt.quote?.expiresAt) ?? .distantPast) > now
        if (receipt.status == .awaitingCheckout || receipt.canResumeCheckout) && currentQuote {
            if CapabilityCache.shared.coinbaseInstallation.supports(receipt) {
                Button("Continue in Coinbase") { run { try await wallet.continueInCoinbase(receipt) } }.buttonStyle(RegentPrimaryButtonStyle())
                    .accessibilityHint("Opens the Coinbase app, or the browser if the app is unavailable.")
                Button("Continue in browser") { hostedCheckout(receipt) }.frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Button(receipt.status == .pending ? "Resume Coinbase checkout" : (receipt.method == .applePay ? "Continue to Apple Pay" : "Continue to Coinbase")) { hostedCheckout(receipt) }.buttonStyle(RegentPrimaryButtonStyle())
            }
        } else if receipt.status == .pending && receipt.method == .coinbase && receipt.providerId == nil {
            Text("Coinbase hasn’t confirmed this checkout. You can leave it in Activity and review a new quote.").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
            Button("Check status and review a new quote") {
                run {
                    let latest = try await wallet.refreshRamp(id: receipt.id)
                    if latest.status == .expired || (latest.status == .pending && latest.providerId == nil) { activeReceiptSheet = .requote(RampDraft(receipt: latest, locale: locale)) }
                }
            }.buttonStyle(RegentPrimaryButtonStyle())
        } else if receipt.status == .awaitingCheckout || receipt.status == .expired {
            Button("Get a new quote") { activeReceiptSheet = .requote(RampDraft(receipt: receipt, locale: locale)) }.buttonStyle(RegentPrimaryButtonStyle())
        } else if let smart = wallet.session?.smartAccountAddress, receipt.transferForSigning(wallet: smart, now: now) != nil {
            Button(wallet.needsTransferCheck(receipt) ? "Check transfer before retrying" : "Review USDC transfer") { run { activeReceiptSheet = .signing(try await wallet.reviewRampTransfer(receipt)) } }.buttonStyle(RegentPrimaryButtonStyle())
        } else if receipt.status == .failed {
            Link("Get help from Coinbase", destination: URL(string: "https://help.coinbase.com/en/contact-us")!).buttonStyle(RegentPrimaryButtonStyle())
        } else if receipt.status != .complete {
            Button("Refresh status") { Task { await refresh() } }.buttonStyle(RegentPrimaryButtonStyle())
        }
    }

    private func hostedCheckout(_ receipt: RampTransaction) {
        run { let url = try await wallet.startRampCheckout(receipt); if receipt.method == .applePay { activeReceiptSheet = .guest(url) } else { try await wallet.openHostedRamp(url, id: id) } }
    }
    private func statusIcon(_ s: RampTransaction.Status) -> String {
        switch s { case .awaitingCheckout: "receipt"; case .transferRequired: "arrow.up.right.circle"; case .complete: "checkmark.circle.fill"; case .failed, .expired: "exclamationmark.circle"; case .pending, .submitted: "clock" }
    }
    private func refresh() async { guard !loading, !busy else { return }; loading = true; defer { loading = false }; do { _ = try await wallet.refreshRamp(id: id); error = nil } catch { self.error = error.localizedDescription } }
    private func run(_ work: @escaping @MainActor () async throws -> Void) { guard !busy else { return }; busy = true; error = nil; Task { defer { busy = false }; do { try await work() } catch { self.error = error.localizedDescription } } }
}

private struct RampSellTransferSignSheet: View {
    let reviewed: RampTransaction
    let requireBiometric: Bool
    let allowsLiveActions: Bool
    let onSign: () async throws -> Void
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var isWorking = false
    @State private var localError: String?

    var body: some View {
        let expiryDate = RampTransaction.date(reviewed.transfer?.expiresAt)
        let deadlines = [Date.distantPast, expiryDate?.addingTimeInterval(0.05)].compactMap { $0 }
        NavigationStack {
            TimelineView(.explicit(deadlines)) { ctx in
                let isExpired = expiryDate.map { ctx.date >= $0 } ?? false
                ScrollView {
                    VStack(alignment: .leading, spacing: RegentSpacing.md) {
                        if let t = reviewed.transfer {
                            Text("Send \(t.amount) USDC on Base?").font(.regentDisplay(24, relativeTo: .title2))
                            Text("Coinbase pays out after it receives this transfer.")
                            RegentHairlines {
                                RegentFactRow("From your smart account", value: reviewed.walletAddress.rawValue, mono: true)
                                RegentFactRow("To Coinbase", value: t.address.rawValue, mono: true)
                                if let d = expiryDate { RegentFactRow("Deadline", value: d.formatted()) }
                            }
                            if isExpired {
                                Label("This transfer window expired. Refresh the receipt for updated instructions.", systemImage: "clock.badge.exclamationmark")
                                    .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError)
                            }
                            if let localError {
                                Label(localError, systemImage: "exclamationmark.circle")
                                    .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError)
                            }
                        }
                    }.font(.regentBody(16)).foregroundStyle(.regentText).padding()
                }.regentBackdrop(.plain)
                .safeAreaInset(edge: .bottom) {
                    if let t = reviewed.transfer {
                        RegentSlideToSignControl(
                            label: "Slide to send \(t.amount) USDC",
                            biometricEnabled: requireBiometric,
                            isDisabled: !allowsLiveActions || isWorking || isExpired,
                            phase: slidePhase
                        ) {
                            guard !isWorking, slidePhase == .ready, !isExpired else { return }
                            isWorking = true; slidePhase = .signing; localError = nil
                            Task {
                                defer { isWorking = false }
                                do {
                                    _ = try await RegentBiometricGate.authorize(
                                        reason: "Sign \(t.amount) USDC sell transfer to Coinbase on Base",
                                        required: requireBiometric
                                    )
                                    if let expiryDate, Date.now >= expiryDate {
                                        throw RegentsWalletError.invalidPreparedAction
                                    }
                                    try await onSign()
                                    slidePhase = .confirmed
                                    try? await Task.sleep(for: .milliseconds(550))
                                    onDismiss()
                                } catch {
                                    localError = error.localizedDescription
                                    slidePhase = .ready
                                }
                            }
                        }
                        .padding().background(Color.regentBg)
                    }
                }
            }
            .navigationTitle("Review transfer").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel", action: onDismiss).disabled(isWorking || slidePhase != .ready)
                    RegentHelpButton(topic: .transfer).disabled(isWorking || slidePhase != .ready)
                }
            }
        }
        .interactiveDismissDisabled(isWorking || slidePhase != .ready)
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }
        .regentSheet(detents: typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
}
