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
        case signing
        case denying
        case approved
        case denied
    }

    @State private var approvalState: ApprovalState = .ready
    @State private var isDismissingAfterConfirm = false
    @State private var approvedDevice: RegentsPairedDevice?
    @State private var errorMessage: String?
    @State private var isExpired = false

    private var slidePhase: RegentSlideToSignControl.Phase {
        switch approvalState {
        case .signing: .signing
        case .approved: .confirmed
        case .ready, .denying, .denied: .ready
        }
    }

    private var isDenying: Bool { approvalState == .denying }
    private var denied: Bool { approvalState == .denied }
    private var isActionLocked: Bool { approvalState == .signing || approvalState == .denying || isDismissingAfterConfirm }

    private var cloakSafetyBlock: String? {
        if case .cloakRemote(let r) = target { return r.safetyBlockReason }
        return nil
    }

    private var canAct: Bool {
        switch target {
        case .qrSignIn(let c): !isExpired && c.status == .pending && approvalState == .ready
        case .cloakRemote(let r): !isExpired && r.safetyBlockReason == nil && cloak.isPairedAndConfirmed && approvalState == .ready
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.section) {
                    headerSection(expired: isExpired)
                    if case .cloakRemote(let r) = target, r.kind.isPrivateMoneyRail || r.privacyMetadata != nil {
                        privateMoneyCard(r)
                    }
                    detailsCard(expired: isExpired)
                    if let block = cloakSafetyBlock {
                        calloutRow("hand.raised.shield.fill", color: .regentError, text: block, card: true)
                    } else if case .cloakRemote(let r) = target, r.kind.isPrivateMoneyRail {
                        calloutRow("lock.shield.fill", color: .regentSuccess,
                                   text: "Hardware \(RegentBiometricGate.hardwareLabel) co-signs only this single-use private-money intent. Shielded notes and spending keys never leave Cloak Desktop.",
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
            let defaultTone: YukonTileTone = r.kind.isPrivateMoneyRail ? .amethyst : (r.kind == .taskmarketAction ? .cobalt : .ochre)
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
                Text(r.formattedAmount).font(.regentNumeral(38, relativeTo: .largeTitle)).tracking(-0.8).monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral).lineLimit(1).minimumScaleFactor(0.5).accessibilityLabel("Amount \(r.formattedAmount)")
                Text(r.summary).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Color.yukonMineralRule).frame(height: 1)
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
            .background(onMineral ? Color.white.opacity(0.18) : Color.regentTintFill(tone), in: Capsule()).accessibilityElement(children: .combine)
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let v = s?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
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
                    if let expiry = r.expiresAtDate { RegentFactRow("Expires", value: expired ? "Expired" : expiry.formatted(date: .omitted, time: .shortened), mono: true) }
                }
            }
        }.regentCard(padding: RegentSpacing.md)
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
                                         biometricEnabled: target.isCloak || preferences.requireBiometricForSigning,
                                         isDisabled: !canAct || isActionLocked, phase: slidePhase) { Task { await perform(approve: true) } }
                if target.isCloak {
                    RegentHoldToConfirmButton(title: "Hold to Reject on Desktop", holdingTitle: "Keep Holding to Reject…", symbol: "xmark.circle",
                                              isWorking: isDenying, isDisabled: approvalState != .ready || expired || !cloak.isPairedAndConfirmed) { Task { await perform(approve: false) } }
                } else {
                    Button { Task { await perform(approve: false) } } label: {
                        HStack(spacing: RegentSpacing.xs) { if isDenying { ProgressView().controlSize(.small).tint(Color.regentChrome) }; Text(isDenying ? "Denying…" : "Deny Sign-In") }
                    }.buttonStyle(RegentSecondaryButtonStyle()).disabled(!canAct || isActionLocked)
                }
            }
        }
    }

    private func perform(approve: Bool) async {
        guard approvalState == .ready else { return }
        if target.isExpired(at: .now) {
            isExpired = true
            errorMessage = "This approval request has expired."
            RegentHapticEngine.shared.playCancelSnapBack()
            return
        }
        errorMessage = nil
        approvalState = approve ? .signing : .denying
        do {
            switch (target, approve) {
            case (.qrSignIn(let c), true):
                let verified = try await RegentBiometricGate.authorize(reason: "Approve Regents sign-in for \(c.origin)", required: preferences.requireBiometricForSigning)
                if target.isExpired(at: .now) {
                    isExpired = true
                    approvalState = .ready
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
                    approvalState = .ready
                    errorMessage = "Cloak Desktop is no longer paired."
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                let verified = try await RegentBiometricGate.authorize(reason: "Approve \(r.formattedAmount) (\(r.kind.label)) on \(r.deviceName)", required: true)
                if target.isExpired(at: .now) {
                    isExpired = true
                    approvalState = .ready
                    errorMessage = "This desktop approval expired while verifying. Re-initiate it from Cloak Desktop."
                    RegentHapticEngine.shared.playCancelSnapBack()
                    return
                }
                let signature = try CloakCompanionKeychain.signApprovalDecision(approvalID: r.id, challengeNonce: r.challengeNonce, decision: .approved)
                _ = try await cloak.transport.submitApprovalDecision(
                    id: r.id,
                    decision: try CloakRemoteApprovalDecisionRequest(
                        decision: .approved, challengeNonce: r.challengeNonce, biometricVerified: verified,
                        decidedByDevice: UIDevice.current.name, signature: signature
                    )
                )
                isDismissingAfterConfirm = true
                approvalState = .approved
                RegentHapticEngine.shared.playTransactionConfirmed()
                onResolved?()
                try? await Task.sleep(for: .milliseconds(650))
                isDismissingAfterConfirm = false
                dismiss()
            case (.cloakRemote(let r), false):
                let signature = try? CloakCompanionKeychain.signApprovalDecision(approvalID: r.id, challengeNonce: r.challengeNonce, decision: .rejected)
                _ = try await cloak.transport.submitApprovalDecision(
                    id: r.id,
                    decision: try CloakRemoteApprovalDecisionRequest(
                        decision: .rejected, challengeNonce: r.challengeNonce, biometricVerified: false,
                        decidedByDevice: UIDevice.current.name, signature: signature, note: "Rejected from iPhone"
                    )
                )
                approvalState = .denied
                RegentHapticEngine.shared.playPrivacyToggle()
                onResolved?()
                dismiss()
            }
        } catch {
            approvalState = .ready
            isDismissingAfterConfirm = false
            if approve { RegentHapticEngine.shared.playCancelSnapBack() }
            if target.isExpired(at: .now) { isExpired = true }
            let desc = error.localizedDescription
            if desc.localizedCaseInsensitiveContains("already") || desc.localizedCaseInsensitiveContains("expired") || desc.localizedCaseInsensitiveContains("not found") || desc.contains("409") || desc.contains("410") {
                onResolved?()
            }
            errorMessage = desc
        }
    }
}
