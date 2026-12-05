import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import SwiftUI

struct ModelPickerSheet: View {
    @Bindable var model: AppModel
    let threadID: UUID
    let currentRoute: InferenceRoute

    @Environment(\.dismiss) private var dismiss
    @State private var pickedRoute = 0
    @State private var selectedEffort: ReasoningEffort

    init(model: AppModel, threadID: UUID, currentRoute: InferenceRoute) {
        self.model = model
        self.threadID = threadID
        self.currentRoute = currentRoute
        if case .onDeviceInkling(let effort) = currentRoute {
            _selectedEffort = State(initialValue: effort)
        } else {
            _selectedEffort = State(initialValue: .medium)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Section 1: On-Device Inkling-2-Mini
                RegentSection {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Inkling 2 Mini")
                                    .font(.regentDisplay(20, relativeTo: .title3))
                                    .lineLimit(1)
                                    .foregroundStyle(Color.regentText)
                                Text(localRuntimeDescription)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentSuccess)
                            }
                            Spacer()
                            if case .onDeviceInkling = currentRoute {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.regentAccent)
                            }
                        }

                        ReasoningEffortPicker(selection: $selectedEffort)

                        checkpointStatusRow
                            .disabled(!model.allowsLiveActions)

                        Button("Use Inkling 2 Mini (\(selectedEffort.label))") {
                            pickedRoute += 1
                            model.requestRouteChange(.onDeviceInkling(effort: selectedEffort), for: threadID)
                            dismiss()
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                        .disabled(!model.hardwareStatus.canRunOnDevice && !model.hardwareStatus.isSimulatorMock)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("On-device")
                }

                // MARK: - Section 2: Venice Private & TEE
                RegentSection {
                    if !model.allowedConnections.allowsRemoteAI {
                        Label(
                            "Blocked by 'On this iPhone only' policy. Switch Allowed Connections in Control Deck or Settings.",
                            systemImage: "lock.iphone"
                        )
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentWarning)
                    } else if model.veniceModels.isEmpty {
                        HStack {
                            if model.isLoadingCloudCatalogs {
                                ProgressView().controlSize(.small)
                                Text("Loading Venice Private & TEE catalog…")
                                    .font(.regentBody(13))
                                    .foregroundStyle(Color.regentTextMuted)
                            } else {
                                Text("Could not load Venice catalog.")
                                    .font(.regentBody(13))
                                    .foregroundStyle(Color.regentTextMuted)
                                Spacer()
                                Button("Retry") {
                                    Task { await model.refreshPrivateCloudCatalogs() }
                                }
                                .disabled(!model.allowsLiveActions)
                            }
                        }
                    } else {
                        ForEach(model.veniceModels.prefix(20)) { item in
                            Button {
                                pickedRoute += 1
                                model.requestRouteChange(
                                    .venice(modelID: item.id, modelName: item.name, tier: item.tier),
                                    for: threadID
                                )
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(item.name)
                                                .font(.regentDisplay(17, relativeTo: .headline))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                                .foregroundStyle(Color.regentText)
                                            Text(item.tier.label)
                                                .font(.regentMono(10, relativeTo: .caption2))
                                                .foregroundStyle(item.tier == .tee ? Color.regentSuccess : Color.regentAccent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background((item.tier == .tee ? Color.regentSuccess : Color.regentAccent).opacity(0.14))
                                                .clipShape(Capsule())
                                        }
                                        Text("\(item.contextTokens / 1024)K ctx · \(item.inputUSDPerMillion.formatted(.currency(code: "USD")))/M in · \(item.outputUSDPerMillion.formatted(.currency(code: "USD")))/M out")
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentTextMuted)
                                    }
                                    Spacer()
                                    if case .venice(let activeID, _, _) = currentRoute, activeID == item.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.regentAccent)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Venice · Private & TEE")
                } footer: {
                    Text("Zero prompt retention + Privacy Shield. Authenticate with a Venice API key or your Base USDC wallet (x402) in Settings.")
                }

                // MARK: - Section 3: Boundless MPP
                RegentSection {
                    if !model.allowedConnections.allowsRemoteAI {
                        Label("Blocked by 'On this iPhone only' policy.", systemImage: "lock.iphone")
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentWarning)
                    } else if model.boundlessModels.isEmpty {
                        Text(model.isLoadingCloudCatalogs ? "Loading Boundless /mpp/v1/models…" : "No Boundless models fetched yet.")
                            .font(.regentBody(13))
                            .foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(model.boundlessModels.prefix(20)) { item in
                            Button {
                                pickedRoute += 1
                                model.requestRouteChange(
                                    .boundless(modelID: item.id, modelName: item.displayName),
                                    for: threadID
                                )
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.displayName)
                                            .font(.regentDisplay(17, relativeTo: .headline))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .foregroundStyle(Color.regentText)
                                        Text(String(format: "%@ · $%.2f/M in · $%.2f/M out", item.id, item.inputUSDPerMillion, item.outputUSDPerMillion))
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentTextMuted)
                                    }
                                    Spacer()
                                    if case .boundless(let activeID, _) = currentRoute, activeID == item.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.regentAccent)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Boundless MPP")
                } footer: {
                    Text("Accountless per-request inference. Configure your Boundless / Cloak gateway in Settings.")
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Select Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refreshPrivateCloudCatalogs() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(!model.allowsLiveActions || model.isLoadingCloudCatalogs || !model.allowedConnections.allowsRemoteAI)
                    .accessibilityLabel("Refresh cloud models")
                }
            }
        }
        .sensoryFeedback(.selection, trigger: pickedRoute)
        .presentationDetents([.fraction(0.82), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .presentationBackground(Color.regentBg)
    }

    private var localRuntimeDescription: String {
        switch model.hardwareStatus {
        case .supported:
            "Local Apple Silicon MLX runtime"
        case .simulatorMock:
            "On-device model preview"
        case .unsupported:
            "Requires an iPhone with Metal and 8 GB of memory"
        }
    }

    @ViewBuilder
    private var checkpointStatusRow: some View {
        switch model.modelInstallState {
        case .installed(let totalBytes, let fileCount):
            HStack {
                Label(
                    "Installed (\(ByteFormatters.formatBytes(totalBytes)) · \(fileCount) files)",
                    systemImage: "checkmark.seal.fill"
                )
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(Color.regentSuccess)
                Spacer()
            }
            InklingWarmUpControl(model: model)
                .buttonStyle(.bordered)
                .controlSize(.small)

        case .checkingManifest:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking Hugging Face manifest…")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fractionCompleted)
                    .tint(Color.regentAccent)
                HStack {
                    Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) (\(progress.completedFiles)/\(progress.totalFiles))")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Button("Pause") {
                        Task { await model.modelManager.pauseDownload() }
                    }
                    .font(.regentMedium(12))
                }
            }

        case .verifying(let file, let completed, let total):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Verifying SHA-256 (\(completed)/\(total)): \(file)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .paused(let downloaded, _):
            HStack {
                Text("Paused (\(ByteFormatters.formatBytes(downloaded)) saved)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentWarning)
                Spacer()
                Button("Resume") {
                    Task { await model.modelManager.startDownload() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.regentBody(12))
                    .foregroundStyle(Color.regentError)
                Button("Retry Download") {
                    Task { await model.modelManager.startDownload() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .notInstalled:
            HStack {
                Text("Offline chat · 9.45 GB download. A first install needs 13 GB free.")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                Spacer()
                Button("Download") {
                    Task { await model.modelManager.startDownload() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.hardwareStatus.canRunOnDevice)
            }
        }
    }
}


/// Shared feedback for an installed checkpoint in the picker, Settings and Control Deck.
struct InklingWarmUpControl: View {
    @Bindable var model: AppModel

    var body: some View {
        let runtime = model.engineSnapshot
        switch runtime.phase {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(runtime.loadProgress ?? "Loading model…")
            }
            .accessibilityElement(children: .combine)
        case .ready, .preparingPrompt, .generating:
            Label("Loaded into RAM", systemImage: "checkmark.circle")
                .foregroundStyle(Color.regentSuccess)
        case .unloaded, .failed:
            VStack(alignment: .leading, spacing: 6) {
                Button("Warm Up") { Task { await model.warmUpLocalModel() } }
                if case .failed(let detail) = runtime.phase {
                    Text(detail)
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
