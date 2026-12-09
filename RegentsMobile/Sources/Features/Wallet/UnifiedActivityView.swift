import RegentsCore
import SwiftUI
import UniformTypeIdentifiers

struct RegentActivityCSVDocument: Transferable {
    let items: [UnifiedActivityItem]
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data(UnifiedActivityExporter.exportCSV($0.items).utf8) }
            .suggestedFileName("regents-activity.csv")
    }
}

struct RegentActivityJSONDocument: Transferable {
    let items: [UnifiedActivityItem]
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { Data(((try? UnifiedActivityExporter.exportJSON($0.items)) ?? "{\"items\":[]}").utf8) }
            .suggestedFileName("regents-activity.json")
    }
}

struct UnifiedActivityView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, onramp, paymentRequest, refill, offramp
        var id: String { rawValue }
        var label: String {
            switch self { case .all: "All"; case .onramp: "Deposits"; case .paymentRequest: "Agents"; case .refill: "Refills"; case .offramp: "Cash Outs" }
        }
        func matches(_ item: UnifiedActivityItem) -> Bool {
            switch self { case .all: true; case .onramp: item.kind == .onramp; case .paymentRequest: item.kind == .paymentRequest; case .refill: item.kind == .refill; case .offramp: item.kind == .offramp }
        }
    }

    let items: [UnifiedActivityItem]
    var isLoading = false, hideBalances = false, hasMore = false
    var onRefresh: (() async -> Void)?, onLoadMore: (() async -> Void)?

    @Environment(\.openURL) private var openURL
    @State private var selectedFilter: Filter = .all
    @State private var selectedItem: UnifiedActivityItem?
    private var filteredItems: [UnifiedActivityItem] { items.filter { selectedFilter.matches($0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.md) {
                ScrollView(.horizontal, showsIndicators: false) {
                    RegentPillPicker(Filter.allCases, selection: $selectedFilter, equalWidth: false) { $0.label }
                        .padding(.trailing, RegentSpacing.lg)
                }
                .mask(
                    LinearGradient(
                        stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.90), .init(color: .clear, location: 1)],
                        startPoint: .leading, endPoint: .trailing
                    )
                )
                if isLoading && items.isEmpty {
                    HStack(spacing: RegentSpacing.sm) {
                        ProgressView().regentAccentTint()
                        Text("Loading Base & agent activity…").font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted)
                    }.frame(maxWidth: .infinity, alignment: .leading).regentCard(padding: RegentSpacing.md)
                } else if filteredItems.isEmpty {
                    RegentEmptyState(
                        title: selectedFilter == .all ? "No activity yet" : "No \(selectedFilter.label.lowercased()) yet",
                        detail: "Coinbase deposits, agent approvals, and Venice, Boundless, and Cloak refills appear here in one ledger.",
                        actionTitle: selectedFilter == .all ? "Refresh" : "Show All"
                    ) { if selectedFilter != .all { selectedFilter = .all } else if let onRefresh { Task { await onRefresh() } } }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { RegentDivider(tone: .border) }
                            UnifiedActivityRow(item: item, hideBalances: hideBalances, onOpenDetail: { selectedItem = item }, onOpenBaseScan: { openURL($0) }).equatable()
                        }
                    }.regentCard(padding: RegentSpacing.cardInset)
                    if hasMore, let onLoadMore { Button("Load Older Activity") { Task { await onLoadMore() } }.buttonStyle(RegentSecondaryButtonStyle()) }
                }
            }.padding(.horizontal, RegentSpacing.md).padding(.top, RegentSpacing.xs).padding(.bottom, RegentSpacing.bottomClearance)
        }
        .regentBackdrop(.plain).regentFastNavigation().refreshable { if let onRefresh { await onRefresh() } }
        .navigationTitle("Activity").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: RegentActivityCSVDocument(items: filteredItems), preview: SharePreview("regents-activity.csv", image: Image(systemName: "tablecells"))) {
                        Label("Export CSV (Spreadsheet Safe)", systemImage: "tablecells")
                    }
                    ShareLink(item: RegentActivityJSONDocument(items: filteredItems), preview: SharePreview("regents-activity.json", image: Image(systemName: "curlybraces"))) {
                        Label("Export JSON Ledger", systemImage: "curlybraces")
                    }
                } label: { Image(systemName: "square.and.arrow.up") }
                .disabled(filteredItems.isEmpty).accessibilityLabel("Export activity as CSV or JSON")
            }
        }
        .regentFastSheet(item: $selectedItem) { UnifiedActivityDetailSheet(item: $0, hideBalances: hideBalances) }
    }
}

