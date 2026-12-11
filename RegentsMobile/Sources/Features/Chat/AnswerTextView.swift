import RegentsCore
import SwiftUI
import UIKit

struct AnswerTextView: View, Equatable {
    let text: String
    var isStreaming: Bool = false
    @Environment(\.regentChapter) private var chapter
    nonisolated static func == (lhs: AnswerTextView, rhs: AnswerTextView) -> Bool { lhs.text == rhs.text && lhs.isStreaming == rhs.isStreaming }

    private struct CacheKey: Hashable { let text: String; let chapter: RegentChapter }
    @MainActor private static var segmentCache: [CacheKey: [RenderedSegment]] = [:]
    @MainActor private static var cacheOrder: [CacheKey] = []
    private static let cacheLimit = 96
    private static let markdownOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible
    )

    @MainActor
    private static func segments(for text: String, chapter: RegentChapter, isStreaming: Bool) -> [RenderedSegment] {
        if isStreaming {
            let blocks = Markdown.blocks(text).map { $0.map(Self.spans) }
            return Self.buildSegments(blocks, headingColor: chapter.key)
        }
        let key = CacheKey(text: text, chapter: chapter)
        if let hit = segmentCache[key] { return hit }
        let blocks = Markdown.cachedBlocks(for: text).map { $0.map(Self.spans) }
        let built = Self.buildSegments(blocks, headingColor: chapter.key)
        if segmentCache.count >= cacheLimit, let oldest = cacheOrder.first { cacheOrder.removeFirst(); segmentCache.removeValue(forKey: oldest) }
        segmentCache[key] = built; cacheOrder.append(key)
        return built
    }

    @MainActor static func clearCache() {
        segmentCache.removeAll(keepingCapacity: false); cacheOrder.removeAll(keepingCapacity: false); Markdown.clearBlockCache()
    }

    var body: some View {
        SegmentsStack(segments: Self.segments(for: text, chapter: chapter, isStreaming: isStreaming))
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }

    private static func spans(_ markdown: String) -> AttributedString {
        var result = AttributedString()
        for part in LatexMath.splitInline(markdown) {
            switch part {
            case .markdown(let chunk): result.append(markdownSpans(chunk))
            case .math(let latex, _): result.append(mathSpans(latex, normal: .callout, subSup: .caption2, subOffset: -3, supOffset: 4.5))
            }
        }
        return result
    }

    private static func markdownSpans(_ markdown: String) -> AttributedString {
        let parsed = (try? AttributedString(markdown: markdown, options: markdownOptions)) ?? AttributedString(markdown)
        var out = AttributedString()
        for (link, image, range) in parsed.runs[\.link, \.imageURL] {
            for run in parsed[range].runs {
                var piece = AttributedString(parsed[run.range]); piece.link = nil; piece.imageURL = nil
                if run.inlinePresentationIntent?.contains(.code) == true {
                    piece.swiftUI.font = .regentMono(13, relativeTo: .callout); piece.swiftUI.backgroundColor = Color.regentSurface
                }
                out.append(piece)
            }
            if let url = link ?? image {
                let words = String(parsed[range].characters), address = url.absoluteString
                guard words != address else { continue }
                var shown = AttributedString(words.isEmpty ? address : " (\(address))"); shown.swiftUI.foregroundColor = Color.regentTextMuted
                out.append(shown)
            }
        }
        return out
    }

    fileprivate static func mathSpans(_ latex: String, normal: Font.TextStyle, subSup: Font.TextStyle, subOffset: CGFloat, supOffset: CGFloat) -> AttributedString {
        let runs = LatexMath.inlineRuns(latex)
        guard !runs.isEmpty else { return AttributedString(latex) }
        var out = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            let style = run.role == .normal ? normal : subSup
            var font: Font = run.monospaced ? .system(style, design: .monospaced) : .system(style, design: .serif).weight(run.bold ? .semibold : .regular)
            if run.italic && !run.monospaced { font = font.italic() }
            piece.swiftUI.font = font
            if run.role == .sub { piece.swiftUI.baselineOffset = subOffset }
            if run.role == .sup { piece.swiftUI.baselineOffset = supOffset }
            out.append(piece)
        }
        return out
    }

    @MainActor
    private static func buildSegments(_ blocks: [Markdown.Block<AttributedString>], headingColor: Color) -> [RenderedSegment] {
        var result: [RenderedSegment] = [], pendingProse = AttributedString()
        func flushProse() { guard !pendingProse.characters.isEmpty else { return }; result.append(.prose(pendingProse)); pendingProse = AttributedString() }
        func separate() { if !pendingProse.characters.isEmpty { pendingProse.append(AttributedString("\n\n")) } }

        for block in blocks {
            switch block {
            case .paragraph(let text): separate(); pendingProse.append(text)
            case .heading(let level, let text):
                separate(); var styled = text
                styled.swiftUI.font = level == 1 ? .regentDisplay(18, relativeTo: .title2) : (level == 2 ? .regentDisplay(16, relativeTo: .title3) : .regentDisplay(15, relativeTo: .headline))
                styled.swiftUI.foregroundColor = headingColor; pendingProse.append(styled)
            case .list(let items):
                separate()
                for (index, item) in items.enumerated() {
                    if index > 0 { pendingProse.append(AttributedString("\n")) }
                    let marker = String(repeating: "   ", count: max(0, item.depth)) + (item.number.map { "\($0). " } ?? (item.depth == 0 ? "• " : "◦ "))
                    var prefix = AttributedString(marker); prefix.swiftUI.foregroundColor = Color.regentTextMuted
                    pendingProse.append(prefix); pendingProse.append(item.text)
                }
            case .code(let code): flushProse(); result.append(.code(code))
            case .math(let latex): flushProse(); result.append(.math(latex))
            case .quote(let inner): flushProse(); result.append(.quote(buildSegments(inner, headingColor: headingColor)))
            case .rule: flushProse(); result.append(.rule)
            case .table(let header, let rows): flushProse(); result.append(.table(header: header, rows: rows))
            }
        }
        flushProse(); return result
    }
}

