import RegentsCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Transferable CSV & JSON Documents for Native ShareLink

struct RegentActivityCSVDocument: Transferable {
    let csvText: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { doc in
            Data(doc.csvText.utf8)
        }
        .suggestedFileName("regents-activity.csv")
    }
}

struct RegentActivityJSONDocument: Transferable {
    let jsonText: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { doc in
            Data(doc.jsonText.utf8)
        }
        .suggestedFileName("regents-activity.json")
    }
}

// MARK: - Unified Activity Feed (Deposits, Agent Approvals, Venice/Boundless & Cloak Refills)

struct UnifiedActivityView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all
        case onramp
        case paymentRequest
        case refill
        case offramp

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: "All"
            case .onramp: "Deposits"
            case .paymentRequest: "Agents"
            case .refill: "Refills"
            case .offramp: "Cash Outs"
            }
        }

        func matches(_ item: UnifiedActivityItem) -> Bool {
            switch self {
            case .all: true
            case .onramp: item.kind == .onramp
            case .paymentRequest: item.kind == .paymentRequest
            case .refill: item.kind == .refill
            case .offramp: item.kind == .offramp
            }
        }
    }

    let items: [UnifiedActivityItem]
    var isLoading: Bool = false
    var hideBalances: Bool = false
    var hasMore: Bool = false
    var onRefresh: (() async -> Void)? = nil
    var onLoadMore: (() async -> Void)? = nil

    @Environment(\.regentChapter) private var chapter
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var selectedFilter: Filter = .all
    @State private var filterTick = 0
    @State private var selectedItem: UnifiedActivityItem?
    @Namespace private var filterIndicator

    private var filteredItems: [UnifiedActivityItem] {
        items.filter { selectedFilter.matches($0) }
    }

    private var csvDocument: RegentActivityCSVDocument {
        RegentActivityCSVDocument(csvText: UnifiedActivityExporter.exportCSV(filteredItems))
    }

    private var jsonDocument: RegentActivityJSONDocument {
        let json = (try? UnifiedActivityExporter.exportJSON(filteredItems)) ?? "{\"items\":[]}"
        return RegentActivityJSONDocument(jsonText: json)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.md) {
                filterBar

                if isLoading && items.isEmpty {
                    loadingState
                } else if filteredItems.isEmpty {
                    emptyState
                } else {
                    activityList
                    if hasMore, let onLoadMore {
                        Button("Load Older Activity") {
                            Task { await onLoadMore() }
                        }
                        .buttonStyle(RegentSecondaryButtonStyle())
                    }
                }
            }
            .padding(.horizontal, RegentSpacing.md)
            .padding(.top, RegentSpacing.xs)
            .padding(.bottom, RegentSpacing.bottomClearance)
        }
        .regentBackdrop(.plain)
        .refreshable {
            if let onRefresh {
                await onRefresh()
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(
                        item: csvDocument,
                        preview: SharePreview("regents-activity.csv", image: Image(systemName: "tablecells"))
                    ) {
                        Label("Export CSV (Spreadsheet Safe)", systemImage: "tablecells")
                    }

                    ShareLink(
                        item: jsonDocument,
                        preview: SharePreview("regents-activity.json", image: Image(systemName: "curlybraces"))
                    ) {
                        Label("Export JSON Ledger", systemImage: "curlybraces")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(filteredItems.isEmpty)
                .accessibilityLabel("Export activity as CSV or JSON")
            }
        }
        .sensoryFeedback(.selection, trigger: filterTick)
        .sheet(item: $selectedItem) { item in
            UnifiedActivityDetailSheet(item: item, hideBalances: hideBalances)
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.compact) {
                ForEach(Filter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    Button {
                        withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) {
                            selectedFilter = filter
                        }
                        filterTick += 1
                    } label: {
                        Text(filter.label)
                            .font(.regentMedium(13, relativeTo: .footnote))
                            .foregroundStyle(isSelected ? Color.regentOnChrome : Color.regentChrome)
                            .padding(.horizontal, RegentSpacing.content)
                            .frame(minHeight: 36)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(chapter.key)
                                        .matchedGeometryEffect(id: "activity-filter", in: filterIndicator)
                                } else {
                                    Capsule()
                                        .fill(Color.regentSurface)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var activityList: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    RegentDivider(tone: .border)
                }
                UnifiedActivityRow(
                    item: item,
                    hideBalances: hideBalances,
                    onOpenDetail: { selectedItem = item },
                    onOpenBaseScan: { url in openURL(url) }
                )
            }
        }
        .regentCard(padding: RegentSpacing.cardInset)
    }

    private var loadingState: some View {
        HStack(spacing: RegentSpacing.sm) {
            ProgressView()
                .regentAccentTint()
            Text("Loading Base & agent activity…")
                .font(.regentBody(14, relativeTo: .subheadline))
                .foregroundStyle(Color.regentTextMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.md)
    }

    private var emptyState: some View {
        RegentEmptyState(
            title: selectedFilter == .all ? "No activity yet" : "No \(selectedFilter.label.lowercased()) yet",
            detail: "Coinbase deposits, agent approvals, and Venice, Boundless, and Cloak refills appear here in one ledger.",
            actionTitle: selectedFilter == .all ? "Refresh" : "Show All"
        ) {
            if selectedFilter != .all {
                selectedFilter = .all
            } else if let onRefresh {
                Task { await onRefresh() }
            }
        }
    }
}

