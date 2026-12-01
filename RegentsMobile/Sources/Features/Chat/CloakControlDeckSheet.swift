import RegentsCore
import RegentsInkling
import SwiftUI
import UniformTypeIdentifiers

/// Native iOS counterpart to Cloak's macOS Menu Bar Panel:
/// answers "What's loaded in RAM?", "What protections are active?", and gives
/// 1-tap Warm Up / Eject / Clear KV / Import Folder / Allowed Connections controls.
struct CloakControlDeckSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showingFolderImporter = false
    @State private var isWarmingUp = false
    @State private var isVerifying = false

    private var snap: InklingRuntimeSnapshot { model.engineSnapshot }

    var body: some View {
        NavigationStack {
            List {
                // MARK: - 1. On-Device Engine & Live Telemetry (Cloak Status + LM Studio RAM Bar)
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(phaseColor)
                                .frame(width: 10, height: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Inkling 2 Mini (Local MLX)")
                                    .font(.regentSemiBold(15))
                                    .foregroundStyle(Color.regentText)
                                Text(snap.phase.label)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(phaseColor)
                            }
                            Spacer()
                            thermalBadge
                        }

                        // Live RAM gauge
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("App Memory")
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                Spacer()
                                Text(String(
                                    format: "%.2f GB active · %.2f GB peak / %.1f GB RAM",
                                    snap.footprintCurrentGB,
                                    snap.footprintPeakGB,
                                    snap.physicalMemoryGB
                                ))
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentText)
                            }
                            ProgressView(value: min(1.0, snap.footprintCurrentGB / max(snap.physicalMemoryGB, 1.0)))
                                .tint(ramBarColor)
                        }

                        // Live KV cache & speed strip
                        HStack(spacing: 12) {
                            telemetryChip(
                                title: "KV Cache",
                                value: "\(snap.kvCacheTokens) tok"
                            )
                            if let tps = snap.lastTokensPerSecond, tps > 0 {
                                telemetryChip(
                                    title: "Decode",
                                    value: String(format: "%.1f tok/s", tps)
                                )
                            }
                            if let hit = snap.coldExpertHitRate {
                                telemetryChip(
                                    title: "Expert Hit",
                                    value: String(format: "%.0f%%", hit * 100)
                                )
                            }
                        }

                        // Warm Up / Eject / Clear KV buttons
                        HStack(spacing: 8) {
                            if snap.phase == .ready || snap.phase == .generating {
                                Button {
                                    Task { await model.ejectLocalModel() }
                                } label: {
                                    Label("Eject RAM", systemImage: "eject.fill")
                                }
                                .buttonStyle(RegentSecondaryButtonStyle())

                                Button {
                                    Task { await model.clearLocalKVCache() }
                                } label: {
                                    Label("Clear KV", systemImage: "trash")
                                }
                                .buttonStyle(RegentSecondaryButtonStyle())
                            } else {
                                Button {
                                    Task {
                                        isWarmingUp = true
                                        await model.warmUpLocalModel()
                                        isWarmingUp = false
                                    }
                                } label: {
                                    if isWarmingUp || snap.phase == .loading {
                                        ProgressView().tint(Color.regentOnAccent)
                                    } else {
                                        Label("Load into RAM", systemImage: "bolt.fill")
                                    }
                                }
                                .buttonStyle(RegentPrimaryButtonStyle())
                                .disabled(
                                    isWarmingUp
                                        || (!model.hardwareStatus.isSimulatorMock
                                            && (!model.hardwareStatus.canRunOnDevice || !model.modelInstallState.isInstalled))
                                )
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Local Runtime")
                }

                // MARK: - 2. Checkpoint Storage (Download / Import Local Folder / Verify)
                Section {
                    checkpointSummaryRow

                    Button {
                        showingFolderImporter = true
                    } label: {
                        Label("Import Checkpoint Folder from Files…", systemImage: "folder.badge.plus")
                    }

                    if model.modelInstallState.isInstalled {
                        Button {
                            Task {
                                isVerifying = true
                                await model.verifyInstalledCheckpoint()
                                isVerifying = false
                            }
                        } label: {
                            HStack {
                                Label("Verify SHA-256 Integrity", systemImage: "checkmark.seal")
                                Spacer()
                                if isVerifying {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isVerifying)
                    }
                } header: {
                    Text("Model Weights (9.45 GB · 72 Files)")
                } footer: {
                    Text("Already downloaded Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB on your Mac? AirDrop or copy the folder to Files on this iPhone and import it directly.")
                }

                // MARK: - 3. Cloak Allowed Connections Policy & Privacy Shield
                Section {
                    Picker("Allowed Connections", selection: $model.allowedConnections) {
                        ForEach(AllowedConnectionsPolicy.allCases) { policy in
                            Label(policy.shortTitle, systemImage: policy.symbol).tag(policy)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(model.allowedConnections.summary)
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)

                    Toggle("Privacy Shield (Secret Tripwire + Aliases)", isOn: $model.privacyShieldPolicy.blockSecrets)
                        .onChange(of: model.privacyShieldPolicy.blockSecrets) { _, newValue in
                            model.privacyShieldPolicy.maskEntities = newValue
                        }

                    Toggle("Review Cloud Requests Before Sending", isOn: $model.reviewBeforeCloudSend)
                        .disabled(!model.allowedConnections.allowsRemoteAI)
                } header: {
                    Text("Cloak Security Profile")
                }

                // MARK: - 4. Active Guarantees for Current Thread
                if let thread = model.activeThread {
                    let guarantees = ActiveGuarantee.evaluate(
                        route: thread.route,
                        policy: model.allowedConnections,
                        shieldEnabled: model.privacyShieldPolicy.isActive,
                        reviewBeforeCloudSend: model.reviewBeforeCloudSend,
                        hasLocalMemory: !model.localMemory.isEmpty,
                        toolsEnabled: thread.toolsEnabled
                    )
                    Section("Active Guarantees · This Thread") {
                        ForEach(guarantees) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.symbol)
                                    .foregroundStyle(item.isStrong ? Color.regentSuccess : Color.regentWarning)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.regentMedium(13))
                                        .foregroundStyle(Color.regentText)
                                    Text(item.detail)
                                        .font(.regentBody(12))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                // MARK: - 5. Quick Funds Snapshot
                Section("Balances") {
                    LabeledContent(
                        "Base Wallet USDC",
                        value: model.primaryHoldings.map { "$\($0.usdcBalance)" } ?? (model.isSignedIn ? "$0.00" : "Not signed in")
                    )
                    if let veniceUSD = model.veniceBalance?.usd {
                        LabeledContent("Venice Cloud", value: veniceUSD.formatted(.currency(code: "USD")))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.regentBg)
            .navigationTitle("Control Deck")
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
        }
    }

    private var phaseColor: Color {
        switch snap.phase {
        case .ready: .regentSuccess
        case .generating, .loading: .regentAccent
        case .unloaded: .regentTextMuted
        case .failed: .regentError
        }
    }

    private var ramBarColor: Color {
        let ratio = snap.footprintCurrentGB / max(snap.physicalMemoryGB, 1.0)
        if ratio > 0.72 { return .regentError }
        if ratio > 0.55 { return .regentWarning }
        return .regentAccent
    }

    private var thermalBadge: some View {
        let color: Color = switch snap.thermalLabel {
        case "Nominal": .regentSuccess
        case "Fair": .regentAccent
        case "Warm": .regentWarning
        default: .regentError
        }
        return Text(snap.thermalLabel)
            .font(.regentMono(10, relativeTo: .caption2))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }

    private func telemetryChip(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.regentMono(10, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
            Text(value)
                .font(.regentMono(12, relativeTo: .caption))
                .foregroundStyle(Color.regentText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.regentSurfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var checkpointSummaryRow: some View {
        switch model.modelInstallState {
        case .installed(let totalBytes, let count):
            HStack {
                Label("\(ByteFormatters.formatBytes(totalBytes)) · \(count) files installed", systemImage: "checkmark.circle.fill")
                    .font(.regentMedium(13))
                    .foregroundStyle(Color.regentSuccess)
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fractionCompleted)
                HStack {
                    Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes))")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Button("Pause") {
                        Task { await model.modelManager.pauseDownload() }
                    }
                }
            }
        case .verifying(let file, let done, let total):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Verifying \(done)/\(total): \(file)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .lineLimit(1)
            }
        case .paused(let bytes, _):
            HStack {
                Text("Paused (\(ByteFormatters.formatBytes(bytes)) saved)")
                    .font(.regentBody(13))
                    .foregroundStyle(Color.regentWarning)
                Spacer()
                Button("Resume") {
                    Task { await model.modelManager.startDownload() }
                }
            }
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 6) {
                Text(msg).font(.regentBody(12)).foregroundStyle(Color.regentError)
                Button("Retry Download") {
                    Task { await model.modelManager.startDownload() }
                }
            }
        case .checkingManifest:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Fetching Hugging Face manifest…")
            }
        case .notInstalled:
            HStack {
                Text("Not downloaded yet")
                    .font(.regentBody(13))
                    .foregroundStyle(Color.regentTextMuted)
                Spacer()
                Button("Download (9.45 GB)") {
                    Task { await model.modelManager.startDownload() }
                }
                .disabled(!model.hardwareStatus.canRunOnDevice)
            }
        }
    }
}
