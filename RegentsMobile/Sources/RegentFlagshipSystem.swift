import Network
import RegentsCore
import SwiftUI
import UIKit

@MainActor @Observable
final class RegentNetworkMonitor {
    private(set) var posture: RegentNetworkPosture = .onlineWiFi
    private(set) var hasInitialPath = false
    @ObservationIgnored var onConnectivityRestored: (@MainActor () -> Void)?
    @ObservationIgnored var onWiFiRestored: (@MainActor () -> Void)?
    @ObservationIgnored var onDownloadWiFiAvailable: (@MainActor () -> Void)?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private let queue = DispatchQueue(label: "com.regentslabs.mobile.network", qos: .utility)

    func startIfNeeded() {
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let next = RegentNetworkPosture(
                isOnline: path.status == .satisfied,
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained,
                isWiFi: path.usesInterfaceType(.wifi)
            )
            let (previous, changed) = RegentNetworkState.shared.update(next)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasInitialized = self.hasInitialPath
                self.hasInitialPath = true
                if self.posture != next {
                    self.posture = next
                }
                if wasInitialized && changed {
                    if !previous.isOnline && next.isOnline {
                        self.onConnectivityRestored?()
                    } else if !previous.isWiFi && next.isWiFi {
                        self.onWiFiRestored?()
                    }
                    if next.isOnline && next.isWiFi && !next.isLowBandwidth {
                        self.onDownloadWiFiAvailable?()
                    }
                }
            }
        }
        pathMonitor.start(queue: queue)
        monitor = pathMonitor
    }

    func stop() { monitor?.cancel(); monitor = nil }
}

struct RegentPrivacyCurtainView: View {
    let isLocked, isAuthenticating: Bool, authError: String?, onUnlock: () -> Void
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            YukonTileTone.carbon.gradient.ignoresSafeArea()
            VStack(spacing: RegentSpacing.lg) {
                Spacer()
                ZStack {
                    RoundedRectangle(cornerRadius: RegentRadius.mineral, style: .continuous)
                        .fill(Color.yukonMineralRecess)
                        .overlay(RoundedRectangle(cornerRadius: RegentRadius.mineral, style: .continuous).strokeBorder(Color.yukonMineralRule, lineWidth: RegentSpacing.hairline))
                        .frame(width: 84, height: 84)
                    Image(systemName: isLocked ? RegentBiometricGate.hardwareSymbol : "lock.shield.fill")
                        .font(.regentIconHero).foregroundStyle(Color.yukonOnMineral)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                VStack(spacing: RegentSpacing.xs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Circle().fill(Color.yukonSpark).frame(width: 6, height: 6)
                        Text(isLocked ? "Regents Locked" : "Protected by Regents")
                            .font(.regentDisplay(22, relativeTo: .title2))
                            .foregroundStyle(Color.yukonOnMineral)
                    }
                    Text(isLocked ? "Verify with \(RegentBiometricGate.hardwareLabel) to view balances and encrypted chats."
                         : "Private chats and Base USDC balances are shielded in App Switcher.")
                        .font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.yukonOnMineralMuted).multilineTextAlignment(.center).padding(.horizontal, RegentSpacing.lg)
                }
                if let authError, isLocked {
                    Text(authError).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonSpark).multilineTextAlignment(.center).padding(.horizontal, RegentSpacing.lg)
                }
                if isLocked {
                    Button(action: onUnlock) {
                        HStack(spacing: RegentSpacing.xs) {
                            if isAuthenticating { ProgressView().tint(YukonTileTone.carbon.bottomColor) }
                            else { Image(systemName: RegentBiometricGate.hardwareSymbol).font(.regentIconMedium); Text("Unlock with \(RegentBiometricGate.hardwareLabel)") }
                        }
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(YukonTileTone.carbon.bottomColor)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .disabled(isAuthenticating)
                    .padding(.horizontal, RegentSpacing.lg).padding(.top, RegentSpacing.xs)
                }
                Spacer()
            }
        }.accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }
}

struct RegentOfflineStatusPill: View {
    let showSwitchToLocalAction: Bool
    var customTitle: String? = nil
    var symbol: String = "wifi.slash"
    var accent: Color = .regentWarning
    let onSwitchToLocal: () -> Void

