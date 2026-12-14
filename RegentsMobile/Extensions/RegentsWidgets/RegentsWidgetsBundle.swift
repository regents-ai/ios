import ActivityKit
import AppIntents
import RegentsCore
import SwiftUI
import WidgetKit

// MARK: - Canonical Extension Palette (Yukon Matte Mineral Tiles & Frontier Spark)

private enum RegentsExtPalette {
    static let forestTop = Color(red: 0x27 / 255.0, green: 0x62 / 255.0, blue: 0x43 / 255.0)
    static let forestBottom = Color(red: 0x1B / 255.0, green: 0x51 / 255.0, blue: 0x35 / 255.0)
    static let carbon = Color(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x18 / 255.0)
    static let surfaceTranslucent = Color.white.opacity(0.14)
    static let spark = Color(red: 0xF2 / 255.0, green: 0x7D / 255.0, blue: 0x52 / 255.0)
    static let cerulean = Color(red: 0x5B / 255.0, green: 0xB3 / 255.0, blue: 0xD6 / 255.0)
    static let pineLight = Color(red: 0x67 / 255.0, green: 0xCF / 255.0, blue: 0xA2 / 255.0)
    static let crimson = Color(red: 0xEE / 255.0, green: 0x6E / 255.0, blue: 0x8E / 255.0)
    static let muted = Color.white.opacity(0.72)

    static let forestGradient = LinearGradient(colors: [forestTop, forestBottom], startPoint: .top, endPoint: .bottom)
}

// MARK: - Widget Bundle

@main
struct RegentsWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RegentsWalletWidget()
        RegentsCloakPostureWidget()
        RegentsLiveActivityWidget()
        AskRegentsControl()
        ReviewRequestsControl()
        LockCloakLocalControl()
        PauseCloakAppsControl()
    }
}

// MARK: - Home Screen & Lock Screen Base Wallet Widget

struct RegentsWalletEntry: TimelineEntry {
    let date: Date
    let snapshot: RegentsWidgetSnapshot
}

struct RegentsWalletProvider: TimelineProvider {
    func placeholder(in context: Context) -> RegentsWalletEntry {
        RegentsWalletEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (RegentsWalletEntry) -> Void) {
        let snap = context.isPreview ? .placeholder : RegentsWidgetSnapshot.load()
        completion(RegentsWalletEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RegentsWalletEntry>) -> Void) {
        let snap = RegentsWidgetSnapshot.load()
        let entry = RegentsWalletEntry(date: Date(), snapshot: snap)
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct RegentsWalletWidget: Widget {
    static let kind = "RegentsWalletWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: RegentsWalletProvider()) { entry in
            RegentsWalletWidgetView(entry: entry)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .containerBackground(RegentsExtPalette.forestGradient, for: .widget)
        }
        .configurationDisplayName("Base Wallet & Agents")
        .description("Track Base USDC, agent requests, and on-device model status — respecting Balance Privacy Shield.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline,
        ])
    }
}

private struct RegentsWalletWidgetView: View {
    let entry: RegentsWalletEntry
    @Environment(\.widgetFamily) private var family

    private var snap: RegentsWidgetSnapshot { entry.snapshot }

