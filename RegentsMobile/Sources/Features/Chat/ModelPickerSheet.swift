import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import SwiftUI

struct ModelPickerSheet: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    let threadID: UUID, currentRoute: InferenceRoute
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @State private var pickedRoute = 0
    @State private var selectedEffort: ReasoningEffort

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
            ModelTransferControls(modelID: modelID)
            if chat.installState(for: modelID).isInstalled {
                InklingWarmUpControl(modelID: modelID).buttonStyle(.bordered).controlSize(.small).disabled(!preferences.allowsLiveActions)
            }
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
}

struct ModelTransferControls: View {
    enum Presentation {
        case banner
        case compact
    }

    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var chat
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmCellular = false
    let modelID: OnDeviceModelID
    var presentation: Presentation = .compact

    private var manager: InklingModelManager { chat.manager(for: modelID) }
    private var restriction: String? {
        if !chat.hardwareStatus.canRunOnDevice { return chat.hardwareStatus.summaryText }
        if preferences.allowedConnections == .localOnly { return InklingModelError.localOnlyBlocked.localizedDescription }
        if !model.networkMonitor.hasInitialPath { return "Checking connection…" }
        if !model.networkMonitor.posture.isOnline { return InklingModelError.offline.localizedDescription }
        return nil
    }

    var body: some View {
        let state = chat.installState(for: modelID)
        let spec = InklingCheckpointSpec.spec(for: modelID)
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            switch state {
            case .installed(let bytes, let count):
                Label("Installed · \(ByteFormatters.formatBytes(bytes)) · \(count == 1 ? "1 file" : "\(count) files")", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.regentSuccess)
            case .checkingManifest:
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    HStack(spacing: RegentSpacing.compact) {
                        ProgressView().controlSize(.small)
                        Text("Checking files…").foregroundStyle(Color.regentTextMuted)
                    }
                } trailing: {
                    cancelButton
                }
            case .downloading(let progress):
                if progress.totalBytes > 0 {
                    let safeTotalBytes = max(progress.totalBytes, 1)
                    let clampedBytes = min(max(progress.downloadedBytes, 0), safeTotalBytes)
                    ProgressView(value: Double(clampedBytes), total: Double(safeTotalBytes)).regentAccentTint()
                    RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            let fileSummary: String = if progress.totalFiles > 0 {
                                " · \(min(max(progress.completedFiles, 0), max(progress.totalFiles, 1)))/\(max(progress.totalFiles, 1)) files"
                            } else {
                                ""
                            }
                            Text("\(ByteFormatters.formatBytes(clampedBytes)) / \(ByteFormatters.formatBytes(safeTotalBytes))\(fileSummary)")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                                .monospacedDigit()
                            if !progress.currentFile.isEmpty {
                                Text(verbatim: progress.currentFile)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }
                    } trailing: {
                        Button("Pause") { Task { await manager.pauseDownload() } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!preferences.allowsLiveActions)
                    }
                } else {
                    RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        HStack(spacing: RegentSpacing.compact) {
                            ProgressView().controlSize(.small)
                            Text("Starting download…").foregroundStyle(Color.regentTextMuted)
                        }
                    } trailing: {
                        cancelButton
                    }
                }
            case .verifying(let file, let completed, let total):
                if total > 0 {
                    let safeTotal = max(total, 1)
                    let safeCompleted = min(max(completed, 0), safeTotal)
                    ProgressView(value: Double(safeCompleted), total: Double(safeTotal)).regentAccentTint()
                    RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text("Verifying SHA-256 · \(safeCompleted)/\(safeTotal)")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                                .monospacedDigit()
                            if !file.isEmpty {
                                Text(verbatim: file)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }
                    } trailing: {
                        cancelButton
                    }
                } else {
                    RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            HStack(spacing: RegentSpacing.compact) {
                                ProgressView().controlSize(.small)
                                Text("Verifying SHA-256…").foregroundStyle(Color.regentTextMuted)
                            }
                            if !file.isEmpty {
                                Text(verbatim: file)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }
                    } trailing: {
                        cancelButton
                    }
                }
            case .paused(let bytes, let total):
                let summary = total > 0
                    ? "Paused · \(ByteFormatters.formatBytes(bytes)) of \(ByteFormatters.formatBytes(total)) saved"
                    : "Paused · \(ByteFormatters.formatBytes(bytes)) saved"
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    Text(summary)
                        .foregroundStyle(Color.regentWarning)
                        .monospacedDigit()
                } trailing: {
                    downloadActionButton("Resume")
                }
                restrictionNote
            case .waitingForWiFi:
                Text("Waiting for Wi-Fi (\(modelID.sizeLabel))")
                    .foregroundStyle(Color.regentWarning)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RegentSpacing.xs) {
                        downloadActionButton("Download anyway").fixedSize(horizontal: true, vertical: false)
                        cancelButton.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        downloadActionButton("Download anyway")
                        cancelButton
                    }
                }
                restrictionNote
            case .failed(let message):
                Text(verbatim: message).foregroundStyle(Color.regentError)
                downloadActionButton("Retry download")
                restrictionNote
            case .notInstalled:
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    Text("\(modelID.sizeLabel) download · Needs \(ByteFormatters.formatBytes(spec.minimumFreeDiskBytes)) free.")
                        .foregroundStyle(Color.regentTextMuted)
                } trailing: {
                    downloadActionButton(presentation == .banner ? "Download" : "Download \(modelID.sizeLabel)")
                }
                restrictionNote
            }
            if !state.isInstalled, let source = URL(string: "https://huggingface.co/\(spec.repoID)/tree/\(spec.revision)") {
                downloadSourceView(spec: spec, url: source)
            }
        }
        .font(.regentBody(13, relativeTo: .footnote))
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Download \(modelID.sizeLabel) on cellular?", isPresented: $confirmCellular, titleVisibility: .visible) {
            Button("Download anyway") { Task { await manager.startDownload(networkPolicy: .allowMetered) } }.disabled(restriction != nil)
            Button("Wait for Wi-Fi") { Task { await manager.waitForWiFi() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Downloading \(modelID.displayName) on cellular or Low Data Mode may incur carrier charges.")
        }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { Task { await manager.pauseDownload() } }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!preferences.allowsLiveActions)
    }

    @ViewBuilder private var restrictionNote: some View {
        if let restriction {
            Text(restriction)
                .font(.regentBody(12, relativeTo: .caption))
                .foregroundStyle(Color.regentTextMuted)
        }
    }

    @ViewBuilder private func downloadActionButton(_ title: String) -> some View {
        let action = {
            chat.lastModelOpError = nil
            let posture = model.networkMonitor.posture
            if !posture.isWiFi || posture.shouldWarnBeforeLargeDownload {
                confirmCellular = true
            } else {
                Task { await manager.startDownload() }
            }
        }
        if presentation == .banner {
            Button(title, action: action)
                .buttonStyle(RegentPrimaryButtonStyle(fillsWidth: typeSize.isAccessibilitySize))
                .disabled(!preferences.allowsLiveActions || restriction != nil)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!preferences.allowsLiveActions || restriction != nil)
        }
    }

    private func downloadSourceView(spec: InklingCheckpointSpec, url: URL) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            Text("Source: Hugging Face · \(spec.repoID)")
                .font(.regentMedium(11, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
            RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxs) {
                Link(destination: url) {
                    HStack(spacing: RegentSpacing.xxxs) {
                        Text(verbatim: url.absoluteString)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .environment(\.layoutDirection, .leftToRight)
                        Image(systemName: "arrow.up.right")
                            .font(.regentIconMicroMedium)
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                    .frame(minHeight: 34, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.regentAccent)
                .accessibilityLabel("Open download source on Hugging Face")
                .accessibilityValue(url.absoluteString)
            } trailing: {
                RegentCopyButton(url.absoluteString, style: .compactPill)
                    .accessibilityLabel("Copy download URL")
            }
        }
        .padding(.top, RegentSpacing.xxxs)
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
