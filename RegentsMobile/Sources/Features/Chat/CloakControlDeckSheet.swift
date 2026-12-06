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
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var dialSize: CGFloat = 138
    @State private var commandCount = 0
    @State private var showingFolderImporter = false
    @State private var isVerifying = false

    private var snap: InklingRuntimeSnapshot { model.engineSnapshot }

    var body: some View {
        NavigationStack {
            List {
                // MARK: - 1. On-Device Engine & Live Telemetry (Cloak Status + LM Studio RAM Bar)
                RegentSection {
                    VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
                        HStack(spacing: RegentSpacing.sm) {
                            Image(systemName: snap.phase.hasLoadedWeights ? "cpu.fill" : "cpu")
                                .font(.regentIconLarge)
                                .foregroundStyle(phaseColor)
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                                .symbolEffect(.pulse, options: .nonRepeating, isActive: !reduceMotion && snap.phase == .loading)
                                .frame(width: 40, height: 40)
                                .background(Color.regentTintFill(phaseColor), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("Inkling 2 Mini")
                                    .font(.regentDisplay(20, relativeTo: .title3))
                                    .lineLimit(1)
                                    .foregroundStyle(.regentText)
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
                            ? AnyLayout(VStackLayout(spacing: RegentSpacing.compact))
                            : AnyLayout(HStackLayout(spacing: RegentSpacing.compact))
                        controls {
                            if snap.phase.hasLoadedWeights {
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
                                InklingWarmUpControl(model: model)
                                    .buttonStyle(RegentPrimaryButtonStyle())
                                    .disabled(!model.hardwareStatus.isSimulatorMock
                                              && (!model.hardwareStatus.canRunOnDevice || !model.modelInstallState.isInstalled))
                            }
                        }
                    }
                    .padding(.vertical, RegentSpacing.compact)
                } header: {
                    Text("Local Runtime")
                }

                // MARK: - 3. Cloak Allowed Connections Policy & Privacy Shield
                RegentSection {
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
                        .regentAccentTint()
                        .onChange(of: model.privacyShieldPolicy.blockSecrets) { _, newValue in
                            model.privacyShieldPolicy.maskEntities = newValue
                        }

                    Text("Blocks secrets and replaces identifying details with reversible aliases.")
                        .font(.regentBody(12, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)

                    Toggle("Review before sending to cloud", isOn: $model.reviewBeforeCloudSend)
                        .regentAccentTint()
                        .disabled(!model.allowedConnections.allowsRemoteAI)
                } header: {
                    Text("Privacy & connections")
                }

                // MARK: - 2. Checkpoint Storage (Download / Import Local Folder / Verify)
                RegentSection {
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
                    Text("A first install needs 13 GB free. You can also import an existing checkpoint folder from Files.")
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
                    RegentSection("Active Guarantees · This Thread") {
                        ForEach(guarantees) { item in
                            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                                Image(systemName: item.symbol)
                                    .foregroundStyle(item.isStrong ? Color.regentSuccess : Color.regentWarning)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(item.title)
                                        .font(.regentMedium(13))
                                        .foregroundStyle(.regentText)
                                    Text(item.detail)
                                        .font(.regentBody(12))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                            }
                            .padding(.vertical, RegentSpacing.xxxs)
                        }
                    }
                }

                RegentSection("Hardware") {
                    Text(model.hardwareStatus.summaryText)
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                }

                // MARK: - 5. Quick Funds Snapshot
                RegentSection("Balances") {
                    LabeledContent(
                        "Base Wallet USDC",
                        value: model.primaryHoldings.map { "$\($0.usdcBalance)" } ?? (model.isSignedIn ? "$0.00" : "Not signed in")
                    )
                    if let veniceUSD = model.veniceCreditUSD {
                        LabeledContent("Venice Cloud", value: veniceUSD.formatted(.currency(code: "USD")))
                    }
                }
            }
            .regentGroupedList(.plain)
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
        return VStack(spacing: RegentSpacing.xxxs) {
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color.regentTrack, style: stroke)
                Circle().trim(from: 0, to: 0.75 * active)
                    .stroke(memoryColor, style: stroke)
                Circle().trim(from: max(0, 0.75 * peak - 0.002), to: min(0.75, 0.75 * peak + 0.002))
                    .stroke(.regentText, lineWidth: 13)
            }
            .rotationEffect(.degrees(135))
            .frame(width: min(dialSize, 220), height: min(dialSize, 220))
            .overlay {
                VStack(spacing: RegentSpacing.xxxs) {
                    Text(snap.footprintCurrentGB, format: .number.precision(.fractionLength(2)))
                        .font(.regentNumeral(32, relativeTo: .title))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text("GB active").font(.regentBody(12, relativeTo: .caption))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, RegentSpacing.cardInset)
            }
            Text(String(format: "%.2f GB peak", snap.footprintPeakGB))
                .font(.regentBody(12, relativeTo: .caption).monospacedDigit())
                .foregroundStyle(Color.regentTextMuted)
            Text(String(format: "of %.1f GB RAM", snap.physicalMemoryGB))
                .font(.regentBody(11, relativeTo: .caption2).monospacedDigit())
                .foregroundStyle(Color.regentTextMuted)
        }
        .animation(reduceMotion ? nil : RegentMotion.standard, value: active)
        .animation(reduceMotion ? nil : RegentMotion.standard, value: peak)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "Memory, %.2f gigabytes active, %.2f peak of %.1f gigabytes", snap.footprintCurrentGB, snap.footprintPeakGB, snap.physicalMemoryGB))
    }

    private var telemetryReadings: some View {
        RegentHairlines {
            telemetryStat(title: "KV Cache", value: "\(snap.kvCacheTokens.formatted()) tok")
            telemetryStat(title: "Decode", value: snap.lastTokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "—")
            telemetryStat(title: "Expert Hit", value: snap.coldExpertHitRate.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
        }
    }

    private var phaseColor: Color {
        switch snap.phase {
        case .ready: .regentSuccess
        case .generating, .preparingPrompt, .loading: chapter.key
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
        case "Fair": chapter.key
        case "Warm": .regentWarning
        default: .regentError
        }
        return Text(snap.thermalLabel)
            .font(.regentMono(10, relativeTo: .caption2))
            .foregroundStyle(color)
            .padding(.horizontal, RegentSpacing.compact)
            .padding(.vertical, RegentSpacing.xxs)
            .background(Color.regentTintFill(color), in: Capsule())
    }

    private func telemetryStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            Text(title)
                .font(.regentMono(10, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
            Text(value)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .font(.regentNumeral(20, relativeTo: .title3))
                .foregroundStyle(.regentText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, RegentSpacing.compact)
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
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ProgressView(value: progress.fractionCompleted)
                    .regentAccentTint()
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
            HStack(spacing: RegentSpacing.compact) {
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
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text(msg).font(.regentBody(12)).foregroundStyle(Color.regentError)
                Button("Retry Download") {
                    Task { await model.modelManager.startDownload() }
                }
            }
        case .checkingManifest:
            HStack(spacing: RegentSpacing.compact) {
                ProgressView().controlSize(.small)
                Text("Fetching Hugging Face manifest…")
            }
        case .notInstalled:
            HStack {
                Text("Download Inkling for offline chat")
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
