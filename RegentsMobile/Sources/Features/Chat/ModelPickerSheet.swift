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
    @State private var deleteWeightsTarget: OnDeviceModelID?
    @State private var inspectedMeshModel: CloakMeshModel?
    @State private var pendingRouteAfterInspect: InferenceRoute?
    @State private var showingOpenFaceBrowse = false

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
                    onDeviceModelCard(.nanbeige43_3B, subtitle: "4.17B looped reasoning · 3.20 GB · Apache-2.0 · QAT 4-bit MLX")
                    onDeviceModelCard(.inkling2Mini, subtitle: "Split-quant MoE · 9.45 GB · \(localRuntimeDescription)")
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
                                meshModelRow(remote, selected: currentRoute == .cloakMac(modelName: remote.id))
                            }
                        }
                        if cloak.supportsOpenFaceBrowse {
                            Button {
                                showingOpenFaceBrowse = true
                            } label: {
                                HStack(spacing: RegentSpacing.sm) {
                                    Label("Browse OpenFace on \(desktopLabel)…", systemImage: "magnifyingglass.circle.fill")
                                        .font(.regentSemiBold(14, relativeTo: .callout))
                                        .foregroundStyle(.regentAccent)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.regentIconSmallBold)
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(!preferences.allowsLiveActions || preferences.allowedConnections == .localOnly)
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
            .modelDeleteConfirmation(target: $deleteWeightsTarget, chat: chat, includeInstalled: false)
            .regentFastSheet(item: $inspectedMeshModel, onDismiss: {
                guard let pendingRoute = pendingRouteAfterInspect else { return }
                pendingRouteAfterInspect = nil
                selectRoute(pendingRoute)
            }) { remote in
                CloakMeshModelDetailSheet(
                    model: remote,
                    desktopName: cloak.pairedDeviceName,
                    desktopPlatformLabel: cloak.pairedPlatform.label,
                    isSelected: currentRoute == .cloakMac(modelName: remote.id),
                    onSelect: { pendingRouteAfterInspect = .cloakMac(modelName: remote.id) }
                )
            }
            .regentFastSheet(isPresented: $showingOpenFaceBrowse) {
                OpenFaceDesktopBrowseSheet()
            }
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

    private func modelHeading(_ title: String, font: Font, badge: String?, badgeSymbol: String? = nil, tone: Color) -> some View {
        let name = Text(title).font(font).foregroundStyle(.regentText)
        let tag = badge.map { label in
            HStack(spacing: RegentSpacing.xxxs) {
                if let badgeSymbol {
                    Image(systemName: badgeSymbol)
                        .font(.regentIconMicroBold)
                        .accessibilityHidden(true)
                }
                Text(label).font(.regentMono(10, relativeTo: .caption2))
            }
            .foregroundStyle(tone)
            .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
            .background(Color.regentTintFill(tone), in: Capsule())
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: RegentSpacing.xs) { name; tag }
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) { name; tag }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func meshBadgeTone(_ tone: CloakMeshModelBadge.Tone) -> Color {
        switch tone {
        case .warning: .regentWarning
        case .success: .regentSuccess
        case .muted: .regentTextMuted
        case .accent: chapter.key
        }
    }

    private func meshModelRow(_ remote: CloakMeshModel, selected: Bool) -> some View {
        let badge = remote.primaryBadge
        let formattedSize = remote.sizeBytes > 0 ? ByteFormatters.formatBytes(remote.sizeBytes) : nil
        let metadata = remote.metadataSummary(formattedSize: formattedSize, desktopShortLabel: cloak.pairedPlatform.shortLabel)
        return HStack(spacing: RegentSpacing.xs) {
            Button {
                selectRoute(.cloakMac(modelName: remote.id))
            } label: {
                HStack(spacing: RegentSpacing.sm) {
                    VStack(alignment: .leading, spacing: RegentSpacing.pillInset) {
                        modelHeading(
                            remote.pinned ? "★ \(remote.name)" : remote.name,
                            font: .regentDisplay(17, relativeTo: .headline),
                            badge: badge.label,
                            badgeSymbol: badge.symbol,
                            tone: meshBadgeTone(badge.tone)
                        )
                        Text(metadata)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .monospacedDigit()
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: RegentSpacing.xs)
                    if selected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.regentAccent)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])

            Button {
                inspectedMeshModel = remote
            } label: {
                Image(systemName: "info.circle")
                    .font(.regentIconMedium)
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Provenance and details for \(remote.name)")
        }
    }

    private func onDeviceModelCard(_ modelID: OnDeviceModelID, subtitle: String) -> some View {
        let isSelected = currentRoute.onDeviceModelID == modelID
        let state = chat.installState(for: modelID)
        return VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    modelHeading(modelID.displayName, font: .regentDisplay(20, relativeTo: .title3),
                                 badge: modelID.isRecommended ? "Recommended" : nil, tone: chapter.key)
                    Text(subtitle).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.regentAccent)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            ReasoningEffortPicker(selection: $selectedEffort)
            ModelTransferControls(modelID: modelID)
            if state.isInstalled {
                InklingWarmUpControl(modelID: modelID)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!preferences.allowsLiveActions)
            } else if let deletePrompt = LocalModelDeletePrompt.forModel(
                modelID,
                state: state,
                hasStoredFiles: chat.hasStoredLocalFiles(for: modelID),
                includeInstalled: false
            ) {
                Button(deletePrompt.buttonTitle, role: .destructive) {
                    deleteWeightsTarget = modelID
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!preferences.allowsLiveActions)
                .accessibilityLabel("\(deletePrompt.buttonTitle) for \(modelID.displayName)")
            }
            Button("Use \(modelID.displayName) (\(selectedEffort.label))") {
                selectRoute(modelID.route(effort: selectedEffort))
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(!chat.hardwareStatus.canRunOnDevice && !chat.hardwareStatus.isSimulatorMock)
        }.padding(.vertical, RegentSpacing.xxs)
    }
    private func policyBlockedLabel(_ text: String) -> some View { Label(text, systemImage: "lock.iphone").font(.regentBody(13)).foregroundStyle(Color.regentWarning) }

    private func modelRow(title: String, subtitle: String, badge: String?, badgeTone: Color, selected: Bool, check: String = "checkmark", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: RegentSpacing.sm) {
                VStack(alignment: .leading, spacing: RegentSpacing.pillInset) {
                    modelHeading(title, font: .regentDisplay(17, relativeTo: .headline), badge: badge, tone: badgeTone)
                    Text(subtitle).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RegentSpacing.xs)
                if selected {
                    Image(systemName: check)
                        .foregroundStyle(.regentAccent)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                            .accessibilityLabel("Pause \(modelID.displayName) download")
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
            Button("Download anyway") { Task { await chat.startLocalModelDownload(for: modelID, networkPolicy: .allowMetered) } }
                .disabled(!preferences.allowsLiveActions || restriction != nil)
            Button("Wait for Wi-Fi") { Task { await manager.waitForWiFi() } }
                .disabled(!preferences.allowsLiveActions)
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
            .accessibilityLabel("Cancel \(modelID.displayName) transfer")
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
                Task { await chat.startLocalModelDownload(for: modelID) }
            }
        }
        if presentation == .banner {
            Button(title, action: action)
                .buttonStyle(RegentPrimaryButtonStyle(fillsWidth: typeSize.isAccessibilitySize))
                .disabled(!preferences.allowsLiveActions || restriction != nil)
                .accessibilityLabel("\(title) \(modelID.displayName)")
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!preferences.allowsLiveActions || restriction != nil)
                .accessibilityLabel("\(title) \(modelID.displayName)")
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
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.regentAccent)
                .accessibilityLabel("Open \(modelID.displayName) download source on Hugging Face")
                .accessibilityValue(url.absoluteString)
            } trailing: {
                RegentCopyButton(url.absoluteString, style: .compactPill)
                    .accessibilityLabel("Copy \(modelID.displayName) download URL")
            }
        }
        .padding(.top, RegentSpacing.xxxs)
    }
}

