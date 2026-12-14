import RegentsCore
import SwiftUI

/// `.cloakvault` Secure Enclave / Device-Only Keychain Recovery Guardian.
struct CloakVaultGuardianView: View {
    @Bindable var transport: CloakCompanionTransport
    let requireBiometric: Bool

    private enum GuardianOp: Equatable {
        case syncing, verifying, openingQR, removing
    }

    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var storedBundle: CloakVaultGuardianBundle?
    @State private var hasUnloadedShard = false
    @State private var activeOp: GuardianOp?
    @State private var showingRestoreQR = false
    @State private var restoreQRPayload: String?
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var feedbackTicks = 0
    @State private var pendingOverwriteBundle: CloakVaultGuardianBundle?

    private var isMutating: Bool { activeOp == .syncing || activeOp == .removing }
    private var isBusy: Bool { activeOp != nil }

    private var health: CloakGuardianHealth { storedBundle?.health() ?? .notBackedUp }
    private var healthSymbol: String {
        if hasUnloadedShard && storedBundle == nil { return "lock.shield.fill" }
        return switch health { case .notBackedUp: "shield.slash"; case .healthy: "checkmark.shield.fill"; case .stale: "exclamationmark.shield.fill"; case .corrupted: "xmark.shield.fill" }
    }
    private var healthTone: Color {
        if hasUnloadedShard && storedBundle == nil { return chapter.key }
        return switch health { case .notBackedUp: .regentTextMuted; case .healthy: .regentSuccess; case .stale: .regentWarning; case .corrupted: .regentError }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.section) {
                    healthHeroCard
                    actionsCard
                    if let bundle = storedBundle { vaultMetadataCard(bundle).transition(RegentMotion.transition(reduceMotion: reduceMotion)) }
                    else if hasUnloadedShard { lockedShardCard.transition(RegentMotion.transition(reduceMotion: reduceMotion)) }
                    securityGuaranteesCard
                }
                .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: storedBundle != nil)
                .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: hasUnloadedShard)
                .padding(.horizontal, RegentSpacing.md).padding(.vertical, RegentSpacing.md)
            }
            .regentBackdrop(.plain).navigationTitle("Vault Guardian").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .vaultGuardian).disabled(isMutating) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(isMutating) }
            }
            .interactiveDismissDisabled(isMutating)
            .task { hasUnloadedShard = await CloakCompanionKeychain.hasStoredGuardianBundleOffMain() }
            .regentFastSheet(isPresented: $showingRestoreQR) {
                if let restoreQRPayload, let bundle = storedBundle {
                    CloakVaultRestoreQRSheet(deviceName: bundle.deviceName, checksum: bundle.shortChecksum, payload: restoreQRPayload)
                }
            }
            .confirmationDialog(
                "Replace Saved Recovery Shard?",
                isPresented: Binding(get: { pendingOverwriteBundle != nil }, set: { if !$0 { pendingOverwriteBundle = nil } }),
                titleVisibility: .visible,
                presenting: pendingOverwriteBundle
            ) { incoming in
                Button("Replace Shard", role: .destructive) {
                    pendingOverwriteBundle = nil
                    Task { await saveFetchedBundle(incoming) }
                }
                Button("Keep Existing", role: .cancel) { pendingOverwriteBundle = nil }
            } message: { incoming in
                Text("This iPhone already stores a recovery shard. Replacing it with \(incoming.deviceName) (\(incoming.shortChecksum)) permanently overwrites the earlier shard.")
            }
        }.sensoryFeedback(.success, trigger: feedbackTicks).regentSheet(detents: [.large])
    }

    private var healthHeroCard: some View {
        let headerLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.sm)) : AnyLayout(HStackLayout(spacing: RegentSpacing.sm))
        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            headerLayout {
                Image(systemName: healthSymbol).font(.regentIconLarge).foregroundStyle(healthTone)
                    .frame(width: 44, height: 44).background(Color.regentTintFill(healthTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(".cloakvault Guardian").font(.regentDisplay(18, relativeTo: .headline)).foregroundStyle(Color.regentChrome)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : nil).minimumScaleFactor(0.75).allowsTightening(true)
                    Text(hasUnloadedShard && storedBundle == nil ? "Encrypted shard locked with \(RegentBiometricGate.hardwareLabel)" : health.label)
                        .font(.regentMono(12, relativeTo: .caption)).foregroundStyle(healthTone).fixedSize(horizontal: false, vertical: true)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            }
            Text("Holds an encrypted, password-hardened recovery shard of your Cloak Desktop wallets inside this iPhone’s hardware-backed Keychain. Plaintext keys never leave your desktop.")
                .font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
            if let statusBanner {
                Text(statusBanner).font(.regentMedium(13, relativeTo: .footnote)).foregroundStyle(Color.regentSuccess)
                    .fixedSize(horizontal: false, vertical: true).transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
            if let errorMessage {
                Text(errorMessage).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError)
                    .fixedSize(horizontal: false, vertical: true).transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
        }
        .animation(RegentMotion.animation(statusBanner != nil ? RegentMotion.standard : RegentMotion.exit, reduceMotion: reduceMotion), value: statusBanner)
        .animation(RegentMotion.animation(errorMessage != nil ? RegentMotion.standard : RegentMotion.exit, reduceMotion: reduceMotion), value: errorMessage)
        .regentCard()
    }

    private var actionsCard: some View {
        VStack(spacing: RegentSpacing.sm) {
            Button { Task { await syncFromMac() } } label: {
                HStack(spacing: RegentSpacing.xs) {
                    if activeOp == .syncing { ProgressView().tint(Color.regentOnChrome) } else { Image(systemName: "arrow.triangle.2.circlepath").font(.regentIconMedium) }
                    Text(hasUnloadedShard || storedBundle != nil ? "Refresh Shard from Desktop" : "Sync Recovery Shard")
                }
            }.buttonStyle(RegentPrimaryButtonStyle()).disabled(isBusy || !transport.isPairedAndConfirmed)

            if hasUnloadedShard || storedBundle != nil {
                Button { Task { await verifyStoredShard() } } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if activeOp == .verifying { ProgressView().tint(Color.regentChrome) } else { Image(systemName: RegentBiometricGate.hardwareSymbol).font(.regentIconMedium) }
                        Text(storedBundle == nil ? "Rehearse Restore & Verify Shard" : "Rehearse Restore Check Again")
                    }
                }.buttonStyle(RegentSecondaryButtonStyle()).disabled(isBusy)

                Button { Task { await openRestoreQR() } } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if activeOp == .openingQR { ProgressView().tint(Color.regentChrome) } else { Image(systemName: "qrcode").font(.regentIconMedium) }
                        Text("Show Offline Restore QR")
                    }
                }.buttonStyle(RegentSecondaryButtonStyle()).disabled(isBusy)
            }
        }.animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: hasUnloadedShard || storedBundle != nil)
    }

    private var lockedShardCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Protected in Keychain").regentEyebrowStyle(13)
            Text("Authenticate with \(RegentBiometricGate.hardwareLabel) to inspect wallet addresses, verify SHA-256 integrity, or display the offline restore QR.")
                .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).regentCard()
    }

    private func vaultMetadataCard(_ bundle: CloakVaultGuardianBundle) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Shard details").regentEyebrowStyle(13)
            RegentHairlines {
                RegentFactRow("Paired Desktop", value: bundle.deviceName)
                RegentFactRow("Protected wallets", value: bundle.walletKinds.map(\.capitalized).joined(separator: ", "))
                RegentFactRow("Key derivation", value: "\(bundle.envelope.kdf) · \(bundle.envelope.rounds.formatted()) rounds", mono: true)
                RegentFactRow(label: "SHA-256") { RegentCopyButton(bundle.envelopeSHA256, style: .labeled(bundle.shortChecksum)) }
            }
            RegentHoldToConfirmButton(title: "Hold to Remove Shard", holdingTitle: "Keep Holding to Remove…", symbol: "trash", isWorking: activeOp == .removing, isDisabled: isBusy) {
                Task { await removeStoredShard() }
            }.buttonStyle(RegentPressScaleButtonStyle())
        }.regentCard()
    }

    private var securityGuaranteesCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Hardware posture").regentEyebrowStyle(13)
            guaranteeRow(symbol: "lock.iphone", title: "Device-only Keychain", detail: "Stored with WhenUnlockedThisDeviceOnly — never synced to iCloud or backups.")
            RegentDivider(tone: .border)
            guaranteeRow(symbol: "checkmark.shield.fill", title: "HMAC + SHA-256 verified", detail: "Authenticated in transit and verified against the canonical envelope checksum before saving. Restore rehearsal checks Keychain unlock and shard integrity without modifying desktop keys.")
            RegentDivider(tone: .border)
            guaranteeRow(symbol: "network", title: "Honest Tailscale & LAN boundary", detail: "LAN stays local; Tailscale encrypts payloads end-to-end but uses a hosted coordination plane and possible DERP relays. Remote desktop inference is network egress, not on-device Local only.")
        }.regentCard()
    }

    private func guaranteeRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: symbol).font(.regentIconMedium).foregroundStyle(Color.regentSuccess).frame(width: 24)
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(title).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome)
                Text(detail).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, RegentSpacing.xxs)
    }

    private func setStatus(_ message: String) {
        errorMessage = nil
        statusBanner = message
    }

    private func setError(_ message: String) {
        statusBanner = nil
        errorMessage = message
    }

    private func runAction(op: GuardianOp, work: () async throws -> Void) async {
        guard activeOp == nil else { return }
        activeOp = op
        defer { activeOp = nil }
        errorMessage = nil; statusBanner = nil
        do { try await work() }
        catch { setError(error.localizedDescription) }
    }

    private func syncFromMac() async {
        await runAction(op: .syncing) {
            let bundle = try await transport.fetchGuardianBundle()
            if let existing = storedBundle, existing.envelopeSHA256.lowercased() == bundle.envelopeSHA256.lowercased() {
                setStatus("Recovery shard from \(bundle.deviceName) is already up to date.")
                feedbackTicks += 1
                return
            }
            if hasUnloadedShard || storedBundle != nil {
                pendingOverwriteBundle = bundle
                return
            }
            try await RegentBiometricGate.authorize(reason: "Store your encrypted .cloakvault recovery shard in Keychain", required: requireBiometric)
            try await CloakCompanionKeychain.saveGuardianBundleOffMain(bundle)
            storedBundle = bundle
            hasUnloadedShard = true
            await cloak.refreshGuardianStatus()
            setStatus("Verified & sealed encrypted shard from \(bundle.deviceName).")
            feedbackTicks += 1
        }
    }

    private func saveFetchedBundle(_ bundle: CloakVaultGuardianBundle) async {
        await runAction(op: .syncing) {
            try await RegentBiometricGate.authorize(reason: "Store your encrypted .cloakvault recovery shard in Keychain", required: requireBiometric)
            try await CloakCompanionKeychain.saveGuardianBundleOffMain(bundle)
            storedBundle = bundle
            hasUnloadedShard = true
            await cloak.refreshGuardianStatus()
            setStatus("Verified & sealed encrypted shard from \(bundle.deviceName).")
            feedbackTicks += 1
        }
    }

    private func verifyStoredShard() async {
        // Keychain item is protected with `.userPresence`, so reading it prompts Face ID once
        // without double-prompting via RegentBiometricGate beforehand.
        await runAction(op: .verifying) {
            switch await CloakCompanionKeychain.loadGuardianBundleOffMain(prompt: "Verify your encrypted .cloakvault recovery guardian") {
            case .loaded(let loaded):
                try loaded.verifyIntegrity()
                storedBundle = loaded
                hasUnloadedShard = true
                setStatus("SHA-256 integrity verified.")
                feedbackTicks += 1
            case .authCancelled:
                setError("Authentication cancelled. Your encrypted shard remains locked in Keychain.")
            case .notFound:
                hasUnloadedShard = false
                storedBundle = nil
                await cloak.refreshGuardianStatus()
                setError("No recovery shard found in Keychain.")
            case .corrupted(let detail):
                setError(detail)
            }
        }
    }

    private func openRestoreQR() async {
        await runAction(op: .openingQR) {
            let bundle: CloakVaultGuardianBundle
            if let existing = storedBundle {
                try await RegentBiometricGate.authorize(reason: "Display encrypted .cloakvault restore QR code", required: requireBiometric)
                bundle = existing
            } else {
                switch await CloakCompanionKeychain.loadGuardianBundleOffMain(prompt: "Display encrypted .cloakvault restore QR code") {
                case .loaded(let loaded):
                    storedBundle = loaded
                    hasUnloadedShard = true
                    bundle = loaded
                case .authCancelled:
                    setError("Authentication cancelled. Your encrypted shard remains locked in Keychain.")
                    return
                case .notFound:
                    hasUnloadedShard = false
                    storedBundle = nil
                    await cloak.refreshGuardianStatus()
                    setError("Sync a recovery shard from your desktop first.")
                    return
                case .corrupted(let detail):
                    setError(detail)
                    return
                }
            }
            restoreQRPayload = try bundle.qrRestorePayloadString()
            showingRestoreQR = true
        }
    }

    private func removeStoredShard() async {
        guard activeOp == nil else { return }
        activeOp = .removing
        defer { activeOp = nil }
        await CloakCompanionKeychain.deleteGuardianBundleOffMain()
        await cloak.refreshGuardianStatus()
        withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
            storedBundle = nil
            hasUnloadedShard = false
            restoreQRPayload = nil
            setStatus("Removed encrypted guardian shard from this iPhone.")
        }
    }
}

private struct CloakVaultRestoreQRSheet: View {
    let deviceName: String, checksum: String, payload: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.stack) {
                    Text("Scan this encrypted recovery shard in Cloak on a new computer. Your desktop vault passphrase is still required to decrypt.")
                        .font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    QRCodeView(payload: payload).frame(width: 240, height: 240).accessibilityLabel("Encrypted Cloak vault recovery QR code")
                    VStack(spacing: RegentSpacing.xxs) {
                        Text(deviceName).font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                        Text("SHA-256 \(checksum)").font(.regentMono(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                    }
                }.padding(RegentSpacing.lg)
            }.regentBackdrop(.plain).navigationTitle("Restore QR").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .vaultGuardian) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }.regentSheet(detents: [.medium, .large])
    }
}
