import RegentsCore
import RegentsInkling
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var model: AppModel
    @AppStorage("regents.appearance") private var appearanceRaw = RegentAppearance.dark.rawValue
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDeleteWeights = false
    @State private var showingFolderImporter = false
    @State private var showingLocalMemoryEditor = false

    var body: some View {
        NavigationStack {
            Form {
                // MARK: - Appearance
                Section("Appearance") {
                    Picker("Theme", selection: $appearanceRaw) {
                        ForEach(RegentAppearance.allCases) { item in
                            Text(item.label).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                // MARK: - Cloak Security Profile & Privacy Shield
                Section {
                    Picker("Allowed Connections", selection: $model.allowedConnections) {
                        ForEach(AllowedConnectionsPolicy.allCases) { policy in
                            Text(policy.shortTitle).tag(policy)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(model.allowedConnections.summary)
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)

                    Toggle("Secret Tripwire (Block Keys & Seeds)", isOn: $model.privacyShieldPolicy.blockSecrets)
                    Toggle("Reversible Entity Shield (Emails, 0x, .eth, IPs)", isOn: $model.privacyShieldPolicy.maskEntities)
                    Toggle("Review Cloud Requests Before Sending", isOn: $model.reviewBeforeCloudSend)
                        .disabled(!model.allowedConnections.allowsRemoteAI)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Private Terms (comma-separated)")
                            .font(.regentMedium(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                        TextField("e.g. Acme Corp, Sean, Project Atlas", text: $model.privateTermsText)
                            .font(.regentBody(14))
                    }
                } header: {
                    Text("Cloak Privacy Shield")
                } footer: {
                    Text("Shielded terms are replaced with [ENTITY_1] before cloud sends and restored on-device in replies. Nothing is logged.")
                }

                // MARK: - Local-Only Memory (USER.md / MEMORY.md)
                Section {
                    Button {
                        showingLocalMemoryEditor = true
                    } label: {
                        HStack {
                            Label("Edit Local USER.md & MEMORY.md", systemImage: "memorychip")
                            Spacer()
                            Text(model.localMemory.isEmpty ? "Empty" : "Active")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(model.localMemory.isEmpty ? Color.regentTextMuted : Color.regentSuccess)
                        }
                    }
                } header: {
                    Text("Local-Only Memory")
                } footer: {
                    Text("Stored on this iPhone only (excluded from iCloud Backup) and injected strictly into On-Device Inkling 2 Mini — never sent to Venice or Boundless.")
                }

                // MARK: - On-Device Inkling-2-Mini Checkpoint
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB")
                            .font(.regentMedium(14))
                        Text(model.hardwareStatus.summaryText)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    checkpointActionControls

                    Button {
                        showingFolderImporter = true
                    } label: {
                        Label("Import Checkpoint Folder from Files…", systemImage: "folder.badge.plus")
                    }
                } header: {
                    Text("On-Device Model (Apple Silicon MLX)")
                } footer: {
                    Text("Weights (~9.45 GB, 72 files) are stored in Application Support with iCloud Backup disabled and verified via streaming SHA-256.")
                }

                // MARK: - Venice AI Private Cloud
                Section {
                    SecureField("Venice API Key (optional if using Base USDC x402)", text: $model.veniceAPIKey)
                        .font(.regentMono(13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Toggle("Prefer Base USDC Wallet (x402)", isOn: $model.useVeniceWalletX402)

                    if let balance = model.veniceBalance?.usd {
                        LabeledContent("Venice Balance", value: balance.formatted(.currency(code: "USD")))
                    }

                    Button("Refresh Venice Balance & Models") {
                        Task { await model.refreshPrivateCloudCatalogs() }
                    }
                    .disabled(!model.allowedConnections.allowsRemoteAI)
                } header: {
                    Text("Venice AI · Private & TEE")
                } footer: {
                    Text("Keys are stored exclusively in the device-only iOS Keychain (never synced to iCloud).")
                }

                // MARK: - Boundless MPP
                Section {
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
                Section("Privacy & Network") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Direct HTTPS · Ephemeral Sessions", systemImage: "network.badge.shield.half.filled")
                            .font(.regentMedium(14))
                            .foregroundStyle(Color.regentText)
                        Text("On-device Inkling sends 0 bytes over the network. Remote calls to Venice and Boundless use ephemeral direct HTTPS with no cookies or disk cache. To mask your IP address, enable Orbot, WireGuard, or iCloud Private Relay in iOS Settings — Regents inherits system VPN routing automatically.")
                            .font(.regentBody(12))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(.vertical, 4)
                }

                // MARK: - Account
                Section("Regents Account") {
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
                    } else {
                        Button("Sign In with Privy") {
                            dismiss()
                            model.showingSignInSheet = true
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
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
    }

    @ViewBuilder
    private var checkpointActionControls: some View {
        switch model.modelInstallState {
        case .installed(let totalBytes, let fileCount):
            LabeledContent("Installed", value: "\(ByteFormatters.formatBytes(totalBytes)) (\(fileCount) files)")
            if model.engineSnapshot.phase == .ready {
                Button("Eject From RAM") {
                    Task { await model.ejectLocalModel() }
                }
            } else {
                Button("Warm Up Into RAM") {
                    Task { await model.warmUpLocalModel() }
                }
            }
            Button("Verify SHA-256 Integrity") {
                Task { await model.verifyInstalledCheckpoint() }
            }
            Button("Delete Weights", role: .destructive) {
                confirmDeleteWeights = true
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fractionCompleted)
                Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) · \(progress.currentFile)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
            }
            Button("Pause Download") {
                Task { await model.modelManager.pauseDownload() }
            }

        case .checkingManifest:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Fetching checkpoint manifest…")
            }

        case .verifying(let file, let completed, let total):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Verifying (\(completed)/\(total)): \(file)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .lineLimit(1)
            }

        case .paused(let downloaded, _):
            LabeledContent("Partial Download", value: ByteFormatters.formatBytes(downloaded))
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
            Button("Download Inkling 2 Mini (9.45 GB)") {
                Task { await model.modelManager.startDownload() }
            }
            .disabled(!model.hardwareStatus.canRunOnDevice)
        }
    }
}

private struct LocalMemoryEditorSheet: View {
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
                Section {
                    TextEditor(text: $userProfile)
                        .font(.regentBody(14))
                        .frame(minHeight: 110)
                } header: {
                    Text("USER.md (\(userProfile.count)/\(LocalMemoryStore.userLimit))")
                } footer: {
                    Text("Your role, preferences, and style notes. Strictly local to this iPhone.")
                }

                Section {
                    TextEditor(text: $memoryNotes)
                        .font(.regentBody(14))
                        .frame(minHeight: 140)
                } header: {
                    Text("MEMORY.md (\(memoryNotes.count)/\(LocalMemoryStore.memoryLimit))")
                } footer: {
                    Text("Persistent working notes injected ONLY into On-Device Inkling 2 Mini turns — never transmitted to Venice or Boundless.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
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
    }
}
