import RegentsCore
import SwiftUI
import UIKit

// MARK: - Apple-Wallet-Style Regents Account Identity Card

/// Unified Regents Account identity pass for Settings and Wallet headers.
/// Displays handle, Keyfleet Key verification pill, primary Base Smart Account,
/// linked wallets count, and paired devices count with full AX3 and Reduce Motion support.
struct RegentsAccountCard: View {
    let summary: RegentsAccountSummary?
    var isLoading: Bool = false
    var compact: Bool = false
    var onScanQR: (() -> Void)? = nil
    var onOpenDetails: (() -> Void)? = nil

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copiedAddress = false
    @State private var copyTick = 0
    @State private var showingDetailSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? RegentSpacing.cardInset : RegentSpacing.md) {
            headerRow

            if let summary {
                if !compact, let shortAddress = summary.shortPrimarySmartAccount, let fullAddress = summary.primarySmartAccount {
                    addressStrip(shortAddress: shortAddress, fullAddress: fullAddress)
                }

                RegentDivider(tone: .border)

                footerStatsRow(summary: summary)
            } else if isLoading {
                loadingRow
            } else {
                signedOutHint
            }
        }
        .regentCard(padding: compact ? RegentSpacing.content : RegentSpacing.md)
        .background {
            RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.regentTintFill(chapter.glow), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
        .onTapGesture {
            guard summary != nil else { return }
            if let onOpenDetails {
                onOpenDetails()
            } else {
                showingDetailSheet = true
            }
        }
        .sensoryFeedback(.selection, trigger: copyTick)
        .sheet(isPresented: $showingDetailSheet) {
            if let summary {
                RegentsAccountDetailSheet(summary: summary, onScanQR: onScanQR)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var headerRow: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.compact))
            : AnyLayout(HStackLayout(alignment: .top, spacing: RegentSpacing.cardInset))

        layout {
            HStack(spacing: RegentSpacing.cardInset) {
                emblemBadge
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(summary?.formattedHandle ?? "Regents Account")
                        .font(.regentDisplay(compact ? 17 : 20, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let name = summary?.displayName, !name.isEmpty, name != summary?.formattedHandle {
                        Text(name)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                            .lineLimit(1)
                    } else if summary == nil {
                        Text("Unified identity across iPhone, Mac & Web")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let summary {
                keyfleetPill(badge: summary.keyfleetKey)
            }
        }
    }

    private var emblemBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                .fill(Color.regentTintFill(chapter.key))
                .frame(width: 40, height: 40)
            RegentEmblem()
                .fill(chapter.key)
                .frame(width: 20, height: 12)
        }
        .accessibilityHidden(true)
    }

    private func keyfleetPill(badge: KeyfleetKeyBadge?) -> some View {
        let verified = badge?.verified == true
        let tone: Color = verified ? Color.regentSuccess : Color.regentTextMuted
        return HStack(spacing: RegentSpacing.xxs) {
            Image(systemName: verified ? "key.fill" : "key")
                .font(.regentIconMicroBold)
            Text(verified ? (badge?.label ?? "Keyfleet Key") : "Keyfleet Unlinked")
                .font(.regentMono(11, relativeTo: .caption2))
                .lineLimit(1)
        }
        .foregroundStyle(tone)
        .padding(.horizontal, RegentSpacing.sm)
        .padding(.vertical, RegentSpacing.xs)
        .background(Color.regentTintFill(tone), in: Capsule())
        .accessibilityLabel(verified ? "Keyfleet Key verified: \(badge?.label ?? "Active")" : "Keyfleet Key not linked")
    }

    private func addressStrip(shortAddress: String, fullAddress: String) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.compact))

        return layout {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text("Base Smart Account")
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                Text(shortAddress)
                    .font(.regentMono(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentProse)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            if !stacked {
                Spacer(minLength: RegentSpacing.compact)
            }
            Button {
                UIPasteboard.general.string = fullAddress
                copiedAddress = true
                copyTick += 1
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.8))
                    copiedAddress = false
                }
            } label: {
                HStack(spacing: RegentSpacing.xxs) {
                    Image(systemName: copiedAddress ? "checkmark" : "doc.on.doc")
                        .font(.regentIconSmallMedium)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    Text(copiedAddress ? "Copied" : "Copy")
                        .font(.regentMedium(12, relativeTo: .caption))
                }
                .foregroundStyle(copiedAddress ? Color.regentSuccess : Color.regentChrome)
                .padding(.horizontal, RegentSpacing.sm)
                .frame(minHeight: 36)
                .background(Color.regentTrack, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .accessibilityLabel(copiedAddress ? "Address copied" : "Copy Base Smart Account address")
        }
    }

    @ViewBuilder
    private func footerStatsRow(summary: RegentsAccountSummary) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.compact))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.md))
        let statsLayout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.md))

        layout {
            statsLayout {
                statChip(
                    symbol: "wallet.bifold",
                    value: "\(summary.linkedWalletsCount)",
                    label: summary.linkedWalletsCount == 1 ? "Wallet" : "Wallets"
                )
                statChip(
                    symbol: "laptopcomputer.and.iphone",
                    value: "\(summary.pairedDevicesCount)",
                    label: summary.pairedDevicesCount == 1 ? "Device" : "Devices"
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let onScanQR {
                Button(action: onScanQR) {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.regentIconSmallBold)
                        Text("Scan QR")
                            .font(.regentSemiBold(13, relativeTo: .footnote))
                    }
                    .foregroundStyle(Color.regentOnChrome)
                    .padding(.horizontal, RegentSpacing.cardInset)
                    .frame(minHeight: 36)
                    .background(Color.regentChrome, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .accessibilityLabel("Scan QR to sign in or pair device")
            }
        }
    }

    private func statChip(symbol: String, value: String, label: String) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: symbol)
                .font(.regentIconSmallMedium)
                .foregroundStyle(.regentAccent)
            Text(value)
                .font(.regentSemiBold(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentChrome)
                .monospacedDigit()
            Text(label)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
        }
        .accessibilityElement(children: .combine)
    }

    private var loadingRow: some View {
        HStack(spacing: RegentSpacing.compact) {
            ProgressView()
                .controlSize(.small)
                .regentAccentTint()
            Text("Syncing Regents Account…")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
        }
        .padding(.vertical, RegentSpacing.xxs)
    }

    private var signedOutHint: some View {
        Text("Sign in to link your handle, Keyfleet Key, Base Smart Account, and paired Cloak devices.")
            .font(.regentBody(13, relativeTo: .footnote))
            .foregroundStyle(Color.regentTextMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Expanded Account Details Sheet

struct RegentsAccountDetailSheet: View {
    let summary: RegentsAccountSummary
    var onScanQR: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Identity") {
                    RegentFactRow("Handle", value: summary.formattedHandle)
                    if let name = summary.displayName, !name.isEmpty {
                        RegentFactRow("Name", value: name)
                    }
                    if let key = summary.keyfleetKey {
                        RegentFactRow(
                            "Keyfleet Key",
                            value: key.verified ? "\(key.label) · Verified" : key.label
                        )
                        if let fp = key.shortFingerprint {
                            RegentFactRow("Fingerprint", value: fp, mono: true)
                        }
                    } else {
                        RegentFactRow("Keyfleet Key", value: "Not linked")
                    }
                    RegentFactRow(
                        "Directory",
                        value: summary.source == .regentsBridge ? "regents.sh Live" : "Mobile Profile"
                    )
                }

                RegentSection("Linked Wallets (\(summary.linkedWalletsCount))") {
                    if summary.linkedWallets.isEmpty {
                        Text("No linked wallets reported yet.")
                            .font(.regentBody(14, relativeTo: .subheadline))
                            .foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(summary.linkedWallets) { wallet in
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: wallet.kind.systemSymbol)
                                    .font(.regentIconMedium)
                                    .foregroundStyle(wallet.isPrimary ? chapter.key : Color.regentChrome)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    HStack(spacing: RegentSpacing.xs) {
                                        Text(wallet.label)
                                            .font(.regentSemiBold(15, relativeTo: .callout))
                                            .foregroundStyle(Color.regentChrome)
                                        if wallet.isPrimary {
                                            Text("Primary")
                                                .font(.regentMono(11, relativeTo: .caption2))
                                                .foregroundStyle(Color.regentSuccess)
                                        }
                                    }
                                    Text("\(wallet.kind.displayLabel) · \(wallet.shortAddress)")
                                        .font(.regentMono(12, relativeTo: .caption))
                                        .foregroundStyle(Color.regentTextMuted)
                                }
                            }
                            .padding(.vertical, RegentSpacing.xxs)
                        }
                    }
                }

                RegentSection("Paired Devices (\(summary.pairedDevicesCount))") {
                    if summary.pairedDevices.isEmpty {
                        Text("No paired Mac or web sessions yet.")
                            .font(.regentBody(14, relativeTo: .subheadline))
                            .foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(summary.pairedDevices) { device in
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: device.kind.systemSymbol)
                                    .font(.regentIconMedium)
                                    .foregroundStyle(.regentAccent)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(device.name)
                                        .font(.regentSemiBold(15, relativeTo: .callout))
                                        .foregroundStyle(Color.regentChrome)
                                    HStack(spacing: RegentSpacing.xs) {
                                        Text(device.kind.displayLabel)
                                            .font(.regentBody(12, relativeTo: .caption))
                                            .foregroundStyle(Color.regentTextMuted)
                                        if let seen = device.lastSeenDate {
                                            Text("·")
                                                .foregroundStyle(Color.regentTextMuted)
                                            Text(seen, style: .relative)
                                                .font(.regentMono(11, relativeTo: .caption2))
                                                .foregroundStyle(Color.regentTextMuted)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, RegentSpacing.xxs)
                        }
                    }
                }

                if let onScanQR {
                    RegentSection {
                        Button {
                            dismiss()
                            onScanQR()
                        } label: {
                            Label("Sign in on regents.sh or Cloak Mac", systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                        .listRowInsets(RegentListInsets.buttonRow)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Regents Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
    }
}
