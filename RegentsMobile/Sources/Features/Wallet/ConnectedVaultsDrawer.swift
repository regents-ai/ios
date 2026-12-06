import RegentsCore
import SwiftUI
import UIKit

/// Collapsible "Connected vaults" drawer designed to sit beneath the single Base Smart Account
/// USDC hero balance so the Wallet hero stays ruthlessly simple while putting Cloak on Mac local
/// wallets, paired Agents, and Venice Credit 1 tap away.
struct ConnectedVaultsDrawer: View {
    @Bindable var model: AppModel
    @Bindable var transport: CloakCompanionTransport
    let onOpenVeniceTopUp: () -> Void
    let onOpenCloakHandoff: () -> Void

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var isExpanded = false
    @State private var refillTarget: CloakRefillTarget?
    @State private var selectedApproval: CloakRemoteApprovalRequest?
    @State private var showingVaultGuardian = false
    @State private var copiedTargetID: String?
    @State private var copyTicks = 0

    private var connectedCount: Int {
        var count = 0
        if transport.isPairedAndConfirmed { count += 1 }
        if !model.agents.isEmpty { count += model.agents.count }
        if model.veniceCreditUSD != nil { count += 1 }
        return count
    }

    private var summarySubtitle: String {
        var parts: [String] = []
        if let wallets = transport.walletsSummary {
            parts.append(model.hideBalances ? "Mac ••••" : "Mac \(wallets.formattedTotalUSD)")
        } else if transport.isPairedAndConfirmed {
            parts.append(transport.pairedDeviceName)
        }
        if !model.agents.isEmpty {
            parts.append(model.agents.count == 1 ? "1 agent" : "\(model.agents.count) agents")
        }
        if let venice = model.veniceCreditUSD {
            parts.append(model.hideBalances ? "Venice ••••" : "Venice \(venice.formatted(.currency(code: "USD")))")
        }
        return parts.isEmpty ? "Cloak on Mac, Agents & Venice" : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            disclosureHeader

            if isExpanded {
                VStack(alignment: .leading, spacing: RegentSpacing.md) {
                    RegentDivider(tone: .border)
                    cloakMacSection
                    if !model.agents.isEmpty {
                        RegentDivider(tone: .border)
                        agentsSection
                    }
                    RegentDivider(tone: .border)
                    veniceSection
                }
                .padding(.top, RegentSpacing.cardInset)
                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
        }
        .regentCard()
        .sensoryFeedback(.success, trigger: copyTicks)
        .sheet(item: $refillTarget) { target in
            CloakWalletRefillSheet(model: model, target: target)
        }
        .sheet(item: $selectedApproval) { approval in
            CloakRemoteApprovalSheet(request: approval, transport: transport)
        }
        .sheet(isPresented: $showingVaultGuardian) {
            CloakVaultGuardianView(
                transport: transport,
                requireBiometric: model.requireBiometricForSigning
            )
        }
    }

    // MARK: - Collapsed Header (Ruthlessly Simple)

