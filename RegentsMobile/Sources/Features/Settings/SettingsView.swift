import RegentsCore
import RegentsInkling
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmDeleteWeights = false
    @State private var confirmCellularDownload = false
    @State private var showingFolderImporter = false
    @State private var showingLocalMemoryEditor = false

    var body: some View {
        NavigationStack {
            Form {
                // MARK: - Unified Regents Account Card
                RegentSection {
                    RegentsAccountCard(
                        summary: model.accountSummary,
                        isLoading: model.isRefreshingAccount,
                        onScanQR: {
                            dismiss()
                            model.showingUniversalQRScanner = true
                        }
                    )
                    .listRowInsets(RegentListInsets.buttonRow)
                    .listRowBackground(Color.clear)
                }

                // MARK: - Universal Privacy Mode & Biometric Signing
                RegentSection {
                    RegentUniversalPrivacyToggleCard(controller: model.universalPrivacy)
                        .listRowInsets(RegentListInsets.buttonRow)
                        .listRowBackground(Color.clear)

                    Toggle(isOn: $model.requireBiometricForSigning) {
                        Label("Require \(RegentBiometricGate.hardwareLabel) to sign", systemImage: RegentBiometricGate.hardwareSymbol)
                    }
                    .regentAccentTint()
                    .sensoryFeedback(.selection, trigger: model.requireBiometricForSigning)
                } header: {
                    Label("Security & Privacy", systemImage: "faceid")
                } footer: {
                    Text("Privacy Mode links Balance Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only routing in one switch. Individual overrides stay preserved.")
                }

                // MARK: - Cloak on Mac & Vault Guardian
                RegentSection("Cloak on Mac") {
                    Button {
                        dismiss()
                        model.showingVaultGuardianSheet = true
                    } label: {
                        HStack {
                            Label("Vault Guardian (.cloakvault)", systemImage: "lock.shield")
                            Spacer()
                            Text(model.cloakCompanion.isPairedAndConfirmed ? model.cloakCompanion.activeRoute.label : "Not Paired")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(model.cloakCompanion.isPairedAndConfirmed ? Color.regentSuccess : Color.regentTextMuted)
                        }
                    }
                }

                RegentSection("Diagnostics") {
                    if #available(iOS 27, *) {
                        NavigationLink {
                            MemoryReportsView()
                        } label: {
                            Label("Memory-limit reports", systemImage: "waveform.path.ecg")
                        }
                    } else {
                        Text("Memory-limit reports require iOS 27 or later.")
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }

                // MARK: - Cloak Security Profile & Privacy Shield
                RegentSection {
                    Picker("Allowed connections", selection: $model.allowedConnections) {
                        ForEach(AllowedConnectionsPolicy.allCases) { policy in
                            Text(policy.shortTitle).tag(policy)
                        }
                    }
                    .pickerStyle(.menu)
                    .sensoryFeedback(.selection, trigger: model.allowedConnections)

                    Text(model.allowedConnections.summary)
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)

                    Toggle("Block keys and seed phrases", isOn: $model.privacyShieldPolicy.blockSecrets)
                        .regentAccentTint()
                        .sensoryFeedback(.selection, trigger: model.privacyShieldPolicy.blockSecrets)
                    Toggle("Mask identifying details", isOn: $model.privacyShieldPolicy.maskEntities)
                        .regentAccentTint()
                        .accessibilityHint("Replaces emails, wallet addresses, ENS names, and IP addresses before sending.")
                        .sensoryFeedback(.selection, trigger: model.privacyShieldPolicy.maskEntities)
                    Toggle("Review before sending to cloud", isOn: $model.reviewBeforeCloudSend)
                        .regentAccentTint()
                        .disabled(!model.allowedConnections.allowsRemoteAI)

                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        Text("Private terms, separated by commas")
                            .font(.regentMedium(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                        TextField("Organization, name, project", text: $model.privateTermsText)
                            .font(.regentBody(14))
                    }
                } header: {
                    Label("Cloak Privacy Shield", systemImage: "lock.shield")
                } footer: {
                    Text("Cloak can mask email, wallet and IP addresses, ENS names, and your private terms. Originals are restored on this iPhone when a reply arrives.")
                }

                // MARK: - Local-Only Memory (USER.md / MEMORY.md)
                RegentSection {
                    Button {
                        showingLocalMemoryEditor = true
                    } label: {
                        HStack {
                            Label("Edit local memory", systemImage: "memorychip")
                            Spacer()
                            Text(model.localMemory.isEmpty ? "Empty" : "Active")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(model.localMemory.isEmpty ? Color.regentTextMuted : Color.regentSuccess)
                        }
                    }
                } header: {
                    Label("Local memory", systemImage: "memorychip")
                } footer: {
                    Text("Inkling uses USER.md and MEMORY.md on this iPhone. These files stay out of cloud requests and iCloud Backup.")
                }

                // MARK: - On-Device Inkling-2-Mini Checkpoint
                RegentSection {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        Text("Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB")
                            .font(.regentDisplay(17, relativeTo: .headline))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(model.hardwareStatus.summaryText)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    Group { checkpointActionControls }
                        .disabled(!model.allowsLiveActions)

                    Button {
                        showingFolderImporter = true
                    } label: {
                        Label("Import checkpoint folder", systemImage: "folder.badge.plus")
                    }
                    .disabled(!model.allowsLiveActions)
                } header: {
                    Text("On-Device Model (Apple Silicon MLX)")
                } footer: {
                    Text("The 9.45 GB download needs 13 GB free for a first install. Files are stored in Application Support with iCloud Backup disabled and verified via streaming SHA-256.")
                }

                // MARK: - Venice AI Private Cloud
                RegentSection {
                    SecureField("Venice API Key (optional if using Base USDC x402)", text: $model.veniceAPIKey)
                        .font(.regentMono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Toggle("Prefer Base USDC Wallet (x402)", isOn: $model.useVeniceWalletX402)
                        .regentAccentTint()

                    if let balance = model.veniceCreditUSD {
                        LabeledContent("Venice credit") {
                            Text(balance.formatted(.currency(code: "USD")))
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                        }
                    }

                    Button("Refresh Venice Balance & Models") {
                        Task { await model.refreshPrivateCloudCatalogs() }
                    }
                    .disabled(!model.allowsLiveActions || !model.allowedConnections.allowsRemoteAI)
                } header: {
                    Text("Venice AI · Private & TEE")
                } footer: {
                    Text("Keys are stored exclusively in the device-only iOS Keychain (never synced to iCloud).")
                }

                // MARK: - Boundless MPP
                RegentSection {
                    TextField("Cloak / Boundless Gateway URL (HTTPS)", text: $model.boundlessGatewayURL)
                        .font(.regentMono(13))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("Gateway Bearer Key", text: $model.boundlessGatewayKey)
                        .font(.regentMono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Boundless · Tempo USDC.e MPP")
                } footer: {
                    Text("Boundless public catalog loads directly from api.inference.boundless.network/mpp/v1/models. Configure a Cloak HTTPS gateway or build the optional Rust Tempo MPP XCFramework.")
                }

                // MARK: - Network & Privacy Posture
                RegentSection("Privacy & Network") {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        Label("Direct HTTPS · Ephemeral Sessions", systemImage: "network.badge.shield.half.filled")
                            .font(.regentDisplay(17, relativeTo: .headline))
                            .foregroundStyle(.regentText)
                        Text("On-device Inkling sends 0 bytes over the network. Remote calls to Venice and Boundless use ephemeral direct HTTPS with no cookies or disk cache. To mask your IP address, route Regents through a VPN such as WireGuard or Orbot. iCloud Private Relay does not cover these HTTPS requests.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(.vertical, RegentSpacing.xxs)
                }

                // MARK: - Account
                RegentSection("Regents Account") {
                    if let session = model.session {
                        if let email = session.linkedEmail {
                            LabeledContent("Email", value: email)
                        }
                        if let phone = session.linkedPhone {
                            LabeledContent("Phone", value: phone)
                        }
                        if let addr = session.smartAccountAddress {
                            LabeledContent("Base Wallet", value: addr.shortDisplay)
                        }
                        Button("Sign Out", role: .destructive) {
                            Task {
                                await model.signOut()
                                dismiss()
                            }
                        }
                        .disabled(!model.allowsLiveActions)
                    } else {
                        Button("Sign In with Privy") {
                            dismiss()
                            model.showingSignInSheet = true
                        }
                    }
                }
            }
            .regentGroupedList(.glows)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingFolderImporter,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let folder = urls.first {
                    Task { await model.importLocalCheckpointFolder(folder) }
                }
            }
            .sheet(isPresented: $showingLocalMemoryEditor) {
                LocalMemoryEditorSheet(
                    initial: model.localMemory,
                    onSave: { updated in
                        model.saveLocalMemory(updated)
                        showingLocalMemoryEditor = false
                    },
                    onCancel: { showingLocalMemoryEditor = false }
                )
            }
            .confirmationDialog(
                "Delete Inkling 2 Mini Weights?",
                isPresented: $confirmDeleteWeights,
                titleVisibility: .visible
            ) {
                Button("Delete 9.45 GB Checkpoint", role: .destructive) {
                    Task {
                        await model.inklingEngine.unload()
                        try? await model.modelManager.deleteModel()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This frees local disk space. You can re-download or import the checkpoint anytime.")
            }
        }
        .regentSheet()
    }

    @ViewBuilder
    private var checkpointActionControls: some View {
        switch model.modelInstallState {
        case .installed(let totalBytes, let fileCount):
            LabeledContent("Installed", value: "\(ByteFormatters.formatBytes(totalBytes)) (\(fileCount) files)")
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
            InklingWarmUpControl(model: model)
            if model.engineSnapshot.phase.hasLoadedWeights {
                Button("Eject From RAM") {
                    Task { await model.ejectLocalModel() }
                }
            }
            Button("Verify SHA-256 Integrity") {
                Task { await model.verifyInstalledCheckpoint() }
            }
            Button("Delete Weights", role: .destructive) {
                confirmDeleteWeights = true
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ProgressView(value: progress.fractionCompleted)
                    .regentAccentTint()
                Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) · \(progress.currentFile)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }
            Button("Pause Download") {
                Task { await model.modelManager.pauseDownload() }
            }

        case .checkingManifest:
            HStack(spacing: RegentSpacing.compact) {
                ProgressView().controlSize(.small)
                Text("Fetching checkpoint manifest…")
            }

        case .verifying(let file, let completed, let total):
            HStack(spacing: RegentSpacing.compact) {
                ProgressView().controlSize(.small)
                Text("Verifying (\(completed)/\(total)): \(file)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }

        case .paused(let downloaded, _):
            LabeledContent("Partial Download", value: ByteFormatters.formatBytes(downloaded))
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
            Button("Resume Download") {
                Task { await model.modelManager.startDownload() }
            }
            Button("Delete Partial Files", role: .destructive) {
                confirmDeleteWeights = true
            }

        case .failed(let message):
            Text(message)
                .font(.regentBody(12))
                .foregroundStyle(Color.regentError)
            Button("Retry Download") {
                Task { await model.modelManager.startDownload() }
            }

        case .notInstalled:
            Button("Download Inkling for offline chat") {
                if model.networkMonitor.posture.shouldWarnBeforeLargeDownload {
                    confirmCellularDownload = true
                } else {
                    Task { await model.modelManager.startDownload() }
                }
            }
            .disabled(!model.hardwareStatus.canRunOnDevice)
            .confirmationDialog(
                "Download 9.45 GB over cellular?",
                isPresented: $confirmCellularDownload,
                titleVisibility: .visible
            ) {
                Button("Download Anyway") {
                    Task { await model.modelManager.startDownload() }
                }
                Button("Wait for Wi-Fi", role: .cancel) {}
            } message: {
                Text("Inkling 2 Mini weights are 9.45 GB and may use significant cellular data or Low Data Mode allowance.")
            }
        }
    }
}

private struct MemoryReportsView: View {
    @Environment(MemoryTerminationHistory.self) private var history

    var body: some View {
        List {
            if let error = history.storageError {
                Text(error)
                    .foregroundStyle(Color.regentError)
            }
            if history.reports.isEmpty && history.storageError == nil {
                Text("iOS hasn’t delivered any memory-limit reports for Regents.")
            } else if !history.reports.isEmpty {
                RegentSection {
                    Text("iOS recorded these memory-limit terminations. The 10 most recent reports are kept on this device.")
                        .font(.regentBody(16))
                }
            }
            ForEach(history.reports, id: \.self) { report in
                RegentSection {
                    LabeledContent("App build", value: "\(report.appVersion) (\(report.appBuild))")
                    LabeledContent("Device", value: "\(report.deviceModel), iOS \(report.systemVersion)")
                    ShareLink(item: report.shareText) {
                        Label("Share report", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share memory report from \(report.end.formatted())")
                } header: {
                    Text((report.start..<report.end).formatted(.interval.year().month(.abbreviated).day().hour().minute().second()))
                }
            }
        }
        .regentGroupedList(.plain)
        .navigationTitle("Memory-limit reports")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LocalMemoryEditorSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var userProfile: String
    @State private var memoryNotes: String
    let onSave: (LocalMemoryStore.Contents) -> Void
    let onCancel: () -> Void

    init(
        initial: LocalMemoryStore.Contents,
        onSave: @escaping (LocalMemoryStore.Contents) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _userProfile = State(initialValue: initial.userProfile)
        _memoryNotes = State(initialValue: initial.memoryNotes)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            Form {
                RegentSection {
                    TextEditor(text: $userProfile)
                        .font(.regentBody(14))
                        .foregroundStyle(Color.regentProse)
                        .frame(minHeight: 110)
                        .accessibilityLabel("Your local user profile")
                } header: {
                    Text("USER.md (\(userProfile.count)/\(LocalMemoryStore.userLimit))")
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                } footer: {
                    Text("Your role, preferences, and style notes. Strictly local to this iPhone.")
                }

                RegentSection {
                    TextEditor(text: $memoryNotes)
                        .font(.regentBody(14))
                        .foregroundStyle(Color.regentProse)
                        .frame(minHeight: 140)
                        .accessibilityLabel("Local memory notes")
                } header: {
                    Text("MEMORY.md (\(memoryNotes.count)/\(LocalMemoryStore.memoryLimit))")
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                } footer: {
                    Text("Persistent working notes injected ONLY into On-Device Inkling 2 Mini turns — never transmitted to Venice or Boundless.")
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Local-Only Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(LocalMemoryStore.Contents(
                            userProfile: LocalMemoryStore.clamped(userProfile, limit: LocalMemoryStore.userLimit),
                            memoryNotes: LocalMemoryStore.clamped(memoryNotes, limit: LocalMemoryStore.memoryLimit)
                        ))
                    }
                }
            }
        }
        .regentSheet()
    }
}