struct LocalModelDeletePrompt {
    let buttonTitle: String
    let dialogTitle: String
    let confirmTitle: String
    let message: String

    static func forModel(
        _ modelID: OnDeviceModelID,
        state: InklingModelInstallState,
        hasStoredFiles: Bool,
        includeInstalled: Bool
    ) -> LocalModelDeletePrompt? {
        switch state {
        case .installed:
            guard includeInstalled else { return nil }
            return LocalModelDeletePrompt(
                buttonTitle: "Delete Weights",
                dialogTitle: "Delete \(modelID.displayName) Weights?",
                confirmTitle: "Delete \(modelID.sizeLabel) Checkpoint",
                message: "This frees local disk space. You can re-download or import the checkpoint anytime."
            )
        case .paused:
            return LocalModelDeletePrompt(
                buttonTitle: "Delete Partial Files",
                dialogTitle: "Delete \(modelID.displayName) Partial Files?",
                confirmTitle: "Delete Partial Files",
                message: "This removes saved partial files on this iPhone to free disk space. You can re-download or import anytime."
            )
        case .waitingForWiFi:
            guard hasStoredFiles else { return nil }
            return LocalModelDeletePrompt(
                buttonTitle: "Cancel & Delete Partial Files",
                dialogTitle: "Cancel & Delete \(modelID.displayName) Files?",
                confirmTitle: "Cancel & Delete Files",
                message: "This cancels waiting for Wi-Fi and removes saved files on this iPhone to free disk space."
            )
        case .failed:
            guard hasStoredFiles else { return nil }
            return LocalModelDeletePrompt(
                buttonTitle: "Delete Local Files",
                dialogTitle: "Delete \(modelID.displayName) Files?",
                confirmTitle: "Delete Local Files",
                message: "This removes downloaded or corrupted files on this iPhone to free disk space. You can re-download or import anytime."
            )
        case .notInstalled, .checkingManifest, .downloading, .verifying:
            return nil
        }
    }
}

