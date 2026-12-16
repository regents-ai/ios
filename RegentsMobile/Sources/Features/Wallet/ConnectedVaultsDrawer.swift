import RegentsCore
import SwiftUI

/// Collapsible "Connected vaults" drawer sitting beneath the Base Smart Account hero balance.
struct ConnectedVaultsDrawer: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat
    @Environment(AgentsStore.self) private var agentsStore
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    let onOpenVeniceTopUp: () -> Void
    let onOpenCloakHandoff: () -> Void

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isTogglingApps = false
    @State private var showingAllowances = false

    private var transport: CloakCompanionTransport { cloak.transport }
    private var connectedCount: Int { (transport.isPairedAndConfirmed ? 1 : 0) + agentsStore.agents.count + (chat.veniceCreditUSD != nil ? 1 : 0) }
    private var summarySubtitle: String {
        var parts: [String] = []
        if let w = transport.walletsSummary { parts.append(maskedOr("\(transport.pairedPlatform.shortLabel) \(w.formattedTotalUSD)", mask: "\(transport.pairedPlatform.shortLabel) ••••")) }
        else if transport.isPairedAndConfirmed { parts.append(transport.pairedDeviceName) }
        if !agentsStore.agents.isEmpty { parts.append(agentsStore.agents.count == 1 ? "1 agent" : "\(agentsStore.agents.count) agents") }
        if let v = chat.veniceCreditUSD { parts.append(maskedOr("Venice \(v.formatted(.currency(code: "USD")))", mask: "Venice ••••")) }
        return parts.isEmpty ? "Cloak Desktop, Agents & Venice" : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            disclosureHeader
            if isExpanded {
                VStack(alignment: .leading, spacing: RegentSpacing.md) {
                    RegentDivider(tone: .border); cloakMacSection
                    if !agentsStore.agents.isEmpty { RegentDivider(tone: .border); agentsSection }
                    RegentDivider(tone: .border); veniceSection
                }
                .padding(.top, RegentSpacing.cardInset)
                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
        }.regentCard()
    }

    private var disclosureHeader: some View {
        Button {
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { isExpanded.toggle() }
            RegentHapticEngine.shared.playPrivacyToggle()
            if isExpanded && transport.isPairedAndConfirmed { Task { await transport.refreshCompanionState() } }
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "square.stack.3d.up.fill").font(.regentIconMedium).foregroundStyle(.regentAccent).frame(width: 34, height: 34)
                    .background(Color.regentTintFill(chapter.key), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxs) {
                        Text("Connected vaults").font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                    } trailing: {
                        if !transport.pendingApprovals.isEmpty {
                            Text("\(transport.pendingApprovals.count)").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentOnChrome)
                                .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs).background(Color.regentWarning, in: Capsule())
                        }
                    }
                    Text(summarySubtitle).font(.regentMono(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RegentSpacing.xs)
                Image(systemName: "chevron.down").font(.regentIconSmallBold).foregroundStyle(Color.regentTextMuted).rotationEffect(.degrees(isExpanded ? 180 : 0))
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityLabel("Connected vaults, \(connectedCount) connected")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows Cloak Desktop local wallets, paired agents, and Venice credit.")
    }

    private var cloakMacSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xs) {
                Label(transport.pairedDeviceName, systemImage: transport.pairedPlatform.systemSymbol).font(.regentEyebrow(13, relativeTo: .footnote)).foregroundStyle(.regentText)
            } trailing: { cloakRouteBadge }

            if !transport.isPairedAndConfirmed {
                Text("Pair Cloak Desktop (macOS, Windows, or Linux) to monitor local wallets, control Cloak Incognito & idle earn, refill over Base USDC, and co-sign with Face ID.")
                    .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                Button("Pair Cloak Desktop & Web") { router.present(.trioSetup) }.buttonStyle(RegentSecondaryButtonStyle())
            } else {
                if let control = transport.controlStatus {
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xs) {
                        let serving = control.earn.providers.first(where: \.isServing)
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: control.appsPaused ? "pause.circle.fill" : "bolt.shield.fill")
                                .font(.regentIconSmallBold).foregroundStyle(control.appsPaused ? Color.regentWarning : Color.regentSuccess)
                            Text(serving.map { "\(control.appsPaused ? "Apps Paused" : "Cloak Incognito On") · \($0.name) Serving" } ?? (control.appsPaused ? "Cloak Incognito Paused" : "Cloak Incognito Running"))
                                .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentChrome).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    } trailing: {
                        Button {
                            guard !isTogglingApps else { return }
                            isTogglingApps = true
                            let nextPaused = !control.appsPaused
                            Task {
                                defer { isTogglingApps = false }
                                do {
                                    _ = try await transport.setAppsPaused(nextPaused)
                                    RegentHapticEngine.shared.playPrivacyToggle()
                                    router.showToast(nextPaused ? "Cloak Incognito apps paused." : "Cloak Incognito apps started.")
                                } catch {
                                    RegentHapticEngine.shared.playCancelSnapBack()
                                    router.errorMessage = "Could not update Cloak Incognito: \(error.localizedDescription)"
                                }
                            }
                        } label: {
                            HStack(spacing: RegentSpacing.xxs) {
                                if isTogglingApps { ProgressView().controlSize(.mini) }
                                Text(control.appsPaused ? "Start Apps" : "Stop Apps")
                            }
                            .font(.regentSemiBold(12, relativeTo: .caption))
                            .foregroundStyle(control.appsPaused ? Color.regentSuccess : Color.regentWarning)
                            .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 32)
                            .background(Color.regentTintFill(control.appsPaused ? Color.regentSuccess : Color.regentWarning), in: Capsule())
                        }.buttonStyle(RegentPressScaleButtonStyle()).disabled(!router.allowsLiveActions || isTogglingApps)
                    }
                }
                if let firstApproval = transport.pendingApprovals.first {
                    Button { router.present(.cloakRemoteApproval(firstApproval)) } label: {
                        HStack(spacing: RegentSpacing.sm) {
                            Image(systemName: firstApproval.kind.systemSymbol).font(.regentIconMedium).foregroundStyle(Color.regentWarning)
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("Approval waiting on \(transport.pairedPlatform.shortLabel)").font(.regentSemiBold(13, relativeTo: .footnote)).foregroundStyle(Color.regentWarning)
                                Text("\(firstApproval.title) · \(firstApproval.verifiedDisplayAmount)").font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentChrome).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.regentIconSmallBold).foregroundStyle(Color.regentWarning)
                        }.padding(RegentSpacing.cardInset).background(Color.regentTintFill(Color.regentWarning), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    }.buttonStyle(RegentPressScaleButtonStyle())
                }

                if let s = transport.walletsSummary {
                    let refillTransportVerified = transport.lastWalletsSummaryWasAuthenticatedTLS
                    if !refillTransportVerified {
                        Label("Refill is locked on unencrypted Wi-Fi. Re-pair Cloak Desktop over TLS or Tailscale to verify refill addresses.", systemImage: "exclamationmark.shield.fill")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let rails: [(String, String, String, Bool, CloakRefillRail)] = [
                        ("Surplus", "\(s.surplus.network) · \(s.surplus.status.displayLabel)", maskedOr(s.surplus.totalUSDC.formattedUSD), s.surplus.status.isHealthy, .surplus),
                        ("Venice", "\(s.venice.network) · \(s.venice.status.displayLabel)", maskedOr(s.venice.totalUSDC.formattedUSD), s.venice.status.isHealthy, .venice),
                        ("Boundless", "\(s.boundless.network) · \(s.boundless.asset)", maskedOr(s.boundless.totalUSDC.formattedUSD), s.boundless.status.isHealthy, .boundless),
                        ("Arc Bridge", s.arc.pendingCCTPBurns > 0 ? "\(s.arc.pendingCCTPBurns) pending CCTP" : s.arc.status.displayLabel, maskedOr(s.arc.totalUSDC.formattedUSD), s.arc.status.isHealthy, .arc),
                    ]
                    VStack(spacing: RegentSpacing.compact) {
                        ForEach(rails, id: \.0) { title, sub, amt, healthy, rail in
                            let target = s.refillTargets.first { $0.rail == rail }
                            railRow(title, subtitle: sub, amount: amt, dotTone: healthy ? .regentSuccess : .regentWarning) {
                                if let target {
                                    if target.supportsDirectBaseUSDCRefill {
                                        refillPill(target)
                                            .disabled(!refillTransportVerified)
                                            .opacity(refillTransportVerified ? 1 : RegentOpacity.disabledControl)
                                            .accessibilityLabel("Refill \(title) from iPhone")
                                    }
                                    else { RegentCopyButton(target.depositAddress.rawValue, style: .icon).accessibilityLabel("Copy \(title) deposit address") }
                                }
                            }
                        }
                        railRow("Shielded", subtitle: "\(s.shielded.network) · \(s.shielded.torPosture.label) · \(s.shielded.noteCount == 1 ? "1 note" : "\(s.shielded.noteCount) notes")",
                                amount: preferences.hideBalances ? "••••" : (s.shielded.shieldedBalanceText ?? s.shielded.status.displayLabel),
                                dotTone: s.shielded.isAvailable ? .regentSuccess : .regentTextMuted) { EmptyView() }
                        if let aztec = s.aztec {
                            let notes = aztec.noteCount == 1 ? "1 note" : "\(aztec.noteCount) notes"
                            railRow(
                                "Aztec · zk.money",
                                subtitle: "\(aztec.parsedNetwork.shortLabel) · \(aztec.torPosture.label) · \(notes)",
                                amount: preferences.hideBalances ? "••••" : (aztec.shieldedBalanceText ?? aztec.status.displayLabel),
                                dotTone: aztec.status.isHealthy ? .regentSuccess : .regentTextMuted
                            ) {
                                Button {
                                    router.present(.aztecPrivateRamp(initialHandoff: nil))
                                } label: {
                                    Text("Revolut")
                                        .font(.regentSemiBold(11, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentChrome)
                                        .padding(.horizontal, RegentSpacing.sm)
                                        .frame(minHeight: 28)
                                        .background(Color.regentTrack, in: Capsule())
                                }
                                .buttonStyle(RegentPressScaleButtonStyle())
                                .accessibilityLabel("Open Revolut to Aztec private on-ramp")
                            }
                        } else if transport.supportsAztecZkTls {
                            railRow(
                                "Aztec · zk.money",
                                subtitle: "Sandbox Preview · Revolut zkTLS",
                                amount: "Ready",
                                dotTone: .regentSuccess
                            ) {
                                Button {
                                    router.present(.aztecPrivateRamp(initialHandoff: nil))
                                } label: {
                                    Text("Open")
                                        .font(.regentSemiBold(11, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentChrome)
                                        .padding(.horizontal, RegentSpacing.sm)
                                        .frame(minHeight: 28)
                                        .background(Color.regentTrack, in: Capsule())
                                }
                                .buttonStyle(RegentPressScaleButtonStyle())
                            }
                        }
                    }
                    HStack(spacing: RegentSpacing.compact) {
                        if let primaryTarget = s.primaryBaseRefillTarget {
                            actionCapsule("Refill from iPhone", symbol: "arrow.up.right.circle.fill", fg: .regentOnChrome, bg: .regentChrome) {
                                router.present(.cloakRefill(primaryTarget))
                            }.disabled(!router.allowsLiveActions || !refillTransportVerified || wallet.session?.smartAccountAddress == nil)
                        }
                        actionCapsule("Vault Guardian", symbol: "lock.shield", fg: .regentChrome, bg: .regentTrack) {
                            router.present(.vaultGuardian)
                        }
                    }.padding(.top, RegentSpacing.xxs)

                    if transport.supportsClearSign || transport.desktopAllowances != nil {
                        allowanceHygieneRow
                    }
                } else {
                    HStack(spacing: RegentSpacing.sm) {
                        if transport.isRefreshing { ProgressView().controlSize(.small) }
                        Text(transport.isRefreshing ? "Loading desktop local wallets…" : "Tap to refresh local wallet summary from \(transport.pairedDeviceName).")
                            .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                        Spacer(minLength: 0)
                        Button("Refresh") { Task { await transport.refreshCompanionState() } }
                            .font(.regentSemiBold(13, relativeTo: .footnote)).foregroundStyle(.regentAccent).buttonStyle(.plain).frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private var allowanceHygieneRow: some View {
        let allowances = transport.desktopAllowances
        let unlimited = allowances?.unlimitedCount ?? 0
        let isLocalOnlyBlocked = !CloakDesktopAllowancePolicy.isAllowanceScanAllowed(policy: preferences.allowedConnections)
        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            RegentDivider(tone: .rule)
            Button {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    showingAllowances.toggle()
                }
                if showingAllowances && allowances == nil && router.allowsLiveActions && !isLocalOnlyBlocked {
                    Task { _ = try? await cloak.fetchDesktopAllowances() }
                }
            } label: {
                HStack(spacing: RegentSpacing.sm) {
                    Image(systemName: unlimited > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                        .font(.regentIconSmallBold)
                        .foregroundStyle(unlimited > 0 ? Color.regentWarning : Color.regentSuccess)
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("ERC-20 Allowance Hygiene")
                            .font(.regentSemiBold(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                        Text({
                            if let allowances {
                                let torTag = allowances.routedViaTor ? "Tor scan" : "Direct"
                                if allowances.unlimitedCount > 0 {
                                    return "\(allowances.unlimitedCount) unlimited approval\(allowances.unlimitedCount == 1 ? "" : "s") · \(torTag)"
                                }
                                return "\(allowances.allowances.count) active allowance\(allowances.allowances.count == 1 ? "" : "s") · \(torTag)"
                            }
                            return "Inspect Tor-scanned desktop token approvals"
                        }())
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(unlimited > 0 ? Color.regentWarning : Color.regentTextMuted)
                    }
                    Spacer(minLength: 0)
                    if transport.isLoadingAllowances {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "chevron.down")
                            .font(.regentIconMicroBold)
                            .foregroundStyle(Color.regentTextMuted)
                            .rotationEffect(.degrees(showingAllowances ? 180 : 0))
                    }
                }
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showingAllowances {
                if isLocalOnlyBlocked {
                    Label(CloakDesktopAllowancePolicy.localOnlyBlockedMessage, systemImage: "lock.iphone")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let allowances, !allowances.allowances.isEmpty {
                    ForEach(allowances.allowances.prefix(6)) { entry in
                        HStack(spacing: RegentSpacing.sm) {
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("\(entry.tokenSymbol) · \(entry.spenderLabel)")
                                    .font(.regentMedium(12, relativeTo: .caption))
                                    .foregroundStyle(Color.regentChrome)
                                    .lineLimit(1)
                                Text(EVMAddress(entry.spender)?.shortDisplay ?? entry.spender)
                                    .font(.regentMono(10, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                            Spacer(minLength: 0)
                            Text(entry.allowanceFormatted)
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(entry.isUnlimited ? Color.regentError : Color.regentChrome)
                        }
                        .padding(.vertical, RegentSpacing.xxxs)
                    }
                } else if !transport.isLoadingAllowances && !isLocalOnlyBlocked {
                    Text("No active ERC-20 allowances reported by Cloak Desktop.")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                }
                Button {
                    Task { _ = try? await cloak.fetchDesktopAllowances() }
                } label: {
                    Label("Refresh via Tor", systemImage: "arrow.clockwise")
                        .font(.regentSemiBold(12, relativeTo: .caption))
                        .foregroundStyle(isLocalOnlyBlocked ? Color.regentTextMuted : chapter.key)
                }
                .buttonStyle(.plain)
                .disabled(!router.allowsLiveActions || transport.isLoadingAllowances || isLocalOnlyBlocked)
            }
        }
    }

    private var cloakRouteBadge: some View {
        let tone: Color = switch transport.activeRoute { case .lan: .regentSuccess; case .tailscale: chapter.key; case .offline: .regentTextMuted }
        return HStack(spacing: RegentSpacing.xxs) {
            Image(systemName: transport.activeRoute.systemSymbol).font(.regentIconMicroBold)
            Text(transport.activeRoute.label).font(.regentMono(11, relativeTo: .caption2))
        }.foregroundStyle(tone).padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.xxs).background(Color.regentTintFill(tone), in: Capsule())
    }

    private func railRow<Trailing: View>(_ title: String, subtitle: String, amount: String, dotTone: Color, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: RegentSpacing.sm) {
            Circle().fill(dotTone).frame(width: 6, height: 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(title).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome)
                Text(subtitle).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).lineLimit(1)
            }
            Spacer(minLength: RegentSpacing.xs)
            Text(amount).font(.regentMono(13, relativeTo: .footnote)).monospacedDigit().foregroundStyle(Color.regentChrome)
            trailing()
        }.frame(minHeight: 40)
    }

    private func actionCapsule(_ title: String, symbol: String, fg: Color, bg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.regentSemiBold(13, relativeTo: .footnote)).foregroundStyle(fg)
                .frame(maxWidth: .infinity, minHeight: 44).background(bg, in: Capsule())
        }.buttonStyle(RegentPressScaleButtonStyle())
    }

    private func refillPill(_ target: CloakRefillTarget) -> some View {
        Button { router.present(.cloakRefill(target)) } label: {
            Text("Refill").font(.regentSemiBold(12, relativeTo: .caption)).foregroundStyle(.regentAccent)
                .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 32).background(Color.regentTintFill(chapter.key), in: Capsule())
        }.buttonStyle(RegentPressScaleButtonStyle())
    }

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            Label("Paired agents", systemImage: "cpu").font(.regentEyebrow(13, relativeTo: .footnote)).foregroundStyle(.regentText)
            ForEach(agentsStore.agents.prefix(3)) { agent in
                HStack(spacing: RegentSpacing.sm) {
                    Image(systemName: agent.kind.systemSymbol).font(.regentIconSmallMedium).foregroundStyle(.regentAccent).frame(width: 24)
                    Text(agent.name).font(.regentMedium(14, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome).lineLimit(1)
                    Spacer(minLength: RegentSpacing.xs)
                    if let raw = agent.usdcBalance, let parsed = BaseUSDC.parse(raw, allowZero: true) {
                        Text(maskedOr(parsed.formattedUSD)).font(.regentMono(13, relativeTo: .footnote)).monospacedDigit().foregroundStyle(Color.regentChrome)
                    }
                    if let addr = EVMAddress(agent.walletAddress) {
                        refillPill(CloakRefillTarget(rail: .surplus, title: agent.name, network: "Base", asset: "USDC", chainID: Int(BaseChain.chainID),
                                                     depositAddress: addr, currentBalance: agent.usdcBalance.flatMap { BaseUSDC.parse($0, allowZero: true) } ?? .zero, deviceName: "Paired Agent"))
                    }
                }.frame(minHeight: 40)
            }
        }
    }

    private var veniceSection: some View {
        RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text("Venice credit").font(.regentEyebrow(13, relativeTo: .footnote)).foregroundStyle(.regentText)
                Text(chat.veniceCreditUSD.map { maskedOr($0.formatted(.currency(code: "USD"))) } ?? "Pay per token via x402")
                    .font(.regentMono(13, relativeTo: .footnote)).monospacedDigit().foregroundStyle(Color.regentChrome)
            }
        } trailing: {
            Button("Top Up", action: onOpenVeniceTopUp)
                .font(.regentSemiBold(13, relativeTo: .footnote)).foregroundStyle(Color.regentChrome)
                .padding(.horizontal, RegentSpacing.content).frame(minHeight: 40).background(Color.regentTrack, in: Capsule())
                .buttonStyle(RegentPressScaleButtonStyle()).disabled(wallet.session?.ownerEOAAddress == nil)
        }
    }

    private func maskedOr(_ value: String, mask: String = "••••") -> String { preferences.hideBalances ? mask : value }
}
