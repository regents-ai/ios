import RegentsCore
import SwiftUI

/// Compact live telemetry strip embedded directly inside the Darkbloom card on `WorkTabView`.
struct DarkbloomInlineMonitorStrip: View {
    let provider: CloakEarnProviderStatus
    let monitor: CloakDarkbloomMonitor?
    let updatedAt: Date?
    let history: [DarkbloomTelemetrySample]

    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var healthInfo: (label: String, tone: Color) {
        if let monitor {
            let h = monitor.healthSummary
            let tone: Color = switch h.severity {
            case .live: .regentSuccess
            case .working: chapter.key
            case .attention: .regentWarning
            case .offline: .regentTextMuted
            }
            return (h.label, tone)
        }
        if provider.pausedByQoS { return ("QoS Paused", .regentWarning) }
        if provider.isServing { return ("Live", .regentSuccess) }
        return (provider.statusLabel, .regentTextMuted)
    }

    private var throughputSeries: [Double] {
        let tps = history.compactMap(\.tokensPerSecond).filter { $0.isFinite && $0 >= 0 }
        if tps.count >= 2 { return tps }
        return []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            if let monitor {
                if monitor.localBurstYielded {
                    inlineBanner(
                        symbol: "bolt.shield.fill",
                        tone: .regentSuccess,
                        text: monitor.handoffNote ?? "Yielded briefly for a local model on your laptop. Resumes automatically."
                    )
                } else if monitor.pausedByQoS {
                    inlineBanner(
                        symbol: "shield.lefthalf.filled",
                        tone: .regentWarning,
                        text: monitor.qosReason ?? "Paused by battery, thermal, or Quiet Hours QoS guardrail."
                    )
                }

                if let op = monitor.activeOperation, op.isRunning {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        HStack(spacing: RegentSpacing.xs) {
                            ProgressView().controlSize(.mini)
                            Text(op.model.map { "\(op.action.capitalized) · \($0)" } ?? op.action.capitalized)
                                .font(.regentMono(11, relativeTo: .caption2))
                                .foregroundStyle(Color.regentChrome)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            if let p = op.clampedProgress {
                                Text("\(Int((p * 100).rounded()))%")
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                    .monospacedDigit()
                            }
                        }
                        if let p = op.clampedProgress {
                            ProgressView(value: p).regentAccentTint()
                        }
                    }
                    .padding(RegentSpacing.sm)
                    .background(Color.regentSurfaceMuted, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }

                let cols = typeSize.isAccessibilitySize
                    ? [GridItem(.flexible())]
                    : [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: cols, alignment: .leading, spacing: RegentSpacing.sm) {
                    metricCell(
                        label: "Throughput",
                        value: monitor.tokensPerSecond.map { String(format: "%.1f tok/s", $0) }
                            ?? (monitor.isLoadsOnDemand ? "On demand" : "Idle")
                    )
                    metricCell(
                        label: monitor.activeRequests > 0 ? "Active / Served" : "Requests",
                        value: monitor.activeRequests > 0
                            ? "\(monitor.activeRequests) · \(monitor.requestsServed.formatted())"
                            : monitor.requestsServed.formatted()
                    )
                    uptimeMetricCell(monitor)
                }

                if let totalRAM = monitor.totalRAMGB, totalRAM > 0 {
                    let used = monitor.resolvedMemoryUsedGB
                    let cloakGB = monitor.cloakMemoryGB ?? 0
                    let combined = monitor.combinedRAMUsedGB
                    let fraction = monitor.ramUtilizationFraction ?? 0
                    let ramTone: Color = fraction > 0.85 ? .regentWarning : .regentSuccess
                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                            Text("Unified RAM")
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                        } trailing: {
                            let budgetSuffix = monitor.effectiveMemoryBudgetGB.map { String(format: " / %.1f GB cap", $0) } ?? ""
                            Text(monitor.isLoadsOnDemand
                                 ? "0.0 GB\(budgetSuffix) · on demand"
                                 : String(format: "%.1f GB%@ · %.0f GB total", used, budgetSuffix, totalRAM))
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentChrome)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        ProgressView(value: min(combined, totalRAM), total: totalRAM)
                            .tint(ramTone)
                            .accessibilityLabel("Laptop unified memory")
                            .accessibilityValue(String(format: "%.1f of %.0f gigabytes", combined, totalRAM))
                        if cloakGB > 0 {
                            Text(String(format: "Cloak %.1f GB + Darkbloom %.1f GB of %.0f GB", cloakGB, used, totalRAM))
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentTextMuted)
                                .monospacedDigit()
                        }
                    }
                }

                if throughputSeries.count >= 2 {
                    DarkbloomSurfaceSparkline(points: throughputSeries, tone: healthInfo.tone)
                        .frame(height: 28)
                        .accessibilityHidden(true)
                }
            }

            if let beat = monitor?.parsedLastHeartbeatAt ?? updatedAt {
                TimelineView(.periodic(from: beat, by: 5)) { ctx in
                    let age = max(0, Int(ctx.date.timeIntervalSince(beat)))
                    let isStale = age > 20
                    HStack(spacing: RegentSpacing.xs) {
                        Circle().fill(healthInfo.tone).frame(width: 5, height: 5)
                        Text(healthInfo.label)
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(healthInfo.tone)
                            .lineLimit(1)
                        Spacer(minLength: RegentSpacing.xs)
                        Text(age < 5 ? "Live · just now" : (isStale ? "Stale · \(age)s ago" : "Updated \(age)s ago"))
                            .font(.regentMono(10, relativeTo: .caption2))
                            .foregroundStyle(isStale ? Color.regentWarning : Color.regentTextMuted)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func inlineBanner(symbol: String, tone: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.xs) {
            Image(systemName: symbol).font(.regentIconSmallBold).foregroundStyle(tone)
            Text(text)
                .font(.regentBody(12, relativeTo: .caption))
                .foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(RegentSpacing.sm)
        .background(Color.regentTintFill(tone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
    }

    private func metricCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            Text(label)
                .font(.regentMono(10, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
            Text(value)
                .font(.regentNumeral(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentChrome)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .contentTransition(reduceMotion ? .identity : .numericText())
        }
    }

    @ViewBuilder
    private func uptimeMetricCell(_ monitor: CloakDarkbloomMonitor) -> some View {
        if let started = monitor.parsedSessionStartedAt, monitor.state.lowercased() == "running" {
            TimelineView(.periodic(from: started, by: 30)) { ctx in
                let elapsed = max(0, ctx.date.timeIntervalSince(started))
                metricCell(label: "Uptime", value: DarkbloomTelemetryFormatter.formatDuration(elapsed))
            }
        } else if let uptime = monitor.uptimeSeconds, uptime > 0 {
            metricCell(label: "Uptime", value: DarkbloomTelemetryFormatter.formatDuration(uptime))
        } else {
            metricCell(label: "Mode", value: monitor.servingMode == "local_only" ? "Local" : (monitor.state.lowercased() == "running" ? "Live" : "Idle"))
        }
    }
}

/// Full Darkbloom Live Monitor destination pushed from the Work tab.
struct DarkbloomMonitorDetailView: View {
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
    @State private var commandCount = 0

    private var control: CloakRemoteControlStatus? { cloak.controlStatus }
    private var provider: CloakEarnProviderStatus? {
        control?.earn.providers.first { $0.id.lowercased() == "darkbloom" }
    }
    private var monitor: CloakDarkbloomMonitor? { control?.darkbloom }
    private var isLocalOnlyLocked: Bool { control?.securityProfile == .localOnly }

    private var tpsSeries: [Double] {
        cloak.darkbloomTelemetryHistory.compactMap(\.tokensPerSecond).filter { $0.isFinite && $0 >= 0 }
    }

    private var requestDeltaSeries: [Double] {
        let hist = cloak.darkbloomTelemetryHistory
        guard hist.count >= 2 else { return [] }
        return zip(hist, hist.dropFirst()).map { prev, next in
            Double(max(0, next.requestsServed - prev.requestsServed))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.section) {
                if !model.networkMonitor.posture.isOnline || model.networkMonitor.posture.isConstrained {
                    RegentConnectionBanner(posture: model.networkMonitor.posture, lastSyncedAt: cloak.pairedEndpoint?.lastSeenAt)
                }

                if !cloak.isPairedAndConfirmed {
                    RegentEmptyState(
                        title: "Laptop disconnected",
                        detail: "Pair Cloak Desktop to monitor Darkbloom throughput, unified RAM, and settled earnings.",
                        actionTitle: "Open Control Deck"
                    ) { router.present(.controlDeck) }
                } else {
                    heroTelemetryCard
                    if let monitor {
                        if let op = monitor.activeOperation, op.isRunning {
                            activeOperationCard(op)
                        }
                        unifiedMemoryCard(monitor)
                        earningsBreakdownCard(monitor)
                        modelsCard(monitor)
                        qosGuardrailsCard(monitor)
                    } else {
                        legacyTelemetryCard
                    }
                }
            }
            .padding(.horizontal, RegentSpacing.md)
            .padding(.top, RegentSpacing.xs)
            .padding(.bottom, RegentSpacing.bottomClearance)
        }
        .regentBackdrop(.glows)
        .navigationTitle("Darkbloom Monitor")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(false)
        .refreshable {
            guard router.allowsLiveActions, cloak.isPairedAndConfirmed else { return }
            await cloak.refreshCompanionState(force: true)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                RegentHelpButton(topic: .work)
            }
            if cloak.isPairedAndConfirmed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await cloak.refreshCompanionState(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(!router.allowsLiveActions || isBusy || cloak.isRefreshing)
                    .accessibilityLabel("Refresh Darkbloom monitor")
                }
            }
        }
        .alert("Darkbloom Control", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: commandCount)
        .task(id: MonitorPollKey(scenePhase: scenePhase, pairedID: cloak.pairedEndpoint?.id, confirmed: cloak.isPairedAndConfirmed, allowsLive: router.allowsLiveActions)) {
            guard scenePhase == .active, router.allowsLiveActions, cloak.isPairedAndConfirmed else { return }
            while !Task.isCancelled {
                if !isBusy { await cloak.refreshCompanionState() }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private struct MonitorPollKey: Equatable {
        let scenePhase: ScenePhase
        let pairedID: UUID?
        let confirmed: Bool
        let allowsLive: Bool
    }

    // MARK: - Hero Mineral Telemetry Card

    private var heroTelemetryCard: some View {
        let health = monitor?.healthSummary
        let mineralTone: YukonTileTone = switch health?.severity {
        case .live: .olive
        case .attention: .ochre
        case .working: .steel
        case .offline: .carbon
        case nil: (provider?.isServing == true ? .olive : .steel)
        }
        let healthLabel = health?.label ?? provider?.statusLabel ?? "Connecting"
        let dotColor: Color = switch health?.severity {
        case .live: Color.yukonLive
        case .attention: Color.yukonSpark
        case .working: Color.yukonSpark
        case .offline: Color.yukonInactive
        case nil: (provider?.isServing == true ? Color.yukonLive : Color.yukonInactive)
        }
        let activeTPS = monitor?.tokensPerSecond
        let peakTPS = tpsSeries.max() ?? activeTPS
        let curvePoints: [Double] = {
            if tpsSeries.count >= 2 { return tpsSeries }
            if requestDeltaSeries.count >= 2 && requestDeltaSeries.contains(where: { $0 > 0 }) { return requestDeltaSeries }
            return (provider?.isServing == true || monitor?.state.lowercased() == "running")
                ? [0.22, 0.36, 0.36, 0.58, 0.72, 0.72]
                : [0.20, 0.20, 0.22, 0.20]
        }()

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(cloak.pairedDeviceName)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                        .lineLimit(1)
                    Text(monitor?.servingModeLabel ?? (provider?.isServing == true ? "Earn (Network + Local)" : "Darkbloom Idle Compute"))
                        .font(.regentDisplay(18, relativeTo: .headline))
                        .foregroundStyle(Color.yukonOnMineral)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                HStack(spacing: RegentSpacing.xs) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    Text(healthLabel)
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.yukonOnMineral)
                        .fixedSize()
                }
                .padding(.horizontal, RegentSpacing.compact)
                .padding(.vertical, RegentSpacing.xxs)
                .background(Color.yukonMineralRule, in: Capsule())
            }

            YukonTelemetryGraphic(motif: .steppedCurve(curvePoints), height: 42)
                .accessibilityHidden(true)

            let numeralLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xxxs))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: RegentSpacing.xs))
            numeralLayout {
                if let activeTPS {
                    Text(String(format: "%.1f", activeTPS))
                        .font(.regentNumeral(42, relativeTo: .largeTitle))
                        .tracking(-1.0)
                        .monospacedDigit()
                        .foregroundStyle(Color.yukonOnMineral)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text("tok/s")
                        .font(.regentMono(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                        .fixedSize()
                } else {
                    let reqs = monitor?.requestsServed ?? provider?.requestsServed ?? 0
                    Text(reqs.formatted())
                        .font(.regentNumeral(40, relativeTo: .largeTitle))
                        .tracking(-1.0)
                        .monospacedDigit()
                        .foregroundStyle(Color.yukonOnMineral)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    Text(reqs == 1 ? "request served" : "requests served")
                        .font(.regentMono(13, relativeTo: .subheadline))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                        .fixedSize()
                }
            }

            Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)

            let statsCols = typeSize.isAccessibilitySize
                ? [GridItem(.flexible())]
                : [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
            LazyVGrid(columns: statsCols, alignment: .leading, spacing: RegentSpacing.sm) {
                heroStat(
                    label: "Requests",
                    value: {
                        let served = monitor?.requestsServed ?? provider?.requestsServed ?? 0
                        let active = monitor?.activeRequests ?? 0
                        return active > 0 ? "\(served.formatted()) (\(active) live)" : served.formatted()
                    }()
                )
                if let outTok = monitor?.outputTokens, outTok > 0 {
                    heroStat(label: "Output Tokens", value: DarkbloomTelemetryFormatter.formatCompactCount(outTok))
                } else if let peakTPS, peakTPS > 0 {
                    heroStat(label: "Peak Decode", value: String(format: "%.1f tok/s", peakTPS))
                } else {
                    heroStat(label: "Settlement", value: "0% Cut")
                }
                heroUptimeStat
            }

            if let beat = monitor?.parsedLastHeartbeatAt ?? control?.parsedUpdatedAt {
                TimelineView(.periodic(from: beat, by: 5)) { ctx in
                    let age = max(0, Int(ctx.date.timeIntervalSince(beat)))
                    let versionPart = monitor?.version.map { "v\($0) · " } ?? ""
                    let routePart = "\(cloak.activeRoute.shortLabel) · "
                    let freshText = age < 5 ? "Heartbeat just now" : "Heartbeat \(age)s ago"
                    Text("\(versionPart)\(routePart)\(freshText)")
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(age > 20 ? Color.yukonSpark : Color.yukonOnMineralSubtle)
                        .monospacedDigit()
                }
            }

            if let provider, provider.canControl || provider.isServing {
                let start = !provider.isServing
                let isTransitioning = provider.status == "starting" || provider.status == "stopping"
                let disabled = isBusy || isTransitioning || !router.allowsLiveActions || (start && isLocalOnlyLocked)
                Button {
                    commandCount += 1
                    runRemote { _ = try await cloak.setEarnServing(provider: provider.id, start: start) }
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if isBusy {
                            ProgressView().controlSize(.small).tint(Color.yukonOnMineral)
                        } else {
                            Image(systemName: isTransitioning ? "hourglass" : (provider.isServing ? "stop.fill" : "play.fill"))
                        }
                        Text(isTransitioning ? provider.statusLabel : (provider.isServing ? "Stop Serving on Laptop" : "Start Serving on Laptop"))
                            .font(.regentSemiBold(14, relativeTo: .callout))
                    }
                    .foregroundStyle(Color.yukonOnMineral)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(Color.yukonMineralRule, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .disabled(disabled)
                .opacity(disabled ? RegentOpacity.disabledControl : 1)
                .padding(.top, RegentSpacing.xxs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(mineralTone, padding: RegentSpacing.md)
    }

    private func heroStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
            Text(label)
                .font(.regentMono(10, relativeTo: .caption2))
                .foregroundStyle(Color.yukonOnMineralSubtle)
            Text(value)
                .font(.regentNumeral(15, relativeTo: .subheadline))
                .foregroundStyle(Color.yukonOnMineral)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    @ViewBuilder
    private var heroUptimeStat: some View {
        if let started = monitor?.parsedSessionStartedAt, monitor?.state.lowercased() == "running" {
            TimelineView(.periodic(from: started, by: 30)) { ctx in
                heroStat(label: "Uptime", value: DarkbloomTelemetryFormatter.formatDuration(max(0, ctx.date.timeIntervalSince(started))))
            }
        } else if let uptime = monitor?.uptimeSeconds, uptime > 0 {
            heroStat(label: "Uptime", value: DarkbloomTelemetryFormatter.formatDuration(uptime))
        } else {
            heroStat(label: "Uptime", value: "—")
        }
    }

    // MARK: - Active Operation Card

    private func activeOperationCard(_ op: CloakDarkbloomOperationStatus) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Active operation").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                HStack(spacing: RegentSpacing.xs) {
                    ProgressView().controlSize(.small)
                    Text(op.model.map { "\(op.action.capitalized) · \($0)" } ?? op.action.capitalized)
                        .font(.regentSemiBold(14, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if let p = op.clampedProgress {
                        Text("\(Int((p * 100).rounded()))%")
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentChrome)
                            .monospacedDigit()
                    }
                }
                if let p = op.clampedProgress {
                    ProgressView(value: p).regentAccentTint()
                }
                if !op.message.isEmpty {
                    Text(op.message)
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .regentCard(padding: RegentSpacing.content)
        }
    }

    // MARK: - Unified Memory & Coexistence

    private func unifiedMemoryCard(_ monitor: CloakDarkbloomMonitor) -> some View {
        let used = monitor.resolvedMemoryUsedGB
        let cloakGB = monitor.cloakMemoryGB ?? 0
        let total = monitor.totalRAMGB ?? 0
        let combined = monitor.combinedRAMUsedGB
        let fraction = monitor.ramUtilizationFraction ?? 0
        let barTone: Color = fraction > 0.85 ? .regentWarning : .regentSuccess

        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Unified memory & coexistence").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                if total > 0 {
                    RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xxs) {
                        Text("Combined RAM Footprint")
                            .font(.regentSemiBold(14, relativeTo: .callout))
                            .foregroundStyle(Color.regentChrome)
                    } trailing: {
                        Text(String(format: "%.1f / %.0f GB", combined, total))
                            .font(.regentMono(13, relativeTo: .footnote))
                            .foregroundStyle(barTone)
                            .monospacedDigit()
                    }
                    ProgressView(value: min(combined, total), total: total)
                        .tint(barTone)
                        .accessibilityLabel("Combined RAM footprint")
                        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
                }

                RegentHairlines {
                    RegentFactRow(
                        "Darkbloom Models",
                        value: monitor.isLoadsOnDemand
                            ? "0.0 GB · loads on demand"
                            : String(format: "%.1f GB loaded", used),
                        mono: true
                    )
                    if let budget = monitor.effectiveMemoryBudgetGB {
                        let isCapped = monitor.idleMaxRAMGB.map { Double($0) < (monitor.memoryBudgetGB ?? .infinity) } ?? false
                        let capSuffix = isCapped ? " (idle cap)" : ""
                        RegentFactRow("Pin Budget", value: String(format: "%.1f GB%@", budget, capSuffix), mono: true)
                    }
                    if cloakGB > 0 {
                        RegentFactRow("Cloak Local Runtime", value: String(format: "%.1f GB", cloakGB), mono: true)
                    }
                    if total > 0 {
                        RegentFactRow("Laptop Total RAM", value: String(format: "%.0f GB", total), mono: true)
                    }
                }

                if monitor.localBurstYielded || monitor.handoffNote != nil {
                    HStack(alignment: .top, spacing: RegentSpacing.xs) {
                        Image(systemName: monitor.localBurstYielded ? "bolt.shield.fill" : "arrow.triangle.swap")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(Color.regentSuccess)
                        Text(monitor.handoffNote ?? "Yielded Darkbloom temporarily for local model burst; auto-resumes when idle.")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(RegentSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.regentTintFill(Color.regentSuccess), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }
            }
            .regentCard(padding: RegentSpacing.content)
        }
    }

    // MARK: - Earnings & Payouts

    private func earningsBreakdownCard(_ monitor: CloakDarkbloomMonitor) -> some View {
        let masked = preferences.hideBalances
        let hasAnyEarnings = monitor.payoutBalanceMicroUSD != nil
            || monitor.sessionEarnedMicroUSD != nil
            || monitor.todayEarnedMicroUSD != nil
            || monitor.weekEarnedMicroUSD != nil
            || monitor.lifetimeEarnedMicroUSD != nil

        return VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Earnings & payouts · 0% Regents cut").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                if hasAnyEarnings {
                    RegentHairlines {
                        if let payout = monitor.formattedPayoutBalanceUSD {
                            RegentFactRow("Payout Balance", value: masked ? "••••" : payout, mono: true)
                        }
                        if let session = monitor.formattedSessionEarnedUSD {
                            RegentFactRow("Session Settled", value: masked ? "••••" : session, mono: true)
                        }
                        if let today = monitor.formattedTodayEarnedUSD {
                            RegentFactRow("Today", value: masked ? "••••" : today, mono: true)
                        }
                        if let week = monitor.formattedWeekEarnedUSD {
                            RegentFactRow("Last 7 Days", value: masked ? "••••" : week, mono: true)
                        }
                        if let lifetime = monitor.formattedLifetimeEarnedUSD {
                            let jobsSuffix = monitor.settledRecords.map { " · \($0.formatted()) \($0 == 1 ? "job" : "jobs")" } ?? ""
                            RegentFactRow("Lifetime Settled", value: masked ? "••••" : "\(lifetime)\(jobsSuffix)", mono: true)
                        }
                    }
                } else {
                    Text(monitor.linked
                         ? "Account linked. Settled payout metrics appear as Darkbloom serves network inference requests."
                         : "Link your Darkbloom account in Cloak Desktop to accrue network payouts on console.darkbloom.dev.")
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let providerName = monitor.providerName, !providerName.isEmpty {
                    Text("Provider node: \(providerName)")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }
            .regentCard(padding: RegentSpacing.content)
        }
    }

    // MARK: - Models

    private func modelsCard(_ monitor: CloakDarkbloomMonitor) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Darkbloom models").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)
            if monitor.models.isEmpty {
                Text("No Darkbloom models reported yet on \(cloak.pairedDeviceName).")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .regentCard(padding: RegentSpacing.content)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(monitor.models.enumerated()), id: \.element.id) { index, model in
                        if index > 0 { RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xs) }
                        darkbloomModelRow(model)
                    }
                }
                .regentCard(padding: RegentSpacing.content)
            }
        }
    }

    private func darkbloomModelRow(_ model: CloakDarkbloomModelStatus) -> some View {
        let badge: (String, Color) = {
            if model.isRoutable { return ("Routable", .regentSuccess) }
            if model.serving && model.loaded { return ("Serving", .regentSuccess) }
            if model.serving { return ("Joining", chapter.key) }
            if model.loaded { return ("Loaded", chapter.key) }
            if model.downloaded { return ("Downloaded", .regentTextMuted) }
            return ("Available", .regentTextMuted)
        }()

        let metaParts: [String] = [
            model.quantization,
            model.memoryGB.map { String(format: "%.1f GB RAM", $0) } ?? model.sizeGB.map { String(format: "%.1f GB", $0) },
            model.compactRate,
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        return RegentAdaptiveRow(alignment: .top, horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(model.displayName)
                    .font(.regentSemiBold(14, relativeTo: .callout))
                    .foregroundStyle(Color.regentChrome)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " · "))
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } trailing: {
            HStack(spacing: RegentSpacing.xxs) {
                Circle().fill(badge.1).frame(width: 5, height: 5)
                Text(badge.0)
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(badge.1)
                    .fixedSize()
            }
            .padding(.horizontal, RegentSpacing.compact)
            .padding(.vertical, RegentSpacing.xxs)
            .background(Color.regentTintFill(badge.1), in: Capsule())
        }
        .padding(.vertical, RegentSpacing.xxs)
    }

    // MARK: - QoS Guardrails

    private func qosGuardrailsCard(_ monitor: CloakDarkbloomMonitor) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("QoS auto-pause guardrails").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                if monitor.pausedByQoS {
                    HStack(alignment: .top, spacing: RegentSpacing.xs) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(Color.regentWarning)
                        Text(monitor.qosReason ?? "Serving is currently paused by a desktop QoS guardrail.")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(RegentSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.regentTintFill(Color.regentWarning), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }
                RegentHairlines {
                    RegentFactRow("Pause on Battery", value: monitor.pauseOnBattery ? "Enabled" : "Off")
                    RegentFactRow("High Thermal Guard", value: monitor.pauseOnHighThermal ? "Enabled" : "Off")
                    RegentFactRow("Quiet Hours", value: monitor.quietHoursEnabled ? "Scheduled" : "Off")
                    RegentFactRow("Desktop Profile", value: control?.securityProfile.label ?? "Unknown")
                }
            }
            .regentCard(padding: RegentSpacing.content)
        }
    }

    // MARK: - Fallback for Cloak Desktop builds without `control.darkbloom`

    private var legacyTelemetryCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Live telemetry").regentEyebrowStyle(12).padding(.horizontal, RegentSpacing.xxs)
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                if let provider {
                    RegentHairlines {
                        RegentFactRow("Status", value: provider.statusLabel)
                        if let model = provider.activeModel, !model.isEmpty {
                            RegentFactRow("Active Model", value: model, mono: true)
                        }
                        RegentFactRow("Requests Served", value: provider.requestsServed.formatted(), mono: true)
                        if let earned = provider.displayEarnedUSD {
                            RegentFactRow("Session Earned", value: preferences.hideBalances ? "••••" : earned, mono: true)
                        }
                        RegentFactRow("QoS Guardrail", value: provider.pausedByQoS ? "Paused" : "Clear")
                    }
                }
                Text("Update Cloak Desktop to stream live tok/s throughput, unified RAM coexistence, per-model routability, and payout balance breakdown directly into this monitor.")
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .regentCard(padding: RegentSpacing.content)
        }
    }

    private func runRemote(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        actionError = nil
        Task {
            defer { isBusy = false }
            do { try await work() }
            catch { actionError = error.localizedDescription }
        }
    }
}

