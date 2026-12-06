#if DEBUG
import RegentsCore
import SwiftUI

/// Simulator QA showcase rendering the Build 16 WidgetKit cards (visible & Privacy Shield masked),
/// Dynamic Island / Lock Screen Live Activity banners, and Share Extension handoff card.
struct ExtensionsShowcaseSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    private var shieldedSnapshot: RegentsWidgetSnapshot {
        var copy = RegentsWidgetSnapshot.placeholder
        copy.hideBalances = true
        copy.waitingPaymentRequestCount = 0
        return copy
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.section) {
                    sectionHeader("Home Screen Widgets")

                    HStack(spacing: RegentSpacing.sm) {
                        smallWidgetCard(snapshot: .placeholder)
                        smallWidgetCard(snapshot: shieldedSnapshot)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)

                    mediumWidgetCard(snapshot: .placeholder)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)

                    sectionHeader("Dynamic Island & Lock Screen Live Activities")

                    liveActivityCard(
                        symbol: "cpu.fill",
                        title: "Inkling 2 Mini",
                        subtitle: "Downloading weights privately",
                        progress: 0.44,
                        metric: "4.20 GB / 9.45 GB",
                        badge: "44%",
                        accent: RegentChapter.lilac.key
                    )

                    liveActivityCard(
                        symbol: "arrow.left.arrow.right.circle.fill",
                        title: "Add Money · Base",
                        subtitle: "Coinbase purchase settling",
                        progress: 0.78,
                        metric: "$250.00 USDC",
                        badge: "Settling",
                        accent: RegentChapter.lime.key
                    )

                    sectionHeader("Share Extension · Private On-Device Handoff")

                    shareCardPreview
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.vertical, RegentSpacing.sm)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Build 16 Extensions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .regentSheet()
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .regentEyebrowStyle(13)
    }

    private func smallWidgetCard(snapshot: RegentsWidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xxs) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.regentIconMicroBold)
                    .foregroundStyle(RegentChapter.lime.key)
                Text("BASE WALLET")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .lineLimit(1)
                Spacer()
                if snapshot.hideBalances {
                    Image(systemName: "eye.slash")
                        .font(.regentIconMicro)
                        .foregroundStyle(Color.regentTextMuted)
                }
            }
            Spacer(minLength: RegentSpacing.xxs)
            Text(snapshot.displayBalanceText)
                .font(.regentNumeral(28, relativeTo: .title2))
                .foregroundStyle(RegentChapter.lime.key)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("Smart Account · USDC")
                .font(.regentBody(11, relativeTo: .caption2))
                .foregroundStyle(Color.regentTextMuted)
                .lineLimit(1)
            Spacer(minLength: RegentSpacing.xxs)
            if snapshot.waitingPaymentRequestCount > 0 {
                HStack(spacing: RegentSpacing.xxs) {
                    Image(systemName: "bell.badge.fill")
                        .font(.regentIconMicro)
                    Text("\(snapshot.waitingPaymentRequestCount) pending")
                        .font(.regentSemiBold(11, relativeTo: .caption2))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(RegentChapter.coral.key)
                .padding(.horizontal, RegentSpacing.xs)
                .padding(.vertical, RegentSpacing.xxxs)
                .background(Color.regentTintFill(RegentChapter.coral.key), in: Capsule())
            } else {
                HStack(spacing: RegentSpacing.xxs) {
                    Circle()
                        .fill(Color.regentSuccess)
                        .frame(width: 6, height: 6)
                    Text(snapshot.inklingStatusLabel)
                        .font(.regentMedium(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 148, alignment: .leading)
        .regentCard(padding: RegentSpacing.cardInset)
    }

    private func mediumWidgetCard(snapshot: RegentsWidgetSnapshot) -> some View {
        HStack(spacing: RegentSpacing.sm) {
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                HStack(spacing: RegentSpacing.xxs) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.regentIconSmallBold)
                        .foregroundStyle(RegentChapter.lime.key)
                    Text("BASE SMART ACCOUNT")
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                }
                Text(snapshot.displayBalanceText)
                    .font(.regentNumeral(32, relativeTo: .title))
                    .foregroundStyle(RegentChapter.lime.key)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let totalLine = snapshot.displayTotalLine {
                    Text(totalLine)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: RegentSpacing.xxs)
                HStack(spacing: RegentSpacing.xxs) {
                    Circle()
                        .fill(Color.regentSuccess)
                        .frame(width: 6, height: 6)
                    Text(snapshot.inklingStatusLabel)
                        .font(.regentSemiBold(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentChrome)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    HStack(spacing: RegentSpacing.xxs) {
                        Image(systemName: "bell.badge")
                            .font(.regentIconMicroBold)
                            .foregroundStyle(RegentChapter.coral.key)
                        Text("Requests")
                            .font(.regentSemiBold(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentChrome)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Text(snapshot.latestRequestSummary ?? "All caught up")
                        .font(.regentBody(11, relativeTo: .caption2))
                        .foregroundStyle(RegentChapter.coral.key)
                        .lineLimit(2)
                }
                .padding(RegentSpacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.regentBg, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                HStack(spacing: RegentSpacing.xxs) {
                    Image(systemName: "sparkles")
                        .font(.regentIconMicroBold)
                    Text("Ask Inkling")
                        .font(.regentSemiBold(11, relativeTo: .caption2))
                }
                .foregroundStyle(Color.regentOnChrome)
                .frame(maxWidth: .infinity)
                .padding(.vertical, RegentSpacing.xs)
                .background(RegentChapter.lilac.key, in: Capsule())
            }
            .frame(width: 128)
        }
        .frame(minHeight: 148)
        .regentCard(padding: RegentSpacing.cardInset)
    }

    private func liveActivityCard(
        symbol: String,
        title: String,
        subtitle: String,
        progress: Double,
        metric: String,
        badge: String,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: symbol)
                    .font(.regentIconMedium)
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(title)
                        .font(.regentSemiBold(14, relativeTo: .subheadline))
                        .foregroundStyle(Color.regentChrome)
                    Text(subtitle)
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                }
                Spacer()
                Text(badge)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(accent)
                    .padding(.horizontal, RegentSpacing.xs)
                    .padding(.vertical, RegentSpacing.xxxs)
                    .background(Color.regentTintFill(accent), in: Capsule())
            }
            ProgressView(value: progress)
                .tint(accent)
            HStack {
                Text(metric)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentChrome)
                Spacer()
                Text("Regents")
                    .font(.regentSemiBold(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
            }
        }
        .regentCard(padding: RegentSpacing.cardInset)
    }

    private var shareCardPreview: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(spacing: RegentSpacing.xxs) {
                Image(systemName: "lock.shield.fill")
                    .font(.regentIconMicroBold)
                Text("Private · On-Device Inkling")
                    .font(.regentSemiBold(11, relativeTo: .caption2))
            }
            .foregroundStyle(Color.regentSuccess)
            .padding(.horizontal, RegentSpacing.compact)
            .padding(.vertical, RegentSpacing.xxs)
            .background(Color.regentTintFill(Color.regentSuccess), in: Capsule())

            VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                Label("quarterly-treasury-memo.pdf", systemImage: "doc.text")
                    .font(.regentSemiBold(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentChrome)
                Label("https://regents.sh/docs/agent-wallets", systemImage: "link")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(chapter.key)
                    .lineLimit(1)
            }

            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: "arrow.up.forward.app.fill")
                    .font(.regentIconMedium)
                Text("Open in Regents")
                    .font(.regentSemiBold(14, relativeTo: .callout))
            }
            .foregroundStyle(Color.regentOnChrome)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.regentChrome, in: Capsule())
        }
        .regentCard(padding: RegentSpacing.cardInset)
    }
}
#endif