// MARK: - Activity Row (1-Tap BaseScan Receipt + AX3 Adaptive Layout)

private struct UnifiedActivityRow: View {
    let item: UnifiedActivityItem
    let hideBalances: Bool
    let onOpenDetail: () -> Void
    let onOpenBaseScan: (URL) -> Void

    @Environment(\.regentChapter) private var chapter
    @Environment(\.dynamicTypeSize) private var typeSize

    private var accentTone: Color {
        switch item.status {
        case .failed, .declined, .expired: Color.regentError
        case .pending: Color.regentWarning
        case .complete: item.direction == .in ? Color.regentSuccess : chapter.key
        }
    }

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.compact))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.cardInset))

        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Button(action: onOpenDetail) {
                layout {
                    HStack(spacing: RegentSpacing.sm) {
                        Image(systemName: item.kind.systemSymbol)
                            .font(.regentIconMedium)
                            .foregroundStyle(accentTone)
                            .frame(width: 36, height: 36)
                            .background(Color.regentTintFill(accentTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                        VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                            Text(item.title)
                                .font(.regentSemiBold(15, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(metaLine)
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: stacked ? .leading : .trailing, spacing: RegentSpacing.xxxs) {
                        Text(hideBalances ? "••••" : item.formattedSignedAmount)
                            .font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(item.direction == .in && item.status == .complete ? Color.regentSuccess : Color.regentChrome)
                            .monospacedDigit()
                        Text(item.status.label)
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(statusColor)
                    }
                }
                .padding(.vertical, RegentSpacing.sm)
                .contentShape(Rectangle())
            }
            .buttonStyle(RegentPressScaleButtonStyle())

            if let url = item.baseScanURL {
                Button {
                    onOpenBaseScan(url)
                } label: {
                    HStack(spacing: RegentSpacing.xxs) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.regentIconMicroBold)
                        Text("BaseScan Receipt")
                            .font(.regentMono(11, relativeTo: .caption2))
                    }
                    .foregroundStyle(.regentAccent)
                    .padding(.horizontal, RegentSpacing.sm)
                    .padding(.vertical, RegentSpacing.xxs)
                    .background(Color.regentTintFill(chapter.key), in: Capsule())
                    .frame(minHeight: 36, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .padding(.bottom, RegentSpacing.xxs)
                .accessibilityLabel("Open BaseScan transaction receipt for \(item.title)")
            }
        }
    }

    private var statusColor: Color {
        switch item.status {
        case .complete: Color.regentSuccess
        case .pending: Color.regentWarning
        case .failed, .declined, .expired: Color.regentError
        }
    }

    private var metaLine: String {
        var parts: [String] = [item.kind.label]
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        } else if let counterparty = item.counterparty, !counterparty.isEmpty {
            parts.append(counterparty)
        }
        if let date = item.parsedDate {
            parts.append(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Activity Receipt Detail Sheet

private struct UnifiedActivityDetailSheet: View {
    let item: UnifiedActivityItem
    let hideBalances: Bool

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
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        RegentFactRow("Details", value: subtitle)
                    }
                    if let counterparty = item.counterparty, !counterparty.isEmpty {
                        RegentFactRow("Counterparty", value: counterparty, mono: true)
                    }
                    if let date = item.parsedDate {
                        RegentFactRow("Timestamp", value: date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().second()))
                    }
                    if let hash = item.txHash, !hash.isEmpty {
                        RegentFactRow("Transaction", value: hash, mono: true)
                    }
                }

                if let url = item.baseScanURL {
                    RegentSection {
                        Button {
                            openURL(url)
                        } label: {
                            Label("View on BaseScan", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                        .listRowInsets(RegentListInsets.buttonRow)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Activity Receipt")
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