    private var displayBalance: String {
        snap.displayBalanceText
    }

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
        case .systemMedium:
            mediumView
        case .accessoryRectangular:
            accessoryRectangularView
        case .accessoryCircular:
            accessoryCircularView
        case .accessoryInline:
            accessoryInlineView
        default:
            smallView
        }
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(RegentsExtPalette.spark)
                    .frame(width: 6, height: 6)
                Text("Base Wallet")
                    .font(.caption2.monospaced())
                    .foregroundStyle(RegentsExtPalette.muted)
                    .lineLimit(1)
                Spacer()
                if snap.hideBalances {
                    Image(systemName: "eye.slash")
                        .font(.caption2)
                        .foregroundStyle(RegentsExtPalette.muted)
                }
            }

            Spacer(minLength: 2)

            Text(displayBalance)
                .font(.system(size: 27, weight: .semibold, design: .default))
                .foregroundStyle(.white)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            if snap.isSignedIn {
                HStack(spacing: 4) {
                    Text("USDC ·")
                    Text(snap.updatedAt, style: .relative)
                }
                .font(.caption2.monospaced())
                .foregroundStyle(RegentsExtPalette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }

            Spacer(minLength: 2)

            if snap.waitingPaymentRequestCount > 0 {
                HStack(spacing: 4) {
                    Circle().fill(RegentsExtPalette.spark).frame(width: 5, height: 5)
                    Text("\(snap.waitingPaymentRequestCount) pending")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RegentsExtPalette.surfaceTranslucent, in: Capsule())
            } else {
                HStack(spacing: 4) {
                    Circle()
                        .fill(snap.inklingInstalled ? RegentsExtPalette.spark : Color.white.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(snap.inklingStatusLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(snap.primaryDeepLinkURL)
    }

    private var mediumView: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(RegentsExtPalette.spark)
                        .frame(width: 6, height: 6)
                    Text("Base Smart Account")
                        .font(.caption2.monospaced())
                        .foregroundStyle(RegentsExtPalette.muted)
                }

                Text(displayBalance)
                    .font(.system(size: 30, weight: .semibold, design: .default))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)

                if let totalLine = snap.displayTotalLine {
                    Text(totalLine)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(RegentsExtPalette.muted)
                        .lineLimit(1)
                }

                if snap.isSignedIn {
                    HStack(spacing: 4) {
                        Text("Updated")
                        Text(snap.updatedAt, style: .relative)
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(RegentsExtPalette.muted.opacity(0.9))
                    .lineLimit(1)
                }

                Spacer(minLength: 2)

                HStack(spacing: 5) {
                    Circle()
                        .fill(snap.inklingInstalled ? RegentsExtPalette.spark : Color.white.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(snap.inklingStatusLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                Link(destination: URL(string: "regentsmobile://requests")!) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(snap.waitingPaymentRequestCount > 0 ? RegentsExtPalette.spark : Color.white.opacity(0.45))
                                .frame(width: 5, height: 5)
                            Text("Requests")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        if snap.waitingPaymentRequestCount > 0 {
                            Text(snap.latestRequestSummary ?? "\(snap.waitingPaymentRequestCount) awaiting signature")
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.86))
                                .lineLimit(2)
                        } else {
                            Text("All caught up")
                                .font(.caption2)
                                .foregroundStyle(RegentsExtPalette.muted)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RegentsExtPalette.surfaceTranslucent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Link(destination: URL(string: "regentsmobile://chat?new=1")!) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                        Text("Ask Local AI")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(RegentsExtPalette.forestBottom)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .frame(width: 126)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(URL(string: "regentsmobile://wallet"))
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "shield.lefthalf.filled")
                Text("REGENTS · BASE")
                    .font(.caption2.weight(.bold))
            }
            .widgetAccentable()
            Text(displayBalance)
                .font(.headline.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
            Text(snap.waitingPaymentRequestCount > 0
                 ? "\(snap.waitingPaymentRequestCount) agent request\(snap.waitingPaymentRequestCount == 1 ? "" : "s")"
                 : snap.inklingStatusLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .widgetURL(URL(string: snap.waitingPaymentRequestCount > 0 ? "regentsmobile://requests" : "regentsmobile://wallet"))
    }

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: snap.waitingPaymentRequestCount > 0 ? "bell.badge.fill" : "shield.lefthalf.filled")
                    .font(.caption)
                Text(snap.waitingPaymentRequestCount > 0 ? "\(snap.waitingPaymentRequestCount)" : (snap.hideBalances ? "••" : "USDC"))
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
            }
        }
        .widgetURL(URL(string: snap.waitingPaymentRequestCount > 0 ? "regentsmobile://requests" : "regentsmobile://wallet"))
    }

    private var accessoryInlineView: some View {
        Label(
            snap.waitingPaymentRequestCount > 0
                ? "Regents · \(snap.waitingPaymentRequestCount) request\(snap.waitingPaymentRequestCount == 1 ? "" : "s")"
                : "Regents · \(displayBalance)",
            systemImage: "shield.lefthalf.filled"
        )
        .widgetURL(URL(string: "regentsmobile://wallet"))
    }
}

// MARK: - Home Screen & Lock Screen Cloak Posture Widget