    var body: some View {
        HStack(spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: symbol)
                    .font(.regentIconSmallBold)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(customTitle ?? "Offline · On-Device Ready")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentChrome)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: RegentSpacing.xxs)
            if showSwitchToLocalAction {
                Button("Use Local", action: onSwitchToLocal)
                    .font(.regentSemiBold(12, relativeTo: .caption))
                    .foregroundStyle(.regentAccent)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Use Local")
                    .accessibilityHint("Switch this chat to an on-device model.")
            }
        }
        .padding(.horizontal, RegentSpacing.cardInset)
        .padding(.vertical, showSwitchToLocalAction ? 0 : RegentSpacing.xs)
        .background(Color.regentSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.regentBorder, lineWidth: RegentSpacing.hairline))
    }
}

struct RegentConnectionBanner: View {
    let posture: RegentNetworkPosture
    let lastSyncedAt: Date?

    private var bannerText: String? {
        if !posture.isOnline {
            if let lastSyncedAt {
                let relative = lastSyncedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
                return "Offline · Saved \(relative)"
            }
            return "Offline · Showing saved data"
        }
        if posture.isConstrained {
            return posture.constrainedBannerLabel
        }
        return nil
    }

    var body: some View {
        if let text = bannerText {
            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: posture.isOnline ? "antenna.radiowaves.left.and.right.slash" : "airplane")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(posture.isOnline ? Color.regentTextMuted : Color.regentWarning)
                Text(text)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentChrome)
                    .lineLimit(1)
                Spacer(minLength: RegentSpacing.xxs)
            }
            .padding(.horizontal, RegentSpacing.cardInset)
            .padding(.vertical, RegentSpacing.xs)
            .background(Color.regentSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.regentBorder, lineWidth: RegentSpacing.hairline))
            .accessibilityElement(children: .combine)
        }
    }
}

struct RegentSettlementBurstView: View {
    let active: Bool
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var startedAt: Date?
    @State private var burstCompleted = false
    private static let burstDuration: Double = 0.75

