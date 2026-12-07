import Network
import RegentsCore
import SwiftUI
import UIKit

// MARK: - Live Network Posture Monitor (Zero Cold-Launch Overhead)

@MainActor
@Observable
final class RegentNetworkMonitor {
    private(set) var posture: RegentNetworkPosture = .onlineWiFi
    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "com.regentslabs.mobile.network", qos: .utility)

    func startIfNeeded() {
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let next = RegentNetworkPosture(
                isOnline: path.status == .satisfied,
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
            Task { @MainActor [weak self] in
                guard let self, self.posture != next else { return }
                self.posture = next
            }
        }
        pathMonitor.start(queue: queue)
        monitor = pathMonitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}

// MARK: - App Switcher Privacy Curtain & Face ID App Lock Overlay

struct RegentPrivacyCurtainView: View {
    let isLocked: Bool
    let isAuthenticating: Bool
    let authError: String?
    let onUnlock: () -> Void

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.regentBg.ignoresSafeArea()

            VStack(spacing: RegentSpacing.lg) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(Color.regentTintFill(chapter.key))
                        .frame(width: 88, height: 88)
                    Image(systemName: isLocked ? RegentBiometricGate.hardwareSymbol : "lock.shield.fill")
                        .font(.regentDisplay(32, relativeTo: .largeTitle))
                        .foregroundStyle(.regentAccent)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }

                VStack(spacing: RegentSpacing.xs) {
                    Text(isLocked ? "Regents Locked" : "Protected by Regents")
                        .font(.regentDisplay(24, relativeTo: .title2))
                        .foregroundStyle(.regentText)
                    Text(isLocked
                         ? "Verify with \(RegentBiometricGate.hardwareLabel) to view balances and encrypted chats."
                         : "Private chats and Base USDC balances are shielded in App Switcher.")
                        .font(.regentBody(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentTextMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, RegentSpacing.lg)
                }

                if let authError, isLocked {
                    Text(authError)
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentError)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, RegentSpacing.lg)
                }

                if isLocked {
                    Button(action: onUnlock) {
                        HStack(spacing: RegentSpacing.xs) {
                            if isAuthenticating {
                                ProgressView().tint(Color.regentOnChrome)
                            } else {
                                Image(systemName: RegentBiometricGate.hardwareSymbol)
                                    .font(.regentIconMedium)
                                Text("Unlock with \(RegentBiometricGate.hardwareLabel)")
                            }
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(isAuthenticating)
                    .padding(.horizontal, RegentSpacing.lg)
                    .padding(.top, RegentSpacing.xs)
                }

                Spacer()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: - Live Offline Status Pill

struct RegentOfflineStatusPill: View {
    let showSwitchToLocalAction: Bool
    let onSwitchToLocal: () -> Void

    @Environment(\.regentChapter) private var chapter

    var body: some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: "wifi.slash")
                .font(.regentIconSmallBold)
                .foregroundStyle(Color.regentWarning)
            Text("Offline · On-Device Ready")
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(Color.regentChrome)
                .lineLimit(1)
            Spacer(minLength: RegentSpacing.xxs)
            if showSwitchToLocalAction {
                Button("Use Inkling", action: onSwitchToLocal)
                    .font(.regentSemiBold(12, relativeTo: .caption))
                    .foregroundStyle(.regentAccent)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, RegentSpacing.cardInset)
        .padding(.vertical, RegentSpacing.xs)
        .background(Color.regentSurface, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 120Hz Cryptographic Settlement Radial Shimmer Burst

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
                    let elapsed = context.date.timeIntervalSince(startedAt)
                    let progress = min(max(elapsed / Self.burstDuration, 0), 1)
                    Canvas { ctx, size in
                        guard progress < 1 else { return }
                        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                        let maxRadius = min(size.width, size.height) * 0.52
                        let easeOut = 1 - pow(1 - progress, 3)
                        let fade = max(0, 1 - progress)

                        // Expanding subtle precision ring
                        let ringRadius = maxRadius * (0.28 + 0.72 * easeOut)
                        let ringRect = CGRect(
                            x: center.x - ringRadius,
                            y: center.y - ringRadius,
                            width: ringRadius * 2,
                            height: ringRadius * 2
                        )
                        ctx.stroke(
                            Path(ellipseIn: ringRect),
                            with: .color(Color.regentSuccess.opacity(fade * RegentOpacity.slideTrackFill)),
                            lineWidth: 2
                        )

                        // 16 crisp radial sparks alternating mint & chapter accent
                        let count = 16
                        for idx in 0..<count {
                            let angle = (Double(idx) / Double(count)) * .pi * 2
                            let speed = idx.isMultiple(of: 2) ? 1.0 : 0.76
                            let dist = maxRadius * (0.22 + 0.78 * easeOut * speed)
                            let x = center.x + CGFloat(cos(angle)) * dist
                            let y = center.y + CGFloat(sin(angle)) * dist
                            let radius: CGFloat = idx.isMultiple(of: 2) ? 3.0 : 2.0
                            let dot = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                            let tone = idx.isMultiple(of: 2) ? Color.regentSuccess : chapter.key
                            ctx.fill(Path(ellipseIn: dot), with: .color(tone.opacity(fade)))
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: active, initial: true) { _, isActive in
            burstCompleted = false
            startedAt = isActive ? Date() : nil
        }
        .task(id: startedAt) {
            guard startedAt != nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            burstCompleted = true
        }
    }
}

// MARK: - Quick Command Palette (⌘K Spotlight-Style Navigator)

struct RegentCommandPaletteSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private struct CommandEntry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let shortcutBadge: String?
        let keywords: [String]
        let accent: Color
        let run: () -> Void
    }

    private var allCommands: [CommandEntry] {
        var entries: [CommandEntry] = [
            CommandEntry(
                id: "new-chat",
                title: "New Private Inkling Chat",
                subtitle: "Start a fresh on-device conversation",
                symbol: "bubble.left.and.text.bubble.right.fill",
                shortcutBadge: "⌘N",
                keywords: ["chat", "inkling", "local", "ask", "new"],
                accent: RegentChapter.lilac.key
            ) {
                model.selectedTab = .chat
                _ = model.createNewThread(route: .onDeviceInkling(effort: .medium))
            },
            CommandEntry(
                id: "send-usdc",
                title: "Send Base USDC",
                subtitle: "Gasless Smart Account transfer with Slide-to-Sign",
                symbol: "arrow.up.right.circle.fill",
                shortcutBadge: nil,
                keywords: ["wallet", "pay", "transfer", "usdc", "base"],
                accent: RegentChapter.lime.key
            ) {
                model.selectedTab = .wallet
                model.shouldOpenSendSheet = true
            },
            CommandEntry(
                id: "control-deck",
                title: "Open Control Deck",
                subtitle: "Inspect RAM gauge, GPU sparkline & weights",
                symbol: "cpu.fill",
                shortcutBadge: nil,
                keywords: ["ram", "gpu", "sparkline", "model", "weights", "telemetry"],
                accent: RegentChapter.lilac.key
            ) {
                model.selectedTab = .chat
                model.showingControlDeckSheet = true
            },
            CommandEntry(
                id: "requests",
                title: "Review Agent Payment Requests",
                subtitle: model.waitingPaymentRequestCount > 0
                    ? "\(model.waitingPaymentRequestCount) awaiting signature"
                    : "Open Requests tab",
                symbol: "bell.badge.fill",
                shortcutBadge: "⌘4",
                keywords: ["approve", "sign", "agent", "requests", "pay"],
                accent: RegentChapter.coral.key
            ) {
                model.selectedTab = .requests
            },
            CommandEntry(
                id: "screenshots",
                title: "Find Mac Screenshots",
                subtitle: "Search approved folders via paired Cloak",
                symbol: "photo.on.rectangle.angled",
                shortcutBadge: nil,
                keywords: ["cloak", "mac", "search", "screenshots", "photos"],
                accent: RegentChapter.coral.key
            ) {
                model.selectedTab = .agents
                model.shouldOpenScreenshotSearch = true
            },
            CommandEntry(
                id: "toggle-privacy",
                title: model.hideBalances ? "Show Wallet Balances" : "Hide Wallet Balances",
                subtitle: "Toggle Balance Privacy Shield across app & widgets",
                symbol: model.hideBalances ? "eye" : "eye.slash",
                shortcutBadge: "⌘⇧H",
                keywords: ["privacy", "shield", "mask", "eye", "hide"],
                accent: RegentChapter.lime.key
            ) {
                model.hideBalances.toggle()
                RegentHapticEngine.shared.playPrivacyToggle()
            },
            CommandEntry(
                id: "toggle-local-only",
                title: model.allowedConnections == .localOnly ? "Allow Private Cloud" : "Switch to Local-Only Mode",
                subtitle: "Cloak connection policy",
                symbol: "lock.shield.fill",
                shortcutBadge: nil,
                keywords: ["offline", "airplane", "local", "security", "cloak"],
                accent: Color.regentSuccess
            ) {
                model.allowedConnections = model.allowedConnections == .localOnly ? .cloudAllowed : .localOnly
                RegentHapticEngine.shared.playPrivacyToggle()
            },
            CommandEntry(
                id: "settings",
                title: "Open Settings",
                subtitle: "Face ID lock, Privacy Shield, Venice & Boundless",
                symbol: "gearshape.fill",
                shortcutBadge: "⌘,",
                keywords: ["preferences", "faceid", "security", "account"],
                accent: Color.regentChrome
            ) {
                model.showingSettingsSheet = true
            },
        ]

        // Include up to 3 paired agents for 1-tap funding
        for agent in model.agents.prefix(3) {
            entries.append(
                CommandEntry(
                    id: "agent-\(agent.id)",
                    title: "Open \(agent.name)",
                    subtitle: "Paired agent · \(EVMAddress(agent.walletAddress)?.shortDisplay ?? agent.walletAddress)",
                    symbol: agent.kind.systemSymbol,
                    shortcutBadge: nil,
                    keywords: ["agent", "wallet", agent.name],
                    accent: RegentChapter.coral.key
                ) {
                    model.selectedTab = .agents
                }
            )
        }
        return entries
    }

    private var filteredCommands: [CommandEntry] {
        let items = allCommands
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let candidates = items.map { RegentCommandPaletteMatcher.Candidate(id: $0.id, title: $0.title, keywords: $0.keywords) }
        return RegentCommandPaletteMatcher.rank(candidates, query: query).compactMap { byID[$0] }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: RegentSpacing.xs) {
                    Image(systemName: "magnifyingglass")
                        .font(.regentIconMedium)
                        .foregroundStyle(Color.regentTextMuted)
                    TextField("Jump to action, agent, or setting…", text: $query)
                        .font(.regentBody(16))
                        .foregroundStyle(Color.regentChrome)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        .onSubmit {
                            if let first = filteredCommands.first {
                                execute(first)
                            }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.regentIconSmall)
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, RegentSpacing.cardInset)
                .padding(.vertical, RegentSpacing.compact)
                .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                .padding(.horizontal, RegentSpacing.md)
                .padding(.vertical, RegentSpacing.xs)

                List {
                    if filteredCommands.isEmpty {
                        Text("No matching commands.")
                            .font(.regentBody(14))
                            .foregroundStyle(Color.regentTextMuted)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(filteredCommands) { cmd in
                            Button {
                                execute(cmd)
                            } label: {
                                HStack(spacing: RegentSpacing.sm) {
                                    Image(systemName: cmd.symbol)
                                        .font(.regentIconMedium)
                                        .foregroundStyle(cmd.accent)
                                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                                        .frame(width: 34, height: 34)
                                        .background(Color.regentTintFill(cmd.accent), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                        Text(cmd.title)
                                            .font(.regentSemiBold(15, relativeTo: .callout))
                                            .foregroundStyle(Color.regentChrome)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(cmd.subtitle)
                                            .font(.regentBody(12, relativeTo: .caption))
                                            .foregroundStyle(Color.regentTextMuted)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: RegentSpacing.xs)
                                    if let badge = cmd.shortcutBadge {
                                        Text(badge)
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentTextMuted)
                                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                                            .padding(.horizontal, RegentSpacing.xs)
                                            .padding(.vertical, RegentSpacing.xxxs)
                                            .background(Color.regentTrack, in: Capsule())
                                    }
                                }
                                .padding(.vertical, RegentSpacing.xxs)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RegentPressScaleButtonStyle())
                        }
                    }
                }
                .listStyle(.plain)
                .regentGroupedList(.plain)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Quick Actions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .onAppear { searchFocused = true }
        .regentSheet(detents: [.medium, .large])
    }

    private func execute(_ command: CommandEntry) {
        RegentHapticEngine.shared.playPrivacyToggle()
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            command.run()
        }
    }
}
