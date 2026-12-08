import RegentsCore
import RegentsInkling
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var isVerifying = false
    @State private var handoffReview: HandoffReview?
    @State private var handoffError: String?
    @State private var handoffBusy = false
    @State private var pendingConfirmAction: DangerousDesktopAction?

    private enum DangerousDesktopAction: Identifiable {
        case lockLocalOnly, pauseApps, disconnectDesktop
        var id: Int { hashValue }
        var title: String {
            switch self {
            case .lockLocalOnly: "Lock Desktop to Local Only?"
            case .pauseApps: "Stop CloakDoor Connected Apps?"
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
                queuedHandoffSection
                if let current = chat.activeThread { compareRepliesSection(current) }
                RegentSection {
                    checkpointSummaryRow
                    Button { showingFolderImporter = true } label: { Label("Import Checkpoint Folder from Files…", systemImage: "folder.badge.plus") }
                    if chat.modelInstallState.isInstalled {
                        Button { Task { isVerifying = true; await chat.verifyInstalledCheckpoint(); isVerifying = false } } label: { HStack { Label("Verify SHA-256 Integrity", systemImage: "checkmark.seal"); Spacer(); if isVerifying { ProgressView().controlSize(.small) } } }.disabled(isVerifying)
                    }
                } header: { Text("Model weights · 9.45 GB") } footer: { Text("A first install needs 13 GB free. You can also import an existing checkpoint folder from Files.").fixedSize(horizontal: false, vertical: true) }.disabled(!preferences.allowsLiveActions)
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
            .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { if case .success(let u) = $0, let f = u.first { Task { await chat.importLocalCheckpointFolder(f) } } }
            .regentFastSheet(item: $handoffReview) { reviewSheet($0) }
            .alert("Cloak handoff", isPresented: Binding(get: { handoffError != nil && handoffReview == nil }, set: { if !$0 { handoffError = nil } })) { Button("OK") { handoffError = nil } } message: { Text(handoffError ?? "") }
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
                    case .disconnectDesktop: runHandoff { try await cloak.disconnect() }
                    }
                }
                Button("Cancel", role: .cancel) { pendingConfirmAction = nil }
            } message: { action in
                Text(action.message)
            }
            .task(id: scenePhase) {
                guard scenePhase == .active, preferences.allowsLiveActions else { return }
                while !Task.isCancelled {
                    if !handoffBusy {
                        await cloak.syncCloak(chat: chat)
                        if cloak.isPairedAndConfirmed { await cloak.refreshCompanionState() }
                    }
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
        }.sensoryFeedback(.impact(weight: .light), trigger: commandCount).sensoryFeedback(.selection, trigger: preferences.privacyShieldPolicy.blockSecrets).regentSheet()
    }

    private var localRuntimeSection: some View {
        RegentSection("Local Runtime") {
            VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
                RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    HStack(spacing: RegentSpacing.sm) {
                        Image(systemName: snap.phase.hasLoadedWeights ? "cpu.fill" : "cpu").font(.regentIconLarge).foregroundStyle(phaseColor).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)).symbolEffect(.pulse, options: .nonRepeating, isActive: !reduceMotion && snap.phase == .loading)
                            .frame(width: 40, height: 40).background(Color.regentTintFill(phaseColor), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) { Text("Inkling 2 Mini").font(.regentDisplay(20, relativeTo: .title3)).fixedSize(horizontal: false, vertical: true).foregroundStyle(.regentText); Text(snap.phase.label).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(phaseColor) }
                    }
                } trailing: {
                    Text(snap.thermalLabel).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(thermalColor).lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.xxs).background(Color.regentTintFill(thermalColor), in: Capsule())
                }
                ViewThatFits(in: .horizontal) { HStack(spacing: RegentSpacing.md) { memoryGauge; telemetryReadings }; VStack(spacing: RegentSpacing.md) { memoryGauge; telemetryReadings } }.frame(maxWidth: .infinity)
                if chat.telemetryHistory.count >= 2 { RuntimeTelemetrySparkline(points: chat.telemetryHistory) }
                let controls = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: RegentSpacing.compact)) : AnyLayout(HStackLayout(spacing: RegentSpacing.compact))
                controls {
                    if snap.phase.hasLoadedWeights {
                        Button { commandCount += 1; Task { await chat.ejectLocalModel() } } label: { Label("Eject RAM", systemImage: "eject.fill") }.buttonStyle(RegentSecondaryButtonStyle())
                        Button { commandCount += 1; Task { await chat.clearLocalKVCache() } } label: { Label("Clear KV", systemImage: "trash") }.buttonStyle(RegentSecondaryButtonStyle())
                    } else { InklingWarmUpControl().buttonStyle(RegentPrimaryButtonStyle()).disabled(!chat.hardwareStatus.isSimulatorMock && (!chat.hardwareStatus.canRunOnDevice || !chat.modelInstallState.isInstalled)) }
                }
            }.padding(.vertical, RegentSpacing.compact)
        }
    }

    @ViewBuilder private var cloakHandoffSection: some View {
        RegentSection("Cloak Desktop · Companion") {
            if let mac = cloak.pairedEndpoint {
                LabeledContent(mac.deviceName, value: mac.confirmed ? "\(cloak.pairedPlatform.shortLabel) · \(cloak.activeRoute.shortLabel)" : "Awaiting approval")
                if let host = mac.tailscaleOrigin?.host ?? mac.lanOrigin?.host { Text(verbatim: host).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted) }
                if !mac.confirmed { Text("Approve this iPhone in Cloak Desktop."); Button("Discard invitation", role: .destructive) { cloak.discardPendingPairing() } }
                Button("Refresh desktop status") { Task { await cloak.syncCloak(chat: chat); await cloak.refreshCompanionState() } }
                Button("Disconnect desktop", role: .destructive) { pendingConfirmAction = .disconnectDesktop }.disabled(cloak.exchangingCloak || handoffBusy)
                if mac.confirmed {
                    if let activeThread = chat.activeThread {
                        Button {
                            commandCount += 1
                            chat.requestRouteChange(.hybridAuto(effort: .medium, preferredDesktopModel: nil), for: activeThread.id)
                            router.showToast("Switched active chat to Auto (Hybrid Cascade).")
                        } label: {
                            HStack {
                                Label("Use Auto (Hybrid Cascade)", systemImage: "sparkles.rectangle.stack.fill")
                                Spacer()
                                if activeThread.route.isHybridAuto { Image(systemName: "checkmark").foregroundStyle(.regentAccent) }
                            }
                        }
                        if !cloak.remoteModels.isEmpty {
                            ForEach(cloak.remoteModels.prefix(6)) { remote in
                                let isSelected: Bool = {
                                    if case .cloakMac(let activeID) = activeThread.route { return activeID == remote.id }
                                    return false
                                }()
                                Button {
                                    commandCount += 1
                                    chat.requestRouteChange(.cloakMac(modelName: remote.id), for: activeThread.id)
                                    router.showToast("Using \(remote.name) on \(mac.deviceName).")
                                } label: {
                                    HStack(spacing: RegentSpacing.xs) {
                                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                            Text(remote.pinned ? "★ \(remote.name)" : remote.name).font(.regentMedium(14, relativeTo: .subheadline)).foregroundStyle(.regentText)
                                            Text([remote.loaded ? "Loaded" : nil, remote.quant, remote.sizeBytes > 0 ? ByteFormatters.formatBytes(remote.sizeBytes) : nil].compactMap { $0 }.joined(separator: " · "))
                                                .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                                        }
                                        Spacer()
                                        if isSelected { Image(systemName: "checkmark").foregroundStyle(.regentAccent) }
                                    }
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
                    }
                    if let thread = chat.activeThread, !thread.messages.isEmpty, thread.pendingCloakTransfer == nil {
                        Button("Review conversation for desktop") { prepareHandoff(thread, mac: mac, compare: false) }
                        if thread.messages.contains(where: { $0.role == .user }) { Button("Compare answers to latest question") { prepareHandoff(thread, mac: mac, compare: true) } }
                    }
                    ForEach(cloak.incomingTransfers) { transfer in
                        Button("From \(mac.deviceName): \(transfer.title)") { handoffReview = HandoffReview(snapshot: transfer, peerID: mac.id, peerName: mac.deviceName, sourceThreadID: nil) }.accessibilityIdentifier("cloak-delivery-" + transfer.id.uuidString)
                    }
                }
            } else {
                Text("Connect both devices to Wi-Fi or Tailscale. Scan or paste the pairing invitation from Cloak Desktop (macOS, Windows, or Linux).").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                Button("Scan Pairing QR", systemImage: "qrcode.viewfinder") { dismiss(); router.present(.qrScanner) }
                Button("3-Step Desktop & Web Guide", systemImage: "laptopcomputer.and.iphone") { dismiss(); router.present(.trioSetup) }
                PasteButton(payloadType: String.self) { strings in
                    guard let raw = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { handoffError = "Paste a pairing invitation from Cloak."; return }
                    do { try cloak.reviewPairingInput(raw) } catch { handoffError = error.localizedDescription }
                }
                if let invite = cloak.pendingInvite {
                    Text(invite.tailscaleOrigin?.absoluteString ?? invite.lanOrigin?.absoluteString ?? invite.deviceName).font(.regentMono(12, relativeTo: .caption)).textSelection(.enabled)
                    Button("Pair with \(invite.deviceName)") { runHandoff { await cloak.pair(invite: invite, router: router) } }
                }
            }
            if let delivered = cloak.lastCloakDelivery { Text(delivered).foregroundStyle(Color.regentTextMuted) }
            if let notice = cloak.notice { Text(notice).foregroundStyle(Color.regentTextMuted) }
        }
    }

    @ViewBuilder private var desktopControlsSection: some View {
        if cloak.isPairedAndConfirmed, let control = cloak.controlStatus {
            RegentSection {
                RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("CloakDoor Connected Apps").font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(.regentText)
                        Text(control.appsPaused ? "Paused · \(control.connectedAppCount) apps blocked" : "Running · \(control.connectedAppCount) apps · \(control.securityProfile.label)")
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
                            Button {
                                commandCount += 1
                                runHandoff { _ = try await cloak.setEarnServing(provider: provider.id, start: !provider.isServing) }
                            } label: {
                                Text(provider.isServing ? "Stop" : "Start")
                                    .font(.regentSemiBold(12, relativeTo: .caption))
                                    .foregroundStyle(provider.isServing ? Color.regentError : Color.regentSuccess)
                                    .padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
                                    .background(Color.regentTintFill(provider.isServing ? Color.regentError : Color.regentSuccess), in: Capsule())
                            }.buttonStyle(RegentPressScaleButtonStyle()).disabled(handoffBusy || !preferences.allowsLiveActions)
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
                Text("Pause CloakDoor coding agents, start or stop idle compute earning (Darkbloom & Antseed), or lock desktop strictly to Local Only. Mobile can never weaken desktop security.")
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
                    Button("Cancel") { handoffReview = nil }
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
        let cap = max(snap.physicalMemoryGB, 0.01), active = min(max(snap.footprintCurrentGB / cap, 0), 1), peak = min(max(snap.footprintPeakGB / cap, 0), 1), stroke = StrokeStyle(lineWidth: 9, lineCap: .round)
        return VStack(spacing: RegentSpacing.xxxs) {
            ZStack {
                Circle().trim(from: 0, to: 0.75).stroke(Color.regentTrack, style: stroke)
                Circle().trim(from: 0, to: 0.75 * active).stroke(memoryColor, style: stroke)
                Circle().trim(from: max(0, 0.75 * peak - 0.002), to: min(0.75, 0.75 * peak + 0.002)).stroke(.regentText, lineWidth: 13)
            }.rotationEffect(.degrees(135)).frame(width: min(dialSize, 220), height: min(dialSize, 220)).overlay {
                VStack(spacing: RegentSpacing.xxxs) {
                    Text(snap.footprintCurrentGB, format: .number.precision(.fractionLength(2))).font(.regentNumeral(32, relativeTo: .title)).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
                    Text("GB active").font(.regentBody(12, relativeTo: .caption))
                }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, RegentSpacing.cardInset)
            }
            Text(String(format: "%.2f GB peak", snap.footprintPeakGB)).font(.regentBody(12, relativeTo: .caption).monospacedDigit()).foregroundStyle(Color.regentTextMuted)
            Text(String(format: "of %.1f GB RAM", snap.physicalMemoryGB)).font(.regentBody(11, relativeTo: .caption2).monospacedDigit()).foregroundStyle(Color.regentTextMuted)
        }.animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: active).animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: peak)
            .accessibilityElement(children: .ignore).accessibilityLabel(String(format: "Memory, %.2f gigabytes active, %.2f peak of %.1f gigabytes", snap.footprintCurrentGB, snap.footprintPeakGB, snap.physicalMemoryGB))
    }

    private var telemetryReadings: some View {
        RegentHairlines {
            telemetryStat("KV Cache", value: "\(snap.kvCacheTokens.formatted()) tok")
            telemetryStat("Decode", value: snap.lastTokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "—")
            telemetryStat("Expert Hit", value: snap.coldExpertHitRate.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
        }
    }
    private func telemetryStat(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) { Text(title).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted); Text(value).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText()).font(.regentNumeral(20, relativeTo: .title3)).foregroundStyle(.regentText) }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, RegentSpacing.compact)
    }

    private var phaseColor: Color { switch snap.phase { case .ready: .regentSuccess; case .generating, .preparingPrompt, .loading: chapter.key; case .unloaded: .regentTextMuted; case .failed: .regentError } }
    private var thermalColor: Color { switch snap.thermalLabel { case "Nominal": .regentSuccess; case "Fair": chapter.key; case "Warm": .regentWarning; default: .regentError } }
    private var memoryColor: Color { let r = snap.footprintCurrentGB / max(snap.physicalMemoryGB, 1); return (snap.thermalLabel == "Hot" || r > 0.72) ? .regentError : ((snap.thermalLabel == "Warm" || r > 0.55) ? .regentWarning : .regentSuccess) }

    @ViewBuilder private var checkpointSummaryRow: some View {
        switch chat.modelInstallState {
        case .installed(let b, let c): Label("\(ByteFormatters.formatBytes(b)) · \(c) files installed", systemImage: "checkmark.circle.fill").font(.regentMedium(13)).foregroundStyle(Color.regentSuccess)
        case .downloading(let p): VStack(alignment: .leading, spacing: RegentSpacing.xs) { ProgressView(value: p.fractionCompleted).regentAccentTint(); RegentAdaptiveRow { Text("\(ByteFormatters.formatBytes(p.downloadedBytes)) / \(ByteFormatters.formatBytes(p.totalBytes))").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted) } trailing: { Button("Pause") { Task { await chat.modelManager.pauseDownload() } } } }
        case .verifying(let f, let d, let t): HStack(spacing: RegentSpacing.compact) { ProgressView().controlSize(.small); Text("Verifying \(d)/\(t): \(f)").font(.regentMono(11, relativeTo: .caption2)).fixedSize(horizontal: false, vertical: true) }
        case .paused(let b, _): RegentAdaptiveRow { Text("Paused (\(ByteFormatters.formatBytes(b)) saved)").font(.regentBody(13)).foregroundStyle(Color.regentWarning) } trailing: { Button("Resume") { Task { await chat.modelManager.startDownload() } } }
        case .failed(let msg): VStack(alignment: .leading, spacing: RegentSpacing.xs) { Text(msg).font(.regentBody(12)).foregroundStyle(Color.regentError); Button("Retry Download") { Task { await chat.modelManager.startDownload() } } }
        case .checkingManifest: HStack(spacing: RegentSpacing.compact) { ProgressView().controlSize(.small); Text("Fetching Hugging Face manifest…") }
        case .notInstalled: RegentAdaptiveRow { Text("Download Inkling for offline chat").font(.regentBody(13)).foregroundStyle(Color.regentTextMuted) } trailing: { Button("Download (9.45 GB)") { Task { await chat.modelManager.startDownload() } }.disabled(!chat.hardwareStatus.canRunOnDevice) }
        }
    }
}

