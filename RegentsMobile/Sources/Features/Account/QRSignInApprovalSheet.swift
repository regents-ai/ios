import RegentsCore
import SwiftUI

// MARK: - Face ID Slide-to-Sign QR Web / Cloak Mac Sign-In Approval Sheet

/// Hardware-passkey / Face ID confirmation sheet shown after scanning a
/// regents.sh web sign-in or Cloak on Mac device-link QR challenge.
struct QRSignInApprovalSheet: View {
    let challenge: RegentQRSignInChallenge
    let accountHandle: String?
    var requireBiometrics: Bool = true
    let onApprove: (_ biometricVerified: Bool) async throws -> QRAuthApproveResponse?
    let onDeny: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var isDenying = false
    @State private var denied = false
    @State private var approvedDevice: RegentsPairedDevice?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = context.date
                let expired = challenge.isExpired(at: now)
                let remaining = challenge.remainingSeconds(at: now)
                let canAct = challenge.canRespond(at: now) && !denied && slidePhase != .confirmed

                ScrollView {
                    VStack(spacing: RegentSpacing.section) {
                        headerHero(expired: expired, remainingSeconds: remaining)
                        challengeFactsCard
                        securityNotice

                        if let errorMessage {
                            errorCallout(errorMessage)
                        }

                        actionControls(canAct: canAct, expired: expired)
                    }
                    .padding(.horizontal, RegentSpacing.md)
                    .padding(.top, RegentSpacing.sm)
                    .padding(.bottom, RegentSpacing.bottomClearance)
                }
                .regentBackdrop(.plain)
            }
            .navigationTitle("Approve Sign-In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(slidePhase == .signing || isDenying)
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
    }

    private func headerHero(expired: Bool, remainingSeconds: Int) -> some View {
        VStack(spacing: RegentSpacing.cardInset) {
            ZStack {
                RegentSettlementBurstView(active: slidePhase == .confirmed)
                    .frame(width: 140, height: 140)

                Circle()
                    .fill(Color.regentTintFill(heroTone(expired: expired)))
                    .frame(width: 72, height: 72)

                Image(systemName: heroSymbol(expired: expired))
                    .font(.regentDisplay(28, relativeTo: .title))
                    .foregroundStyle(heroTone(expired: expired))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .frame(height: 84)

            VStack(spacing: RegentSpacing.xxs) {
                Text(headerTitle(expired: expired))
                    .font(.regentDisplay(22, relativeTo: .title2))
                    .foregroundStyle(Color.regentChrome)
                    .multilineTextAlignment(.center)
                Text(headerSubtitle(expired: expired))
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentTextMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            statusPill(expired: expired, remainingSeconds: remainingSeconds)
        }
        .frame(maxWidth: .infinity)
    }

    private func heroTone(expired: Bool) -> Color {
        if slidePhase == .confirmed { return Color.regentSuccess }
        if denied || expired { return Color.regentError }
        return chapter.key
    }

    private func heroSymbol(expired: Bool) -> String {
        if slidePhase == .confirmed { return "checkmark.shield.fill" }
        if denied { return "xmark.shield.fill" }
        if expired { return "clock.badge.exclamationmark" }
        return challenge.target.systemSymbol
    }

    private func headerTitle(expired: Bool) -> String {
        if slidePhase == .confirmed { return "Session Approved" }
        if denied { return "Sign-In Denied" }
        if expired { return "QR Code Expired" }
        return challenge.target.displayTitle
    }

    private func headerSubtitle(expired: Bool) -> String {
        if slidePhase == .confirmed {
            if let device = approvedDevice {
                return "\(device.name) is now signed in and linked to your Regents Account."
            }
            return "Your \(challenge.origin) session is now authorized."
        }
        if denied {
            return "This sign-in request was rejected and invalidated."
        }
        if expired {
            return "Refresh the QR code on \(challenge.origin) and scan again."
        }
        return "Verify with \(RegentBiometricGate.hardwareLabel) on this iPhone to authorize \(challenge.origin)."
    }

    private func statusPill(expired: Bool, remainingSeconds: Int) -> some View {
        let label: String
        let tone: Color
        if slidePhase == .confirmed {
            label = "Verified with \(RegentBiometricGate.hardwareLabel)"
            tone = Color.regentSuccess
        } else if denied {
            label = "Denied · Single-use invalidated"
            tone = Color.regentError
        } else if expired {
            label = "Expired"
            tone = Color.regentError
        } else {
            let mins = remainingSeconds / 60
            let secs = remainingSeconds % 60
            let countdown = mins > 0 ? String(format: "%dm %02ds", mins, secs) : "\(secs)s"
            label = "Expires in \(countdown)"
            tone = remainingSeconds <= 20 ? Color.regentWarning : chapter.key
        }

        return HStack(spacing: RegentSpacing.xs) {
            Circle()
                .fill(tone)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.regentMono(12, relativeTo: .caption))
                .foregroundStyle(tone)
                .monospacedDigit()
        }
        .padding(.horizontal, RegentSpacing.cardInset)
        .padding(.vertical, RegentSpacing.xs)
        .background(Color.regentTintFill(tone), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var challengeFactsCard: some View {
        RegentHairlines {
            if let accountHandle, !accountHandle.isEmpty {
                RegentFactRow("Regents Account", value: accountHandle)
            }
            RegentFactRow("Origin", value: challenge.origin)
            RegentFactRow("Device", value: challenge.deviceName ?? "Unrecognized browser")
            if let location = challenge.locationHint, !location.isEmpty {
                RegentFactRow("Location", value: location)
            }
            RegentFactRow("Challenge", value: shortChallengeID, mono: true)
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private var shortChallengeID: String {
        let raw = challenge.challengeId
        guard raw.count > 16 else { return raw }
        return "\(raw.prefix(8))…\(raw.suffix(6))"
    }

    private var securityNotice: some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: "lock.shield.fill")
                .font(.regentIconMedium)
                .foregroundStyle(Color.regentSuccess)
            Text("Approving signs in only this single session. Your Base Smart Account keys never leave your iPhone.")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, RegentSpacing.xxs)
    }

    private func errorCallout(_ message: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.compact) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.regentIconSmallBold)
                .foregroundStyle(Color.regentError)
            Text(message)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentError)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.cardInset)
    }

    @ViewBuilder
    private func actionControls(canAct: Bool, expired: Bool) -> some View {
        VStack(spacing: RegentSpacing.cardInset) {
            if slidePhase == .confirmed || denied || expired {
                Button("Done") { dismiss() }
                    .buttonStyle(RegentPrimaryButtonStyle())
            } else {
                RegentSlideToSignControl(
                    label: "Slide to Sign In",
                    biometricEnabled: requireBiometrics,
                    isDisabled: !canAct || isDenying,
                    phase: slidePhase
                ) {
                    Task { await performApprove() }
                }

                Button {
                    Task { await performDeny() }
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if isDenying {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Color.regentChrome)
                        }
                        Text(isDenying ? "Denying…" : "Deny Sign-In")
                    }
                }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(!canAct || slidePhase == .signing || isDenying)
            }
        }
    }

    @MainActor
    private func performApprove() async {
        errorMessage = nil
        slidePhase = .signing

        do {
            try await RegentBiometricGate.authorize(
                reason: "Approve Regents sign-in for \(challenge.origin)",
                required: requireBiometrics
            )
            let response = try await onApprove(true)
            approvedDevice = response?.linkedDevice
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                slidePhase = .confirmed
            }
            RegentHapticEngine.shared.playTransactionConfirmed()
        } catch {
            slidePhase = .ready
            errorMessage = error.localizedDescription
            RegentHapticEngine.shared.playCancelSnapBack()
        }
    }

    @MainActor
    private func performDeny() async {
        errorMessage = nil
        isDenying = true
        defer { isDenying = false }

        do {
            try await onDeny()
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                denied = true
            }
            RegentHapticEngine.shared.playPrivacyToggle()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