extension View {
    func modelDeleteConfirmation(
        target: Binding<OnDeviceModelID?>,
        chat: ChatStore,
        includeInstalled: Bool
    ) -> some View {
        let prompt = target.wrappedValue.flatMap { modelID in
            LocalModelDeletePrompt.forModel(
                modelID,
                state: chat.installState(for: modelID),
                hasStoredFiles: chat.hasStoredLocalFiles(for: modelID),
                includeInstalled: includeInstalled
            )
        }
        return confirmationDialog(
            prompt?.dialogTitle ?? "Delete \(target.wrappedValue?.displayName ?? "Model") Files?",
            isPresented: Binding(
                get: { target.wrappedValue != nil },
                set: { if !$0 { target.wrappedValue = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let modelID = target.wrappedValue {
                Button(prompt?.confirmTitle ?? "Delete Local Files", role: .destructive) {
                    Task { await chat.deleteLocalModel(modelID) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(prompt?.message ?? "This frees local disk space. You can re-download or import the checkpoint anytime.")
        }
    }
}

struct InklingWarmUpControl: View {
    @Environment(ChatStore.self) private var chat
    var modelID: OnDeviceModelID? = nil
    var onDarkMineral: Bool = false

    private var isLoadedForTarget: Bool {
        if let modelID { return chat.engineSnapshot.isLoaded(modelID) }
        return chat.engineSnapshot.phase.hasLoadedWeights
    }

    private var isLoadingForTarget: Bool {
        if let modelID { return chat.engineSnapshot.isLoading(modelID) }
        return chat.engineSnapshot.phase == .loading
    }

    private var failureDetailForTarget: String? {
        if let modelID { return chat.engineSnapshot.failureDetail(for: modelID) }
        if case .failed(let detail) = chat.engineSnapshot.phase { return detail }
        return nil
    }

    private var isBusyWithAnotherModel: Bool {
        guard let modelID else { return false }
        let runtime = chat.engineSnapshot
        switch runtime.phase {
        case .loading, .preparingPrompt, .generating:
            return runtime.activeModelID != nil && runtime.activeModelID != modelID
        case .unloaded, .ready, .failed:
            return false
        }
    }

    var body: some View {
        let runtime = chat.engineSnapshot
        if isLoadingForTarget {
            HStack(spacing: RegentSpacing.compact) {
                ProgressView().controlSize(.small)
                    .tint(onDarkMineral ? Color.yukonOnMineral : nil)
                Text(runtime.loadProgress ?? "Loading model…")
                    .foregroundStyle(onDarkMineral ? Color.yukonOnMineral : Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } else if isLoadedForTarget {
            Label("Loaded into RAM", systemImage: "checkmark.circle")
                .foregroundStyle(onDarkMineral ? Color.yukonLive : Color.regentSuccess)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(modelID.map { "Loaded into RAM, \($0.displayName)" } ?? "Loaded into RAM")
        } else {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Button("Warm Up") { Task { await chat.warmUpLocalModel(for: modelID) } }
                    .disabled(isBusyWithAnotherModel)
                    .accessibilityLabel(modelID.map { "Warm Up \($0.displayName)" } ?? "Warm Up on-device model")
                    .accessibilityHint(
                        isBusyWithAnotherModel
                            ? "Wait for the active on-device model to finish before switching."
                            : "Loads model weights into memory before your first message."
                    )
                if let detail = failureDetailForTarget {
                    if onDarkMineral {
                        Label {
                            Text(detail)
                                .foregroundStyle(Color.yukonOnMineral)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.yukonSpark)
                        }
                        .font(.regentBody(13, relativeTo: .footnote))
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(detail)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