private struct RuntimeTelemetrySparkline: View {
    let points: [ChatStore.RuntimeTelemetryPoint]
    @Environment(\.regentChapter) private var chapter
    private var latestRate: Double { points.last?.tokensPerSecond ?? 0 }
    private var peakRate: Double { points.map(\.tokensPerSecond).max() ?? 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(alignment: .firstTextBaseline) { Text("Throughput").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted); Spacer(); Text(String(format: "%.1f tok/s · peak %.1f", latestRate, peakRate)).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(.regentAccent).monospacedDigit() }
            Canvas { context, size in
                guard points.count >= 2, size.width > 4, size.height > 4 else { return }
                let rates = points.map(\.tokensPerSecond), minVal = max(0, (rates.min() ?? 0) * 0.82), maxVal = max(minVal + 2.0, (rates.max() ?? 10) * 1.12), range = maxVal - minVal, insetX: CGFloat = 4, usableW = max(1, size.width - insetX * 2), insetTop: CGFloat = 5, usableH = max(1, size.height - insetTop - 4)
                for frac in [0.25, 0.5, 0.75] { let y = insetTop + usableH * CGFloat(frac); var g = Path(); g.move(to: CGPoint(x: insetX, y: y)); g.addLine(to: CGPoint(x: size.width - insetX, y: y)); context.stroke(g, with: .color(Color.regentChrome.opacity(RegentOpacity.subtleGrid)), lineWidth: RegentSpacing.hairline) }
                let coords = rates.enumerated().map { CGPoint(x: insetX + usableW * CGFloat($0) / CGFloat(rates.count - 1), y: insetTop + usableH * CGFloat(1.0 - ($1 - minVal) / range)) }
                var line = Path(); line.move(to: coords[0]); for i in 1..<coords.count { line.addQuadCurve(to: CGPoint(x: (coords[i - 1].x + coords[i].x) * 0.5, y: (coords[i - 1].y + coords[i].y) * 0.5), control: coords[i - 1]) }; if let last = coords.last { line.addLine(to: last) }
                var area = line; if let last = coords.last, let first = coords.first { area.addLine(to: CGPoint(x: last.x, y: size.height)); area.addLine(to: CGPoint(x: first.x, y: size.height)); area.closeSubpath() }
                context.fill(area, with: .linearGradient(Gradient(colors: [chapter.key.opacity(RegentOpacity.sparklineArea), chapter.key.opacity(0)]), startPoint: CGPoint(x: 0, y: insetTop), endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(chapter.key), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if let last = coords.last { context.fill(Path(ellipseIn: CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)), with: .color(chapter.key)) }
            }.frame(height: 52).accessibilityHidden(true)
        }.padding(.vertical, RegentSpacing.xs).accessibilityElement(children: .ignore).accessibilityLabel(String(format: "Decode throughput %.1f tokens per second, peak %.1f", latestRate, peakRate))
    }
}