    var body: some View {
        Group {
            if active, !reduceMotion, !burstCompleted, let startedAt {
                TimelineView(.animation(paused: scenePhase != .active || burstCompleted)) { context in
                    let progress = min(max(context.date.timeIntervalSince(startedAt) / Self.burstDuration, 0), 1)
                    Canvas { ctx, size in
                        guard progress < 1 else { return }
                        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5), maxRadius = min(size.width, size.height) * 0.52
                        let easeOut = 1 - pow(1 - progress, 3), fade = max(0, 1 - progress), ringR = maxRadius * (0.28 + 0.72 * easeOut)
                        ctx.stroke(Path(ellipseIn: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2)),
                                   with: .color(Color.regentSuccess.opacity(fade * RegentOpacity.slideTrackFill)), lineWidth: 2)
                        for idx in 0..<16 {
                            let angle = (Double(idx) / 16.0) * .pi * 2, dist = maxRadius * (0.22 + 0.78 * easeOut * (idx.isMultiple(of: 2) ? 1.0 : 0.76)), r: CGFloat = idx.isMultiple(of: 2) ? 3.0 : 2.0
                            let dot = CGRect(x: center.x + CGFloat(cos(angle)) * dist - r, y: center.y + CGFloat(sin(angle)) * dist - r, width: r * 2, height: r * 2)
                            ctx.fill(Path(ellipseIn: dot), with: .color((idx.isMultiple(of: 2) ? Color.regentSuccess : chapter.key).opacity(fade)))
                        }
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onChange(of: active, initial: true) { _, isActive in burstCompleted = false; startedAt = isActive ? Date() : nil }
        .task(id: startedAt) {
            guard startedAt != nil else { return }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            burstCompleted = true
        }
    }
}

struct RegentCommandPaletteSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private struct CommandEntry: Identifiable {
        let id, title, subtitle, symbol: String, shortcutBadge: String?, keywords: [String], accent: Color, run: () -> Void
    }

    private var allCommands: [CommandEntry] {
        let prefs = model.preferences, router = model.router, waiting = model.wallet.waitingPaymentRequestCount
        var entries: [CommandEntry] = [
            .init(id: "new-chat", title: "New Private Local Chat", subtitle: "Start a fresh on-device conversation",
                  symbol: "bubble.left.and.text.bubble.right.fill", shortcutBadge: "⌘N", keywords: ["chat", "local", "nanbeige", "inkling", "ask", "new"],
                  accent: RegentChapter.lilac.key) { router.selectedTab = .chat; _ = model.chat.createNewThread(route: model.chat.preferredOnDeviceRoute(effort: .medium)) },
            .init(id: "send-usdc", title: "Send Base USDC", subtitle: "Gasless Smart Account transfer with Slide-to-Sign",
                  symbol: "arrow.up.right.circle.fill", shortcutBadge: nil, keywords: ["wallet", "pay", "transfer", "usdc", "base"],
                  accent: RegentChapter.lime.key) { router.selectedTab = .wallet; router.present(.sendUSDC(initialRecipient: nil)) },
            .init(id: "trio-setup", title: "Connect Phone, Desktop & Web", subtitle: "3-step guide to pair Cloak Desktop and regents.sh",
                  symbol: "laptopcomputer.and.iphone", shortcutBadge: nil, keywords: ["pair", "cloak", "desktop", "mac", "windows", "linux", "web", "qr", "trio", "guide"],
                  accent: RegentChapter.lilac.key) { router.present(.trioSetup) },
            .init(id: "control-deck", title: "Open Control Deck", subtitle: "Inspect RAM gauge, GPU sparkline & weights",
                  symbol: "cpu.fill", shortcutBadge: nil, keywords: ["ram", "gpu", "sparkline", "model", "weights", "telemetry"],
                  accent: RegentChapter.lilac.key) { router.selectedTab = .chat; router.present(.controlDeck) },
            .init(id: "work", title: "Open Laptop Work", subtitle: "Control Darkbloom, Antseed & Taskmarket on paired laptop",
                  symbol: "briefcase.fill", shortcutBadge: "⌘4", keywords: ["work", "darkbloom", "antseed", "taskmarket", "earn", "serving", "laptop", "cloak"],
                  accent: RegentChapter.lime.key) { router.selectedTab = .work },
            .init(id: "requests", title: "Review Agent Payment Requests", subtitle: waiting > 0 ? "\(waiting) awaiting signature" : "Open Requests in Agents",
                  symbol: "bell.badge.fill", shortcutBadge: "⌘5", keywords: ["approve", "sign", "agent", "requests", "pay"],
                  accent: RegentChapter.coral.key) { router.selectedTab = .agents; router.selectedAgentsSection = .requests },
            .init(id: "screenshots", title: "Find Paired Screenshots", subtitle: "Search approved folders via paired Cloak Desktop",
                  symbol: "photo.on.rectangle.angled", shortcutBadge: nil, keywords: ["cloak", "desktop", "mac", "windows", "linux", "search", "screenshots", "photos"],
                  accent: RegentChapter.coral.key) { router.selectedTab = .agents; router.selectedAgentsSection = .agents; router.shouldOpenScreenshotSearch = true },
            .init(id: "toggle-privacy", title: prefs.hideBalances ? "Show Wallet Balances" : "Hide Wallet Balances",
                  subtitle: "Toggle Balance Privacy Shield across app & widgets", symbol: prefs.hideBalances ? "eye" : "eye.slash", shortcutBadge: "⌘⇧H",
                  keywords: ["privacy", "shield", "mask", "eye", "hide"], accent: RegentChapter.lime.key) { prefs.hideBalances.toggle(); RegentHapticEngine.shared.playPrivacyToggle() },
            .init(id: "toggle-local-only", title: prefs.allowedConnections == .localOnly ? "Allow Private Cloud" : "Switch to Local-Only Mode",
                  subtitle: "Cloak connection policy", symbol: "lock.shield.fill", shortcutBadge: nil, keywords: ["offline", "airplane", "local", "security", "cloak"],
                  accent: Color.regentSuccess) { prefs.allowedConnections = prefs.allowedConnections == .localOnly ? .cloudAllowed : .localOnly; RegentHapticEngine.shared.playPrivacyToggle() },
            .init(id: "settings", title: "Open Settings", subtitle: "Face ID lock, Privacy Shield, Venice & Boundless",
                  symbol: "gearshape.fill", shortcutBadge: "⌘,", keywords: ["preferences", "faceid", "security", "account"],
                  accent: Color.regentChrome) { router.present(.settings) },
        ]
        if model.cloak.isPairedAndConfirmed, let control = model.cloak.controlStatus {
            entries.insert(.init(
                id: "toggle-cloak-apps",
                title: control.appsPaused ? "Start Cloak Incognito" : "Stop Cloak Incognito",
                subtitle: "\(model.cloak.pairedDeviceName) · \(control.appsPaused ? "Currently paused" : "Currently running")",
                symbol: control.appsPaused ? "play.circle.fill" : "pause.circle.fill", shortcutBadge: nil,
                keywords: ["cloak", "incognito", "pause", "stop", "start", "kill", "agents", "desktop"],
                accent: control.appsPaused ? Color.regentSuccess : Color.regentWarning
            ) {
                let nextPaused = !control.appsPaused
                Task {
                    do {
                        _ = try await model.cloak.setAppsPaused(nextPaused)
                        router.showToast(nextPaused ? "Cloak Incognito apps paused." : "Cloak Incognito apps started.")
                    } catch {
                        RegentHapticEngine.shared.playCancelSnapBack()
                        router.errorMessage = "Could not update Cloak Incognito: \(error.localizedDescription)"
                    }
                }
            }, at: 3)
        }
        entries += model.agentsStore.agents.prefix(3).map { agent in
            CommandEntry(id: "agent-\(agent.id)", title: "Open \(agent.name)",
                         subtitle: "Paired agent · \(EVMAddress(agent.walletAddress)?.shortDisplay ?? agent.walletAddress)",
                         symbol: agent.kind.systemSymbol, shortcutBadge: nil, keywords: ["agent", "wallet", agent.name],
                         accent: RegentChapter.coral.key) { router.selectedTab = .agents }
        }
        return entries
    }

    private var filteredCommands: [CommandEntry] {
        let items = allCommands, byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        return RegentCommandPaletteMatcher.rank(items.map { .init(id: $0.id, title: $0.title, keywords: $0.keywords) }, query: query).compactMap { byID[$0] }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: RegentSpacing.xs) {
                    Image(systemName: "magnifyingglass").font(.regentIconMedium).foregroundStyle(Color.regentTextMuted)
                    TextField("Jump to action, agent, or setting…", text: $query).font(.regentBody(16)).foregroundStyle(Color.regentChrome)
                        .focused($searchFocused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.go)
                        .onSubmit { if let first = filteredCommands.first { execute(first) } }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.regentIconSmall).foregroundStyle(Color.regentTextMuted) }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, RegentSpacing.cardInset).padding(.vertical, RegentSpacing.compact)
                .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                .padding(.horizontal, RegentSpacing.md).padding(.vertical, RegentSpacing.xs)

                List {
                    if filteredCommands.isEmpty {
                        Text("No matching commands.").font(.regentBody(14)).foregroundStyle(Color.regentTextMuted).listRowBackground(Color.clear)
                    } else {
                        ForEach(filteredCommands) { cmd in
                            Button { execute(cmd) } label: {
                                HStack(spacing: RegentSpacing.sm) {
                                    Image(systemName: cmd.symbol).font(.regentIconMedium).foregroundStyle(cmd.accent)
                                        .dynamicTypeSize(...DynamicTypeSize.xxLarge).frame(width: 34, height: 34)
                                        .background(Color.regentTintFill(cmd.accent), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                        Text(cmd.title).font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                        Text(cmd.subtitle).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: RegentSpacing.xs)
                                    if let badge = cmd.shortcutBadge {
                                        Text(badge).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                                            .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs).background(Color.regentTrack, in: Capsule())
                                    }
                                }.padding(.vertical, RegentSpacing.xxs).contentShape(Rectangle())
                            }.buttonStyle(RegentPressScaleButtonStyle())
                        }
                    }
                }.listStyle(.plain).regentGroupedList(.plain)
            }
            .regentBackdrop(.plain).navigationTitle("Quick Actions").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                    RegentHelpButton(topic: .chat)
                }
            }
        }.onAppear { searchFocused = true }.regentSheet(detents: [.medium, .large])
    }

    private func execute(_ command: CommandEntry) { RegentHapticEngine.shared.playPrivacyToggle(); dismiss(); command.run() }
}