/// Adaptive light/dark-surface throughput sparkline for inline cards (uses semantic ink instead of white-on-mineral).
private struct DarkbloomSurfaceSparkline: View {
    let points: [Double]
    let tone: Color

    var body: some View {
        Canvas { ctx, size in
            guard points.count >= 2, size.width > 4, size.height > 4 else { return }
            let lo = points.min() ?? 0
            let hi = points.max() ?? 1
            let span = max(hi - lo, max(hi * 0.25, 1.0))
            let baseLo = max(0, lo - span * 0.15)
            let baseSpan = max((hi + span * 0.1) - baseLo, 1.0)
            let padY: CGFloat = 4
            let usableH = max(1, size.height - padY * 2)
            let usableW = max(1, size.width - 8)
            let step = usableW / CGFloat(points.count - 1)

            var coords: [CGPoint] = []
            coords.reserveCapacity(points.count)
            for (idx, val) in points.enumerated() {
                let norm = min(1, max(0, (val - baseLo) / baseSpan))
                let x = 3 + CGFloat(idx) * step
                let y = padY + (1 - CGFloat(norm)) * usableH
                coords.append(CGPoint(x: x, y: y))
            }

            var baseline = Path()
            baseline.move(to: CGPoint(x: 3, y: size.height - 2))
            baseline.addLine(to: CGPoint(x: size.width - 3, y: size.height - 2))
            ctx.stroke(baseline, with: .color(Color.regentChartBaseline), lineWidth: RegentSpacing.hairline)

            var line = Path()
            line.move(to: coords[0])
            for pt in coords.dropFirst() { line.addLine(to: pt) }

            var fill = line
            if let last = coords.last, let first = coords.first {
                fill.addLine(to: CGPoint(x: last.x, y: size.height - 2))
                fill.addLine(to: CGPoint(x: first.x, y: size.height - 2))
                fill.closeSubpath()
            }
            ctx.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [tone.opacity(RegentOpacity.sparklineArea), .clear]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            ctx.stroke(line, with: .color(tone), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

            if let last = coords.last {
                let ring = Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8))
                ctx.fill(ring, with: .color(Color.regentSurface))
                let dot = Path(ellipseIn: CGRect(x: last.x - 2.75, y: last.y - 2.75, width: 5.5, height: 5.5))
                ctx.fill(dot, with: .color(Color.yukonSpark))
            }
        }
        .padding(.horizontal, RegentSpacing.xxs)
        .background(Color.regentChartBackground, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
    }
}

enum DarkbloomTelemetryFormatter {
    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }

    static func formatCompactCount(_ value: Int) -> String {
        let v = max(0, value)
        if v >= 1_000_000 { return String(format: "%.1fM", Double(v) / 1_000_000.0) }
        if v >= 10_000 { return String(format: "%.1fK", Double(v) / 1_000.0) }
        return v.formatted()
    }
}
