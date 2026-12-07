import RegentsCore
import SwiftUI
import UIKit

/// `.cloakvault` Secure Enclave / Device-Only Keychain Recovery Guardian.
/// Stores an encrypted, SHA-256-verified recovery shard from Cloak on Mac strictly in iOS Keychain
/// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` + Face ID / Passcode protection, never synced to iCloud).
struct CloakVaultGuardianView: View {
    @Bindable var transport: CloakCompanionTransport
    let requireBiometric: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var storedBundle: CloakVaultGuardianBundle?
    @State private var hasUnloadedShard = false
    @State private var isSyncing = false
    @State private var isVerifying = false
    @State private var showingRestoreQR = false
    @State private var restoreQRPayload: String?
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var copiedChecksum = false
    @State private var feedbackTicks = 0

    private var health: CloakGuardianHealth {
        if let storedBundle {
            return storedBundle.health()
        }
        return .notBackedUp
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.section) {
                    healthHeroCard
                    actionsCard
                    if let bundle = storedBundle {
                        vaultMetadataCard(bundle)
                            .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                    } else if hasUnloadedShard {
                        lockedShardCard
                            .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                    }
                    securityGuaranteesCard
                }
                .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: storedBundle != nil)
                .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: hasUnloadedShard)
                .padding(.horizontal, RegentSpacing.md)
                .padding(.vertical, RegentSpacing.md)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Vault Guardian")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                hasUnloadedShard = CloakCompanionKeychain.hasStoredGuardianBundle()
            }
            .sheet(isPresented: $showingRestoreQR) {
                if let restoreQRPayload, let bundle = storedBundle {
                    CloakVaultRestoreQRSheet(
                        deviceName: bundle.deviceName,
                        checksum: bundle.shortChecksum,
                        payload: restoreQRPayload
                    )
                }
            }
        }
        .sensoryFeedback(.success, trigger: feedbackTicks)
        .regentSheet(detents: [.large])
    }

    private var healthHeroCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: healthSymbol)
                    .font(.regentIconLarge)
                    .foregroundStyle(healthTone)
                    .frame(width: 44, height: 44)
                    .background(Color.regentTintFill(healthTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))

                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(".cloakvault Guardian")
                        .font(.regentDisplay(18, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                    Text(hasUnloadedShard && storedBundle == nil ? "Encrypted shard locked with \(RegentBiometricGate.hardwareLabel)" : health.label)
                        .font(.regentMono(12, relativeTo: .caption))
                        .foregroundStyle(healthTone)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Text("Holds an encrypted, password-hardened recovery shard of your Cloak Mac wallets inside this iPhone’s hardware-backed Keychain. Plaintext keys never leave your Mac.")
                .font(.regentBody(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)

            if let statusBanner {
                Text(statusBanner)
                    .font(.regentMedium(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentSuccess)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentError)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
        }
        .animation(
            RegentMotion.animation(statusBanner != nil ? RegentMotion.standard : RegentMotion.exit, reduceMotion: reduceMotion),
            value: statusBanner
        )
        .animation(
            RegentMotion.animation(errorMessage != nil ? RegentMotion.standard : RegentMotion.exit, reduceMotion: reduceMotion),
            value: errorMessage
        )
        .regentCard()
    }

    private var actionsCard: some View {
        VStack(spacing: RegentSpacing.sm) {
            Button {
                Task { await syncFromMac() }
            } label: {
                HStack(spacing: RegentSpacing.xs) {
                    if isSyncing {
                        ProgressView().tint(Color.regentOnChrome)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.regentIconMedium)
                    }
                    Text(hasUnloadedShard || storedBundle != nil ? "Refresh Shard from Mac" : "Sync Recovery Shard from Mac")
                }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(isSyncing || !transport.isPairedAndConfirmed)

            if hasUnloadedShard || storedBundle != nil {
                Button {
                    Task { await verifyStoredShard() }
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if isVerifying {
                            ProgressView().tint(Color.regentChrome)
                        } else {
                            Image(systemName: RegentBiometricGate.hardwareSymbol)
                                .font(.regentIconMedium)
                        }
                        Text(storedBundle == nil ? "Unlock & Verify Shard" : "Verify Integrity Now")
                    }
                }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(isVerifying)

                Button {
                    Task { await openRestoreQR() }
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "qrcode")
                            .font(.regentIconMedium)
                        Text("Show Offline Restore QR")
                    }
                }
                .buttonStyle(RegentSecondaryButtonStyle())
                .disabled(isVerifying)
            }
        }
        .animation(
            RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion),
            value: hasUnloadedShard || storedBundle != nil
        )
    }

    private var lockedShardCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Protected in Keychain")
                .regentEyebrowStyle(13)
            Text("Authenticate with \(RegentBiometricGate.hardwareLabel) to inspect wallet addresses, verify SHA-256 integrity, or display the offline restore QR.")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard()
    }

    private func vaultMetadataCard(_ bundle: CloakVaultGuardianBundle) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Shard details")
                .regentEyebrowStyle(13)

            RegentHairlines {
                RegentFactRow("Paired Mac", value: bundle.deviceName)
                RegentFactRow("Protected wallets", value: bundle.walletKinds.map(\.capitalized).joined(separator: ", "))
                RegentFactRow("Key derivation", value: "\(bundle.envelope.kdf) · \(bundle.envelope.rounds.formatted()) rounds", mono: true)
                RegentFactRow(label: "SHA-256") {
                    Button {
                        UIPasteboard.general.string = bundle.envelopeSHA256
                        copiedChecksum = true
                        feedbackTicks += 1
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Text(copiedChecksum ? "Copied" : bundle.shortChecksum)
                                .font(.regentMono(13, relativeTo: .footnote))
                            Image(systemName: copiedChecksum ? "checkmark" : "doc.on.doc")
                                .font(.regentIconSmallMedium)
                        }
                        .foregroundStyle(copiedChecksum ? Color.regentSuccess : Color.regentChrome)
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                }
            }

            RegentHoldToConfirmButton(
                title: "Hold to Remove Shard",
                holdingTitle: "Keep Holding to Remove…",
                symbol: "trash",
                isDisabled: isSyncing || isVerifying
            ) {
                CloakCompanionKeychain.deleteGuardianBundle()
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    storedBundle = nil
                    hasUnloadedShard = false
                    restoreQRPayload = nil
                    statusBanner = "Removed encrypted guardian shard from this iPhone."
                }
            }
            .buttonStyle(RegentPressScaleButtonStyle())
        }
        .regentCard()
    }

    private var securityGuaranteesCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Hardware posture")
                .regentEyebrowStyle(13)
            guaranteeRow(
                symbol: "lock.iphone",
                title: "Device-only Keychain",
                detail: "Stored with WhenUnlockedThisDeviceOnly — never synced to iCloud or backups."
            )
            RegentDivider(tone: .border)
            guaranteeRow(
                symbol: "checkmark.shield.fill",
                title: "HMAC + SHA-256 verified",
                detail: "Authenticated in transit and verified against the canonical envelope checksum before saving."
            )
        }
        .regentCard()
    }

    private func guaranteeRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: symbol)
                .font(.regentIconMedium)
                .foregroundStyle(Color.regentSuccess)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(title)
                    .font(.regentSemiBold(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentChrome)
                Text(detail)
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, RegentSpacing.xxs)
    }

    private var healthSymbol: String {
        if hasUnloadedShard && storedBundle == nil { return "lock.shield.fill" }
        switch health {
        case .notBackedUp: return "shield.slash"
        case .healthy: return "checkmark.shield.fill"
        case .stale: return "exclamationmark.shield.fill"
        case .corrupted: return "xmark.shield.fill"
        }
    }

    private var healthTone: Color {
        if hasUnloadedShard && storedBundle == nil { return chapter.key }
        switch health {
        case .notBackedUp: return Color.regentTextMuted
        case .healthy: return Color.regentSuccess
        case .stale: return Color.regentWarning
        case .corrupted: return Color.regentError
        }
    }

    private func syncFromMac() async {
        isSyncing = true
        errorMessage = nil
        statusBanner = nil
        defer { isSyncing = false }

        do {
            try await RegentBiometricGate.authorize(
                reason: "Store your encrypted .cloakvault recovery shard in Keychain",
                required: requireBiometric
            )
            let bundle = try await transport.fetchGuardianBundle()
            try CloakCompanionKeychain.saveGuardianBundle(bundle)
            storedBundle = bundle
            hasUnloadedShard = true
            statusBanner = "Verified & sealed encrypted shard from \(bundle.deviceName)."
            feedbackTicks += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifyStoredShard() async {
        isVerifying = true
        errorMessage = nil
        statusBanner = nil
        defer { isVerifying = false }

        do {
            try await RegentBiometricGate.authorize(
                reason: "Verify your encrypted .cloakvault recovery guardian",
                required: requireBiometric
            )
            guard let loaded = CloakCompanionKeychain.loadGuardianBundle() else {
                hasUnloadedShard = false
                storedBundle = nil
                errorMessage = "No recovery shard found in Keychain."
                return
            }
            try loaded.verifyIntegrity()
            storedBundle = loaded
            hasUnloadedShard = true
            statusBanner = "SHA-256 integrity verified."
            feedbackTicks += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openRestoreQR() async {
        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        do {
            try await RegentBiometricGate.authorize(
                reason: "Display encrypted .cloakvault restore QR code",
                required: requireBiometric
            )
            let bundle: CloakVaultGuardianBundle
            if let existing = storedBundle {
                bundle = existing
            } else if let loaded = CloakCompanionKeychain.loadGuardianBundle() {
                storedBundle = loaded
                bundle = loaded
            } else {
                errorMessage = "Sync a recovery shard from your Mac first."
                return
            }
            restoreQRPayload = try bundle.qrRestorePayloadString()
            showingRestoreQR = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CloakVaultRestoreQRSheet: View {
    let deviceName: String
    let checksum: String
    let payload: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.stack) {
                    Text("Scan this encrypted recovery shard in Cloak on a new Mac. Your Mac vault passphrase is still required to decrypt.")
                        .font(.regentBody(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentTextMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    QRCodeView(payload: payload)
                        .frame(width: 240, height: 240)
                        .accessibilityLabel("Encrypted Cloak vault recovery QR code")

                    VStack(spacing: RegentSpacing.xxs) {
                        Text(deviceName)
                            .font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                        Text("SHA-256 \(checksum)")
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }
                .padding(RegentSpacing.lg)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Restore QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
    }
}