private struct UnifiedActivityRow: View, Equatable {
    let item: UnifiedActivityItem, hideBalances: Bool, onOpenDetail: () -> Void, onOpenBaseScan: (URL) -> Void
    nonisolated static func == (lhs: UnifiedActivityRow, rhs: UnifiedActivityRow) -> Bool { lhs.item == rhs.item && lhs.hideBalances == rhs.hideBalances }

    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    private var statusColor: Color { switch item.status { case .complete: .regentSuccess; case .pending: .regentWarning; case .failed, .declined, .expired: .regentError } }
    private var accentTone: Color { item.status == .complete ? (item.direction == .in ? .regentSuccess : chapter.key) : statusColor }
    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    private var metaLine: String {
        var parts = [item.kind.label]
        if let s = item.subtitle.map(Self.singleLine), !s.isEmpty { parts.append(s) }
        else if let c = item.counterparty.map(Self.singleLine), !c.isEmpty { parts.append(c) }
        if let d = item.parsedDate { parts.append(d.formatted(.dateTime.month(.abbreviated).day().hour().minute())) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Button(action: onOpenDetail) {
                RegentAdaptiveRow(horizontalSpacing: RegentSpacing.cardInset, verticalSpacing: RegentSpacing.compact) {
                    HStack(spacing: RegentSpacing.sm) {
                        Image(systemName: item.kind.systemSymbol).font(.regentIconMedium).foregroundStyle(accentTone)
                            .frame(width: 36, height: 36).background(Color.regentTintFill(accentTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text(item.title).font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            Text(metaLine).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } trailing: {
                    VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: RegentSpacing.xxxs) {
                        Text(hideBalances ? "••••" : item.formattedSignedAmount).font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(item.direction == .in && item.status == .complete ? Color.regentSuccess : Color.regentChrome).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Text(item.status.label).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(statusColor)
                    }
                }.padding(.vertical, RegentSpacing.sm).contentShape(Rectangle())
            }.buttonStyle(RegentPressScaleButtonStyle())

            if let url = item.baseScanURL {
                Button { onOpenBaseScan(url) } label: {
                    HStack(spacing: RegentSpacing.xxs) { Image(systemName: "arrow.up.right.square").font(.regentIconMicroBold); Text("BaseScan Receipt").font(.regentMono(11, relativeTo: .caption2)) }
                        .foregroundStyle(.regentAccent).padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xxs)
                        .background(Color.regentTintFill(chapter.key), in: Capsule()).frame(minHeight: 36, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(RegentPressScaleButtonStyle()).padding(.bottom, RegentSpacing.xxs).accessibilityLabel("Open BaseScan transaction receipt for \(item.title)")
            }
        }
    }
}

private struct UnifiedActivityDetailSheet: View {
    let item: UnifiedActivityItem; let hideBalances: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                RegentSection("Receipt") {
                    RegentFactRow("Title", value: item.title)
                    RegentFactRow("Category", value: item.kind.label)
                    RegentFactRow("Amount", value: hideBalances ? "•••• USDC" : "\(item.formattedSignedAmount) USDC", mono: true)
                    RegentFactRow("Status", value: item.status.label)
                    if let s = item.subtitle, !s.isEmpty { RegentFactRow("Details", value: s) }
                    if let c = item.counterparty, !c.isEmpty { RegentFactRow("Counterparty", value: c, mono: true) }
                    if let d = item.parsedDate { RegentFactRow("Timestamp", value: d.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().second())) }
                    if let h = item.txHash, !h.isEmpty { RegentFactRow("Transaction", value: h, mono: true) }
                }
                if let url = item.baseScanURL {
                    RegentSection {
                        Button { openURL(url) } label: { Label("View on BaseScan", systemImage: "arrow.up.right.square") }
                            .buttonStyle(RegentPrimaryButtonStyle()).listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
                    }
                }
            }
            .regentGroupedList(.plain).navigationTitle("Activity Receipt").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .activity) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }.regentSheet(detents: [.medium, .large])
    }
}
