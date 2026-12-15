import RegentsCore
import SwiftUI

struct RegentsAccountCard: View {
    let summary: RegentsAccountSummary?
    var isLoading = false, compact = false
    var onScanQR: (() -> Void)?, onOpenDetails: (() -> Void)?

    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingDetailSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? RegentSpacing.cardInset : RegentSpacing.md) {
            headerRow
            if let summary {
                if !compact, let shortAddress = summary.shortPrimarySmartAccount, let fullAddress = summary.primarySmartAccount {
                    addressStrip(shortAddress: shortAddress, fullAddress: fullAddress)
                }
                Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline)
                footerStatsRow(summary: summary)
            } else if isLoading {
                HStack(spacing: RegentSpacing.compact) {
                    ProgressView().controlSize(.small).tint(Color.white)
                    Text("Syncing Regents Account…").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted)
                }.padding(.vertical, RegentSpacing.xxs)
            } else {
                Text("Sign in to link your handle, Keyfleet Key, Base Smart Account, and paired Cloak devices.")
                    .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .yukonMineralCard(.indigo, padding: compact ? RegentSpacing.content : RegentSpacing.md)
        .contentShape(RoundedRectangle(cornerRadius: RegentRadius.mineral, style: .continuous))
        .onTapGesture {
            guard summary != nil else { return }
            if let onOpenDetails { onOpenDetails() } else { showingDetailSheet = true }
        }
        .regentFastSheet(isPresented: $showingDetailSheet) { if let summary { RegentsAccountDetailSheet(summary: summary, onScanQR: onScanQR) } }
        .accessibilityElement(children: .contain)
    }

    private var headerRow: some View {
        let avatar = ZStack {
            RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous).fill(Color.yukonMineralFill).frame(width: 40, height: 40)
            RegentEmblem().fill(Color.yukonOnMineral).frame(width: 20, height: 12)
        }.accessibilityHidden(true)

        let identitySingleLine = HStack(spacing: RegentSpacing.cardInset) {
            avatar
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(summary?.formattedHandle ?? "Regents Account").font(.regentDisplay(compact ? 17 : 20, relativeTo: .headline))
                    .foregroundStyle(Color.yukonOnMineral).lineLimit(1).fixedSize()
                if let name = summary?.displayName, !name.isEmpty, name != summary?.formattedHandle {
                    Text(name).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted).lineLimit(1)
                } else if summary == nil {
                    Text("Unified identity across iPhone, Desktop & Web").font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.yukonOnMineralMuted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        let identityFull = HStack(alignment: .top, spacing: RegentSpacing.cardInset) {
            avatar
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(summary?.formattedHandle ?? "Regents Account").font(.regentDisplay(compact ? 17 : 20, relativeTo: .headline))
                    .foregroundStyle(Color.yukonOnMineral).lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                if let name = summary?.displayName, !name.isEmpty, name != summary?.formattedHandle {
                    Text(name).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } else if summary == nil {
                    Text("Unified identity across iPhone, Desktop & Web").font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.yukonOnMineralMuted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: RegentSpacing.cardInset) {
                identitySingleLine
                Spacer(minLength: RegentSpacing.xs)
                if let summary {
                    keyfleetPill(badge: summary.keyfleetKey).fixedSize()
                } else {
                    YukonTelemetryGraphic(motif: .matrixGrid(active: 5, spark: 1), size: CGSize(width: 26, height: 24))
                }
            }
            VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                identityFull
                if let summary {
                    keyfleetPill(badge: summary.keyfleetKey)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func keyfleetPill(badge: KeyfleetKeyBadge?) -> some View {
        let verified = badge?.verified == true
        return HStack(spacing: RegentSpacing.xxs) {
            Circle().fill(verified ? Color.yukonSpark : Color.yukonInactive).frame(width: 5, height: 5)
            Text(verified ? (badge?.label ?? "Keyfleet Key") : "Keyfleet Unlinked").font(.regentMono(11, relativeTo: .caption2)).lineLimit(1)
        }.foregroundStyle(Color.yukonOnMineral).padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xs)
            .background(verified ? Color.yukonMineralSelected : Color.regentTintFill(.yukonOnMineral), in: Capsule())
            .accessibilityLabel(verified ? "Keyfleet Key verified: \(badge?.label ?? "Active")" : "Keyfleet Key not linked")
    }

    private func addressStrip(shortAddress: String, fullAddress: String) -> some View {
        RegentAdaptiveRow(horizontalSpacing: RegentSpacing.compact, verticalSpacing: RegentSpacing.xs) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text("Base Smart Account").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.yukonOnMineralSubtle)
                Text(shortAddress).font(.regentMono(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineral)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
        } trailing: {
            RegentCopyButton(fullAddress, style: .compactPill)
                .environment(\.colorScheme, .dark)
                .accessibilityLabel("Copy Base Smart Account address")
        }
    }

    private func footerStatsRow(summary: RegentsAccountSummary) -> some View {
        let statsLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xs)) : AnyLayout(HStackLayout(spacing: RegentSpacing.md))
        return RegentAdaptiveRow(horizontalSpacing: RegentSpacing.md, verticalSpacing: RegentSpacing.compact) {
            statsLayout {
                statChip(symbol: "wallet.bifold", value: "\(summary.linkedWalletsCount)", label: summary.linkedWalletsCount == 1 ? "Wallet" : "Wallets")
                statChip(symbol: "laptopcomputer.and.iphone", value: "\(summary.pairedDevicesCount)", label: summary.pairedDevicesCount == 1 ? "Device" : "Devices")
            }
        } trailing: {
            if let onScanQR {
                Button(action: onScanQR) {
                    HStack(spacing: RegentSpacing.xs) {
                        Image(systemName: "qrcode.viewfinder").font(.regentIconSmallBold)
                        Text("Scan QR").font(.regentSemiBold(13, relativeTo: .footnote))
                    }.foregroundStyle(YukonTileTone.indigo.bottomColor).padding(.horizontal, RegentSpacing.cardInset).frame(minHeight: 36)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityLabel("Scan QR to sign in or pair device")
            }
        }
    }

    private func statChip(symbol: String, value: String, label: String) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: symbol).font(.regentIconSmallMedium).foregroundStyle(Color.yukonOnMineralMuted)
            Text(value).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(Color.yukonOnMineral).monospacedDigit()
            Text(label).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.yukonOnMineralMuted).lineLimit(1).minimumScaleFactor(0.85)
        }.accessibilityElement(children: .combine)
    }
}

