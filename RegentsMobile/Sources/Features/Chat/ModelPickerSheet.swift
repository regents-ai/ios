import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import SwiftUI

struct ModelPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    let threadID: UUID, currentRoute: InferenceRoute
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @State private var pickedRoute = 0
    @State private var selectedEffort: ReasoningEffort
    @State private var cellularConfirmModel: OnDeviceModelID?

    init(threadID: UUID, currentRoute: InferenceRoute) {
        self.threadID = threadID; self.currentRoute = currentRoute
        _selectedEffort = State(initialValue: currentRoute.onDeviceEffort ?? .medium)
    }

    var body: some View {
        NavigationStack {
            List {
                RegentSection {
                    let isHybridSelected = currentRoute.isHybridAuto
                    modelRow(
                        title: "Auto (Hybrid Cascade)",
                        subtitle: hybridCascadeSubtitle,
                        badge: preferences.allowedConnections == .localOnly ? "Local-First" : "Smart Cascade",
                        badgeTone: .regentSuccess,
                        selected: isHybridSelected,
                        check: "checkmark.circle.fill"
                    ) {
                        selectRoute(.hybridAuto(effort: selectedEffort, preferredDesktopModel: nil))
                    }
                } header: { Text("Hybrid Auto") }.unboxed()

                RegentSection {
                    onDeviceModelCard(
                        modelID: .nanbeige43_3B,
                        title: "Nanbeige 4.3 3B",
                        badge: "Recommended",
                        subtitle: "4.17B looped reasoning · 3.20 GB · Apache-2.0 · QAT 4-bit MLX",
                        isSelected: { if case .onDeviceNanbeige = currentRoute { return true }; return false }(),
                        route: .onDeviceNanbeige(effort: selectedEffort)
                    )
                    onDeviceModelCard(
                        modelID: .inkling2Mini,
                        title: "Inkling 2 Mini",
                        badge: nil,
                        subtitle: "Split-quant MoE · 9.45 GB · \(localRuntimeDescription)",
                        isSelected: { if case .onDeviceInkling = currentRoute { return true }; return false }(),
                        route: .onDeviceInkling(effort: selectedEffort)
                    )
                } header: { Text("On-device") }.unboxed()

                RegentSection {
                    if cloak.isPairedAndConfirmed {
                        let desktopLabel = cloak.pairedDeviceName
                        let isDefaultSelected: Bool = {
                            if case .cloakMac(let name) = currentRoute {
                                return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name == desktopLabel
                            }
                            return false
                        }()
                        modelRow(title: desktopLabel, subtitle: "Runs active model on your \(cloak.pairedPlatform.label) via Cloak Mesh SSE · respects approved folders & security profile",
                                 badge: "\(cloak.pairedPlatform.shortLabel) · \(cloak.activeRoute.shortLabel)", badgeTone: .regentSuccess, selected: isDefaultSelected, check: "checkmark.circle.fill") {
                            selectRoute(.cloakMac(modelName: ""))
                        }
                        if cloak.isLoadingRemoteModels && cloak.remoteModels.isEmpty {
                            HStack(spacing: RegentSpacing.compact) {
                                ProgressView().controlSize(.small)
                                Text("Loading models from \(desktopLabel)…").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                            }
                        } else {
                            ForEach(cloak.remoteModels) { remote in
                                let isSelected: Bool = {
                                    if case .cloakMac(let activeID) = currentRoute { return activeID == remote.id }
                                    return false
                                }()
                                let metaParts = [
                                    remote.quant,
                                    remote.sizeBytes > 0 ? ByteFormatters.formatBytes(remote.sizeBytes) : nil,
                                    remote.capabilities.isEmpty ? nil : remote.capabilities.prefix(3).joined(separator: " · "),
                                ].compactMap { $0 }
                                modelRow(
                                    title: remote.pinned ? "★ \(remote.name)" : remote.name,
                                    subtitle: metaParts.isEmpty ? remote.id : metaParts.joined(separator: " · "),
                                    badge: remote.loaded ? "Loaded" : (remote.family.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mesh" : remote.family),
                                    badgeTone: remote.loaded ? .regentSuccess : chapter.key,
                                    selected: isSelected
                                ) {
                                    selectRoute(.cloakMac(modelName: remote.id))
                                }
                            }
                        }
                    } else {
                        RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm) {
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("Cloak Desktop").font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText)
                                Text("Pair Cloak on macOS, Windows, or Linux to run larger local models over LAN Wi-Fi or Tailscale.")
                                    .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                            }
                        } trailing: { Button("Pair") { router.presentAfterDismiss(.controlDeck) }.buttonStyle(.bordered).controlSize(.small) }
                    }
                } header: { Text("Cloak Desktop · Mesh") }.unboxed()

                RegentSection {
                    if !preferences.allowedConnections.allowsRemoteAI {
                        policyBlockedLabel("Blocked by 'On this iPhone only' policy. Switch Allowed Connections in Control Deck or Settings.")
                    } else if chat.veniceModels.isEmpty {
                        HStack {
                            if chat.isLoadingCloudCatalogs {
                                ProgressView().controlSize(.small)
                                Text("Loading Venice Private & TEE catalog…").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                            } else {
                                Text("Could not load Venice catalog.").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted); Spacer()
                                Button("Retry") { Task { await chat.refreshPrivateCloudCatalogs() } }.disabled(!preferences.allowsLiveActions)
                            }
                        }
                    } else {
                        ForEach(chat.veniceModels.prefix(20)) { item in
                            let isSelected = { if case .venice(let activeID, _, _) = currentRoute { return activeID == item.id }; return false }()
                            modelRow(title: item.name,
                                     subtitle: "\(item.contextTokens / 1024)K ctx · \(item.inputUSDPerMillion.formatted(.currency(code: "USD")))/M in · \(item.outputUSDPerMillion.formatted(.currency(code: "USD")))/M out",
                                     badge: item.tier.label, badgeTone: item.tier == .tee ? .regentSuccess : chapter.key, selected: isSelected) {
                                selectRoute(.venice(modelID: item.id, modelName: item.name, tier: item.tier))
                            }
                        }
                    }
                } header: { Text("Venice · Private & TEE") } footer: {
                    Text("Zero prompt retention + Privacy Shield. Authenticate with a Venice API key or your Base USDC wallet (x402) in Settings.")
                }.unboxed()

                RegentSection {
                    if !preferences.allowedConnections.allowsRemoteAI {
                        policyBlockedLabel("Blocked by 'On this iPhone only' policy.")
                    } else if chat.boundlessModels.isEmpty {
                        Text(chat.isLoadingCloudCatalogs ? "Loading Boundless /mpp/v1/models…" : "No Boundless models fetched yet.").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(chat.boundlessModels.prefix(20)) { item in
                            let isSelected = { if case .boundless(let activeID, _) = currentRoute { return activeID == item.id }; return false }()
                            modelRow(title: item.displayName, subtitle: String(format: "%@ · $%.2f/M in · $%.2f/M out", item.id, item.inputUSDPerMillion, item.outputUSDPerMillion),
                                     badge: nil, badgeTone: chapter.key, selected: isSelected) { selectRoute(.boundless(modelID: item.id, modelName: item.displayName)) }
                        }
                    }
                } header: { Text("Boundless MPP") } footer: {
                    Text("Accountless per-request inference. Configure your Boundless / Cloak gateway in Settings.")
                }.unboxed()
            }
            .regentGroupedList(.plain).navigationTitle("Select Model").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                    RegentHelpButton(topic: .modelPicker)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            if cloak.isPairedAndConfirmed { _ = try? await cloak.fetchRemoteModels() }
                            if preferences.allowedConnections.allowsRemoteAI { await chat.refreshPrivateCloudCatalogs() }
                        }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(!preferences.allowsLiveActions || chat.isLoadingCloudCatalogs || cloak.isLoadingRemoteModels || (!preferences.allowedConnections.allowsRemoteAI && !cloak.isPairedAndConfirmed))
                        .accessibilityLabel("Refresh available models")
                }
            }
            .task {
                if cloak.isPairedAndConfirmed, cloak.remoteModels.isEmpty, preferences.allowsLiveActions {
                    _ = try? await cloak.fetchRemoteModels()
                }
            }
            .confirmationDialog(
                "Download \(cellularConfirmModel?.sizeLabel ?? "model") on Cellular?",
                isPresented: Binding(
                    get: { cellularConfirmModel != nil },
                    set: { if !$0 { cellularConfirmModel = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = cellularConfirmModel {
                    Button("Download Anyway") { Task { await chat.manager(for: target).startDownload(networkPolicy: .allowMetered) } }
                }
                Button("Wait for Wi-Fi", role: .cancel) {}
            } message: {
                if let target = cellularConfirmModel {
                    Text("\(target.displayName) is \(target.sizeLabel). Downloading on cellular or Low Data Mode may incur carrier charges.")
                }
            }
        }.sensoryFeedback(.selection, trigger: pickedRoute).regentSheet(detents: [.fraction(0.82), .large])
    }

    private var hybridCascadeSubtitle: String {
        if preferences.allowedConnections == .localOnly {
            return "Paired Desktop (LAN) → On-Device MLX (Nanbeige 4.3 / Inkling). Cloud & Tailscale blocked."
        }
        return "Paired Desktop (LAN/Tailscale) → On-Device MLX → Privacy-Shielded Cloud."
    }

    private func selectRoute(_ route: InferenceRoute) {
        pickedRoute += 1
        router.runAfterDismiss { chat.requestRouteChange(route, for: threadID) }
    }

    private func requestDownload(for modelID: OnDeviceModelID) {
        if model.networkMonitor.posture.shouldWarnBeforeLargeDownload {
            cellularConfirmModel = modelID
        } else {
            Task { await chat.manager(for: modelID).startDownload(networkPolicy: .wifiOnly) }
        }
    }

    @ViewBuilder
    private func onDeviceModelCard(
        modelID: OnDeviceModelID,
        title: String,
        badge: String?,
        subtitle: String,
        isSelected: Bool,
        route: InferenceRoute
    ) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(title).font(.regentDisplay(20, relativeTo: .title3)).lineLimit(1).foregroundStyle(.regentText)
                        if let badge {
                            Text(badge).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(chapter.key)
                                .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
                                .background(Color.regentTintFill(chapter.key), in: Capsule())
                        }
                    }
                    Text(subtitle).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if isSelected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.regentAccent) }
            }
            ReasoningEffortPicker(selection: $selectedEffort)
            checkpointStatusRow(for: modelID).disabled(!preferences.allowsLiveActions)
            Button("Use \(title) (\(selectedEffort.label))") { selectRoute(route) }
                .buttonStyle(RegentPrimaryButtonStyle())
                .disabled(!chat.hardwareStatus.canRunOnDevice && !chat.hardwareStatus.isSimulatorMock)
        }.padding(.vertical, RegentSpacing.xxs)
    }
    private func policyBlockedLabel(_ text: String) -> some View { Label(text, systemImage: "lock.iphone").font(.regentBody(13)).foregroundStyle(Color.regentWarning) }

    private func modelRow(title: String, subtitle: String, badge: String?, badgeTone: Color, selected: Bool, check: String = "checkmark", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: RegentSpacing.sm) {
                VStack(alignment: .leading, spacing: RegentSpacing.pillInset) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(title).font(.regentDisplay(17, relativeTo: .headline)).lineLimit(1).truncationMode(.tail).foregroundStyle(.regentText)
                        if let badge {
                            Text(badge).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(badgeTone)
                                .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs).background(Color.regentTintFill(badgeTone), in: Capsule())
                        }
                    }
                    Text(subtitle).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RegentSpacing.xs)
                if selected { Image(systemName: check).foregroundStyle(.regentAccent) }
            }
        }.buttonStyle(.plain)
    }

    private var localRuntimeDescription: String {
        switch chat.hardwareStatus {
        case .supported: "Local Apple Silicon MLX runtime"
        case .simulatorMock: "On-device model preview"
        case .unsupported: "Requires an iPhone with Metal and 8 GB of memory"
        }
    }

    @ViewBuilder
    private func checkpointStatusRow(for modelID: OnDeviceModelID) -> some View {
        let state = chat.installState(for: modelID)
        let manager = chat.manager(for: modelID)
        let diskNeedLabel = modelID == .nanbeige43_3B ? "5 GB" : "13 GB"
        switch state {
        case .installed(let totalBytes, let fileCount):
            Label("Installed (\(ByteFormatters.formatBytes(totalBytes)) · \(fileCount) files)", systemImage: "checkmark.seal.fill")
                .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess).frame(maxWidth: .infinity, alignment: .leading)
            InklingWarmUpControl(modelID: modelID).buttonStyle(.bordered).controlSize(.small)
        case .checkingManifest:
            HStack(spacing: RegentSpacing.compact) { ProgressView().controlSize(.small); Text("Checking Hugging Face manifest…").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted) }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ProgressView(value: progress.fractionCompleted).regentAccentTint()
                HStack {
                    Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) (\(progress.completedFiles)/\(progress.totalFiles))").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                    Spacer()
                    Button("Pause") { Task { await manager.pauseDownload() } }.font(.regentMedium(12))
                }
            }
        case .verifying(let file, let completed, let total):
            HStack(spacing: RegentSpacing.compact) { ProgressView().controlSize(.small); Text("Verifying SHA-256 (\(completed)/\(total)): \(file)").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true) }
        case .paused(let downloaded, _):
            RegentAdaptiveRow { Text("Paused (\(ByteFormatters.formatBytes(downloaded)) saved)").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentWarning) } trailing: {
                Button("Resume") { requestDownload(for: modelID) }.buttonStyle(.bordered).controlSize(.small)
            }
        case .waitingForWiFi:
            RegentAdaptiveRow {
                Text("Waiting for Wi-Fi (\(modelID.sizeLabel))")
                    .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentWarning)
            } trailing: {
                Button("Download Anyway") { cellularConfirmModel = modelID }.buttonStyle(.bordered).controlSize(.small)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text(message).font(.regentBody(12)).foregroundStyle(Color.regentError)
                Button("Retry Download") { requestDownload(for: modelID) }.buttonStyle(.bordered).controlSize(.small)
            }
        case .notInstalled:
            RegentAdaptiveRow { Text("Offline chat · \(modelID.sizeLabel) download. Needs \(diskNeedLabel) free.").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted) } trailing: {
                Button("Download") { requestDownload(for: modelID) }.buttonStyle(.bordered).controlSize(.small).disabled(!chat.hardwareStatus.canRunOnDevice)
            }
        }
    }
}

struct InklingWarmUpControl: View {
    @Environment(ChatStore.self) private var chat
    var modelID: OnDeviceModelID? = nil
    var body: some View {
        let runtime = chat.engineSnapshot
        switch runtime.phase {
        case .loading: HStack(spacing: RegentSpacing.compact) { ProgressView().controlSize(.small); Text(runtime.loadProgress ?? "Loading model…") }.accessibilityElement(children: .combine)
        case .ready, .preparingPrompt, .generating: Label("Loaded into RAM", systemImage: "checkmark.circle").foregroundStyle(Color.regentSuccess)
        case .unloaded, .failed:
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Button("Warm Up") { Task { await chat.warmUpLocalModel(for: modelID) } }
                if case .failed(let detail) = runtime.phase { Text(detail).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}
