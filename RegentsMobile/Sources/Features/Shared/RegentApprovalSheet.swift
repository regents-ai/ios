import RegentsCore
import SwiftUI
import UIKit

enum RegentApprovalTarget: Identifiable, Hashable {
    case qrSignIn(RegentQRSignInChallenge)
    case cloakRemote(CloakRemoteApprovalRequest)

    var id: String { switch self { case .qrSignIn(let c): "qr-\(c.id)"; case .cloakRemote(let r): "cloak-\(r.id.uuidString)" } }
    var isCloak: Bool { if case .cloakRemote = self { true } else { false } }
    func isExpired(at now: Date) -> Bool { switch self { case .qrSignIn(let c): c.isExpired(at: now); case .cloakRemote(let r): r.isExpired(at: now) } }
    func remainingSeconds(at now: Date) -> Int {
        switch self {
        case .qrSignIn(let c): c.remainingSeconds(at: now)
        case .cloakRemote(let r): r.expiresAtDate.map { max(0, Int($0.timeIntervalSince(now).rounded(.down))) } ?? 0
        }
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct RegentApprovalSheet: View {
    let target: RegentApprovalTarget
    var onResolved: (() -> Void)? = nil

    @Environment(WalletStore.self) private var wallet
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private enum ApprovalState: Equatable {
        case ready
        case approved
        case denied
    }

    @State private var approvalState: ApprovalState = .ready
    /// Approvals still signing. A Cloak approval takes every press, so a repeat press keeps the spinner up.
    @State private var signing = 0
    /// Kept apart from `signing`, so an approve and a reject in flight together each keep their own spinner.
    @State private var isDenying = false
    @State private var isDismissingAfterConfirm = false
    @State private var approvedDevice: RegentsPairedDevice?
    @State private var errorMessage: String?
    @State private var isExpired = false
    @State private var clearSignRiskAcknowledged = false

    private var slidePhase: RegentSlideToSignControl.Phase { approvalState == .approved ? .confirmed : (signing > 0 ? .signing : .ready) }

    private var denied: Bool { approvalState == .denied }
    private var isActionLocked: Bool { signing > 0 || isDenying || isDismissingAfterConfirm }

    private var cloakSafetyBlock: String? {
        if case .cloakRemote(let r) = target {
            if let baseBlock = r.safetyBlockReason { return baseBlock }
            if r.kind.isAztecZkTlsAction,
               !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: preferences.allowedConnections) {
                return CloakAztecHandoffPolicy.localOnlyBlockedMessage
            }
        }
        return nil
    }

    private var requiresClearSignAck: Bool {
        if case .cloakRemote(let r) = target {
            return r.clearSignMetadata?.requiresExplicitRiskAck == true
                || r.tripwireMetadata?.requiresExplicitRiskAck == true
                || r.aztecZkTlsMetadata?.requiresExplicitRiskAck == true
                || r.kind.isAztecZkTlsAction
                || r.kind == .secretTripwire
        }
        return false
    }

    private var canAct: Bool {
        switch target {
        case .qrSignIn(let c): !isExpired && c.status == .pending && approvalState == .ready && !isActionLocked
        case .cloakRemote: !isExpired && cloakSafetyBlock == nil && cloak.isPairedAndConfirmed && (!requiresClearSignAck || clearSignRiskAcknowledged)
        }
    }

    private var isAztecLocalOnlyBlocked: Bool {
        if case .cloakRemote(let r) = target, r.kind.isAztecZkTlsAction {
            return !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: preferences.allowedConnections)
        }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.section) {
                    headerSection(expired: isExpired)
                    if case .cloakRemote(let r) = target, let az = r.aztecZkTlsMetadata {
                        aztecZkTlsCard(r, meta: az)
                    }
                    if case .cloakRemote(let r) = target, (r.kind.isPrivateMoneyRail && !r.kind.isAztecZkTlsAction) || r.privacyMetadata != nil {
                        privateMoneyCard(r)
                    }
                    if case .cloakRemote(let r) = target, let cs = r.clearSignMetadata {
                        clearSignCard(r, meta: cs)
                    }
                    if case .cloakRemote(let r) = target, let ah = r.agentHomeMetadata {
                        agentHomeProposalCard(r, meta: ah)
                    }
                    if case .cloakRemote(let r) = target, let sb = r.secretsBrokerMetadata {
                        secretsBrokerCard(r, meta: sb)
                    }
                    if case .cloakRemote(let r) = target, let tw = r.tripwireMetadata {
                        tripwireCard(r, meta: tw)
                    } else if case .cloakRemote(let r) = target, r.kind == .secretTripwire {
                        tripwireFallbackAckCard
                    }
                    detailsCard(expired: isExpired)
                    if let block = cloakSafetyBlock {
                        calloutRow("hand.raised.shield.fill", color: .regentError, text: block, card: true)
                    } else if case .cloakRemote(let r) = target, r.kind.isAztecZkTlsAction {
                        calloutRow("lock.shield.fill", color: .regentSuccess,
                                   text: "Hardware \(RegentBiometricGate.hardwareLabel) co-signs only this single-use Aztec zkTLS proof commitment at PolicyEpoch #\(r.policyEpoch ?? 0). Revolut credentials and Aztec spending keys never leave their respective devices.",
                                   card: false)
                    } else if case .cloakRemote(let r) = target, r.kind.isPrivateMoneyRail {
                        calloutRow("lock.shield.fill", color: .regentSuccess,
                                   text: "Hardware \(RegentBiometricGate.hardwareLabel) co-signs only this single-use private-money intent. Shielded notes and spending keys never leave Cloak Desktop.",
                                   card: false)
                    } else if case .cloakRemote(let r) = target, r.kind.isClearSignWalletAction {
                        calloutRow("checkmark.seal.fill", color: .regentSuccess,
                                   text: "ERC-7730 clear-signed via Cloak Desktop’s Native Wallet-Signer. Signing keys remain sealed in desktop hardware or OS vault.",
                                   card: false)
                    } else if case .cloakRemote(let r) = target, r.kind == .agentHomeProposal {
                        calloutRow("folder.badge.person.crop", color: .regentSuccess,
                                   text: "Co-signs only this exact SHA-256 Personal Agent Home proposal at PolicyEpoch #\(r.policyEpoch ?? 0). Any edit invalidates this signature.",
                                   card: false)
                    } else if case .cloakRemote(let r) = target, r.kind == .secretsBrokerLease || r.kind == .secretTripwire {
                        calloutRow("key.horizontal.fill", color: .regentWarning,
                                   text: "Issues a time-bounded Secrets Broker handle without exposing raw credentials to the requesting agent or to this iPhone.",
                                   card: false)
                    } else if case .cloakRemote(let r) = target, r.kind == .arkhaiDeal {
                        calloutRow("briefcase.fill", color: .regentSuccess,
                                   text: "Co-signs only this single-use Arkhai deal obligation with your hardware \(RegentBiometricGate.hardwareLabel) key.",
                                   card: false)
                    } else if case .cloakRemote(let r) = target, r.kind == .taskmarketAction {
                        calloutRow("lock.shield.fill", color: .regentSuccess,
                                   text: "Hardware \(RegentBiometricGate.hardwareLabel) co-signs only this single-use Taskmarket operation. Wallet keys stay sealed inside Cloak Desktop’s OS vault.",
                                   card: false)
                    } else if !target.isCloak {
                        calloutRow("lock.shield.fill", color: .regentSuccess, text: "Approving signs in only this single session. Your Base Smart Account keys never leave your iPhone.", card: false)
                    }
                    if let errorMessage { calloutRow("exclamationmark.triangle.fill", color: .regentError, text: errorMessage, card: true) }
                    actionControls(canAct: canAct, expired: isExpired)
                }.padding(.horizontal, RegentSpacing.md).padding(.top, RegentSpacing.sm).padding(.bottom, RegentSpacing.bottomClearance)
            }.regentBackdrop(.plain)
            .navigationTitle(target.isCloak ? "Approve on Desktop" : "Approve Sign-In").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Close") { dismiss() }.disabled(isActionLocked)
                    RegentHelpButton(topic: .approval).disabled(isActionLocked)
                }
            }
        }
        .task(id: target.id) {
            while !Task.isCancelled {
                if target.isExpired(at: .now) {
                    isExpired = true
                    return
                }
                isExpired = false
                let remaining = max(1, target.remainingSeconds(at: .now))
                try? await Task.sleep(for: .seconds(min(remaining, 15)))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { isExpired = target.isExpired(at: .now) }
        }
        .interactiveDismissDisabled(isActionLocked)
        .overlay { RegentSettlementBurstView(active: approvalState == .approved) }
        .regentSheet(detents: target.isCloak ? [.large] : [.medium, .large])
    }

    @ViewBuilder
    private func headerSection(expired: Bool) -> some View {
        let tone: Color = slidePhase == .confirmed ? .regentSuccess : (denied || expired ? .regentError : chapter.key)
        switch target {
        case .qrSignIn(let c):
            let symbol = slidePhase == .confirmed ? "checkmark.shield.fill" : (denied ? "xmark.shield.fill" : (expired ? "clock.badge.exclamationmark" : c.target.systemSymbol))
            let title = slidePhase == .confirmed ? "Session Approved" : (denied ? "Sign-In Denied" : (expired ? "QR Code Expired" : c.target.displayTitle))
            let sub = slidePhase == .confirmed
                ? (approvedDevice.map { "\($0.name) is now signed in and linked to your Regents Account." } ?? "Your \(c.origin) session is now authorized.")
                : (denied ? "This sign-in request was rejected and invalidated."
                    : (expired ? "Refresh the QR code on \(c.origin) and scan again." : "Verify with \(RegentBiometricGate.hardwareLabel) on this iPhone to authorize \(c.origin)."))
            VStack(spacing: RegentSpacing.cardInset) {
                ZStack {
                    Circle().fill(Color.regentTintFill(tone)).frame(width: 72, height: 72)
                    Image(systemName: symbol).font(.regentDisplay(28, relativeTo: .title)).foregroundStyle(tone)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }.frame(height: 84)
                VStack(spacing: RegentSpacing.xxs) {
                    Text(title).font(.regentDisplay(22, relativeTo: .title2)).foregroundStyle(Color.regentChrome).multilineTextAlignment(.center)
                    Text(sub).font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                statusPill(expired: expired)
            }.frame(maxWidth: .infinity)
        case .cloakRemote(let r):
            let defaultTone: YukonTileTone = {
                if r.clearSignMetadata?.isUnlimitedApproval == true || r.kind == .secretTripwire { return .crimson }
                if r.kind.isPrivateMoneyRail { return .amethyst }
                if r.kind == .agentHomeProposal { return .cerulean }
                if r.kind == .secretsBrokerLease { return .steel }
                if r.kind == .taskmarketAction || r.kind == .arkhaiDeal { return .cobalt }
                return .ochre
            }()
            let mineralTone: YukonTileTone = slidePhase == .confirmed ? .forest : (denied || expired ? .crimson : defaultTone)
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                HStack(alignment: .top, spacing: RegentSpacing.sm) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text(r.kind.label).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineralMuted)
                        Text(r.title).font(.regentDisplay(19, relativeTo: .headline)).foregroundStyle(Color.yukonOnMineral).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: RegentSpacing.xs)
                    YukonTelemetryGraphic(motif: r.kind.isPrivateMoneyRail ? .radarRing : .signalBars([0.92, 0.70, 0.45]), size: CGSize(width: 30, height: 26))
                }
                Text(r.verifiedDisplayAmount).font(.regentNumeral(38, relativeTo: .largeTitle)).tracking(-0.8).monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral).lineLimit(1).minimumScaleFactor(0.5).accessibilityLabel("Amount \(r.verifiedDisplayAmount)")
                Text(r.summary).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)
                statusPill(expired: expired, onMineral: true)
            }.frame(maxWidth: .infinity, alignment: .leading).yukonMineralCard(mineralTone, padding: RegentSpacing.md)
        }
    }

    @ViewBuilder
    private func statusPill(expired: Bool, onMineral: Bool = false) -> some View {
        if slidePhase == .confirmed {
            pillBadge(label: "Verified with \(RegentBiometricGate.hardwareLabel)", tone: .regentSuccess, onMineral: onMineral)
        } else if denied {
            pillBadge(label: "Denied · Single-use invalidated", tone: .regentError, onMineral: onMineral)
        } else if expired {
            pillBadge(label: "Expired", tone: .regentError, onMineral: onMineral)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = target.remainingSeconds(at: context.date)
                let label = remaining <= 0 ? "Expired" : "Expires in \(remaining >= 60 ? "\(remaining / 60)m \(String(format: "%02d", remaining % 60))s" : "\(remaining)s")"
                let tone: Color = remaining <= 0 ? .regentError : (remaining <= 20 ? .regentWarning : chapter.key)
                pillBadge(label: label, tone: tone, onMineral: onMineral)
            }
        }
    }

    private func pillBadge(label: String, tone: Color, onMineral: Bool = false) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            Circle().fill(onMineral ? Color.yukonSpark : tone).frame(width: 6, height: 6)
            Text(label).font(.regentMono(12, relativeTo: .caption)).foregroundStyle(onMineral ? Color.yukonOnMineral : tone).monospacedDigit()
        }.padding(.horizontal, RegentSpacing.cardInset).padding(.vertical, RegentSpacing.xs)
            .background(onMineral ? Color.yukonMineralRule : Color.regentTintFill(tone), in: Capsule()).accessibilityElement(children: .combine)
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let v = s?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }

    private func aztecZkTlsCard(_ r: CloakRemoteApprovalRequest, meta: CloakApprovalAztecZkTlsMetadata) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(spacing: RegentSpacing.xs) {
                Text("Aztec · Revolut zkTLS").regentEyebrowStyle(13)
                Spacer(minLength: 0)
                Text(meta.parsedNetwork.label)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(r.safetyBlockReason != nil ? Color.regentError : Color.regentTextMuted)
            }
            calloutRow(
                "testtube.2",
                color: meta.isPreviewNetwork ? .regentWarning : .regentError,
                text: meta.isPreviewNetwork
                    ? "Preview network (\(meta.parsedNetwork.label)): proof verified locally before reaching Cloak Desktop. No live mainnet funds."
                    : "Blocked non-preview network. Mainnet zkTLS approvals are disabled.",
                card: false
            )
            ForEach(meta.warnings, id: \.self) { warn in
                calloutRow("exclamationmark.triangle.fill", color: .regentWarning, text: warn, card: false)
            }
            RegentHairlines {
                RegentFactRow("Fiat rail", value: meta.displayFiatRail)
                if let amt = nonEmpty(meta.fiatAmountDisplay) {
                    RegentFactRow("Revolut amount", value: amt, mono: true)
                }
                RegentFactRow("Proof scheme", value: meta.displayZkTlsScheme)
                if let notary = nonEmpty(meta.notaryLabel) {
                    RegentFactRow("Notary", value: notary)
                }
                if let recipient = nonEmpty(meta.aztecRecipientShort) {
                    RegentFactRow("Aztec recipient", value: recipient, mono: true)
                }
                RegentFactRow(label: "Proof SHA-256") {
                    RegentCopyButton(meta.proofCommitment, style: .labeled(meta.shortProofCommitment))
                }
                RegentFactRow(label: "Nullifier") {
                    RegentCopyButton(meta.nullifierHash, style: .labeled(meta.shortNullifierHash))
                }
                RegentFactRow("Network path", value: meta.torRouted ? "Isolated Tor circuit" : (meta.parsedNetwork == .sandbox ? "Sandbox loopback" : "Clearnet (blocked)"))
                RegentFactRow("Local proof check", value: meta.localProofVerified ? "Verified on-device" : "Unverified (blocked)")
            }
            RegentDivider(tone: .rule)
            Toggle(isOn: $clearSignRiskAcknowledged) {
                Text("I verified the Revolut amount and confirm this \(meta.parsedNetwork.label) shielded action")
                    .font(.regentMedium(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .regentAccentTint()
            .disabled(isActionLocked || approvalState != .ready)
        }
        .textSelection(.enabled)
        .regentCard(padding: RegentSpacing.md)
    }

    private func privateMoneyCard(_ r: CloakRemoteApprovalRequest) -> some View {
        let meta = r.privacyMetadata
        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xs) {
                Text("Private Money Proof").regentEyebrowStyle(13)
                Spacer(minLength: 0)
                if let badge = nonEmpty(meta?.protocolBadge) {
                    pillBadge(label: badge, tone: r.safetyBlockReason != nil ? .regentError : chapter.key)
                }
            }
            RegentHairlines {
                if let aspStatus = nonEmpty(meta?.aspStatus) {
                    RegentFactRow("ASP status", value: aspStatus.capitalized, mono: true)
                }
                if let root = meta?.shortASPRoot {
                    RegentFactRow("ASP root", value: root, mono: true)
                }
                if let commitment = meta?.shortProofCommitment {
                    RegentFactRow(r.kind == .zkapiCredential ? "Nullifier commitment" : "ZK proof digest", value: commitment, mono: true)
                }
                if let fee = nonEmpty(meta?.relayerFeeFormatted) {
                    RegentFactRow("Relayer fee", value: fee, mono: true)
                }
                if let pq = nonEmpty(meta?.pqScheme) {
                    RegentFactRow("PQ signature", value: pq, mono: true)
                }
                if let nonce = meta?.frameNonce {
                    RegentFactRow("Frame nonce", value: "#\(nonce)", mono: true)
                }
                if let tor = meta?.torRouted {
                    RegentFactRow("Network path", value: tor ? "Isolated Tor circuit" : "Clearnet (blocked)")
                }
                if let cap = nonEmpty(meta?.spendGuardrailCap) {
                    RegentFactRow("Spend guardrail", value: cap, mono: true)
                }
                if let model = nonEmpty(meta?.formalModelRef) {
                    RegentFactRow("TLA+ invariant", value: model, mono: true)
                }
            }
        }.regentCard(padding: RegentSpacing.md)
    }

    private func clearSignCard(_ r: CloakRemoteApprovalRequest, meta: CloakApprovalClearSignMetadata) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(spacing: RegentSpacing.xs) {
                Text("ERC-7730 Clear-Signing").regentEyebrowStyle(13)
                Spacer(minLength: 0)
                if let proto = nonEmpty(meta.protocolName) {
                    pillBadge(label: proto, tone: meta.requiresExplicitRiskAck ? .regentWarning : .regentSuccess)
                }
            }
            if let intent = nonEmpty(meta.intentLabel) {
                Text(intent)
                    .font(.regentSemiBold(15, relativeTo: .callout))
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if meta.isUnlimitedApproval {
                calloutRow("exclamationmark.octagon.fill", color: .regentError, text: "Unlimited token approval requested. Review spender and allowance before signing.", card: false)
            }
            if meta.isUpgradeableProxy {
                calloutRow("exclamationmark.triangle.fill", color: .regentWarning, text: "Target contract is an upgradeable proxy.", card: false)
            }
            ForEach(meta.warnings, id: \.self) { warn in
                calloutRow("exclamationmark.triangle.fill", color: .regentWarning, text: warn, card: false)
            }
            RegentHairlines {
                if let addr = nonEmpty(meta.contractAddress) {
                    RegentFactRow("Contract", value: EVMAddress(addr)?.shortDisplay ?? addr, mono: true)
                }
                if let cid = meta.chainId {
                    RegentFactRow("Chain ID", value: "\(cid)", mono: true)
                }
                ForEach(meta.fields) { field in
                    RegentFactRow(field.label, value: field.value, mono: true)
                }
                if let cap = nonEmpty(meta.zodiacDailyCapSummary) {
                    RegentFactRow("Zodiac daily cap", value: cap, mono: true)
                }
                if let guardHash = nonEmpty(meta.clearSignGuardHash) {
                    RegentFactRow("Clear-sign guard", value: shortHash(guardHash), mono: true)
                }
            }
            if meta.requiresExplicitRiskAck {
                RegentDivider(tone: .rule)
                Toggle(isOn: $clearSignRiskAcknowledged) {
                    Text("I reviewed the warnings and decoded parameters above")
                        .font(.regentMedium(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentChrome)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .regentAccentTint()
                .disabled(isActionLocked || approvalState != .ready)
            }
        }.regentCard(padding: RegentSpacing.md)
    }

    private func agentHomeProposalCard(_ r: CloakRemoteApprovalRequest, meta: CloakApprovalAgentHomeMetadata) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xs) {
                Text("Personal Agent Home").regentEyebrowStyle(13)
                Spacer(minLength: 0)
                if let epoch = r.policyEpoch {
                    pillBadge(label: "Epoch #\(epoch)", tone: chapter.key)
                }
            }
            RegentHairlines {
                if let pack = nonEmpty(meta.packName) { RegentFactRow("Context Pack", value: pack) }
                if let from = nonEmpty(meta.proposingAgent) { RegentFactRow("Proposing agent", value: from) }
                if let to = nonEmpty(meta.targetAgent) { RegentFactRow("Target agent", value: to) }
                if let count = meta.fileCount { RegentFactRow("Files touched", value: count == 1 ? "1 file" : "\(count) files", mono: true) }
                if let hash = nonEmpty(meta.proposalHash) { RegentFactRow("Proposal SHA-256", value: shortHash(hash), mono: true) }
            }
            if let excerpt = nonEmpty(meta.excerpt) {
                Text(excerpt)
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .padding(RegentSpacing.cardInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.regentSurfaceMuted, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .regentCard(padding: RegentSpacing.md)
    }

    private func secretsBrokerCard(_ r: CloakRemoteApprovalRequest, meta: CloakApprovalSecretsBrokerMetadata) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xs) {
                Text("Secrets & SSH Broker JIT").regentEyebrowStyle(13)
                Spacer(minLength: 0)
                pillBadge(label: meta.operationLabel, tone: chapter.key)
            }
            RegentHairlines {
                RegentFactRow("Handle", value: meta.handleName, mono: true)
                if let agent = nonEmpty(meta.requestingAgent) { RegentFactRow("Agent", value: agent) }
                if let host = nonEmpty(meta.hostOrRepo) { RegentFactRow("Host / Repo", value: host, mono: true) }
                if let cmd = nonEmpty(meta.commandSummary) { RegentFactRow("Command", value: cmd, mono: true) }
                if let fp = nonEmpty(meta.sshKeyFingerprint) { RegentFactRow("SSH key", value: shortHash(fp), mono: true) }
                if let ttl = meta.ttlSeconds, ttl > 0 {
                    let mins = max(1, (ttl + 59) / 60)
                    RegentFactRow("Lease TTL", value: mins == 1 ? "1 min" : "\(mins) mins", mono: true)
                }
            }
        }
        .textSelection(.enabled)
        .regentCard(padding: RegentSpacing.md)
    }

    private func tripwireCard(_ r: CloakRemoteApprovalRequest, meta: CloakApprovalTripwireMetadata) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(spacing: RegentSpacing.xs) {
                Text("Privacy Shield Tripwire").regentEyebrowStyle(13)
                Spacer(minLength: 0)
                pillBadge(label: meta.secretKind, tone: .regentError)
            }
            calloutRow("exclamationmark.octagon.fill", color: .regentError, text: "Cloak intercepted a suspected secret before it left your desktop. Reject to keep it blocked, or explicitly confirm to allow once.", card: false)
            RegentHairlines {
                RegentFactRow("Source app", value: meta.sourceApp)
                if let endpoint = nonEmpty(meta.targetEndpoint) { RegentFactRow("Target", value: endpoint, mono: true) }
                if let preview = nonEmpty(meta.redactedPreview) { RegentFactRow("Redacted match", value: preview, mono: true) }
                if let rule = nonEmpty(meta.ruleId) { RegentFactRow("Rule", value: rule, mono: true) }
            }
            RegentDivider(tone: .rule)
            Toggle(isOn: $clearSignRiskAcknowledged) {
                Text("I understand this overrides Privacy Shield for this single request")
                    .font(.regentMedium(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .regentAccentTint()
            .disabled(isActionLocked || approvalState != .ready)
        }
        .textSelection(.enabled)
        .regentCard(padding: RegentSpacing.md)
    }

    private var tripwireFallbackAckCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            calloutRow("exclamationmark.octagon.fill", color: .regentError, text: "Privacy Shield flagged this request as containing sensitive material. Reject to block, or explicitly confirm below to allow once.", card: false)
            Toggle(isOn: $clearSignRiskAcknowledged) {
                Text("I understand this overrides Privacy Shield for this single request")
                    .font(.regentMedium(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .regentAccentTint()
            .disabled(isActionLocked || approvalState != .ready)
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private func shortHash(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 18 else { return trimmed }
        return "\(trimmed.prefix(12))…\(trimmed.suffix(6))"
    }

    private func detailsCard(expired: Bool) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            if target.isCloak { Text("Action details").regentEyebrowStyle(13) }
            RegentHairlines {
                switch target {
                case .qrSignIn(let c):
                    if let h = wallet.accountSummary?.formattedHandle, !h.isEmpty { RegentFactRow("Regents Account", value: h) }
                    RegentFactRow("Origin", value: c.origin)
                    RegentFactRow("Device", value: c.deviceName ?? "Unrecognized browser")
                    if let loc = c.locationHint, !loc.isEmpty { RegentFactRow("Location", value: loc) }
                    RegentFactRow("Challenge", value: c.challengeId.count > 16 ? "\(c.challengeId.prefix(8))…\(c.challengeId.suffix(6))" : c.challengeId, mono: true)
                case .cloakRemote(let r):
                    RegentFactRow("Requested by", value: r.deviceName)
                    RegentFactRow("Source rail", value: r.sourceRail.capitalized)
                    if let dRail = r.destinationRail { RegentFactRow("Destination rail", value: dRail.capitalized) }
                    if let dest = r.destinationShortDisplay { RegentFactRow("Destination", value: dest, mono: true) }
                    RegentFactRow("Policy reason", value: r.reason)
                    if r.schemaVersion == 3 {
                        RegentFactRow("Cryptographic binding", value: "RFC 8785 JCS v3", mono: true)
                    }
                    if let stage = r.stage {
                        RegentFactRow("Stage", value: stage.rawValue, mono: true)
                    }
                    if let epoch = r.policyEpoch, epoch > 0 {
                        RegentFactRow("PolicyEpoch", value: "#\(epoch)", mono: true)
                    }
                    if let digest = nonEmpty(r.artifactOrArgsSha256) {
                        HStack {
                            RegentFactRow("Artifact SHA-256", value: shortHash(digest), mono: true)
                            RegentCopyButton(digest, style: .icon)
                                .accessibilityLabel("Copy artifact SHA-256 digest")
                        }
                    }
                    if let posture = nonEmpty(r.postureHash) {
                        RegentFactRow("Posture hash", value: shortHash(posture), mono: true)
                    }
                    if let expiry = r.expiresAtDate { RegentFactRow("Expires", value: expired ? "Expired" : expiry.formatted(date: .omitted, time: .shortened), mono: true) }
                }
            }
        }
        .textSelection(.enabled)
        .regentCard(padding: RegentSpacing.md)
    }

    @ViewBuilder
    private func calloutRow(_ symbol: String, color: Color, text: String, card: Bool) -> some View {
        let row = HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: symbol).font(.regentIconMedium).foregroundStyle(color)
            Text(text).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(card ? color : Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if card { row.regentCard(padding: RegentSpacing.cardInset) } else { row.padding(.horizontal, RegentSpacing.xxs) }
    }

    private func actionControls(canAct: Bool, expired: Bool) -> some View {
        VStack(spacing: RegentSpacing.cardInset) {
            if approvalState == .approved || approvalState == .denied || expired {
                if target.isCloak && expired && approvalState == .ready {
                    calloutRow("clock.badge.exclamationmark", color: .regentWarning,
                               text: "This approval request has expired. Re-initiate the action from Cloak Desktop if you still want to proceed.", card: true)
                }
                if !isDismissingAfterConfirm {
                    Button("Done") { dismiss() }.buttonStyle(RegentPrimaryButtonStyle())
                }
            } else {
                RegentSlideToSignControl(label: target.isCloak ? "Slide to approve" : "Slide to Sign In",
                                         biometricEnabled: true,
                                         isDisabled: !canAct, phase: slidePhase) { Task { await perform(approve: true) } }
                if target.isCloak {
                    RegentHoldToConfirmButton(title: "Hold to Reject on Desktop", holdingTitle: "Keep Holding to Reject…", symbol: "xmark.circle",
                                              isWorking: isDenying, isDisabled: expired || !cloak.isPairedAndConfirmed || isAztecLocalOnlyBlocked) { Task { await perform(approve: false) } }
                } else {
                    Button { Task { await perform(approve: false) } } label: {
                        HStack(spacing: RegentSpacing.xs) { if isDenying { ProgressView().controlSize(.small).tint(Color.regentChrome) }; Text(isDenying ? "Denying…" : "Deny Sign-In") }
                    }.buttonStyle(RegentSecondaryButtonStyle()).disabled(!canAct)
                }
            }
        }
    }

    private func perform(approve: Bool) async {
        guard target.isCloak || (approvalState == .ready && !isActionLocked) else { return }
        if target.isExpired(at: .now) {
            isExpired = true
            errorMessage = "This approval request has expired."
            RegentHapticEngine.shared.playCancelSnapBack()
            return
        }
        errorMessage = nil
        if approve { signing += 1 } else { isDenying = true }
        defer { if approve { signing -= 1 } else { isDenying = false } }
        do {
            switch (target, approve) {
            case (.qrSignIn(let c), true):
                let verified = try await RegentBiometricGate.authorize(reason: "Approve Regents sign-in for \(c.origin)", required: true)
                if target.isExpired(at: .now) {
                    isExpired = true
                    errorMessage = "This QR sign-in expired while verifying. Refresh the QR code and scan again."
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                approvedDevice = try await wallet.approveQRSignIn(challenge: c, biometricVerified: verified)?.linkedDevice
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { approvalState = .approved }
                RegentHapticEngine.shared.playTransactionConfirmed(); onResolved?()
            case (.qrSignIn(let c), false):
                try await wallet.denyQRSignIn(challenge: c)
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { approvalState = .denied }
                RegentHapticEngine.shared.playPrivacyToggle(); onResolved?()
            case (.cloakRemote(let r), true):
                guard cloak.isPairedAndConfirmed else {
                    errorMessage = "Cloak Desktop is no longer paired."
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                if let block = cloakSafetyBlock {
                    errorMessage = block
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                let deviceName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let prevalidatedV3Binding: CloakApprovalBindingV3? = if r.schemaVersion == 3 {
                    try r.validatedApprovalBindingV3(approvingDeviceId: deviceName, requireSafetyClear: true)
                } else {
                    nil
                }
                let verified = try await RegentBiometricGate.authorize(reason: "Approve \(r.verifiedDisplayAmount) (\(r.kind.label)) on \(r.deviceName)", required: true)
                if target.isExpired(at: .now) {
                    isExpired = true
                    errorMessage = "This desktop approval expired while verifying. Re-initiate it from Cloak Desktop."
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                if r.kind.isAztecZkTlsAction,
                   !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: preferences.allowedConnections) {
                    errorMessage = CloakAztecHandoffPolicy.localOnlyBlockedMessage
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                let decisionReq = try buildCloakDecisionRequest(
                    for: r,
                    decision: .approved,
                    biometricVerified: verified,
                    note: nil,
                    deviceName: deviceName,
                    validatedV3Binding: prevalidatedV3Binding
                )
                _ = try await cloak.transport.submitApprovalDecision(id: r.id, decision: decisionReq, kind: r.kind)
                isDismissingAfterConfirm = true
                approvalState = .approved
                RegentHapticEngine.shared.playTransactionConfirmed()
                onResolved?()
                try? await Task.sleep(for: .milliseconds(650))
                isDismissingAfterConfirm = false
                dismiss()
            case (.cloakRemote(let r), false):
                if r.kind.isAztecZkTlsAction,
                   !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: preferences.allowedConnections) {
                    errorMessage = CloakAztecHandoffPolicy.localOnlyBlockedMessage
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                let deviceName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let prevalidatedV3Binding: CloakApprovalBindingV3? = if r.schemaVersion == 3 {
                    try r.validatedApprovalBindingV3(approvingDeviceId: deviceName, requireSafetyClear: false)
                } else {
                    nil
                }
                let decisionReq = try buildCloakDecisionRequest(
                    for: r,
                    decision: .rejected,
                    biometricVerified: false,
                    note: "Rejected from iPhone",
                    deviceName: deviceName,
                    validatedV3Binding: prevalidatedV3Binding
                )
                _ = try await cloak.transport.submitApprovalDecision(id: r.id, decision: decisionReq, kind: r.kind)
                approvalState = .denied
                RegentHapticEngine.shared.playPrivacyToggle()
                onResolved?()
                dismiss()
            }
        } catch {
            if approve { RegentHapticEngine.shared.playCancelSnapBack() }
            if target.isExpired(at: .now) { isExpired = true }
            let desc = error.localizedDescription
            if desc.localizedCaseInsensitiveContains("already")
                || desc.localizedCaseInsensitiveContains("expired")
                || desc.localizedCaseInsensitiveContains("not found")
                || desc.localizedCaseInsensitiveContains("policy_epoch_drift")
                || desc.localizedCaseInsensitiveContains("policyepoch")
                || desc.localizedCaseInsensitiveContains("security posture changed")
                || desc.contains("409")
                || desc.contains("410")
            {
                onResolved?()
            }
            errorMessage = desc
        }
    }

    private func buildCloakDecisionRequest(
        for r: CloakRemoteApprovalRequest,
        decision: CloakRemoteApprovalDecision,
        biometricVerified: Bool,
        note: String?,
        deviceName: String,
        validatedV3Binding: CloakApprovalBindingV3?
    ) throws -> CloakRemoteApprovalDecisionRequest {
        if r.schemaVersion == 3 {
            let binding = try validatedV3Binding ?? r.validatedApprovalBindingV3(
                approvingDeviceId: deviceName,
                requireSafetyClear: decision == .approved
            )
            let sig = try CloakCompanionKeychain.signApprovalDecisionV3(binding: binding, decision: decision)
            return try CloakRemoteApprovalDecisionRequest(
                decision: decision,
                challengeNonce: binding.challengeNonce,
                biometricVerified: biometricVerified,
                decidedByDevice: binding.approvingDeviceId,
                signature: sig,
                note: note,
                signaturePayloadVersion: 3,
                approvingDeviceId: binding.approvingDeviceId,
                expectedPolicyEpoch: binding.policyEpoch
            )
        }
        let sig = try CloakCompanionKeychain.signApprovalDecision(
            approvalID: r.id,
            challengeNonce: r.challengeNonce,
            decision: decision
        )
        return try CloakRemoteApprovalDecisionRequest(
            decision: decision,
            challengeNonce: r.challengeNonce,
            biometricVerified: biometricVerified,
            decidedByDevice: deviceName,
            signature: sig,
            note: note
        )
    }
}