private enum RenderedSegment {
    case prose(AttributedString), code(String), math(String), quote([RenderedSegment]), rule, table(header: [AttributedString], rows: [[AttributedString]])
}

private struct SegmentsStack: View {
    let segments: [RenderedSegment]
    var proseColor: Color = .regentProse

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            ForEach(segments.indices, id: \.self) { idx in
                switch segments[idx] {
                case .prose(let text):
                    Text(text).font(.regentBody(15)).foregroundStyle(proseColor).lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                case .code(let code):
                    CodeBlockCard(code: code)
                case .math(let latex):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(AnswerTextView.mathSpans(latex, normal: .body, subSup: .caption, subOffset: -3.5, supOffset: 5))
                            .foregroundStyle(Color.regentProse).padding(.horizontal, RegentSpacing.content).padding(.vertical, RegentSpacing.sm)
                    }.frame(maxWidth: .infinity, alignment: .center).regentCard(padding: 0).clipped()
                case .quote(let inner):
                    SegmentsStack(segments: inner, proseColor: .regentTextMuted)
                        .padding(.leading, RegentSpacing.cardInset).overlay(alignment: .leading) { Capsule().fill(.regentRule).frame(width: 3) }
                case .rule:
                    RegentDivider(tone: .rule).padding(.vertical, RegentSpacing.xxxs)
                case .table(let header, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow { tableCells(header, font: .regentSemiBold(13, relativeTo: .footnote), color: Color.regentChrome) }
                            ForEach(rows.indices, id: \.self) { r in
                                RegentDivider(tone: .rule)
                                GridRow { tableCells(rows[r], font: .regentBody(13, relativeTo: .footnote), color: Color.regentProse) }
                            }
                        }.regentCard(padding: 0)
                    }.frame(maxWidth: .infinity, alignment: .leading).clipped()
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tableCells(_ cells: [AttributedString], font: Font, color: Color) -> some View {
        ForEach(cells.indices, id: \.self) { col in
            Text(cells[col]).font(font).foregroundStyle(color).padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xs)
        }
    }
}

private struct CodeBlockCard: View {
    let code: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: RegentSpacing.compact) {
                HStack(spacing: RegentSpacing.xs) {
                    Circle().fill(Color.yukonSpark).frame(width: 5, height: 5)
                    Text("code")
                        .font(.regentMono(11, relativeTo: .caption))
                        .foregroundStyle(Color.yukonOnMineralMuted)
                }
                Spacer(minLength: RegentSpacing.xs)
                RegentCopyButton(code, style: .compactPill)
                    .environment(\.colorScheme, .dark)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Copy code block")
            }
            .textSelection(.disabled)
            .padding(.horizontal, RegentSpacing.cardInset)
            .padding(.vertical, RegentSpacing.xs)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.yukonMineralRule).frame(height: RegentSpacing.hairline) }

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.regentMono(13, relativeTo: .callout))
                    .foregroundStyle(Color.yukonOnMineral)
                    .lineSpacing(3)
                    .padding(RegentSpacing.cardInset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.carbon, padding: 0)
        .clipped()
    }
}
