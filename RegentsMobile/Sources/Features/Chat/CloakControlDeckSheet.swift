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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var dialSize: CGFloat = 138
    @State private var commandCount = 0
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
                            Image(systemName: snap.phase == .ready || snap.phase == .generating ? "cpu.fill" : "cpu")
                                .font(.title3)
                                .foregroundStyle(phaseColor)
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                                .symbolEffect(.pulse, options: .nonRepeating, isActive: !reduceMotion && snap.phase == .loading)
                                .frame(width: 40, height: 40)
                                .background(phaseColor.opacity(0.10), in: RoundedRectangle(cornerRadius: RegentRadius.control))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Inkling 2 Mini")
                                    .font(.regentSemiBold(19, relativeTo: .title3))
                                    .foregroundStyle(Color.regentText)
                                Text(snap.phase.label)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(phaseColor)
                            }
                            Spacer()
                            thermalBadge
                        }

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: RegentSpacing.md) {
                                memoryGauge
                                telemetryReadings
                            }
                            VStack(spacing: RegentSpacing.md) {
                                memoryGauge
                                telemetryReadings
                            }
                        }
                        .frame(maxWidth: .infinity)

                        // Warm Up / Eject / Clear KV buttons
                        let controls = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 8))
                            : AnyLayout(HStackLayout(spacing: 8))
                        controls {
                            if snap.phase == .ready || snap.phase == .generating {
                                Button {
                                    commandCount += 1
                                    Task { await model.ejectLocalModel() }
                                } label: {
                                    Label("Eject RAM", systemImage: "eject.fill")
                                }
                                .buttonStyle(RegentSecondaryButtonStyle())

                                Button {
                                    commandCount += 1
                                    Task { await model.clearLocalKVCache() }
                                } label: {
                                    Label("Clear KV", systemImage: "trash")
                                }
                                .buttonStyle(RegentSecondaryButtonStyle())
                            } else {
                                Button {
                                    commandCount += 1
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
                    .padding(.vertical, 8)
                } header: {
                    Text("Local Runtime")
                }

                // MARK: - 3. Cloak Allowed Connections Policy & Privacy Shield
                Section {
                    Picker("Allowed Connections", selection: $model.allowedConnections) {
                        ForEach(AllowedConnectionsPolicy.allCases) { policy in
                            Label(policy.shortTitle, systemImage: policy.symbol).tag(policy)
                        }
                    }
                    .pickerStyle(.menu)

                    Text(model.allowedConnections.summary)
                        .font(.regentBody(12))
                        .foregroundStyle(Color.regentTextMuted)

                    Toggle("Privacy Shield", isOn: $model.privacyShieldPolicy.blockSecrets)
                        .onChange(of: model.privacyShieldPolicy.blockSecrets) { _, newValue in
                            model.privacyShieldPolicy.maskEntities = newValue
                        }

                    Text("Blocks secrets and replaces identifying details with reversible aliases.")
                        .font(.regentBody(12, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)

                    Toggle("Review before sending to cloud", isOn: $model.reviewBeforeCloudSend)
                        .disabled(!model.allowedConnections.allowsRemoteAI)
                } header: {
                    Text("Privacy & connections")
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
                    Text("Model weights · 9.45 GB")
                } footer: {
                    Text("Import an existing checkpoint folder from Files, or download the 72 model files here.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!model.allowsLiveActions)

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

                Section("Hardware") {
                    Text(model.hardwareStatus.summaryText)
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                }

                // MARK: - 5. Quick Funds Snapshot
                Section("Balances") {
                    LabeledContent(
                        "Base Wallet USDC",
                        value: model.primaryHoldings.map { "$\($0.usdcBalance)" } ?? (model.isSignedIn ? "$0.00" : "Not signed in")
                    )
                    if let veniceUSD = model.veniceCreditUSD {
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
        .sensoryFeedback(.impact(weight: .light), trigger: commandCount)
        .sensoryFeedback(.selection, trigger: model.privacyShieldPolicy.blockSecrets)
        .regentSheet()
    }

    private var memoryGauge: some View {
        let capacity = max(snap.physicalMemoryGB, 0.01)
        let active = min(max(snap.footprintCurrentGB / capacity, 0), 1)
        let peak = min(max(snap.footprintPeakGB / capacity, 0), 1)
        let stroke = StrokeStyle(lineWidth: 9, lineCap: .round)
        return VStack(spacing: 2) {
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color.regentBorder, style: stroke)
                Circle().trim(from: 0, to: 0.75 * active)
                    .stroke(memoryColor, style: stroke)
                Circle().trim(from: max(0, 0.75 * peak - 0.002), to: min(0.75, 0.75 * peak + 0.002))
                    .stroke(Color.regentText, lineWidth: 13)
            }
            .rotationEffect(.degrees(135))
            .frame(width: min(dialSize, 220), height: min(dialSize, 220))
            .overlay {
                VStack(spacing: 2) {
                    Text(snap.footprintCurrentGB, format: .number.precision(.fractionLength(2)))
                        .font(.regentDisplay(29, relativeTo: .title))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text("GB active").font(.caption)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
            }
            Text(String(format: "%.2f GB peak", snap.footprintPeakGB))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.regentTextMuted)
            Text(String(format: "of %.1f GB RAM", snap.physicalMemoryGB))
                .font(.caption2.monospacedDigit())
        }
        .animation(reduceMotion ? nil : RegentMotion.standard, value: active)
        .animation(reduceMotion ? nil : RegentMotion.standard, value: peak)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "Memory, %.2f gigabytes active, %.2f peak of %.1f gigabytes", snap.footprintCurrentGB, snap.footprintPeakGB, snap.physicalMemoryGB))
    }

    private var telemetryReadings: some View {
        VStack(alignment: .leading, spacing: 6) {
            telemetryChip(title: "KV Cache", value: "\(snap.kvCacheTokens.formatted()) tok")
            telemetryChip(title: "Decode", value: snap.lastTokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "—")
            telemetryChip(title: "Expert Hit", value: snap.coldExpertHitRate.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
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

    private var memoryColor: Color {
        let ratio = snap.footprintCurrentGB / max(snap.physicalMemoryGB, 1.0)
        if snap.thermalLabel == "Hot" || ratio > 0.72 { return .regentError }
        if snap.thermalLabel == "Warm" || ratio > 0.55 { return .regentWarning }
        return .regentSuccess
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
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .font(.regentMono(12, relativeTo: .caption))
                .foregroundStyle(Color.regentText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.regentSurfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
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
                    .fixedSize(horizontal: false, vertical: true)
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
