import RegentsCore
import SwiftUI

struct CloakChatContinuityBar: View {
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Bindable var transport: CloakCompanionTransport

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isBusy = false
    @State private var feedbackText: String?
    @State private var feedbackIsError = false

    private var canPushActiveThread: Bool {
        guard let thread = chat.activeThread, !thread.messages.isEmpty else { return false }
        return transport.isPairedAndConfirmed
    }

    var body: some View {
        if transport.isPairedAndConfirmed {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.compact, verticalSpacing: RegentSpacing.xs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: transport.activeRoute.systemSymbol).font(.regentIconSmallBold)
                            .foregroundStyle(transport.activeRoute == .lan ? Color.regentSuccess : chapter.key)
                        Text(transport.pairedDeviceName).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentChrome).lineLimit(1)
                    }
                } trailing: {
                    let buttonLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xs)) : AnyLayout(HStackLayout(spacing: RegentSpacing.compact))
                    buttonLayout {
                        if let incoming = cloak.incomingTransfers.first {
                            pillButton("Pull from \(transport.pairedPlatform.shortLabel)", symbol: "arrow.down.circle.fill", fg: .regentOnChrome, bg: .regentChrome) { await pullFromMac(incoming) }
                        } else {
                            pillButton("Pull", symbol: "arrow.down.circle", fg: .regentChrome, bg: .regentTrack) { await refreshOrPullFromMac() }
                                .accessibilityLabel("Pull latest chat from Cloak Desktop")
                        }
                        if canPushActiveThread {
                            pillButton("Continue on \(transport.pairedPlatform.shortLabel)", symbol: transport.pairedPlatform.systemSymbol, fg: chapter.key, bg: Color.regentTintFill(chapter.key)) { await continueOnMac() }
                        }
                    }
                }
                if let feedbackText {
                    Text(feedbackText).font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(feedbackIsError ? Color.regentError : Color.regentSuccess)
                        .fixedSize(horizontal: false, vertical: true).transition(RegentMotion.transition(reduceMotion: reduceMotion))
                }
            }
            .padding(.horizontal, RegentSpacing.cardInset).padding(.vertical, RegentSpacing.compact)
            .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
        }
    }

    private func pillButton(_ title: String, symbol: String, fg: Color, bg: Color, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Label(title, systemImage: symbol).font(.regentSemiBold(12, relativeTo: .caption)).foregroundStyle(fg)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1).fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                .padding(.horizontal, RegentSpacing.sm).padding(.vertical, typeSize.isAccessibilitySize ? RegentSpacing.xs : 0).frame(minHeight: 34).background(bg, in: Capsule())
        }.buttonStyle(RegentPressScaleButtonStyle()).disabled(isBusy)
    }

    private func runBusy(_ work: () async throws -> String) async {
        guard !isBusy else { return }; isBusy = true; feedbackText = nil; defer { isBusy = false }
        do { let msg = try await work(); RegentHapticEngine.shared.playPrivacyToggle(); feedbackIsError = false; feedbackText = msg }
        catch { feedbackIsError = true; feedbackText = error.localizedDescription }
    }

    private func continueOnMac() async {
        guard let thread = chat.activeThread else { return }
        await runBusy {
            let snapshot = CloakTranscript(reviewing: thread, excluding: chat.streamingMessageID, throughLastQuestion: false)
            try snapshot.validate()
            guard transport.isPairedAndConfirmed else { throw CloakCompanionTransportError.notPaired }
            try await transport.sendTranscript(snapshot)
            return "Sent “\(snapshot.title)” to \(transport.pairedDeviceName)."
        }
    }

    private func pullFromMac(_ transfer: CloakTranscript) async {
        await runBusy {
            if let macID = cloak.pairedEndpoint?.id, cloak.incomingTransfers.contains(transfer) {
                try await chat.openCloak(transfer, from: macID)
            } else {
                try transfer.validate(); chat.importCloakCompanionThread(transfer.localThread())
                try? await transport.acknowledgeTransfer(transfer.id)
            }
            return "Pulled “\(transfer.title)” from \(transport.pairedDeviceName)."
        }
    }

    private func refreshOrPullFromMac() async {
        await runBusy {
            if transport.isPairedAndConfirmed, let latest = (try? await transport.fetchIncomingTransfers())?.first {
                chat.importCloakCompanionThread(latest.localThread()); try? await transport.acknowledgeTransfer(latest.id)
                return "Pulled “\(latest.title)” from \(transport.pairedDeviceName)."
            }
            await cloak.syncCloak(chat: chat)
            if let latest = cloak.incomingTransfers.first, let macID = cloak.pairedEndpoint?.id {
                try await chat.openCloak(latest, from: macID)
                return "Pulled “\(latest.title)” from \(transport.pairedDeviceName)."
            }
            return "No new chats waiting on \(transport.pairedDeviceName)."
        }
    }
}