    private var disclosureHeader: some View {
        Button {
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                isExpanded.toggle()
            }
            RegentHapticEngine.shared.playPrivacyToggle()
            if isExpanded && transport.isPairedAndConfirmed {
                Task { await transport.refreshCompanionState() }
            }
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.regentIconMedium)
                    .foregroundStyle(.regentAccent)
                    .frame(width: 34, height: 34)
                    .background(
                        Color.regentTintFill(chapter.key),
                        in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text("Connected vaults")
                            .font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                        if !transport.pendingApprovals.isEmpty {
                            Text("\(transport.pendingApprovals.count)")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentOnChrome)
                                .padding(.horizontal, RegentSpacing.xs)
                                .padding(.vertical, RegentSpacing.xxxs)
                                .background(Color.regentWarning, in: Capsule())
                        }
                    }
                    Text(summarySubtitle)
                        .font(.regentMono(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: RegentSpacing.xs)

                Image(systemName: "chevron.down")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityLabel("Connected vaults, \(connectedCount) connected")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows Cloak on Mac local wallets, paired agents, and Venice credit.")
    }

    // MARK: - Cloak on Mac Local Wallets Section

    private var cloakMacSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RegentSpacing.xs) {
                    cloakHeaderTitle
                    Spacer(minLength: RegentSpacing.xs)
                    cloakRouteBadge
                }
                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    cloakHeaderTitle
                    cloakRouteBadge
                }
            }

            if !transport.isPairedAndConfirmed {
                HStack(spacing: RegentSpacing.sm) {
                    Text("Pair Cloak on your Mac to monitor local wallets, refill over Base USDC, and co-sign with Face ID.")
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                Button("Pair Cloak on Mac", action: onOpenCloakHandoff)
                    .buttonStyle(RegentSecondaryButtonStyle())
            } else {
                if let firstApproval = transport.pendingApprovals.first {
                    Button {
                        selectedApproval = firstApproval
                    } label: {
                        HStack(spacing: RegentSpacing.sm) {
                            Image(systemName: firstApproval.kind.systemSymbol)
                                .font(.regentIconMedium)
                                .foregroundStyle(Color.regentWarning)
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("Approval waiting on Mac")
                                    .font(.regentSemiBold(13, relativeTo: .footnote))
                                    .foregroundStyle(Color.regentWarning)
                                Text("\(firstApproval.title) · \(firstApproval.formattedAmount)")
                                    .font(.regentBody(12, relativeTo: .caption))
                                    .foregroundStyle(Color.regentChrome)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(Color.regentWarning)
                        }
                        .padding(RegentSpacing.cardInset)
                        .background(
                            Color.regentTintFill(Color.regentWarning),
                            in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                        )
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                }

                if let summary = transport.walletsSummary {
                    VStack(spacing: RegentSpacing.compact) {
                        macRailRow(
                            title: "Surplus",
                            subtitle: "\(summary.surplus.network) · \(summary.surplus.status.displayLabel)",
                            amount: maskedOr(summary.surplus.totalUSDC.formattedUSD),
                            statusHealthy: summary.surplus.status.isHealthy,
                            refillTarget: summary.refillTargets.first(where: { $0.rail == .surplus })
                        )
                        macRailRow(
                            title: "Venice",
                            subtitle: "\(summary.venice.network) · \(summary.venice.status.displayLabel)",
                            amount: maskedOr(summary.venice.totalUSDC.formattedUSD),
                            statusHealthy: summary.venice.status.isHealthy,
                            refillTarget: summary.refillTargets.first(where: { $0.rail == .venice })
                        )
                        macRailRow(
                            title: "Boundless",
                            subtitle: "\(summary.boundless.network) · \(summary.boundless.asset)",
                            amount: maskedOr(summary.boundless.totalUSDC.formattedUSD),
                            statusHealthy: summary.boundless.status.isHealthy,
                            refillTarget: summary.refillTargets.first(where: { $0.rail == .boundless })
                        )
                        macRailRow(
                            title: "Arc Bridge",
                            subtitle: summary.arc.pendingCCTPBurns > 0
                                ? "\(summary.arc.pendingCCTPBurns) pending CCTP"
                                : summary.arc.status.displayLabel,
                            amount: maskedOr(summary.arc.totalUSDC.formattedUSD),
                            statusHealthy: summary.arc.status.isHealthy,
                            refillTarget: summary.refillTargets.first(where: { $0.rail == .arc })
                        )
                        shieldedRailRow(summary.shielded)
                    }

                    HStack(spacing: RegentSpacing.compact) {
                        if let primaryTarget = summary.primaryBaseRefillTarget {
                            Button {
                                refillTarget = primaryTarget
                            } label: {
                                Label("Refill from iPhone", systemImage: "arrow.up.right.circle.fill")
                                    .font(.regentSemiBold(13, relativeTo: .footnote))
                                    .foregroundStyle(Color.regentOnChrome)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(Color.regentChrome, in: Capsule())
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                            .disabled(!model.allowsLiveActions || model.session?.smartAccountAddress == nil)
                        }

                        Button {
                            showingVaultGuardian = true
                        } label: {
                            Label("Vault Guardian", systemImage: "lock.shield")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentChrome)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color.regentTrack, in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                    }
                    .padding(.top, RegentSpacing.xxs)
                } else {
                    HStack(spacing: RegentSpacing.sm) {
                        if transport.isRefreshing {
                            ProgressView().controlSize(.small)
                        }
                        Text(transport.isRefreshing ? "Loading Mac local wallets…" : "Tap to refresh local wallet summary from \(transport.pairedDeviceName).")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                        Spacer(minLength: 0)
                        Button("Refresh") {
                            Task { await transport.refreshCompanionState() }
                        }
                        .font(.regentSemiBold(13, relativeTo: .footnote))
                        .foregroundStyle(.regentAccent)
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private var cloakHeaderTitle: some View {
        Label(transport.pairedDeviceName, systemImage: "laptopcomputer")
            .font(.regentEyebrow(13, relativeTo: .footnote))
            .foregroundStyle(.regentText)
    }

    private var cloakRouteBadge: some View {
        let tone: Color = switch transport.activeRoute {
        case .lan: Color.regentSuccess
        case .tailscale: chapter.key
        case .offline: Color.regentTextMuted
        }
        return HStack(spacing: RegentSpacing.xxs) {
            Image(systemName: transport.activeRoute.systemSymbol)
                .font(.regentIconMicroBold)
            Text(transport.activeRoute.label)
                .font(.regentMono(11, relativeTo: .caption2))
        }
        .foregroundStyle(tone)
        .padding(.horizontal, RegentSpacing.compact)
        .padding(.vertical, RegentSpacing.xxs)
        .background(Color.regentTintFill(tone), in: Capsule())
    }

    private func macRailRow(
        title: String,
        subtitle: String,
        amount: String,
        statusHealthy: Bool,
        refillTarget: CloakRefillTarget?
    ) -> some View {
        HStack(spacing: RegentSpacing.sm) {
            Circle()
                .fill(statusHealthy ? Color.regentSuccess : Color.regentWarning)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(title)
                    .font(.regentSemiBold(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentChrome)
                Text(subtitle)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: RegentSpacing.xs)

            Text(amount)
                .font(.regentMono(13, relativeTo: .footnote))
                .monospacedDigit()
                .foregroundStyle(Color.regentChrome)

            if let target = refillTarget {
                if target.supportsDirectBaseUSDCRefill {
                    Button {
                        self.refillTarget = target
                    } label: {
                        Text("Refill")
                            .font(.regentSemiBold(12, relativeTo: .caption))
                            .foregroundStyle(.regentAccent)
                            .padding(.horizontal, RegentSpacing.sm)
                            .frame(minHeight: 32)
                            .background(Color.regentTintFill(chapter.key), in: Capsule())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityLabel("Refill \(title) from iPhone")
                } else {
                    Button {
                        UIPasteboard.general.string = target.depositAddress.rawValue
                        copiedTargetID = target.id
                        copyTicks += 1
                    } label: {
                        Image(systemName: copiedTargetID == target.id ? "checkmark" : "doc.on.doc")
                            .font(.regentIconSmallMedium)
                            .foregroundStyle(copiedTargetID == target.id ? Color.regentSuccess : Color.regentTextMuted)
                            .frame(width: 32, height: 32)
                            .background(Color.regentTrack, in: Circle())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityLabel("Copy \(title) deposit address")
                }
            }
        }
        .frame(minHeight: 40)
    }

    private func shieldedRailRow(_ shielded: CloakShieldedWalletSummary) -> some View {
        HStack(spacing: RegentSpacing.sm) {
            Circle()
                .fill(shielded.isAvailable ? Color.regentSuccess : Color.regentTextMuted)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text("Shielded")
                    .font(.regentSemiBold(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentChrome)
                Text("\(shielded.network) · \(shielded.torPosture.label) · \(shielded.noteCount) notes")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: RegentSpacing.xs)

            Text(model.hideBalances ? "••••" : (shielded.shieldedBalanceText ?? shielded.status.displayLabel))
                .font(.regentMono(13, relativeTo: .footnote))
                .monospacedDigit()
                .foregroundStyle(Color.regentChrome)
        }
        .frame(minHeight: 40)
    }

    // MARK: - Paired Agents Summary

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            Label("Paired agents", systemImage: "cpu")
                .font(.regentEyebrow(13, relativeTo: .footnote))
                .foregroundStyle(.regentText)

            ForEach(model.agents.prefix(3)) { agent in
                HStack(spacing: RegentSpacing.sm) {
                    Image(systemName: agent.kind.systemSymbol)
                        .font(.regentIconSmallMedium)
                        .foregroundStyle(.regentAccent)
                        .frame(width: 24)
                    Text(agent.name)
                        .font(.regentMedium(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(1)
                    Spacer(minLength: RegentSpacing.xs)
                    if let raw = agent.usdcBalance, let parsed = BaseUSDC.parse(raw, allowZero: true) {
                        Text(maskedOr(parsed.formattedUSD))
                            .font(.regentMono(13, relativeTo: .footnote))
                            .monospacedDigit()
                            .foregroundStyle(Color.regentChrome)
                    }
                    if let addr = EVMAddress(agent.walletAddress) {
                        Button {
                            refillTarget = CloakRefillTarget(
                                rail: .surplus,
                                title: agent.name,
                                network: "Base",
                                asset: "USDC",
                                chainID: Int(BaseChain.chainID),
                                depositAddress: addr,
                                currentBalance: agent.usdcBalance.flatMap { BaseUSDC.parse($0, allowZero: true) } ?? .zero,
                                deviceName: "Paired Agent"
                            )
                        } label: {
                            Text("Refill")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                                .foregroundStyle(.regentAccent)
                                .padding(.horizontal, RegentSpacing.sm)
                                .frame(minHeight: 32)
                                .background(Color.regentTintFill(chapter.key), in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                    }
                }
                .frame(minHeight: 40)
            }
        }
    }

    // MARK: - Venice Credit Summary

    private var veniceSection: some View {
        HStack(spacing: RegentSpacing.sm) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text("Venice credit")
                    .font(.regentEyebrow(13, relativeTo: .footnote))
                    .foregroundStyle(.regentText)
                Text(
                    model.veniceCreditUSD.map {
                        model.hideBalances ? "••••" : $0.formatted(.currency(code: "USD"))
                    } ?? "Pay per token via x402"
                )
                .font(.regentMono(13, relativeTo: .footnote))
                .monospacedDigit()
                .foregroundStyle(Color.regentChrome)
            }
            Spacer(minLength: RegentSpacing.xs)
            Button("Top Up", action: onOpenVeniceTopUp)
                .font(.regentSemiBold(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentChrome)
                .padding(.horizontal, RegentSpacing.content)
                .frame(minHeight: 40)
                .background(Color.regentTrack, in: Capsule())
                .buttonStyle(RegentPressScaleButtonStyle())
                .disabled(model.session?.ownerEOAAddress == nil)
        }
    }

    private func maskedOr(_ value: String) -> String {
        model.hideBalances ? "••••" : value
    }
}

// MARK: - 1-Tap Refill from iPhone (Slide-to-Sign Base USDC)

struct CloakWalletRefillSheet: View {
    @Bindable var model: AppModel
    let target: CloakRefillTarget

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var amountText = "10"
    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var localError: String?

    private var enteredAmount: BaseUSDC? {
        BaseUSDC.parseUserAmount(amountText, locale: locale)
    }

    private var availableMaxText: String? {
        guard let raw = model.primaryHoldings?.usdcBalance,
              let parsed = BaseUSDC.parse(raw, allowZero: false)
        else { return nil }
        return parsed.decimalString.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection("Destination") {
                    RegentFactRow("Vault", value: "\(target.title) (\(target.deviceName))")
                    RegentFactRow("Network", value: "\(target.network) · \(target.asset)")
                    RegentFactRow("Deposit address", value: target.depositAddress.shortDisplay, mono: true)
                    RegentFactRow("Current balance", value: model.hideBalances ? "••••" : target.currentBalance.formattedUSD, mono: true)
                }

                RegentSection("Refill amount (Base USDC)") {
                    TextField("Amount (USDC)", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentMono(16))
                    RegentQuickAmountBar(
                        presets: ["5", "10", "25", "50"],
                        maxAmountText: availableMaxText,
                        amountText: $amountText
                    )
                }

                if let localError {
                    RegentSection {
                        Text(localError)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                    }
                }

                RegentSection {
                    RegentSlideToSignControl(
                        label: enteredAmount.map { "Slide to refill \($0.formattedUSD)" } ?? "Slide to refill",
                        biometricEnabled: model.requireBiometricForSigning,
                        isDisabled: !model.allowsLiveActions || enteredAmount == nil || !target.supportsDirectBaseUSDCRefill,
                        phase: slidePhase
                    ) {
                        Task { await submitRefill() }
                    }
                    .listRowInsets(RegentListInsets.buttonRow)
                    .listRowBackground(Color.clear)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Refill \(target.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(slidePhase == .signing)
                }
            }
        }
        .interactiveDismissDisabled(slidePhase == .signing)
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }
        .regentSheet(detents: [.medium, .large])
    }

    private func submitRefill() async {
        guard let amount = enteredAmount, target.supportsDirectBaseUSDCRefill else {
            slidePhase = .ready
            return
        }
        localError = nil
        slidePhase = .signing
        do {
            try await RegentBiometricGate.authorize(
                reason: "Refill \(target.title) with \(amount.description) on Base",
                required: model.requireBiometricForSigning
            )
            _ = try await model.sendBaseUSDC(to: target.depositAddress, amount: amount)
            slidePhase = .confirmed
            try? await Task.sleep(for: .milliseconds(650))
            dismiss()
        } catch {
            localError = error.localizedDescription
            slidePhase = .ready
        }
    }
}