struct RegentsAccountDetailSheet: View {
    let summary: RegentsAccountSummary
    var onScanQR: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(WalletStore.self) private var wallet
    @Environment(AgentsStore.self) private var agentsStore
    @Environment(NavigationRouter.self) private var router

    @State private var upliftOrders: [TechtreeUpliftOrder] = []
    @State private var isLoadingUpliftOrders = false
    @State private var upliftError: String?
    @State private var downloadingOrderId: String?
    @State private var downloadedPackages: [String: TechtreeUpliftDownloadedPackage] = [:]

    private var upliftService: TechtreeUpliftOrders {
        agentsStore.techtreeUpliftOrders(
            session: wallet.session,
            walletController: wallet.walletController,
            allowsLiveActions: router.allowsLiveActions
        )
    }

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Identity") {
                    RegentFactRow("Handle", value: summary.formattedHandle)
                    if let name = summary.displayName, !name.isEmpty { RegentFactRow("Name", value: name) }
                    if let key = summary.keyfleetKey {
                        RegentFactRow("Keyfleet Key", value: key.verified ? "\(key.label) · Verified" : key.label)
                        if let fp = key.shortFingerprint { RegentFactRow("Fingerprint", value: fp, mono: true) }
                    } else { RegentFactRow("Keyfleet Key", value: "Not linked") }
                    RegentFactRow("Directory", value: summary.source == .regentsBridge ? "regents.sh Live" : "Mobile Profile")
                }

                RegentSection("Linked Wallets (\(summary.linkedWalletsCount))") {
                    if summary.linkedWallets.isEmpty {
                        Text("No linked wallets reported yet.").font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(summary.linkedWallets) { w in
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: w.kind.systemSymbol).font(.regentIconMedium).foregroundStyle(w.isPrimary ? chapter.key : Color.regentChrome).frame(width: 28)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    HStack(spacing: RegentSpacing.xs) {
                                        Text(w.label).font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                                        if w.isPrimary { Text("Primary").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess) }
                                    }
                                    Text("\(w.kind.displayLabel) · \(w.shortAddress)").font(.regentMono(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                                }
                            }.padding(.vertical, RegentSpacing.xxs)
                        }
                    }
                }

                RegentSection("Paired Devices (\(summary.pairedDevicesCount))") {
                    if summary.pairedDevices.isEmpty {
                        Text("No paired Mac or web sessions yet.").font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(summary.pairedDevices) { device in
                            HStack(spacing: RegentSpacing.sm) {
                                Image(systemName: device.kind.systemSymbol).font(.regentIconMedium).foregroundStyle(.regentAccent).frame(width: 28)
                                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                    Text(device.name).font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                                    HStack(spacing: RegentSpacing.xs) {
                                        Text(device.kind.displayLabel).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                                        if let seen = device.lastSeenDate {
                                            Text("·").foregroundStyle(Color.regentTextMuted)
                                            Text(seen, style: .relative).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                                        }
                                    }
                                }
                            }.padding(.vertical, RegentSpacing.xxs)
                        }
                    }
                }

                RegentSection {
                    if isLoadingUpliftOrders && upliftOrders.isEmpty {
                        HStack(spacing: RegentSpacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Loading Techtree deliveries…")
                                .font(.regentBody(14, relativeTo: .subheadline))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    } else if upliftOrders.isEmpty {
                        Text(upliftError ?? "No Base x402 or Tempo MPP Skill uplift orders yet.")
                            .font(.regentBody(14, relativeTo: .subheadline))
                            .foregroundStyle(Color.regentTextMuted)
                    } else {
                        ForEach(upliftOrders) { order in
                            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                                HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.xs) {
                                    Text(order.title)
                                        .font(.regentSemiBold(15, relativeTo: .callout))
                                        .foregroundStyle(Color.regentChrome)
                                        .lineLimit(2)
                                    Spacer(minLength: RegentSpacing.xs)
                                    Text(order.paymentRailLabel)
                                        .font(.regentMono(11, relativeTo: .caption2))
                                        .foregroundStyle(chapter.key)
                                }
                                Text(order.statusSummary)
                                    .font(.regentBody(12, relativeTo: .caption))
                                    .foregroundStyle(Color.regentTextMuted)

                                if let saved = downloadedPackages[order.id] {
                                    HStack(spacing: RegentSpacing.sm) {
                                        ShareLink(item: saved.fileURL) {
                                            Label("Save / Share .tar.gz", systemImage: "square.and.arrow.up")
                                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(chapter.key)
                                        Text("SHA-256 \(saved.sha256.prefix(12))…")
                                            .font(.regentMono(11, relativeTo: .caption2))
                                            .foregroundStyle(Color.regentSuccess)
                                    }
                                    .padding(.top, RegentSpacing.xxxs)
                                } else if order.packageReady {
                                    Button {
                                        Task { await downloadUpliftPackage(order) }
                                    } label: {
                                        if downloadingOrderId == order.id {
                                            HStack(spacing: RegentSpacing.xs) {
                                                ProgressView().controlSize(.small)
                                                Text("Verifying & downloading…")
                                                    .font(.regentSemiBold(13, relativeTo: .footnote))
                                            }
                                        } else {
                                            Label("Download .tar.gz", systemImage: "arrow.down.circle")
                                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(chapter.key)
                                    .disabled(downloadingOrderId != nil)
                                    .padding(.top, RegentSpacing.xxxs)
                                }
                            }
                            .padding(.vertical, RegentSpacing.xxs)
                        }
                    }

                    if let upliftError, !upliftOrders.isEmpty {
                        Text(upliftError)
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentError)
                    }
                } header: {
                    HStack {
                        Text("Techtree Uplift Deliveries (\(upliftOrders.count))")
                        Spacer()
                        Button {
                            Task { await loadUpliftOrders() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.regentIconSmallMedium)
                        }
                        .disabled(isLoadingUpliftOrders)
                        .accessibilityLabel("Refresh Techtree uplift deliveries")
                    }
                }

                if let onScanQR {
                    RegentSection {
                        Button { dismiss(); onScanQR() } label: { Label("Sign in on regents.sh or Cloak Desktop", systemImage: "qrcode.viewfinder") }
                            .buttonStyle(RegentPrimaryButtonStyle()).listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
                    }
                }
            }
            .regentGroupedList(.plain).navigationTitle("Regents Account").navigationBarTitleDisplayMode(.inline)
            .task { await loadUpliftOrders() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .accountCard) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }.regentSheet(detents: [.medium, .large])
    }

    private func loadUpliftOrders() async {
        guard wallet.isExternalNetworkAllowed, router.allowsLiveActions else { return }
        isLoadingUpliftOrders = true
        upliftError = nil
        defer { isLoadingUpliftOrders = false }
        do {
            upliftOrders = try await upliftService.list()
        } catch {
            upliftError = error.localizedDescription
        }
    }

    private func downloadUpliftPackage(_ order: TechtreeUpliftOrder) async {
        downloadingOrderId = order.id
        upliftError = nil
        defer { downloadingOrderId = nil }
        do {
            let saved = try await upliftService.downloadPackage(
                orderId: order.id,
                expectedSha256: order.packageSha256,
                preferredFilename: order.packageFilename
            )
            downloadedPackages[order.id] = saved
        } catch {
            upliftError = error.localizedDescription
        }
    }
}
