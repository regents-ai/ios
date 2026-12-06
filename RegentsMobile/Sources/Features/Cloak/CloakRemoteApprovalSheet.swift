import RegentsCore
import SwiftUI
import UIKit

/// Face ID Slide-to-Sign co-signing sheet for sensitive Cloak on Mac local wallet actions
/// (large Arc cross-rail bridge, Shielded withdrawal, spend-cap override, or wallet transfer).
struct CloakRemoteApprovalSheet: View {
    let request: CloakRemoteApprovalRequest
    @Bindable var transport: CloakCompanionTransport
    let onDecided: ((CloakRemoteApprovalDecisionResponse) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var slidePhase: RegentSlideToSignControl.Phase = .ready
    @State private var isRejecting = false
    @State private var errorMessage: String?

    init(
        request: CloakRemoteApprovalRequest,
        transport: CloakCompanionTransport,
        onDecided: ((CloakRemoteApprovalDecisionResponse) -> Void)? = nil
    ) {
        self.request = request
        self.transport = transport
        self.onDecided = onDecided
    }

    private var isExpired: Bool {
        request.isExpired()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.section) {
                    headerCard
                    detailsCard
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                            .regentCard(padding: RegentSpacing.cardInset)
                    }
                    decisionControls
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.vertical, RegentSpacing.md)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Approve on Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(slidePhase == .signing || isRejecting)
                }
            }
        }
        .interactiveDismissDisabled(slidePhase == .signing || isRejecting)
        .overlay { RegentSettlementBurstView(active: slidePhase == .confirmed) }
        .regentSheet(detents: [.large])
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: request.kind.systemSymbol)
                    .font(.regentIconLarge)
                    .foregroundStyle(isExpired ? Color.regentWarning : chapter.key)
                    .frame(width: 44, height: 44)
                    .background(
                        Color.regentTintFill(isExpired ? Color.regentWarning : chapter.key),
                        in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(request.kind.label)
                        .font(.regentMono(12, relativeTo: .caption))
                        .foregroundStyle(isExpired ? Color.regentWarning : chapter.key)
                    Text(request.title)
                        .font(.regentDisplay(18, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Text(request.formattedAmount)
                .font(.regentNumeral(44, relativeTo: .largeTitle))
                .monospacedDigit()
                .foregroundStyle(.regentAccent)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Amount \(request.formattedAmount)")

            Text(request.summary)
                .font(.regentBody(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentProse)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard()
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Action details")
                .regentEyebrowStyle(13)

            RegentHairlines {
                RegentFactRow("Requested by", value: request.deviceName)
                RegentFactRow("Source rail", value: request.sourceRail.capitalized)
                if let destRail = request.destinationRail {
                    RegentFactRow("Destination rail", value: destRail.capitalized)
                }
                if let destAddress = request.destinationShortDisplay {
                    RegentFactRow("Destination", value: destAddress, mono: true)
                }
                RegentFactRow("Policy reason", value: request.reason)
                if let expiry = request.expiresAtDate {
                    RegentFactRow(
                        "Expires",
                        value: isExpired ? "Expired" : expiry.formatted(date: .omitted, time: .shortened),
                        mono: true
                    )
                }
            }
        }
        .regentCard()
    }

    private var decisionControls: some View {
        VStack(spacing: RegentSpacing.sm) {
            if isExpired {
                Text("This approval request has expired. Re-initiate the action from Cloak on your Mac if you still want to proceed.")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .regentCard(padding: RegentSpacing.cardInset)
            }

            RegentSlideToSignControl(
                label: "Slide with \(RegentBiometricGate.hardwareLabel) to approve",
                biometricEnabled: true,
                isDisabled: isExpired || isRejecting || !transport.isPairedAndConfirmed,
                phase: slidePhase
            ) {
                Task { await approveWithBiometrics() }
            }

            Button(role: .destructive) {
                Task { await rejectAction() }
            } label: {
                HStack(spacing: RegentSpacing.xs) {
                    if isRejecting {
                        ProgressView().tint(Color.regentError)
                    } else {
                        Image(systemName: "xmark.circle")
                            .font(.regentIconMedium)
                    }
                    Text("Reject on Mac")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                }
                .foregroundStyle(Color.regentError)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.regentSurface, in: Capsule())
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .disabled(slidePhase != .ready || isRejecting || isExpired)
        }
    }

    private func approveWithBiometrics() async {
        errorMessage = nil
        slidePhase = .signing
        do {
            try await RegentBiometricGate.authorize(
                reason: "Approve \(request.formattedAmount) (\(request.kind.label)) on \(request.deviceName)",
                required: true
            )
            let payload = try CloakRemoteApprovalDecisionRequest(
                decision: .approved,
                challengeNonce: request.challengeNonce,
                biometricVerified: true,
                decidedByDevice: UIDevice.current.name
            )
            let response = try await transport.submitApprovalDecision(id: request.id, decision: payload)
            slidePhase = .confirmed
            onDecided?(response)
            try? await Task.sleep(for: .milliseconds(650))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            slidePhase = .ready
        }
    }

    private func rejectAction() async {
        errorMessage = nil
        isRejecting = true
        defer { isRejecting = false }
        do {
            let payload = try CloakRemoteApprovalDecisionRequest(
                decision: .rejected,
                challengeNonce: request.challengeNonce,
                biometricVerified: false,
                decidedByDevice: UIDevice.current.name,
                note: "Rejected from iPhone"
            )
            let response = try await transport.submitApprovalDecision(id: request.id, decision: payload)
            RegentHapticEngine.shared.playPrivacyToggle()
            onDecided?(response)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
