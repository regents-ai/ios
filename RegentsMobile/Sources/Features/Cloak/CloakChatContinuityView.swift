import RegentsCore
import SwiftUI

/// Compact 1-tap "Continue on Mac / Pull from Mac" continuity strip for Chat.
/// Works seamlessly over zero-config LAN Bonjour or private Tailscale failover.
struct CloakChatContinuityBar: View {
    @Bindable var model: AppModel
    @Bindable var transport: CloakCompanionTransport

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isBusy = false
    @State private var feedbackText: String?
    @State private var feedbackIsError = false

    private var canPushActiveThread: Bool {
        guard let thread = model.activeThread, !thread.messages.isEmpty else { return false }
        return model.cloakPeer.connection?.confirmed == true || transport.isPairedAndConfirmed
    }

    private var incomingTransfer: CloakTranscript? {
        model.cloakPeer.incoming.first
    }

    var body: some View {
        if model.cloakPeer.connection?.confirmed == true || transport.isPairedAndConfirmed {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RegentSpacing.compact) {
                        deviceLabel
                        Spacer(minLength: RegentSpacing.xs)
                        continuityButtons
                    }
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        deviceLabel
                        HStack(spacing: RegentSpacing.compact) {
                            continuityButtons
                            Spacer(minLength: 0)
                        }
                    }
                }

                if let feedbackText {
                    Text(feedbackText)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(feedbackIsError ? Color.regentError : Color.regentSuccess)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                }
            }
            .padding(.horizontal, RegentSpacing.cardInset)
            .padding(.vertical, RegentSpacing.compact)
            .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
        }
    }

    private var deviceLabel: some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: transport.activeRoute.systemSymbol)
                .font(.regentIconSmallBold)
                .foregroundStyle(transport.activeRoute == .lan ? Color.regentSuccess : chapter.key)
            Text(transport.pairedDeviceName)
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(Color.regentChrome)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var continuityButtons: some View {
        if let incoming = incomingTransfer {
            Button {
                Task { await pullFromMac(incoming) }
            } label: {
                Label("Pull from Mac", systemImage: "arrow.down.circle.fill")
                    .font(.regentSemiBold(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentOnChrome)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, RegentSpacing.sm)
                    .frame(minHeight: 34)
                    .background(Color.regentChrome, in: Capsule())
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .disabled(isBusy)
        } else {
            Button {
                Task { await refreshOrPullFromMac() }
            } label: {
                Label("Pull", systemImage: "arrow.down.circle")
                    .font(.regentSemiBold(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentChrome)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, RegentSpacing.sm)
                    .frame(minHeight: 34)
                    .background(Color.regentTrack, in: Capsule())
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .disabled(isBusy)
            .accessibilityLabel("Pull latest chat from Mac")
        }

        if canPushActiveThread {
            Button {
                Task { await continueOnMac() }
            } label: {
                Label("Continue on Mac", systemImage: "laptopcomputer")
                    .font(.regentSemiBold(12, relativeTo: .caption))
                    .foregroundStyle(.regentAccent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, RegentSpacing.sm)
                    .frame(minHeight: 34)
                    .background(Color.regentTintFill(chapter.key), in: Capsule())
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .disabled(isBusy)
        }
    }

    private func continueOnMac() async {
        guard !isBusy, let thread = model.activeThread else { return }
        isBusy = true
        feedbackText = nil
        defer { isBusy = false }

        do {
            let snapshot = CloakTranscript(
                reviewing: thread,
                excluding: model.streamingMessageID,
                throughLastQuestion: false
            )
            try snapshot.validate()
            if transport.isPairedAndConfirmed {
                try await transport.sendTranscript(snapshot)
            } else if let peerID = model.cloakPeer.connection?.id {
                try model.queueCloak(snapshot, from: thread.id, to: peerID)
                await model.syncCloak()
            } else {
                throw CloakCompanionTransportError.notPaired
            }
            RegentHapticEngine.shared.playPrivacyToggle()
            feedbackIsError = false
            feedbackText = "Sent “\(snapshot.title)” to \(transport.pairedDeviceName)."
        } catch {
            feedbackIsError = true
            feedbackText = error.localizedDescription
        }
    }

    private func pullFromMac(_ transfer: CloakTranscript) async {
        guard !isBusy else { return }
        isBusy = true
        feedbackText = nil
        defer { isBusy = false }

        do {
            if let peerID = model.cloakPeer.connection?.id, model.cloakPeer.incoming.contains(transfer) {
                try await model.openCloak(transfer, from: peerID)
            } else {
                try transfer.validate()
                let thread = transfer.localThread()
                model.importCloakCompanionThread(thread)
                try? await transport.acknowledgeTransfer(transfer.id)
            }
            RegentHapticEngine.shared.playPrivacyToggle()
            feedbackIsError = false
            feedbackText = "Pulled “\(transfer.title)” from \(transport.pairedDeviceName)."
        } catch {
            feedbackIsError = true
            feedbackText = error.localizedDescription
        }
    }

    private func refreshOrPullFromMac() async {
        guard !isBusy else { return }
        isBusy = true
        feedbackText = nil
        defer { isBusy = false }

        if transport.isPairedAndConfirmed {
            do {
                let incoming = try await transport.fetchIncomingTransfers()
                if let latest = incoming.first {
                    let thread = latest.localThread()
                    model.importCloakCompanionThread(thread)
                    try? await transport.acknowledgeTransfer(latest.id)
                    RegentHapticEngine.shared.playPrivacyToggle()
                    feedbackIsError = false
                    feedbackText = "Pulled “\(latest.title)” from \(transport.pairedDeviceName)."
                    return
                }
            } catch {
                // Fall through to legacy peer sync below
            }
        }

        await model.syncCloak()
        if let latest = model.cloakPeer.incoming.first, let peerID = model.cloakPeer.connection?.id {
            do {
                try await model.openCloak(latest, from: peerID)
                RegentHapticEngine.shared.playPrivacyToggle()
                feedbackIsError = false
                feedbackText = "Pulled “\(latest.title)” from \(transport.pairedDeviceName)."
            } catch {
                feedbackIsError = true
                feedbackText = error.localizedDescription
            }
        } else {
            feedbackIsError = false
            feedbackText = "No new chats waiting on \(transport.pairedDeviceName)."
        }
    }
}
