import RegentsCore
import RegentsInkling
import SwiftUI

struct CloakControlDeckSheet: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(ChatStore.self) private var chat
    @Environment(WalletStore.self) private var wallet
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .title) private var dialSize: CGFloat = 138
    @State private var commandCount = 0
    @State private var showingFolderImporter = false
    @State private var deleteWeightsTarget: OnDeviceModelID?
    @State private var handoffReview: HandoffReview?
    @State private var handoffError: String?
    @State private var handoffBusy = false
    @State private var pendingConfirmAction: DangerousDesktopAction?
    @State private var confirmForceDisconnect = false
    @State private var forceDisconnectDesktopID: UUID?
    @State private var disconnectErrorDetail = ""
    @State private var inspectedMeshModel: CloakMeshModel?
    @State private var showingOpenFaceBrowse = false

    private enum DangerousDesktopAction: Identifiable {
        case lockLocalOnly, pauseApps, disconnectDesktop(UUID?)
        var id: String {
            switch self {
            case .lockLocalOnly: "lockLocalOnly"
            case .pauseApps: "pauseApps"
            case .disconnectDesktop(let id): "disconnect-\(id?.uuidString ?? "active")"
            }
        }
        var title: String {
            switch self {
            case .lockLocalOnly: "Lock Desktop to Local Only?"
            case .pauseApps: "Stop Cloak Incognito?"
            case .disconnectDesktop: "Disconnect Paired Desktop?"
            }
        }
        var confirmLabel: String {
            switch self {
            case .lockLocalOnly: "Lock to Local Only"
            case .pauseApps: "Stop Connected Apps"
            case .disconnectDesktop: "Disconnect"
            }
        }
        var message: String {
            switch self {
            case .lockLocalOnly: "This switches Cloak Desktop to Local Only and blocks cloud AI until changed directly on the desktop."
            case .pauseApps: "Connected coding agents and apps on Cloak Desktop will be paused immediately."
            case .disconnectDesktop: "This removes pairing credentials from this iPhone. You will need to scan a new QR code to reconnect."
            }
        }
    }

    private struct HandoffReview: Identifiable { let snapshot: CloakTranscript, peerID: UUID, peerName: String, sourceThreadID: UUID?; var id: UUID { snapshot.id } }
    private var snap: InklingRuntimeSnapshot { chat.engineSnapshot }

    var body: some View {
        @Bindable var prefs = preferences
        NavigationStack {
            List {
                desktopControlsSection
                localRuntimeSection
                RegentSection("Privacy & connections") {
                    Picker("Allowed Connections", selection: $prefs.allowedConnections) { ForEach(AllowedConnectionsPolicy.allCases) { Label($0.shortTitle, systemImage: $0.symbol).tag($0) } }.pickerStyle(.menu)
                    Text(preferences.allowedConnections.summary).font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                    Toggle("Privacy Shield", isOn: $prefs.privacyShieldPolicy.blockSecrets).regentAccentTint().onChange(of: preferences.privacyShieldPolicy.blockSecrets) { _, v in preferences.privacyShieldPolicy.maskEntities = v }
                    Text("Blocks secrets and replaces identifying details with reversible aliases.").font(.regentBody(12, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                    Toggle("Review before sending to cloud", isOn: $prefs.reviewBeforeCloudSend).regentAccentTint().disabled(!preferences.allowedConnections.allowsRemoteAI)
                }
                cloakHandoffSection
                privyMachineDirectorySection
                queuedHandoffSection
                if let current = chat.activeThread { compareRepliesSection(current) }
                RegentSection {
                    let target = activeLocalModel
                    let state = chat.installState(for: target)
                    ModelTransferControls(modelID: target).id(target)
                    if state.isInstalled {
                        Button("Check files") { Task { await chat.verifyInstalledCheckpoint(for: target) } }
                            .disabled(!preferences.allowsLiveActions)
                            .accessibilityLabel("Check files for \(target.displayName)")
                    } else if let deletePrompt = LocalModelDeletePrompt.forModel(
                        target,
                        state: state,
                        hasStoredFiles: chat.hasStoredLocalFiles(for: target),
                        includeInstalled: false
                    ) {
                        Button(deletePrompt.buttonTitle, role: .destructive) { deleteWeightsTarget = target }
                            .disabled(!preferences.allowsLiveActions)
                            .accessibilityLabel("\(deletePrompt.buttonTitle) for \(target.displayName)")
                    }
                    ModelFolderImportButton(isPresented: $showingFolderImporter)
                } header: { Text(activeLocalModel.displayName) } footer: {
                    Text("Import a complete model folder from Files or check installed files offline.")
                }
                activeGuaranteesSection
                RegentSection("Hardware") { Text(chat.hardwareStatus.summaryText).font(.regentBody(13)).foregroundStyle(Color.regentTextMuted) }
                RegentSection("Balances") {
                    LabeledContent("Base Wallet USDC", value: preferences.hideBalances ? "••••" : (wallet.primaryHoldings.map { "$\($0.usdcBalance)" } ?? (wallet.isSignedIn ? "$0.00" : "Not signed in")))
                    if let veniceUSD = chat.veniceCreditUSD { LabeledContent("Venice Cloud", value: preferences.hideBalances ? "••••" : veniceUSD.formatted(.currency(code: "USD"))) }
                }
            }
            .regentGroupedList(.plain).navigationTitle("Control Deck").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .controlDeck) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .modelFolderImporter(isPresented: $showingFolderImporter, chat: chat)
            .modelDeleteConfirmation(target: $deleteWeightsTarget, chat: chat, includeInstalled: false)
            .regentFastSheet(item: $handoffReview, onDismiss: { handoffError = nil }) { reviewSheet($0) }
            .regentFastSheet(item: $inspectedMeshModel) { remote in
                let isSelected: Bool = {
                    if case .cloakMac(let activeID) = chat.activeThread?.route { return activeID == remote.id }
                    return false
                }()
                CloakMeshModelDetailSheet(
                    model: remote,
                    desktopName: cloak.pairedDeviceName,
                    desktopPlatformLabel: cloak.pairedPlatform.label,
                    isSelected: isSelected,
                    onSelect: {
                        guard let activeThread = chat.activeThread else { return }
                        commandCount += 1
                        if chat.requestRouteChange(.cloakMac(modelName: remote.id), for: activeThread.id) {
                            router.showToast("Using \(remote.name) on \(cloak.pairedDeviceName).")
                        }
                    }
                )
            }
            .regentFastSheet(isPresented: $showingOpenFaceBrowse) {
                OpenFaceDesktopBrowseSheet()
            }
            .alert("Cloak handoff", isPresented: Binding(get: { handoffError != nil && handoffReview == nil && !confirmForceDisconnect }, set: { if !$0 { handoffError = nil } })) { Button("OK") { handoffError = nil } } message: { Text(handoffError ?? "") }
            .alert("Laptop Unreachable", isPresented: $confirmForceDisconnect) {
                Button("Remove from this iPhone anyway", role: .destructive) {
                    let targetID = forceDisconnectDesktopID
                    confirmForceDisconnect = false
                    forceDisconnectDesktopID = nil
                    disconnectErrorDetail = ""
                    handoffError = nil
                    cloak.forceDisconnectLocally(id: targetID)
                }
                Button("Keep Paired", role: .cancel) {
                    confirmForceDisconnect = false
                    forceDisconnectDesktopID = nil
                    disconnectErrorDetail = ""
                }
            } message: {
                Text("Cloak Desktop couldn’t be reached (\(disconnectErrorDetail)). You can still remove pairing credentials from this iPhone so you can pair another laptop.")
            }
            .confirmationDialog(
                pendingConfirmAction?.title ?? "",
                isPresented: Binding(get: { pendingConfirmAction != nil }, set: { if !$0 { pendingConfirmAction = nil } }),
                titleVisibility: .visible,
                presenting: pendingConfirmAction
            ) { action in
                Button(action.confirmLabel, role: .destructive) {
                    pendingConfirmAction = nil
                    commandCount += 1
                    switch action {
                    case .lockLocalOnly: runHandoff { _ = try await cloak.lockDesktopToLocalOnly() }
                    case .pauseApps: runHandoff { _ = try await cloak.setAppsPaused(true) }
                    case .disconnectDesktop(let targetID):
                        runHandoff {
                            do {
                                try await cloak.disconnect(id: targetID)
                            } catch {
                                let resolvedID = targetID ?? cloak.pairedEndpoint?.id
                                if resolvedID != nil && cloak.pairedMacs.contains(where: { $0.id == resolvedID }) {
                                    forceDisconnectDesktopID = resolvedID
                                    disconnectErrorDetail = error.localizedDescription
                                    confirmForceDisconnect = true
                                } else {
                                    throw error
                                }
                            }
                        }
                    }
                }
                Button("Cancel", role: .cancel) { pendingConfirmAction = nil }
            } message: { action in
                Text(action.message)
            }
            .onDisappear { chat.lastModelOpError = nil }
            .task(id: scenePhase) {
                guard scenePhase == .active, preferences.allowsLiveActions else { return }
                if wallet.isSignedIn, preferences.allowedConnections != .localOnly {
                    await wallet.refreshMachineDirectory()
                }
                var consecutiveOfflinePolls = 0
                while !Task.isCancelled {
                    if !handoffBusy {
                        await cloak.syncCloak(chat: chat)
                        if cloak.isPairedAndConfirmed { await cloak.refreshCompanionState() }
                    }
                    if cloak.pairedEndpoint == nil {
                        consecutiveOfflinePolls = 0
                    } else if cloak.activeRoute == .offline {
                        consecutiveOfflinePolls = min(consecutiveOfflinePolls + 1, 4)
                    } else {
                        consecutiveOfflinePolls = 0
                    }
                    let delaySeconds = consecutiveOfflinePolls == 0 ? 5 : min(30, 5 * (1 << consecutiveOfflinePolls))
                    do { try await Task.sleep(for: .seconds(delaySeconds)) } catch { return }
                }
            }
        }.sensoryFeedback(.impact(weight: .light), trigger: commandCount).sensoryFeedback(.selection, trigger: preferences.privacyShieldPolicy.blockSecrets).regentSheet()
    }

    private var localRuntimeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
                RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Apple Silicon MLX · \(snap.phase.label)")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineralMuted)
                        Text(runtimeTargetModel.displayName)
                            .font(.regentDisplay(21, relativeTo: .title3))
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(Color.yukonOnMineral)
                    }
                } trailing: {
                    HStack(spacing: RegentSpacing.xs) {
                        let dotColor: Color = switch snap.thermalLabel {
                        case "Nominal": Color.yukonLive
                        case "Fair", "Warm": Color.yukonSpark
                        default: Color.yukonCritical
                        }
                        Circle().fill(dotColor).frame(width: 6, height: 6)
                        Text(snap.thermalLabel)
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(Color.yukonOnMineral)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, RegentSpacing.compact)
                    .padding(.vertical, RegentSpacing.xxs)
                    .background(Color.yukonMineralFill, in: Capsule())
                }
                ViewThatFits(in: .horizontal) { HStack(spacing: RegentSpacing.md) { memoryGauge; telemetryReadings }; VStack(spacing: RegentSpacing.md) { memoryGauge; telemetryReadings } }.frame(maxWidth: .infinity)
                if chat.telemetryHistory.count >= 2 { RuntimeTelemetrySparkline(points: chat.telemetryHistory) }
                let controls = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: RegentSpacing.compact)) : AnyLayout(HStackLayout(spacing: RegentSpacing.compact))
                controls {
                    if snap.phase.hasLoadedWeights {
                        Button { commandCount += 1; Task { await chat.ejectLocalModel() } } label: {
                            Label("Eject RAM", systemImage: "eject.fill")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.yukonOnMineral)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(Color.yukonMineralFill, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }.buttonStyle(RegentPressScaleButtonStyle())
                        Button { commandCount += 1; Task { await chat.clearLocalKVCache() } } label: {
                            Label("Clear KV", systemImage: "trash")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.yukonOnMineral)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(Color.yukonMineralFill, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }.buttonStyle(RegentPressScaleButtonStyle())
                    } else {
                        InklingWarmUpControl(modelID: runtimeTargetModel, onDarkMineral: true)
                            .environment(\.colorScheme, .dark)
                            .buttonStyle(RegentPrimaryButtonStyle())
                            .disabled(!chat.hardwareStatus.isSimulatorMock && (!chat.hardwareStatus.canRunOnDevice || !chat.installState(for: runtimeTargetModel).isInstalled))
                    }
                }
            }
            .yukonMineralCard(.steel, padding: RegentSpacing.md)
            .listRowInsets(RegentListInsets.buttonRow)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } header: {
            Text("Local Runtime").regentEyebrowStyle(12)
        }
    }

    @ViewBuilder private var cloakHandoffSection: some View {
        RegentSection("Cloak Desktops · \(cloak.pairedMacs.count)/\(CloakPairedDesktopRoster.maxPairedDesktops)") {
            if !cloak.pairedMacs.isEmpty {
                ForEach(cloak.pairedMacs) { desktop in
                    let isSelected = desktop.id == cloak.pairedEndpoint?.id
                    HStack(spacing: RegentSpacing.sm) {
                        Button {
                            commandCount += 1
                            runHandoff { await cloak.selectDesktop(desktop.id) }
                        } label: {
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: (desktop.platform ?? .unknown).systemSymbol)
                                    .foregroundStyle(isSelected ? chapter.key : Color.regentTextMuted)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    HStack(spacing: RegentSpacing.xs) {
                                        Text(desktop.deviceName)
                                            .font(.regentSemiBold(14, relativeTo: .subheadline))
                                            .foregroundStyle(.regentText)
                                        if isSelected && cloak.controlStatus?.activeAtKeyboard == true {
                                            Text("At Keyboard")
                                                .font(.regentMono(10, relativeTo: .caption2))
                                                .foregroundStyle(Color.regentSuccess)
                                                .padding(.horizontal, RegentSpacing.xs)
                                                .padding(.vertical, 2)
                                                .background(Color.regentTintFill(.regentSuccess), in: Capsule())
                                        }
                                    }
                                    let subtitleParts: [String] = [
                                        (desktop.platform ?? .unknown).shortLabel,
                                        desktop.confirmed ? (isSelected ? cloak.activeRoute.shortLabel : (desktop.lastResolvedRoute?.shortLabel ?? "Paired")) : "Awaiting approval",
                                        desktop.tailscaleOrigin?.host ?? desktop.lanOrigin?.host
                                    ].compactMap { $0 }
                                    Text(subtitleParts.joined(separator: " · "))
                                        .font(.regentMono(11, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentTextMuted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: RegentSpacing.xs)
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(chapter.key)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(handoffBusy)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Disconnect", role: .destructive) {
                            pendingConfirmAction = .disconnectDesktop(desktop.id)
                        }
                    }
                }
            }

            if let mac = cloak.pairedEndpoint {
                if !mac.confirmed {
                    Text("Approve this iPhone in Cloak Desktop.")
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                    Button("Discard invitation", role: .destructive) { cloak.discardPendingPairing() }
                }
                Button("Refresh active desktop") { Task { await cloak.syncCloak(chat: chat); await cloak.refreshCompanionState(force: true) } }
                Button("Disconnect \(mac.deviceName)", role: .destructive) { pendingConfirmAction = .disconnectDesktop(mac.id) }.disabled(cloak.exchangingCloak || handoffBusy)
                if mac.confirmed {
                    if let activeThread = chat.activeThread {
                        Button {
                            commandCount += 1
                            let hybridRoute = InferenceRoute.hybridAuto(effort: .medium, preferredDesktopModel: nil)
                            if chat.streamingThreadID != activeThread.id,
                               chat.requiresProviderSwitchConfirmation(hybridRoute, for: activeThread.id) {
                                router.runAfterDismiss {
                                    if chat.requestRouteChange(hybridRoute, for: activeThread.id) {
                                        router.showToast("Switched active chat to Auto (Hybrid Cascade).")
                                    }
                                }
                            } else if chat.requestRouteChange(hybridRoute, for: activeThread.id) {
                                router.showToast("Switched active chat to Auto (Hybrid Cascade).")
                            }
                        } label: {
                            HStack {
                                Label("Use Auto (Hybrid Cascade)", systemImage: "sparkles.rectangle.stack.fill")
                                Spacer()
                                if activeThread.route.isHybridAuto {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.regentAccent)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .accessibilityAddTraits(activeThread.route.isHybridAuto ? .isSelected : [])
                        if !cloak.remoteModels.isEmpty {
                            ForEach(cloak.remoteModels.prefix(6)) { remote in
                                let isSelected: Bool = {
                                    if case .cloakMac(let activeID) = activeThread.route { return activeID == remote.id }
                                    return false
                                }()
                                let badge = remote.primaryBadge
                                let badgeColor: Color = switch badge.tone {
                                case .warning: .regentWarning
                                case .success: .regentSuccess
                                case .muted: .regentTextMuted
                                case .accent: chapter.key
                                }
                                let formattedSize = remote.sizeBytes > 0 ? ByteFormatters.formatBytes(remote.sizeBytes) : nil
                                let meta = remote.metadataSummary(formattedSize: formattedSize, desktopShortLabel: cloak.pairedPlatform.shortLabel)
                                HStack(spacing: RegentSpacing.xs) {
                                    Button {
                                        commandCount += 1
                                        if chat.requestRouteChange(.cloakMac(modelName: remote.id), for: activeThread.id) {
                                            router.showToast("Using \(remote.name) on \(mac.deviceName).")
                                        }
                                    } label: {
                                        HStack(spacing: RegentSpacing.xs) {
                                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                                ViewThatFits(in: .horizontal) {
                                                    HStack(spacing: RegentSpacing.xs) {
                                                        Text(remote.pinned ? "★ \(remote.name)" : remote.name)
                                                            .font(.regentMedium(14, relativeTo: .subheadline))
                                                            .foregroundStyle(.regentText)
                                                        if badge.priority <= 5 {
                                                            HStack(spacing: RegentSpacing.xxxs) {
                                                                if let symbol = badge.symbol {
                                                                    Image(systemName: symbol)
                                                                        .font(.regentIconMicroBold)
                                                                        .accessibilityHidden(true)
                                                                }
                                                                Text(badge.label)
                                                                    .font(.regentMono(10, relativeTo: .caption2))
                                                            }
                                                            .foregroundStyle(badgeColor)
                                                        }
                                                    }
                                                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                                        Text(remote.pinned ? "★ \(remote.name)" : remote.name)
                                                            .font(.regentMedium(14, relativeTo: .subheadline))
                                                            .foregroundStyle(.regentText)
                                                        if badge.priority <= 5 {
                                                            HStack(spacing: RegentSpacing.xxxs) {
                                                                if let symbol = badge.symbol {
                                                                    Image(systemName: symbol)
                                                                        .font(.regentIconMicroBold)
                                                                        .accessibilityHidden(true)
                                                                }
                                                                Text(badge.label)
                                                                    .font(.regentMono(10, relativeTo: .caption2))
                                                            }
                                                            .foregroundStyle(badgeColor)
                                                        }
                                                    }
                                                }
                                                Text(meta)
                                                    .font(.regentMono(11, relativeTo: .caption2))
                                                    .monospacedDigit()
                                                    .foregroundStyle(Color.regentTextMuted)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            Spacer(minLength: RegentSpacing.xs)
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .foregroundStyle(.regentAccent)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])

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
                        }
                        Button {
                            runHandoff { _ = try await cloak.fetchRemoteModels() }
                        } label: {
                            HStack {
                                Label("Refresh desktop models", systemImage: "arrow.clockwise")
                                Spacer()
                                if cloak.isLoadingRemoteModels { ProgressView().controlSize(.small) }
                            }
                        }.disabled(cloak.isLoadingRemoteModels || handoffBusy)
                        if cloak.supportsOpenFaceBrowse {
                            Button {
                                showingOpenFaceBrowse = true
                            } label: {
                                Label("Browse OpenFace on \(mac.deviceName)…", systemImage: "magnifyingglass.circle.fill")
                            }
                            .disabled(!preferences.allowsLiveActions || preferences.allowedConnections == .localOnly)
                        }
                    }
                    if let thread = chat.activeThread, !thread.messages.isEmpty, thread.pendingCloakTransfer == nil {
                        Button("Review conversation for desktop") { prepareHandoff(thread, mac: mac, compare: false) }
                        if thread.messages.contains(where: { $0.role == .user }) { Button("Compare answers to latest question") { prepareHandoff(thread, mac: mac, compare: true) } }
                    }
                    ForEach(cloak.incomingTransfers) { transfer in
                        Button("From \(mac.deviceName): \(transfer.title)") {
                            handoffError = nil
                            handoffReview = HandoffReview(snapshot: transfer, peerID: mac.id, peerName: mac.deviceName, sourceThreadID: nil)
                        }.accessibilityIdentifier("cloak-delivery-" + transfer.id.uuidString)
                    }
                }
            } else {
                Text("Connect both devices to Wi-Fi or Tailscale. Scan or paste the pairing invitation from Cloak Desktop (macOS, Windows, or Linux).").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
            }

            if cloak.pairedMacs.count < CloakPairedDesktopRoster.maxPairedDesktops {
                Button(cloak.pairedMacs.isEmpty ? "Scan Pairing QR" : "Pair Another Desktop (Scan QR)", systemImage: "qrcode.viewfinder") { router.presentAfterDismiss(.qrScanner) }
                if cloak.pairedMacs.isEmpty {
                    Button("3-Step Desktop & Web Guide", systemImage: "laptopcomputer.and.iphone") { router.presentAfterDismiss(.trioSetup) }
                }
                PasteButton(payloadType: String.self) { strings in
                    guard let raw = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { handoffError = "Paste a pairing invitation from Cloak."; return }
                    do { try cloak.reviewPairingInput(raw) } catch { handoffError = error.localizedDescription }
                }
            }
            if let invite = cloak.pendingInvite {
                Text(invite.tailscaleOrigin?.absoluteString ?? invite.lanOrigin?.absoluteString ?? invite.deviceName).font(.regentMono(12, relativeTo: .caption)).textSelection(.enabled)
                Button("Pair with \(invite.deviceName)") { runHandoff { await cloak.pair(invite: invite, router: router) } }
            }
            if let delivered = cloak.lastCloakDelivery { Text(delivered).foregroundStyle(Color.regentTextMuted) }
            if let notice = cloak.notice { Text(notice).foregroundStyle(Color.regentTextMuted) }
        }
    }

    @ViewBuilder private var privyMachineDirectorySection: some View {
        if wallet.isSignedIn && preferences.allowedConnections != .localOnly {
            let directory = wallet.machineDirectory
            RegentSection {
                if let directory {
                    if directory.desktopActiveAtKeyboard {
                        Label("Active at Cloak Desktop keyboard · phone alerts paused", systemImage: "keyboard")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentSuccess)
                    }

                    ForEach(directory.cloakDesktops) { desktop in
                        RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: desktop.resolvedPlatform.systemSymbol)
                                    .foregroundStyle(desktop.activeAtKeyboard ? Color.regentSuccess : chapter.key)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(desktop.label).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(.regentText)
                                    Text([desktop.resolvedPlatform.shortLabel, desktop.activeAtKeyboard ? "Active at keyboard" : "Linked via Privy", desktop.validatedTailscaleURL?.host].compactMap { $0 }.joined(separator: " · "))
                                        .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).lineLimit(1)
                                }
                            }
                        } trailing: {
                            let isMinting = wallet.wakingMachineIDs.contains(desktop.deviceId)
                            Button {
                                commandCount += 1
                                runHandoff {
                                    let pass = try await wallet.openMachinePass(machineId: desktop.deviceId, targetKind: .cloakDesktop, backgroundPoll: false)
                                    router.showToast("Signed pass ready for \(desktop.label) (\(pass.ttlSeconds)s).")
                                }
                            } label: {
                                if isMinting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(wallet.lastMintedPasses[desktop.deviceId] != nil ? "Ready" : "Connect")
                                        .font(.regentSemiBold(12, relativeTo: .caption))
                                        .foregroundStyle(chapter.key)
                                        .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 32)
                                        .background(Color.regentTintFill(chapter.key), in: Capsule())
                                }
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                            .disabled(isMinting || handoffBusy || !preferences.allowsLiveActions)
                        }
                    }

                    ForEach(directory.cloudSprites) { sprite in
                        let isWaking = wallet.wakingMachineIDs.contains(sprite.id)
                        let hasPass = wallet.lastMintedPasses[sprite.id] != nil
                        RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: sprite.isAwake ? "cloud.bolt.fill" : "moon.zzz.fill")
                                    .foregroundStyle(sprite.isAwake ? Color.regentSuccess : Color.regentTextMuted)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(sprite.displayName).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(.regentText)
                                    Text("Fly Sprite · \(isWaking ? "Waking…" : sprite.statusLabel)\(sprite.wakeOnOpenOnly && !sprite.isAwake ? " · Never woken in background" : "")")
                                        .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } trailing: {
                            Button {
                                commandCount += 1
                                runHandoff {
                                    let pass = try await wallet.openMachinePass(
                                        machineId: sprite.id,
                                        targetKind: .cloudSprite,
                                        currentStatus: sprite.status,
                                        backgroundPoll: false
                                    )
                                    router.showToast(sprite.isAwake ? "Connected to \(sprite.displayName)." : "Waking \(sprite.displayName) · pass valid \(pass.ttlSeconds)s.")
                                }
                            } label: {
                                HStack(spacing: RegentSpacing.xxs) {
                                    if isWaking { ProgressView().controlSize(.small) }
                                    Text(isWaking ? "Waking…" : (sprite.isAwake || hasPass ? "Open" : "Tap to Wake"))
                                        .font(.regentSemiBold(12, relativeTo: .caption))
                                }
                                .foregroundStyle(sprite.isAwake ? Color.regentSuccess : chapter.key)
                                .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 32)
                                .background(Color.regentTintFill(sprite.isAwake ? Color.regentSuccess : chapter.key), in: Capsule())
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                            .disabled(isWaking || handoffBusy || !preferences.allowsLiveActions)
                        }
                    }

                    if directory.cloakDesktops.isEmpty && directory.cloudSprites.isEmpty {
                        Text("No Privy-linked desktops or Fly Sprites found yet.")
                            .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                    }
                } else if wallet.isRefreshingDirectory {
                    HStack(spacing: RegentSpacing.compact) {
                        ProgressView().controlSize(.small)
                        Text("Loading Privy machine directory…").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                    }
                } else {
                    Text("View Privy-linked Cloak Desktops and Fly Sprites without waking sleeping machines.")
                        .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                }

                Button {
                    Task { await wallet.refreshMachineDirectory() }
                } label: {
                    HStack {
                        Label("Refresh Privy Directory", systemImage: "arrow.clockwise")
                        Spacer()
                        if wallet.isRefreshingDirectory { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(wallet.isRefreshingDirectory || !preferences.allowsLiveActions)
            } header: {
                Text("Privy Machine Directory")
            } footer: {
                Text("Background refreshes strictly read status without waking sleeping Fly Sprites. Tap a sleeping sprite to wake it explicitly.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var desktopControlsSection: some View {
        if cloak.isPairedAndConfirmed, let control = cloak.controlStatus {
            RegentSection {
                RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Cloak Incognito").font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(.regentText)
                        let appsCountLabel = control.connectedAppCount == 1 ? "1 app" : "\(control.connectedAppCount) apps"
                        Text(control.appsPaused ? "Paused · \(appsCountLabel) blocked" : "Running · \(appsCountLabel) · \(control.securityProfile.label)")
                            .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(control.appsPaused ? Color.regentWarning : Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } trailing: {
                    Button {
                        if control.appsPaused {
                            commandCount += 1
                            runHandoff { _ = try await cloak.setAppsPaused(false) }
                        } else {
                            pendingConfirmAction = .pauseApps
                        }
                    } label: {
                        Label(control.appsPaused ? "Start" : "Stop", systemImage: control.appsPaused ? "play.fill" : "pause.fill")
                            .font(.regentSemiBold(12, relativeTo: .caption))
                            .foregroundStyle(control.appsPaused ? Color.regentSuccess : Color.regentWarning)
                            .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
                            .background(Color.regentTintFill(control.appsPaused ? Color.regentSuccess : Color.regentWarning), in: Capsule())
                    }.buttonStyle(RegentPressScaleButtonStyle()).disabled(handoffBusy || !preferences.allowsLiveActions)
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }

                ForEach(control.earn.providers) { provider in
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxs) {
                                Text(provider.name).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(.regentText)
                            } trailing: {
                                Text(provider.statusLabel).font(.regentMono(10, relativeTo: .caption2))
                                    .foregroundStyle(provider.isServing ? Color.regentSuccess : Color.regentTextMuted)
                                    .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
                                    .background(Color.regentTintFill(provider.isServing ? Color.regentSuccess : Color.regentTextMuted), in: Capsule())
                            }
                            Text([provider.activeModel, provider.formattedEarnedUSD, provider.settlement].compactMap { $0 }.joined(separator: " · "))
                                .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } trailing: {
                        if provider.canControl || provider.isServing {
                            let isTransitioning = provider.status == "starting" || provider.status == "stopping"
                            Button {
                                commandCount += 1
                                runHandoff { _ = try await cloak.setEarnServing(provider: provider.id, start: !provider.isServing) }
                            } label: {
                                Text(isTransitioning ? provider.statusLabel : (provider.isServing ? "Stop" : "Start"))
                                    .font(.regentSemiBold(12, relativeTo: .caption))
                                    .foregroundStyle(isTransitioning ? Color.regentTextMuted : (provider.isServing ? Color.regentError : Color.regentSuccess))
                                    .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
                                    .background(Color.regentTintFill(isTransitioning ? Color.regentTextMuted : (provider.isServing ? Color.regentError : Color.regentSuccess)), in: Capsule())
                            }.buttonStyle(RegentPressScaleButtonStyle()).disabled(handoffBusy || isTransitioning || !preferences.allowsLiveActions)
                        }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                }

                if control.securityProfile == .localOnly {
                    Label("Desktop locked to Local Only", systemImage: "lock.shield.fill")
                        .font(.regentMedium(13, relativeTo: .footnote)).foregroundStyle(Color.regentSuccess)
                } else {
                    Button(role: .destructive) {
                        pendingConfirmAction = .lockLocalOnly
                    } label: {
                        Label("Lock Desktop to Local Only", systemImage: "lock.shield")
                    }.disabled(handoffBusy || !preferences.allowsLiveActions)
                }
            } header: {
                Text("Remote Controls & Idle Earn")
            } footer: {
                Text("Pause Cloak Incognito coding agents, start or stop idle compute earning (Darkbloom & Antseed), or lock desktop strictly to Local Only. Mobile can never weaken desktop security.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var queuedHandoffSection: some View {
        let queued = chat.threads.filter { $0.pendingCloakTransfer != nil }
        if !queued.isEmpty {
            RegentSection("Waiting to send") {
                ForEach(queued) { thread in
                    Text(thread.pendingCloakTransfer?.title ?? thread.title)
                    Button("Cancel queued send", role: .destructive) { runHandoff { try await chat.removeQueuedCloak(thread.id) } }.disabled(cloak.exchangingCloak || handoffBusy)
                }
            }
        }
    }

    @ViewBuilder private func compareRepliesSection(_ current: ChatThread) -> some View {
        let family = current.cloakThreadID ?? current.id, transcript = CloakTranscript(reviewing: current, excluding: chat.streamingMessageID, throughLastQuestion: true)
        if let question = transcript.messages.last, question.role == .user {
            let answers = chat.threads.compactMap { thread -> (UUID, CloakTranscript.Message)? in
                guard (thread.cloakThreadID ?? thread.id) == family else { return nil }
                let msgs = CloakTranscript(reviewing: thread, excluding: chat.streamingMessageID, throughLastQuestion: false).messages, count = transcript.messages.count
                return (msgs.count > count && msgs.prefix(count).elementsEqual(transcript.messages) && msgs[count].role == .assistant) ? (thread.id, msgs[count]) : nil
            }
            let unique = answers.enumerated().filter { i, ans in !answers.prefix(i).contains { $0.1.id == ans.1.id } }.map(\.element)
            if unique.count > 1 {
                RegentSection("Compare replies") {
                    Text(verbatim: question.text).font(.regentDisplay(17, relativeTo: .headline))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: width == .regular && !typeSize.isAccessibilitySize ? 2 : 1), alignment: .leading, spacing: RegentSpacing.md) {
                        ForEach(unique, id: \.0) { answer in
                            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                                Text(answer.1.model ?? "Assistant").font(.regentSemiBold(14, relativeTo: .subheadline)); Text(verbatim: answer.1.text).textSelection(.enabled)
                                Button("Continue this conversation") { chat.selectedThreadID = answer.0; dismiss() }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
    }

    private func reviewSheet(_ item: HandoffReview) -> some View {
        NavigationStack {
            List {
                RegentSection { Text(item.sourceThreadID == nil ? "Save a separate copy on this iPhone." : "Only the text below will be sent to the paired desktop. Attachments, drafts and private instructions stay here.") }
                RegentSection(item.snapshot.title) {
                    ForEach(item.snapshot.messages) { msg in VStack(alignment: .leading, spacing: RegentSpacing.xxs) { Text(msg.role == .user ? "You" : msg.model ?? "Assistant").font(.regentSemiBold(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted); Text(verbatim: msg.text).textSelection(.enabled) } }
                }
                RegentSection {
                    if let handoffError { Text(handoffError).foregroundStyle(Color.regentError) }
                    Button(item.sourceThreadID == nil ? "Continue on iPhone" : "Send to " + item.peerName) {
                        runHandoff {
                            if let id = item.sourceThreadID { try await chat.queueCloak(item.snapshot, from: id, to: item.peerID); handoffReview = nil; await cloak.syncCloak(chat: chat) }
                            else { try await chat.openCloak(item.snapshot, from: item.peerID); handoffReview = nil; dismiss() }
                        }
                    }.disabled(handoffBusy)
                }
            }.regentGroupedList(.plain).navigationTitle(item.sourceThreadID == nil ? "From " + item.peerName : "Review handoff").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel") { handoffError = nil; handoffReview = nil }
                    RegentHelpButton(topic: .controlDeck)
                }
            }
        }.regentSheet()
    }

    private func prepareHandoff(_ thread: ChatThread, mac: CloakPairedMacEndpoint, compare: Bool) {
        let snapshot = CloakTranscript(reviewing: thread, excluding: chat.streamingMessageID, throughLastQuestion: compare)
        do { try snapshot.validate(); guard !compare || snapshot.messages.last?.role == .user else { handoffError = "Choose a question with visible text."; return }
            handoffError = nil; handoffReview = HandoffReview(snapshot: snapshot, peerID: mac.id, peerName: mac.deviceName, sourceThreadID: thread.id)
        } catch { handoffError = "This chat needs visible text and must fit in a 1 MB handoff of up to 512 messages." }
    }

    private func runHandoff(_ action: @escaping @MainActor () async throws -> Void) { guard !handoffBusy else { return }; handoffBusy = true; handoffError = nil; Task { defer { handoffBusy = false }; do { try await action() } catch { handoffError = error.localizedDescription } } }

    @ViewBuilder private var activeGuaranteesSection: some View {
        if let thread = chat.activeThread {
            RegentSection("Active Guarantees · This Thread") {
                ForEach(ActiveGuarantee.evaluate(route: thread.route, policy: preferences.allowedConnections, shieldEnabled: preferences.privacyShieldPolicy.isActive, reviewBeforeCloudSend: preferences.reviewBeforeCloudSend, hasLocalMemory: !chat.localMemory.isEmpty, toolsEnabled: thread.toolsEnabled)) { item in
                    HStack(alignment: .top, spacing: RegentSpacing.sm) {
                        Image(systemName: item.symbol).foregroundStyle(item.isStrong ? Color.regentSuccess : Color.regentWarning).frame(width: 20)
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) { Text(item.title).font(.regentMedium(13)).foregroundStyle(.regentText); Text(item.detail).font(.regentBody(12)).foregroundStyle(Color.regentTextMuted) }
                    }.padding(.vertical, RegentSpacing.xxxs)
                }
            }
        }
    }

    private var memoryGauge: some View {
        let cap = max(snap.physicalMemoryGB, 0.01), active = min(max(snap.footprintCurrentGB / cap, 0), 1), peak = min(max(snap.footprintPeakGB / cap, 0), 1), stroke = StrokeStyle(lineWidth: 7, lineCap: .round)
        return VStack(spacing: RegentSpacing.xxxs) {
            ZStack {
                Circle().trim(from: 0, to: 0.75).stroke(Color.yukonMineralRule, style: stroke)
                Circle().trim(from: 0, to: 0.75 * active).stroke(Color.white, style: stroke)
                Circle().trim(from: max(0, 0.75 * peak - 0.004), to: min(0.75, 0.75 * peak + 0.004)).stroke(Color.yukonSpark, lineWidth: 11)
            }.rotationEffect(.degrees(135)).frame(width: min(dialSize, 200), height: min(dialSize, 200)).overlay {
                VStack(spacing: RegentSpacing.xxxs) {
                    Text(snap.footprintCurrentGB, format: .number.precision(.fractionLength(2))).font(.regentNumeral(30, relativeTo: .title)).foregroundStyle(Color.yukonOnMineral).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
                    Text("GB active").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineralMuted)
                }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, RegentSpacing.cardInset)
            }
            Text(String(format: "%.2f GB peak · of %.1f GB", snap.footprintPeakGB, snap.physicalMemoryGB)).font(.regentMono(10, relativeTo: .caption2).monospacedDigit()).foregroundStyle(Color.yukonOnMineralSubtle)
        }.animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: active).animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: peak)
            .accessibilityElement(children: .ignore).accessibilityLabel(String(format: "Memory, %.2f gigabytes active, %.2f peak of %.1f gigabytes", snap.footprintCurrentGB, snap.footprintPeakGB, snap.physicalMemoryGB))
    }

    private var telemetryReadings: some View {
        VStack(spacing: 0) {
            telemetryStat("KV Cache", value: "\(snap.kvCacheTokens.formatted()) tok")
            Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)
            telemetryStat("Decode", value: snap.lastTokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "—")
            Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)
            telemetryStat("Expert Hit", value: snap.coldExpertHitRate.map { String(format: "%.0f%%", min(max($0, 0), 1) * 100) } ?? "—")
        }
    }
    private func telemetryStat(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            Text(title).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineralSubtle)
            Text(value).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText()).font(.regentNumeral(19, relativeTo: .title3)).foregroundStyle(Color.yukonOnMineral)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, RegentSpacing.compact)
    }

    private var phaseColor: Color { switch snap.phase { case .ready: .regentSuccess; case .generating, .preparingPrompt, .loading: chapter.key; case .unloaded: .regentTextMuted; case .failed: .regentError } }
    private var thermalColor: Color { switch snap.thermalLabel { case "Nominal": .regentSuccess; case "Fair": chapter.key; case "Warm": .regentWarning; default: .regentError } }
    private var memoryColor: Color { let r = snap.footprintCurrentGB / max(snap.physicalMemoryGB, 1); return (snap.thermalLabel == "Hot" || r > 0.72) ? .regentError : ((snap.thermalLabel == "Warm" || r > 0.55) ? .regentWarning : .regentSuccess) }

    private var runtimeTargetModel: OnDeviceModelID {
        snap.loadedModelID ?? snap.activeModelID ?? chat.activeThread?.route.onDeviceModelID ?? chat.preferredInstalledOnDeviceModel
    }

    private var activeLocalModel: OnDeviceModelID {
        if let transfer = chat.pendingModelTransfer { return transfer }
        if let selected = chat.activeThread?.route.onDeviceModelID { return selected }
        if case .failed = chat.modelInstallState { return .inkling2Mini }
        if case .failed = chat.nanbeigeInstallState { return .nanbeige43_3B }
        return chat.preferredInstalledOnDeviceModel
    }
}

private struct RuntimeTelemetrySparkline: View {
    let points: [ChatStore.RuntimeTelemetryPoint]
    private var latestRate: Double { points.last?.tokensPerSecond ?? 0 }
    private var peakRate: Double { points.map(\.tokensPerSecond).max() ?? 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text("Throughput over time").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineralSubtle)
                Spacer()
                Text(String(format: "%.1f tok/s · peak %.1f", latestRate, peakRate)).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineral).monospacedDigit()
            }
            YukonTelemetryGraphic(motif: .steppedCurve(points.map(\.tokensPerSecond)), height: 52)
        }.padding(.vertical, RegentSpacing.xs).accessibilityElement(children: .ignore).accessibilityLabel(String(format: "Decode throughput %.1f tokens per second, peak %.1f", latestRate, peakRate))
    }
}