struct RegentsCloakPostureWidget: Widget {
    static let kind = "RegentsCloakPostureWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: RegentsWalletProvider()) { entry in
            RegentsCloakPostureWidgetView(entry: entry)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .containerBackground(RegentsExtPalette.carbon, for: .widget)
        }
        .configurationDisplayName("Cloak Desktop Posture")
        .description("Track paired desktop security posture, PolicyEpoch, daily spend guardrail, and pending co-sign approvals.")
        .supportedFamilies([
            .systemSmall,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

private struct RegentsCloakPostureWidgetView: View {
    let entry: RegentsWalletEntry
    @Environment(\.widgetFamily) private var family

    private var snap: RegentsWidgetSnapshot { entry.snapshot }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: snap.cloakPendingApprovalCount > 0 ? "hand.raised.fill" : "shield.lefthalf.filled")
                        .font(.caption2)
                    Text(snap.cloakDeviceName ?? "Cloak Desktop")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                }
                Text(snap.cloakPaired ? (snap.cloakPostureLabel ?? "Connected") : "Not paired")
                    .font(.headline)
                    .lineLimit(1)
                Text(snap.cloakPendingApprovalCount > 0
                     ? "\(snap.cloakPendingApprovalCount) approval\(snap.cloakPendingApprovalCount == 1 ? "" : "s") waiting"
                     : (snap.cloakSpendSummary ?? (snap.cloakPolicyEpoch.map { "PolicyEpoch #\($0)" } ?? "Open Work")))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .widgetURL(snap.cloakDeepLinkURL)
        case .accessoryInline:
            Label(
                snap.cloakPaired
                    ? "Cloak · \(snap.cloakPostureLabel ?? "Online")\(snap.cloakPendingApprovalCount > 0 ? " (\(snap.cloakPendingApprovalCount))" : "")"
                    : "Cloak · Pair Desktop",
                systemImage: "desktopcomputer"
            )
            .widgetURL(snap.cloakDeepLinkURL)
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(snap.cloakPaired ? (snap.cloakPendingApprovalCount > 0 ? RegentsExtPalette.spark : RegentsExtPalette.pineLight) : RegentsExtPalette.muted)
                        .frame(width: 6, height: 6)
                    Text(snap.cloakDeviceName ?? "Cloak Desktop")
                        .font(.caption2.monospaced())
                        .foregroundStyle(RegentsExtPalette.muted)
                        .lineLimit(1)
                    Spacer()
                    if let ep = snap.cloakPolicyEpoch, snap.cloakPaired {
                        Text("Ep #\(ep)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(RegentsExtPalette.cerulean)
                    }
                }

                Spacer(minLength: 2)

                Text(snap.cloakPaired ? (snap.cloakPostureLabel ?? "Connected") : "Unpaired")
                    .font(.system(size: 20, weight: .semibold, design: .default))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                if let spend = snap.cloakSpendSummary, snap.cloakPaired {
                    Text(spend)
                        .font(.caption2.monospaced())
                        .foregroundStyle(RegentsExtPalette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if snap.cloakPendingApprovalCount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(RegentsExtPalette.spark).frame(width: 5, height: 5)
                        Text("\(snap.cloakPendingApprovalCount) to sign")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RegentsExtPalette.surfaceTranslucent, in: Capsule())
                } else {
                    Text(snap.cloakPaired ? "Ready · Work" : "Scan pairing QR")
                        .font(.caption2)
                        .foregroundStyle(RegentsExtPalette.muted)
                }
            }
            .widgetURL(snap.cloakDeepLinkURL)
        }
    }
}

// MARK: - Dynamic Island & Lock Screen Live Activity

