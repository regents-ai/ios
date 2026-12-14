import RegentsCore
import SwiftUI

struct WorkTabView: View {
    private enum ConfirmAction: Identifiable {
        case pauseApps
        case lockLocalOnly
        case strictOfflineSession
        case rotatePolicyEpoch
        case revokeBrokerLeases
        case stopEngine(CloakActiveEngineSummary)
        case cancelTask(CloakTaskmarketTask)

        var id: String {
            switch self {
            case .pauseApps: "pause-apps"
            case .lockLocalOnly: "lock-local-only"
            case .strictOfflineSession: "strict-offline-session"
            case .rotatePolicyEpoch: "rotate-policy-epoch"
            case .revokeBrokerLeases: "revoke-broker-leases"
            case .stopEngine(let e): "stop-engine-\(e.id)"
            case .cancelTask(let task): "cancel-\(task.id)"
            }
        }

        var title: String {
            switch self {
            case .pauseApps: "Stop Cloak Incognito?"
            case .lockLocalOnly: "Lock Desktop to Local Only?"
            case .strictOfflineSession: "Trigger Strict Offline Session?"
            case .rotatePolicyEpoch: "Rotate PolicyEpoch?"
            case .revokeBrokerLeases: "Revoke All Secrets & SSH Leases?"
            case .stopEngine(let e): "Stop \(e.name)?"
            case .cancelTask: "Cancel Taskmarket Job?"
            }
        }

        var confirmLabel: String {
            switch self {
            case .pauseApps: "Stop Connected Apps"
            case .lockLocalOnly: "Lock to Local Only"
            case .strictOfflineSession: "Enforce Strict Offline"
            case .rotatePolicyEpoch: "Rotate Epoch Now"
            case .revokeBrokerLeases: "Revoke All Leases"
            case .stopEngine: "Stop Engine"
            case .cancelTask: "Cancel Job"
            }
        }

        var message: String {
            switch self {
            case .pauseApps: "Connected coding agents and apps on your paired laptop will be paused immediately."
            case .lockLocalOnly: "Switches Cloak Desktop to Local Only and blocks Darkbloom, Antseed, Taskmarket, and cloud AI until re-enabled physically on the laptop."
            case .strictOfflineSession: "One-way lockdown: blocks all cloud & remote traffic, stops serving, and pauses apps. Re-enabling requires physical interaction on your desktop."
            case .rotatePolicyEpoch: "Increments Cloak Desktop’s PolicyEpoch so all previously staged agent proposals and stale grants immediately fail closed."
            case .revokeBrokerLeases: "Immediately revokes all active 1Password JIT handles and timed SSH leases issued by Cloak Desktop’s Secrets Broker."
            case .stopEngine(let e): "Requests Cloak Desktop to stop active runs in \(e.name) immediately."
            case .cancelTask(let task): "Stops “\(task.title)” on your paired laptop. Any unsubmitted work on this job will be discarded."
            }
        }
    }

    private struct WorkPollKey: Equatable {
        let scenePhase: ScenePhase
        let pairedID: UUID?
        let isPairedAndConfirmed: Bool
        let allowsLiveActions: Bool
    }

    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isBusy = false
    @State private var actionError: String?
    @State private var pendingConfirm: ConfirmAction?
    @State private var commandCount = 0
    @State private var isLiveActivityPinned = false
    @State private var showingPOIDHCapture = false
    #if DEBUG
    @State private var openPreviewDarkbloomMonitor = false
    #endif

    private var control: CloakRemoteControlStatus? { cloak.controlStatus }
    private var isLocalOnlyLocked: Bool { control?.securityProfile == .localOnly }
    private var isTaskmarketProfileBlocked: Bool { control?.securityProfile != .privateCloud }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RegentSpacing.section) {
                    if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                        RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: cloak.pairedEndpoint?.lastSeenAt)
                    }

                    if !cloak.isPairedAndConfirmed {
                        unpairedState
                        poidhSensorCard
                    } else {
                        pairedHeroCard
                        if let notice = cloak.lastLockdownNotice {
                            lockdownDeliveryBanner(notice: notice, state: cloak.lastLockdownDeliveryState)
                        }
                        if !cloak.pendingApprovals.isEmpty {
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                if let firstApproval = cloak.pendingApprovals.first(where: { !$0.isExpired(at: ctx.date) }) {
                                    pendingApprovalBanner(firstApproval)
                                }
                            }
                        }
                        if let control {
                            if !control.activeEngines.isEmpty {
                                activeEnginesSection(control)
                            }
                            if control.memoryGovernor != nil || control.spendGuardrails != nil {
                                desktopComputeAndSpendSection(control)
                            }
                            inferenceServingSection(control)
                            taskmarketSection(control)
                            poidhSensorCard
                            desktopGuardrailsSection(control)
                        } else {
                            connectingDesktopCard
                            poidhSensorCard
                        }
                        controlDeckLinkCard
                    }
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.top, RegentSpacing.xxs)
                .padding(.bottom, RegentSpacing.bottomClearance)
            }
            .defaultScrollAnchor(cloak.isPairedAndConfirmed ? .top : .center, for: .alignment)
            .regentBackdrop(.glows)
            .regentFastNavigation()
            .refreshable {
                guard router.allowsLiveActions else { return }
                guard cloak.isPairedAndConfirmed else { return }
                await cloak.refreshCompanionState(force: true)
            }
            .navigationTitle("Work")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    RegentHelpButton(topic: .work)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if cloak.isPairedAndConfirmed {
                        Button {
                            Task { await cloak.refreshCompanionState(force: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(!router.allowsLiveActions || isBusy)
                        .accessibilityLabel("Refresh laptop work status")
                    } else {
                        Button {
                            router.present(.qrScanner)
                        } label: {
                            Image(systemName: "qrcode.viewfinder")
                        }
                        .accessibilityLabel("Scan Cloak Desktop pairing QR")
                    }
                    Button {
                        router.present(.settings)
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .alert("Laptop Work", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
                Button("OK", role: .cancel) { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
            .confirmationDialog(
                pendingConfirm?.title ?? "",
                isPresented: Binding(get: { pendingConfirm != nil }, set: { if !$0 { pendingConfirm = nil } }),
                titleVisibility: .visible,
                presenting: pendingConfirm
            ) { action in
                Button(action.confirmLabel, role: .destructive) {
                    executeConfirmedAction(action)
                }
                Button("Cancel", role: .cancel) { pendingConfirm = nil }
            } message: { action in
                Text(action.message)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: commandCount)
            .onChange(of: cloak.isPairedAndConfirmed) { _, paired in
                if !paired {
                    pendingConfirm = nil
                    if isLiveActivityPinned {
                        isLiveActivityPinned = false
                        model.liveActivityCoordinator.endDesktopWorkActivity()
                    }
                }
            }
            .onChange(of: cloak.controlStatus) { _, updated in
                if let updated, isLiveActivityPinned, cloak.isPairedAndConfirmed {
                    model.liveActivityCoordinator.syncDesktopWorkActivity(
                        deviceName: cloak.pairedDeviceName,
                        control: updated,
                        hideBalances: preferences.hideBalances
                    )
                }
            }
            .onChange(of: router.pendingDesktopQuickAction, initial: true) { _, action in
                guard let action else { return }
                router.pendingDesktopQuickAction = nil
                guard cloak.isPairedAndConfirmed else {
                    router.showToast("Pair Cloak Desktop first to run quick lockdown actions.")
                    return
                }
                switch action {
                case "lock-local": pendingConfirm = .lockLocalOnly
                case "pause-apps": pendingConfirm = .pauseApps
                case "strict-offline": pendingConfirm = .strictOfflineSession
                default: break
                }
            }
            .onAppear {
                isLiveActivityPinned = model.liveActivityCoordinator.isDesktopWorkActivityActive
            }
            .regentFastSheet(isPresented: $showingPOIDHCapture) {
                POIDHProofCaptureSheet()
            }
            .onChange(of: cloak.controlStatus?.taskmarket?.activeTasks) { _, tasks in
                if case .cancelTask(let target) = pendingConfirm {
                    let stillCancellable = tasks?.contains(where: { $0.id == target.id && $0.canCancel }) ?? false
                    if !stillCancellable { pendingConfirm = nil }
                }
            }
            .task(id: WorkPollKey(
                scenePhase: scenePhase,
                pairedID: cloak.pairedEndpoint?.id,
                isPairedAndConfirmed: cloak.isPairedAndConfirmed,
                allowsLiveActions: router.allowsLiveActions
            )) {
                guard scenePhase == .active, router.allowsLiveActions, cloak.isPairedAndConfirmed else { return }
                while !Task.isCancelled {
                    if !isBusy {
                        await cloak.refreshCompanionState()
                    }
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
            #if DEBUG
            .navigationDestination(isPresented: $openPreviewDarkbloomMonitor) {
                DarkbloomMonitorDetailView()
            }
            .onAppear {
                if router.previewMode == .darkbloomMonitor, !openPreviewDarkbloomMonitor {
                    openPreviewDarkbloomMonitor = true
                }
            }
            #endif
        }
    }

    // MARK: - Unpaired State

    private var unpairedState: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            VStack(alignment: .leading, spacing: RegentSpacing.md) {
                HStack {
                    RegentEmblem().fill(YukonTileTone.olive.topColor).frame(width: 30, height: 18).accessibilityHidden(true)
                    Spacer()
                    HStack(spacing: RegentSpacing.xs) {
                        Circle().fill(Color.yukonSpark).frame(width: 6, height: 6)
                        Text("cloak desktop").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                    }
                }
                Text("Put your laptop to work")
                    .font(.regentDisplay(24, relativeTo: .title2))
                    .tracking(-0.5)
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Pair Cloak Desktop on your Mac, Windows PC, or Linux machine to remotely monitor and control Darkbloom, Antseed, and Taskmarket over encrypted Wi-Fi or Tailscale.")
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .lineSpacing(2)
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: RegentSpacing.compact) {
                    Button {
                        router.present(.qrScanner)
                    } label: {
                        Label("Scan Cloak Pairing QR", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())

                    Button {
                        router.present(.trioSetup)
                    } label: {
                        Label("3-Step Laptop Setup Guide", systemImage: "laptopcomputer.and.iphone")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                }
                .padding(.top, RegentSpacing.xxs)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .regentCard(padding: RegentSpacing.lg)

            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text("What unlocks when paired").regentEyebrowStyle(12)
                let cols = typeSize.isAccessibilitySize
                    ? [GridItem(.flexible())]
                    : [GridItem(.flexible(), spacing: RegentSpacing.sm), GridItem(.flexible(), spacing: RegentSpacing.sm)]
                LazyVGrid(columns: cols, spacing: RegentSpacing.sm) {
                    unpairedFeatureTile(eyebrow: "Idle Compute", title: "Darkbloom", detail: "Monitor live tok/s, RAM, models & control serving · 0% cut", tone: .olive, motif: .steppedCurve([0.22, 0.38, 0.52, 0.78, 0.90]))
                    unpairedFeatureTile(eyebrow: "P2P Compute", title: "Antseed", detail: "Base USDC compute routing · Coming soon", tone: .teal, motif: .radarRing)
                }
                unpairedFeatureTile(eyebrow: "Agent Jobs · Base USDC", title: "Taskmarket", detail: "Approve, monitor, and pause laptop-executed x402 tasks remotely.", tone: .cobalt, motif: .signalBars([0.92, 0.72, 0.48]))
            }
        }
    }

    private func unpairedFeatureTile(eyebrow: String, title: String, detail: String, tone: YukonTileTone, motif: YukonTelemetryMotif) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(alignment: .top) {
                Text(eyebrow).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineralMuted).lineLimit(1)
                Spacer(minLength: RegentSpacing.xxs)
                YukonTelemetryGraphic(motif: motif, size: CGSize(width: 26, height: 22))
            }
            Text(title).font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(Color.yukonOnMineral)
            Text(detail).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.yukonOnMineralMuted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(tone, padding: RegentSpacing.cardInset)
    }

    // MARK: - Paired Olive Mineral Hero

    private var pairedHeroCard: some View {
        let earnedText: String = {
            if preferences.hideBalances { return "••••" }
            guard let control else { return "—" }
            return control.combinedEarnedUSDC.formattedUSD
        }()
        let servingCount = control?.earn.providers.filter(\.isServing).count ?? 0
        let activeJobs = control?.taskmarket?.activeTaskCount ?? 0
        let liveDarkbloomCurve = cloak.darkbloomTelemetryHistory.compactMap(\.tokensPerSecond).filter { $0.isFinite && $0 >= 0 }
        let curveSeries: [Double] = {
            if liveDarkbloomCurve.count >= 2 { return liveDarkbloomCurve }
            return (servingCount > 0 || activeJobs > 0)
                ? [0.22, 0.34, 0.34, 0.56, 0.68, 0.68, 0.88]
                : [0.28, 0.28, 0.30, 0.28, 0.28, 0.30]
        }()

        let liveSummary: String = {
            var parts: [String] = []
            if servingCount > 0 { parts.append("\(servingCount) serving") }
            if let db = control?.darkbloom, let tps = db.tokensPerSecond, tps > 0 {
                parts.append(String(format: "%.1f tok/s", tps))
            } else if let db = control?.darkbloom, db.activeRequests > 0 {
                parts.append(db.activeRequests == 1 ? "1 live req" : "\(db.activeRequests) live reqs")
            }
            if activeJobs > 0 { parts.append(activeJobs == 1 ? "1 active job" : "\(activeJobs) active jobs") }
            if let tm = control?.taskmarket, tm.offeredTaskCount > 0 {
                parts.append(tm.offeredTaskCount == 1 ? "1 offer" : "\(tm.offeredTaskCount) offers")
            }
            if parts.isEmpty { return isLocalOnlyLocked ? "Locked · Local Only" : "Idle · Ready to earn" }
            return parts.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Connected Laptop")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                    Text(cloak.pairedDeviceName)
                        .font(.regentDisplay(18, relativeTo: .headline))
                        .foregroundStyle(Color.yukonOnMineral)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                HStack(spacing: RegentSpacing.xs) {
                    Circle()
                        .fill(cloak.activeRoute == .offline ? Color.yukonInactive : (servingCount > 0 || activeJobs > 0 ? Color.yukonSpark : Color.yukonLive))
                        .frame(width: 6, height: 6)
                    Text(cloak.activeRoute.shortLabel)
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.yukonOnMineral)
                        .fixedSize()
                }
                .padding(.horizontal, RegentSpacing.compact)
                .padding(.vertical, RegentSpacing.xxs)
                .background(Color.yukonMineralRule, in: Capsule())
            }

            YukonTelemetryGraphic(motif: .steppedCurve(curveSeries), height: 32)

            let amountLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xxxs))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: RegentSpacing.xs))
            amountLayout {
                Text(earnedText)
                    .font(.regentNumeral(42, relativeTo: .largeTitle))
                    .tracking(-1.0)
                    .monospacedDigit()
                    .foregroundStyle(Color.yukonOnMineral)
                    .lineLimit(1)
                    .minimumScaleFactor(0.32)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                Text("earned")
                    .font(.regentMono(13, relativeTo: .subheadline))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(preferences.hideBalances ? "Laptop earnings hidden" : "Laptop earnings \(earnedText)")

            Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)

            RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                Text(liveSummary)
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                let postureText = control?.humanFirstPostureLabel ?? "Connecting"
                let epochSuffix = control?.policyEpoch.map { " · Ep #\($0)" } ?? ""
                Text("\(cloak.pairedPlatform.shortLabel) · \(postureText)\(epochSuffix)")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.yukonOnMineralSubtle)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.olive, padding: RegentSpacing.md)
    }

    private func pendingApprovalBanner(_ approval: CloakRemoteApprovalRequest) -> some View {
        let profileBlocked = approval.kind == .taskmarketAction && isTaskmarketProfileBlocked
        let bannerDisabled = isBusy || !router.allowsLiveActions || profileBlocked
        return Button {
            router.present(.cloakRemoteApproval(approval))
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: approval.kind.systemSymbol)
                    .font(.regentIconMedium)
                    .foregroundStyle(profileBlocked ? Color.regentTextMuted : Color.yukonSpark)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(profileBlocked ? "Desktop locked · Private Cloud required" : "Desktop approval waiting")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(profileBlocked ? Color.regentTextMuted : Color.regentWarning)
                    Text("\(approval.title) · \(approval.verifiedDisplayAmount)")
                        .font(.regentSemiBold(14, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RegentSpacing.xs)
                Image(systemName: "chevron.right")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(profileBlocked ? Color.regentTextMuted : Color.regentWarning)
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .regentCard(padding: RegentSpacing.content)
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .disabled(bannerDisabled)
        .opacity(bannerDisabled ? RegentOpacity.disabledControl : 1)
    }

    private var connectingDesktopCard: some View {
        HStack(spacing: RegentSpacing.sm) {
            if cloak.isRefreshing {
                ProgressView().controlSize(.small)
                Text("Waiting for control telemetry from \(cloak.pairedDeviceName)…")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Image(systemName: "wifi.slash")
                    .font(.regentIconMedium)
                    .foregroundStyle(Color.regentWarning)
                Text("\(cloak.pairedDeviceName) is unreachable right now. Open Cloak Desktop on Wi-Fi or Tailscale and tap Retry.")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Retry") { Task { await cloak.refreshCompanionState(force: true) } }
                .font(.regentSemiBold(13, relativeTo: .footnote))
                .foregroundStyle(.regentAccent)
                .buttonStyle(.plain)
                .disabled(!router.allowsLiveActions || cloak.isRefreshing)
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private func lockdownDeliveryBanner(notice: String, state: CloakRemoteCommandDeliveryState?) -> some View {
        let tone: Color = switch state {
        case .executed, .acknowledged: .regentSuccess
        case .unreachablePendingConnectivity, .expired, .rejectedEpochDrift: .regentError
        case .sent, .delivered, .queuedLocally, .none: .regentWarning
        }
        let symbol: String = switch state {
        case .executed, .acknowledged: "checkmark.shield.fill"
        case .unreachablePendingConnectivity, .expired, .rejectedEpochDrift: "exclamationmark.shield.fill"
        default: "paperplane.fill"
        }
        return HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: symbol).font(.regentIconMedium).foregroundStyle(tone)
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(state == .executed ? "Lockdown confirmed" : "Lockdown delivery status")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(tone)
                Text(notice)
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentChrome)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .regentCard(padding: RegentSpacing.content)
    }

    private var poidhSensorCard: some View {
        Button {
            showingPOIDHCapture = true
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "camera.viewfinder")
                    .font(.regentIconMedium)
                    .foregroundStyle(YukonTileTone.cerulean.topColor)
                    .frame(width: 34, height: 34)
                    .background(Color.regentTintFill(YukonTileTone.cerulean.topColor), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("POIDH Proof Scrubber")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                    Text("Strip GPS/EXIF + scan OCR for secrets on-device before staging to desktop")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: RegentSpacing.xs)
                Image(systemName: "chevron.right")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .frame(minHeight: 44)
            .regentCard(padding: RegentSpacing.content)
        }
        .buttonStyle(RegentPressScaleButtonStyle())
    }

    private func activeEnginesSection(_ control: CloakRemoteControlStatus) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Active desktop engines").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)

            ForEach(control.activeEngines) { engine in
                let tone: Color = engine.isRunning ? .regentSuccess : (engine.status.lowercased() == "error" ? .regentError : .regentTextMuted)
                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        HStack(spacing: RegentSpacing.sm) {
                            Image(systemName: engine.systemSymbol)
                                .font(.regentIconMedium)
                                .foregroundStyle(tone)
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text(engine.name)
                                    .font(.regentSemiBold(15, relativeTo: .callout))
                                    .foregroundStyle(Color.regentChrome)
                                if let badge = engine.hardwareBadge {
                                    Text(badge)
                                        .font(.regentMono(10, relativeTo: .caption2))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                            }
                        }
                    } trailing: {
                        HStack(spacing: RegentSpacing.xxs) {
                            Circle().fill(tone).frame(width: 6, height: 6)
                            Text(engine.statusLabel)
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(tone)
                        }
                        .padding(.horizontal, RegentSpacing.compact)
                        .padding(.vertical, RegentSpacing.xxs)
                        .background(Color.regentTintFill(tone), in: Capsule())
                    }

                    if let label = engine.primaryMetricLabel, let val = engine.primaryMetricValue {
                        HStack(spacing: RegentSpacing.xs) {
                            Text(label)
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                            Text(val)
                                .font(.regentMono(12, relativeTo: .caption))
                                .monospacedDigit()
                                .foregroundStyle(Color.regentChrome)
                        }
                        .textSelection(.enabled)
                    }

                    if let detail = engine.secondaryDetail {
                        Text(detail)
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    if engine.canStop && engine.isRunning {
                        HStack {
                            Spacer(minLength: 0)
                            Button {
                                pendingConfirm = .stopEngine(engine)
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.regentSemiBold(12, relativeTo: .caption))
                                    .foregroundStyle(Color.regentError)
                                    .padding(.horizontal, RegentSpacing.sm)
                                    .frame(minHeight: 32)
                                    .background(Color.regentTintFill(.regentError), in: Capsule())
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                            .disabled(isBusy || !router.allowsLiveActions)
                        }
                    }
                }
                .regentCard(padding: RegentSpacing.content)
            }
        }
    }

    private func desktopComputeAndSpendSection(_ control: CloakRemoteControlStatus) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Desktop resources & limits").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)

            if let mem = control.memoryGovernor {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text("Unified Memory Governor")
                                .font(.regentSemiBold(15, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                            Text(mem.activeModel ?? (mem.activeEngine.map { "Engine: \($0)" } ?? "Idle unified memory"))
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } trailing: {
                        Text(String(format: "%.1f / %.0f GB", mem.usedRAMGB, max(mem.totalRAMGB, 1)))
                            .font(.regentMono(12, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Color.regentChrome)
                    }

                    ProgressView(value: mem.usageFraction, total: 1.0)
                        .tint(mem.usageFraction > 0.85 ? Color.regentWarning : YukonTileTone.olive.topColor)

                    if mem.canPreemptForChat {
                        Button {
                            commandCount += 1
                            runRemote {
                                _ = try await cloak.preemptMemoryForChat()
                                router.showToast("Yielded desktop serving RAM for chat.")
                            }
                        } label: {
                            Label("Stop Serving & Preempt for Chat", systemImage: "bolt.horizontal.circle.fill")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentOnChrome)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(Color.regentChrome, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy || !router.allowsLiveActions)
                    }
                }
                .regentCard(padding: RegentSpacing.content)
            }

            if let spend = control.spendGuardrails, spend.enabled || spend.quarantined {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text("Daily Spend Guardrail")
                                .font(.regentSemiBold(15, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                            Text(spend.quarantined ? "Ledger quarantined · spending blocked" : "Enforced locally on \(cloak.pairedDeviceName)")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(spend.quarantined ? Color.regentError : Color.regentTextMuted)
                        }
                    } trailing: {
                        Text(preferences.hideBalances ? "•••• / ••••" : "\(spend.formattedDailySpent) / \(spend.formattedDailyLimit)")
                            .font(.regentMono(12, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(spend.quarantined ? Color.regentError : Color.regentChrome)
                    }
                    ProgressView(value: spend.burnRatio, total: 1.0)
                        .tint(spend.quarantined || spend.burnRatio >= 0.85 ? Color.regentError : .regentSuccess)
                    if spend.quarantined, let reason = spend.quarantineReason {
                        Label(reason, systemImage: "exclamationmark.octagon.fill")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .regentCard(padding: RegentSpacing.content)
            }
        }
    }

    // MARK: - Inference Serving (Darkbloom + Antseed)

    private func inferenceServingSection(_ control: CloakRemoteControlStatus) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Inference serving").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)

            if control.earn.providers.isEmpty {
                Text("No serving networks reported by \(cloak.pairedDeviceName). Update Cloak Desktop to control Darkbloom & Antseed.")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .regentCard(padding: RegentSpacing.md)
            } else {
                ForEach(control.earn.providers) { provider in
                    earnProviderCard(provider)
                }
            }
        }
    }

    private func earnProviderCard(_ provider: CloakEarnProviderStatus) -> some View {
        let isComingSoon = provider.status == "coming_soon"
        let statusTone: Color = switch provider.status {
        case "serving", "starting": .regentSuccess
        case "paused_qos", "not_set_up": .regentWarning
        case "error": .regentError
        default: .regentTextMuted
        }
        let shape = RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)

        let cardBody = VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(provider.name)
                            .font(.regentSemiBold(16, relativeTo: .headline))
                            .foregroundStyle(isComingSoon ? Color.regentTextMuted : Color.regentChrome)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(provider.settlement)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                HStack(spacing: RegentSpacing.xxs) {
                    Circle().fill(statusTone).frame(width: 6, height: 6)
                    Text(provider.statusLabel)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(statusTone)
                        .fixedSize()
                }
                .padding(.horizontal, RegentSpacing.compact)
                .padding(.vertical, RegentSpacing.xxs)
                .background(Color.regentTintFill(statusTone), in: Capsule())
            }

            if let model = provider.activeModel, !model.isEmpty {
                HStack(spacing: RegentSpacing.xs) {
                    Image(systemName: "cpu").font(.regentIconMicroBold).foregroundStyle(Color.regentTextMuted)
                    Text(model)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if !provider.detail.isEmpty {
                Text(provider.detail)
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let isDarkbloom = provider.id.lowercased() == "darkbloom"
            if isDarkbloom && !isComingSoon {
                DarkbloomInlineMonitorStrip(
                    provider: provider,
                    monitor: control?.darkbloom,
                    updatedAt: control?.parsedUpdatedAt,
                    history: cloak.darkbloomTelemetryHistory
                )
            }

            if !isComingSoon {
                RegentDivider(tone: .rule)
                RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.compact) {
                    HStack(spacing: RegentSpacing.md) {
                        if let earned = provider.displayEarnedUSD {
                            compactMetric(label: "Earned", value: preferences.hideBalances ? "••••" : earned)
                        }
                        if !(isDarkbloom && control?.darkbloom != nil), (provider.requestsServed > 0 || provider.isServing) {
                            let reqText = provider.requestsServed == 1 ? "1 req" : "\(provider.requestsServed.formatted()) reqs"
                            compactMetric(label: "Served", value: reqText)
                        }
                    }
                } trailing: {
                    if provider.canControl || provider.isServing {
                        let start = !provider.isServing
                        let isTransitioning = provider.status == "starting" || provider.status == "stopping"
                        let disabled = isBusy || isTransitioning || !router.allowsLiveActions || (start && isLocalOnlyLocked)
                        Button {
                            commandCount += 1
                            runRemote { _ = try await cloak.setEarnServing(provider: provider.id, start: start) }
                        } label: {
                            Label(isTransitioning ? provider.statusLabel : (provider.isServing ? "Stop" : "Start"),
                                  systemImage: isTransitioning ? "hourglass" : (provider.isServing ? "stop.fill" : "play.fill"))
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(isTransitioning ? Color.regentTextMuted : (provider.isServing ? Color.regentError : Color.regentOnChrome))
                                .padding(.horizontal, RegentSpacing.md)
                                .frame(minHeight: 38)
                                .background(
                                    isTransitioning ? Color.regentTrack : (provider.isServing ? Color.regentTintFill(Color.regentError) : Color.regentChrome),
                                    in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                                )
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(disabled)
                        .opacity(disabled ? RegentOpacity.disabledControl : 1)
                    }
                }

                if isDarkbloom {
                    RegentDivider(tone: .rule)
                    NavigationLink {
                        DarkbloomMonitorDetailView()
                    } label: {
                        HStack(spacing: RegentSpacing.sm) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(YukonTileTone.olive.topColor)
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("Live Monitor")
                                    .font(.regentSemiBold(14, relativeTo: .callout))
                                    .foregroundStyle(Color.regentChrome)
                                Text({
                                    if let db = control?.darkbloom {
                                        let routable = db.resolvedRoutableCount
                                        let modelsSummary = routable > 0
                                            ? "\(routable) routable \(routable == 1 ? "model" : "models")"
                                            : "\(db.models.count) \(db.models.count == 1 ? "model" : "models")"
                                        return "\(modelsSummary) · Unified RAM, QoS & payouts"
                                    }
                                    return "Throughput, unified RAM, models & payout breakdown"
                                }())
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: RegentSpacing.xs)
                            Image(systemName: "chevron.right")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(Color.regentTextMuted)
                                .flipsForRightToLeftLayoutDirection(true)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens full Darkbloom throughput, unified memory, models, and payout telemetry.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        return Group {
            if isComingSoon {
                cardBody
                    .padding(RegentSpacing.content)
                    .background(Color.regentSurfaceMuted, in: shape)
                    .overlay(shape.strokeBorder(style: StrokeStyle(lineWidth: RegentSpacing.hairline, dash: [5, 4])).foregroundStyle(Color.regentBorder))
            } else {
                cardBody.regentCard(padding: RegentSpacing.content)
            }
        }
    }

    // MARK: - Taskmarket

    private func taskmarketSection(_ control: CloakRemoteControlStatus) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Taskmarket").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)

            if let tm = control.taskmarket, !tm.isComingSoon {
                taskmarketWorkerCard(tm)
                if !tm.activeTasks.isEmpty {
                    ForEach(tm.activeTasks) { task in
                        taskmarketJobCard(task, settlementAsset: tm.settlementAssetSymbol)
                    }
                }
            } else {
                taskmarketComingSoonCard
            }
        }
    }

    private func taskmarketWorkerCard(_ tm: CloakTaskmarketStatus) -> some View {
        let statusTone: Color = switch tm.status {
        case "running", "starting": .regentSuccess
        case "paused_qos", "not_set_up": .regentWarning
        case "error": .regentError
        default: .regentTextMuted
        }
        let start = !tm.isRunning
        let isTransitioning = tm.status == "starting" || tm.status == "stopping"
        let controlDisabled = isBusy || isTransitioning || !router.allowsLiveActions || (!tm.canControl && !tm.isRunning) || (start && isTaskmarketProfileBlocked)
        let autoClaimToggleDisabled = isBusy || isTransitioning || !router.allowsLiveActions || (!tm.autoAccept && (!tm.canControl || isTaskmarketProfileBlocked))

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Taskmarket Worker")
                        .font(.regentSemiBold(16, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                    Text(tm.settlement)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                }
            } trailing: {
                HStack(spacing: RegentSpacing.xxs) {
                    Circle().fill(statusTone).frame(width: 6, height: 6)
                    Text(tm.statusLabel)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(statusTone)
                        .fixedSize()
                }
                .padding(.horizontal, RegentSpacing.compact)
                .padding(.vertical, RegentSpacing.xxs)
                .background(Color.regentTintFill(statusTone), in: Capsule())
            }

            if let model = tm.activeModel, !model.isEmpty {
                HStack(spacing: RegentSpacing.xs) {
                    Image(systemName: "cpu").font(.regentIconMicroBold).foregroundStyle(Color.regentTextMuted)
                    Text(model).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentChrome).lineLimit(1).truncationMode(.middle)
                }
            }

            if !tm.detail.isEmpty {
                Text(tm.detail)
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            RegentDivider(tone: .rule)

            let statsCols = typeSize.isAccessibilitySize
                ? [GridItem(.flexible())]
                : [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
            LazyVGrid(columns: statsCols, alignment: .leading, spacing: RegentSpacing.sm) {
                compactMetric(label: "Earned", value: preferences.hideBalances ? "••••" : tm.displayEarnedUSD)
                compactMetric(label: "In Escrow", value: preferences.hideBalances ? "••••" : tm.displayPendingUSD)
                compactMetric(label: "Completed", value: tm.completedTaskCount.formatted())
            }

            RegentDivider(tone: .rule)

            RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.compact) {
                Toggle(isOn: Binding(
                    get: { tm.autoAccept },
                    set: { next in
                        commandCount += 1
                        runRemote { _ = try await cloak.setTaskmarketWorker(action: "configure", autoAccept: next) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Auto-claim eligible jobs")
                            .font(.regentMedium(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                        Text("Within desktop fee cap · never auto-funds escrow or withdraws")
                            .font(.regentBody(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .regentAccentTint()
                .disabled(autoClaimToggleDisabled)
            } trailing: {
                if tm.canControl || tm.isRunning {
                    Button {
                        commandCount += 1
                        runRemote { _ = try await cloak.setTaskmarketWorker(action: start ? "start" : "stop") }
                    } label: {
                        Label(isTransitioning ? tm.statusLabel : (tm.isRunning ? "Stop" : "Start"),
                              systemImage: isTransitioning ? "hourglass" : (tm.isRunning ? "stop.fill" : "play.fill"))
                            .font(.regentSemiBold(13, relativeTo: .footnote))
                            .foregroundStyle(isTransitioning ? Color.regentTextMuted : (tm.isRunning ? Color.regentError : Color.regentOnChrome))
                            .padding(.horizontal, RegentSpacing.md)
                            .frame(minHeight: 38)
                            .background(
                                isTransitioning ? Color.regentTrack : (tm.isRunning ? Color.regentTintFill(Color.regentError) : Color.regentChrome),
                                in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                            )
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(controlDisabled)
                    .opacity(controlDisabled ? RegentOpacity.disabledControl : 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.content)
    }

    private func taskmarketJobCard(_ task: CloakTaskmarketTask, settlementAsset: String) -> some View {
        let statusTone: Color = switch task.status {
        case "running", "verifying": chapter.key
        case "offered": .regentWarning
        case "completed", "paid": .regentSuccess
        case "failed", "cancelled", "expired": .regentError
        default: .regentTextMuted
        }
        let formattedReward = settlementAsset.isEmpty ? task.displayRewardUSD : "\(task.displayRewardUSD) \(settlementAsset)"
        let rewardText = preferences.hideBalances ? "••••" : formattedReward
        let stackHeader = typeSize.isAccessibilitySize || rewardText.count > 15
        let matchingApproval = task.pendingApprovalUUID.flatMap { id in cloak.pendingApprovals.first(where: { $0.id == id }) }

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Group {
                if stackHeader {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        taskHeaderLeading(task)
                        HStack(alignment: .firstTextBaseline) {
                            taskRewardText(rewardText)
                            Spacer(minLength: RegentSpacing.xs)
                            taskStatusPill(task.statusLabel, tone: statusTone)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: RegentSpacing.md) {
                        taskHeaderLeading(task).frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .trailing, spacing: RegentSpacing.xxs) {
                            taskRewardText(rewardText).fixedSize()
                            taskStatusPill(task.statusLabel, tone: statusTone)
                        }
                    }
                }
            }

            if let detail = task.detail, !detail.isEmpty {
                Text(detail)
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let progress = task.clampedProgress, ["running", "verifying"].contains(task.status) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    ProgressView(value: progress).regentAccentTint()
                    Text("\(Int((progress * 100).rounded()))% complete")
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                        .monospacedDigit()
                }
            }

            if matchingApproval != nil || task.canAccept || task.canCancel {
                HStack(spacing: RegentSpacing.compact) {
                    if let matchingApproval {
                        Button {
                            commandCount += 1
                            router.present(.cloakRemoteApproval(matchingApproval))
                        } label: {
                            Label("Approve with \(RegentBiometricGate.hardwareLabel)", systemImage: RegentBiometricGate.hardwareSymbol)
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.yukonOnMineral)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(YukonTileTone.cobalt.topColor, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy || !router.allowsLiveActions || isTaskmarketProfileBlocked)
                        .opacity((isBusy || !router.allowsLiveActions || isTaskmarketProfileBlocked) ? 0.45 : 1)

                        if task.canCancel {
                            Button {
                                pendingConfirm = .cancelTask(task)
                            } label: {
                                Text("Cancel")
                                    .font(.regentSemiBold(13, relativeTo: .footnote))
                                    .foregroundStyle(Color.regentError)
                                    .padding(.horizontal, RegentSpacing.sm)
                                    .frame(minHeight: 38)
                                    .background(Color.regentTintFill(Color.regentError), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                            .disabled(isBusy || !router.allowsLiveActions)
                        }
                    } else if task.canAccept {
                        let disabled = isBusy || !router.allowsLiveActions || isTaskmarketProfileBlocked
                        Button {
                            commandCount += 1
                            runRemote {
                                let updated = try await cloak.performTaskmarketTaskAction(taskID: task.id, action: "accept")
                                let approvals = (try? await cloak.fetchPendingApprovals()) ?? cloak.pendingApprovals
                                if let approvalID = updated.taskmarket?.activeTasks.first(where: { $0.id == task.id })?.pendingApprovalUUID,
                                   let approval = approvals.first(where: { $0.id == approvalID }) {
                                    router.present(.cloakRemoteApproval(approval))
                                }
                            }
                        } label: {
                            Text("Accept Job")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentOnChrome)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(Color.regentChrome, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(disabled)
                        .opacity(disabled ? RegentOpacity.disabledControl : 1)

                        Button {
                            commandCount += 1
                            runRemote { _ = try await cloak.performTaskmarketTaskAction(taskID: task.id, action: "decline") }
                        } label: {
                            Text("Decline")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentChrome)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(Color.regentTrack, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy || !router.allowsLiveActions)
                    } else if task.canCancel {
                        Button {
                            pendingConfirm = .cancelTask(task)
                        } label: {
                            Text("Cancel Job")
                                .font(.regentSemiBold(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentError)
                                .padding(.horizontal, RegentSpacing.sm)
                                .frame(minHeight: 34)
                                .background(Color.regentTintFill(Color.regentError), in: Capsule())
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy || !router.allowsLiveActions)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.content)
    }

    private func taskHeaderLeading(_ task: CloakTaskmarketTask) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            if let opLabel = task.displayOpKindLabel {
                Text(opLabel)
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(YukonTileTone.cobalt.topColor)
                    .padding(.horizontal, RegentSpacing.xs)
                    .padding(.vertical, RegentSpacing.xxxs)
                    .background(Color.regentTintFill(YukonTileTone.cobalt.topColor), in: Capsule())
            }
            Text(task.title)
                .font(.regentSemiBold(15, relativeTo: .callout))
                .foregroundStyle(Color.regentChrome)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            let meta: String = {
                var parts: [String] = []
                if !task.requester.isEmpty { parts.append(task.requester) }
                if let exp = task.parsedExpiresDate {
                    parts.append("ends \(exp.formatted(.dateTime.hour().minute()))")
                }
                return parts.joined(separator: " · ")
            }()
            if !meta.isEmpty {
                Text(meta)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func taskRewardText(_ text: String) -> some View {
        Text(text)
            .font(.regentNumeral(16, relativeTo: .headline))
            .foregroundStyle(Color.regentChrome)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }

    private func taskStatusPill(_ label: String, tone: Color) -> some View {
        HStack(spacing: RegentSpacing.xxs) {
            Circle().fill(tone).frame(width: 5, height: 5)
            Text(label).font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(tone).fixedSize()
        }
    }

    private var taskmarketComingSoonCard: some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "briefcase")
                    .font(.regentIconMedium)
                    .foregroundStyle(Color.regentTextMuted)
                Text("Taskmarket")
                    .font(.regentSemiBold(15, relativeTo: .callout))
                    .foregroundStyle(Color.regentTextMuted)
                Spacer(minLength: RegentSpacing.xs)
                Text("Coming Soon")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .padding(.horizontal, RegentSpacing.compact)
                    .padding(.vertical, RegentSpacing.xxs)
                    .background(Color.regentTrack, in: Capsule())
            }
            Text("Connects to Cloak Desktop’s Taskmarket engine so your laptop can claim, execute, and settle Base USDC & Tempo OUSD agent jobs — with remote start/stop, Face ID approvals, and live progress right here.")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(RegentSpacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.regentSurfaceMuted, in: shape)
        .overlay(shape.strokeBorder(style: StrokeStyle(lineWidth: RegentSpacing.hairline, dash: [5, 4])).foregroundStyle(Color.regentBorder))
    }

    // MARK: - Desktop Guardrails

    private func desktopGuardrailsSection(_ control: CloakRemoteControlStatus) -> some View {
        let appsCountLabel = control.connectedAppCount == 1 ? "1 app" : "\(control.connectedAppCount) apps"
        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Desktop guardrails").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)

            VStack(alignment: .leading, spacing: 0) {
                RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Cloak Incognito")
                            .font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                        Text(control.appsPaused ? "Paused · \(appsCountLabel) blocked" : "Running · \(appsCountLabel) · \(control.securityProfile.label)")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(control.appsPaused ? Color.regentWarning : Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } trailing: {
                    Button {
                        if control.appsPaused {
                            commandCount += 1
                            runRemote { _ = try await cloak.setAppsPaused(false) }
                        } else {
                            pendingConfirm = .pauseApps
                        }
                    } label: {
                        Label(control.appsPaused ? "Start" : "Stop", systemImage: control.appsPaused ? "play.fill" : "pause.fill")
                            .font(.regentSemiBold(12, relativeTo: .caption))
                            .foregroundStyle(control.appsPaused ? Color.regentSuccess : Color.regentWarning)
                            .padding(.horizontal, RegentSpacing.sm)
                            .frame(minHeight: 34)
                            .background(Color.regentTintFill(control.appsPaused ? Color.regentSuccess : Color.regentWarning), in: Capsule())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(isBusy || !router.allowsLiveActions)
                }
                .padding(.vertical, RegentSpacing.xs)

                RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xs)

                if control.securityProfile == .localOnly {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "lock.shield.fill").foregroundStyle(Color.regentSuccess)
                        Text("Desktop locked to Local Only")
                            .font(.regentMedium(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentSuccess)
                    }
                    .padding(.vertical, RegentSpacing.xs)
                } else {
                    Button {
                        pendingConfirm = .lockLocalOnly
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: "lock.shield").foregroundStyle(Color.regentError)
                            Text("Lock Desktop to Local Only")
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentError)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(isBusy || !router.allowsLiveActions)
                }

                RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xs)

                if control.strictOfflineSession == true {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "airplane.circle.fill").foregroundStyle(Color.regentSuccess)
                        Text("Strict Offline Session enforced on Mac")
                            .font(.regentMedium(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentSuccess)
                    }
                    .padding(.vertical, RegentSpacing.xs)
                } else {
                    Button {
                        pendingConfirm = .strictOfflineSession
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: "wifi.slash").foregroundStyle(Color.regentError)
                            Text("Trigger Strict Offline Session")
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentError)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(isBusy || !router.allowsLiveActions)
                }

                if let epoch = control.policyEpoch {
                    RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xs)
                    RegentAdaptiveRow(alignment: .center, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text("PolicyEpoch #\(epoch)")
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                            Text("Rotate to invalidate stale agent grants & pending proposals")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } trailing: {
                        Button("Rotate") {
                            pendingConfirm = .rotatePolicyEpoch
                        }
                        .font(.regentSemiBold(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentWarning)
                        .padding(.horizontal, RegentSpacing.sm)
                        .frame(minHeight: 34)
                        .background(Color.regentTintFill(Color.regentWarning), in: Capsule())
                        .buttonStyle(RegentPressScaleButtonStyle())
                        .disabled(isBusy || !router.allowsLiveActions)
                    }
                    .padding(.vertical, RegentSpacing.xxs)
                }

                if cloak.supportsSecretsBroker {
                    RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xs)
                    Button {
                        pendingConfirm = .revokeBrokerLeases
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: "key.slash.fill").foregroundStyle(Color.regentWarning)
                            Text("Revoke Active Secrets & SSH Leases")
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentWarning)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(isBusy || !router.allowsLiveActions)
                }

                RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xs)

                Toggle(isOn: Binding(
                    get: { isLiveActivityPinned },
                    set: { enabled in
                        isLiveActivityPinned = enabled
                        if enabled {
                            model.liveActivityCoordinator.syncDesktopWorkActivity(
                                deviceName: cloak.pairedDeviceName,
                                control: control,
                                hideBalances: preferences.hideBalances
                            )
                        } else {
                            model.liveActivityCoordinator.endDesktopWorkActivity()
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Dynamic Island & Lock Screen")
                            .font(.regentSemiBold(14, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                        Text("Pin live serving, active jobs & posture")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }
                .regentAccentTint()
                .padding(.vertical, RegentSpacing.xxs)
            }
            .regentCard(padding: RegentSpacing.content)
        }
    }

    private var controlDeckLinkCard: some View {
        Button {
            router.present(.controlDeck)
        } label: {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.regentIconMedium)
                    .foregroundStyle(YukonTileTone.olive.topColor)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Control Deck & Local Models")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                    Text("On-device model RAM gauge, desktop models & chat handoff")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: RegentSpacing.xs)
                Image(systemName: "chevron.right")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .frame(minHeight: 44)
            .regentCard(padding: RegentSpacing.cardInset)
        }
        .buttonStyle(RegentPressScaleButtonStyle())
    }

    // MARK: - Helpers

    private func compactMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            Text(label)
                .font(.regentMono(10, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
            Text(value)
                .font(.regentNumeral(16, relativeTo: .headline))
                .foregroundStyle(Color.regentChrome)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    private func executeConfirmedAction(_ action: ConfirmAction) {
        pendingConfirm = nil
        commandCount += 1
        switch action {
        case .pauseApps:
            runRemote { _ = try await cloak.setAppsPaused(true) }
        case .lockLocalOnly:
            runRemote { _ = try await cloak.lockDesktopToLocalOnly() }
        case .strictOfflineSession:
            runRemote { _ = try await cloak.triggerStrictOfflineSession() }
        case .rotatePolicyEpoch:
            runRemote {
                let updated = try await cloak.rotatePolicyEpoch()
                if let ep = updated.policyEpoch {
                    router.showToast("Rotated desktop PolicyEpoch to #\(ep).")
                }
            }
        case .revokeBrokerLeases:
            runRemote {
                _ = try await cloak.revokeAllBrokerLeases()
                router.showToast("Revoked active Secrets & SSH Broker leases on desktop.")
            }
        case .stopEngine(let engine):
            runRemote {
                _ = try await cloak.stopActiveEngine(engineID: engine.id)
                router.showToast("Stopped \(engine.name) on \(cloak.pairedDeviceName).")
            }
        case .cancelTask(let task):
            runRemote { _ = try await cloak.performTaskmarketTaskAction(taskID: task.id, action: "cancel") }
        }
    }

    private func runRemote(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        actionError = nil
        Task {
            defer { isBusy = false }
            do {
                try await work()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