struct RegentsLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RegentsLiveActivityAttributes.self) { context in
            // Lock Screen / Notification Center Banner
            let accent = accentColor(for: context)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: symbol(for: context))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(context.attributes.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        Text(context.state.subtitle)
                            .font(.caption)
                            .foregroundStyle(RegentsExtPalette.muted)
                    }
                    Spacer()
                    Text(context.state.badgeText)
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.18), in: Capsule())
                }

                ProgressView(value: min(max(context.state.progress, 0), 1))
                    .tint(accent)

                HStack {
                    Text(context.state.metricText)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.white.opacity(0.85))
                    Spacer()
                    Text("Regents")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RegentsExtPalette.muted)
                }
            }
            .padding(14)
            .activityBackgroundTint(RegentsExtPalette.carbon)
            .activitySystemActionForegroundColor(accent)
            .widgetURL(URL(string: context.attributes.deepLinkURL))
        } dynamicIsland: { context in
            let accent = accentColor(for: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: symbol(for: context))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(accent)
                        Text(context.attributes.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.badgeText)
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: min(max(context.state.progress, 0), 1))
                            .tint(accent)
                        HStack {
                            Text(context.state.subtitle)
                                .font(.caption2)
                                .foregroundStyle(RegentsExtPalette.muted)
                                .lineLimit(1)
                            Spacer()
                            Text(context.state.metricText)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: symbol(for: context))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                Text(context.state.badgeText)
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
            } minimal: {
                Image(systemName: symbol(for: context))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: context.attributes.deepLinkURL))
            .keylineTint(accent)
        }
    }

    private func symbol(for context: ActivityViewContext<RegentsLiveActivityAttributes>) -> String {
        if context.state.isComplete { return "checkmark.circle.fill" }
        if context.state.isFailed { return "exclamationmark.triangle.fill" }
        switch context.attributes.kind {
        case .modelDownload: return "cpu.fill"
        case .rampSettlement: return "arrow.left.arrow.right.circle.fill"
        case .desktopWork: return "laptopcomputer.and.iphone"
        }
    }

    private func accentColor(for context: ActivityViewContext<RegentsLiveActivityAttributes>) -> Color {
        if context.state.isComplete { return RegentsExtPalette.pineLight }
        if context.state.isFailed { return RegentsExtPalette.crimson }
        switch context.attributes.kind {
        case .modelDownload: return RegentsExtPalette.cerulean
        case .rampSettlement: return RegentsExtPalette.spark
        case .desktopWork: return RegentsExtPalette.pineLight
        }
    }
}

// MARK: - iOS 18 Control Center Controls (Instant Private Chat & Payment Requests)

struct LaunchRegentsChatControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Regents"
    static let description = IntentDescription("Opens a fresh private Regents chat.")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "regentsmobile://chat?new=1")!))
    }
}

struct LaunchRegentsRequestsControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Review Agent Requests"
    static let description = IntentDescription("Opens pending Base USDC payment requests from your agents.")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "regentsmobile://requests")!))
    }
}

struct AskRegentsControl: ControlWidget {
    static let kind = "com.regentslabs.mobile.control.ask"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: LaunchRegentsChatControlIntent()) {
                Label("Ask Regents", systemImage: "bubble.left.and.text.bubble.right.fill")
            }
        }
        .displayName("Ask Regents")
        .description("Jump straight into a private on-device chat.")
    }
}

struct LaunchCloakLockLocalControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock Cloak Desktop"
    static let description = IntentDescription("Opens Regents Work to lock your paired Cloak Desktop to Local only.")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "regentsmobile://work?action=lock-local")!))
    }
}

struct LaunchCloakPauseAppsControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Cloak Incognito"
    static let description = IntentDescription("Opens Regents Work to pause connected coding agents on your paired Cloak Desktop.")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "regentsmobile://work?action=pause-apps")!))
    }
}

struct LockCloakLocalControl: ControlWidget {
    static let kind = "com.regentslabs.mobile.control.cloak-lock-local"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: LaunchCloakLockLocalControlIntent()) {
                Label("Lock Cloak Local", systemImage: "lock.shield.fill")
            }
        }
        .displayName("Lock Cloak Desktop")
        .description("One-way emergency lock switching your paired Cloak Desktop to Local only.")
    }
}

struct PauseCloakAppsControl: ControlWidget {
    static let kind = "com.regentslabs.mobile.control.cloak-pause-apps"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: LaunchCloakPauseAppsControlIntent()) {
                Label("Pause Cloak Apps", systemImage: "pause.circle.fill")
            }
        }
        .displayName("Pause Cloak Incognito")
        .description("Pause connected coding agents on your paired Cloak Desktop.")
    }
}

struct ReviewRequestsControl: ControlWidget {
    static let kind = "com.regentslabs.mobile.control.requests"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: LaunchRegentsRequestsControlIntent()) {
                Label("Agent Requests", systemImage: "bell.badge.fill")
            }
        }
        .displayName("Agent Requests")
        .description("Review pending Base USDC payment requests.")
    }
}
