import RegentsCore
import SwiftUI
import UIKit

/// Native iOS port of Cloak's pure-Swift `AnswerText` renderer:
/// headings, paragraphs, nested lists, quotes, rules, pipe tables, fenced code blocks
/// with 1-tap Copy confirmation, and currency-safe inline/display LaTeX math.
/// Never auto-opens external links or loads remote images.
struct AnswerTextView: View, Equatable {
    let text: String
    @Environment(\.regentChapter) private var chapter

    nonisolated static func == (lhs: AnswerTextView, rhs: AnswerTextView) -> Bool {
        lhs.text == rhs.text
    }

    private var segments: [RenderedSegment] {
        Self.cachedSegments(for: text, chapter: chapter)
    }

    private struct CacheKey: Hashable {
        let text: String
        let chapter: RegentChapter
    }

    @MainActor private static var segmentCache: [CacheKey: [RenderedSegment]] = [:]
    @MainActor private static var cacheOrder: [CacheKey] = []
    private static let cacheLimit = 96

    @MainActor
    private static func cachedSegments(for text: String, chapter: RegentChapter) -> [RenderedSegment] {
        let key = CacheKey(text: text, chapter: chapter)
        if let hit = segmentCache[key] { return hit }
        let blocks = Markdown.blocks(text).map { $0.map(Self.spans) }
        let built = Self.buildSegments(blocks, headingColor: chapter.key)
        if segmentCache.count >= cacheLimit, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            segmentCache.removeValue(forKey: oldest)
        }
        segmentCache[key] = built
        cacheOrder.append(key)
        return built
    }

    @MainActor
    static func clearCache() {
        segmentCache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
    }

    var body: some View {
        SegmentsStack(segments: segments)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private static let markdownOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    private static func spans(_ markdown: String) -> AttributedString {
        let parts = LatexMath.splitInline(markdown)
        var result = AttributedString()
        for part in parts {
            switch part {
            case .markdown(let chunk):
                result.append(markdownSpans(chunk))
            case .math(let latex, _):
                result.append(inlineMathSpans(latex))
            }
        }
        return result
    }

    private static func markdownSpans(_ markdown: String) -> AttributedString {
        let parsed = (try? AttributedString(markdown: markdown, options: markdownOptions)) ?? AttributedString(markdown)
        var out = AttributedString()
        for (link, image, range) in parsed.runs[\.link, \.imageURL] {
            for run in parsed[range].runs {
                var piece = AttributedString(parsed[run.range])
                piece.link = nil
                piece.imageURL = nil
                if run.inlinePresentationIntent?.contains(.code) == true {
                    piece.swiftUI.font = .regentMono(13, relativeTo: .callout)
                    piece.swiftUI.backgroundColor = Color.regentSurface
                }
                out.append(piece)
            }
            if let url = link ?? image {
                let words = String(parsed[range].characters)
                let address = url.absoluteString
                guard words != address else { continue }
                var shown = AttributedString(words.isEmpty ? address : " (\(address))")
                shown.swiftUI.foregroundColor = Color.regentTextMuted
                out.append(shown)
            }
        }
        return out
    }

    private static func inlineMathSpans(_ latex: String) -> AttributedString {
        let runs = LatexMath.inlineRuns(latex)
        guard !runs.isEmpty else { return AttributedString(latex) }
        var out = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            let style: Font.TextStyle = run.role == .normal ? .callout : .caption2
            var font: Font =
                if run.monospaced {
                    .system(style, design: .monospaced)
                } else {
                    .system(style, design: .serif).weight(run.bold ? .semibold : .regular)
                }
            if run.italic && !run.monospaced {
                font = font.italic()
            }
            piece.swiftUI.font = font
            switch run.role {
            case .normal: break
            case .sub: piece.swiftUI.baselineOffset = -3
            case .sup: piece.swiftUI.baselineOffset = 4.5
            }
            out.append(piece)
        }
        return out
    }

    @MainActor
    private static func buildSegments(_ blocks: [Markdown.Block<AttributedString>], headingColor: Color) -> [RenderedSegment] {
        var result: [RenderedSegment] = []
        var pendingProse = AttributedString()

        func flushProse() {
            guard !pendingProse.characters.isEmpty else { return }
            result.append(.prose(pendingProse))
            pendingProse = AttributedString()
        }

        for block in blocks {
            switch block {
            case .paragraph(let text):
                if !pendingProse.characters.isEmpty { pendingProse.append(AttributedString("\n\n")) }
                pendingProse.append(text)
            case .heading(let level, let text):
                if !pendingProse.characters.isEmpty { pendingProse.append(AttributedString("\n\n")) }
                var styled = text
                let font: Font = switch level {
                case 1: .regentDisplay(18, relativeTo: .title2)
                case 2: .regentDisplay(16, relativeTo: .title3)
                default: .regentDisplay(15, relativeTo: .headline)
                }
                styled.swiftUI.font = font
                styled.swiftUI.foregroundColor = headingColor
                pendingProse.append(styled)
            case .list(let items):
                if !pendingProse.characters.isEmpty { pendingProse.append(AttributedString("\n\n")) }
                for (index, item) in items.enumerated() {
                    if index > 0 { pendingProse.append(AttributedString("\n")) }
                    let indent = String(repeating: "   ", count: max(0, item.depth))
                    let marker = item.number.map { "\($0). " } ?? (item.depth == 0 ? "• " : "◦ ")
                    var prefix = AttributedString(indent + marker)
                    prefix.swiftUI.foregroundColor = Color.regentTextMuted
                    pendingProse.append(prefix)
                    pendingProse.append(item.text)
                }
            case .code(let code):
                flushProse()
                result.append(.code(code))
            case .math(let latex):
                flushProse()
                result.append(.math(latex))
            case .quote(let inner):
                flushProse()
                result.append(.quote(buildSegments(inner, headingColor: headingColor)))
            case .rule:
                flushProse()
                result.append(.rule)
            case .table(let header, let rows):
                flushProse()
                result.append(.table(header: header, rows: rows))
            }
        }
        flushProse()
        return result
    }
}

private enum RenderedSegment {
    case prose(AttributedString)
    case code(String)
    case math(String)
    case quote([RenderedSegment])
    case rule
    case table(header: [AttributedString], rows: [[AttributedString]])
}

private struct SegmentsStack: View {
    let segments: [RenderedSegment]
    var proseColor: Color = .regentProse

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            ForEach(segments.indices, id: \.self) { idx in
                switch segments[idx] {
                case .prose(let text):
                    Text(text)
                        .font(.regentBody(15))
                        .foregroundStyle(proseColor)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                case .code(let code):
                    CodeBlockCard(code: code)

                case .math(let latex):
                    DisplayMathCard(latex: latex)

                case .quote(let inner):
                    SegmentsStack(segments: inner, proseColor: .regentTextMuted)
                        .padding(.leading, RegentSpacing.cardInset)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(.regentRule)
                                .frame(width: 3)
                        }

                case .rule:
                    RegentDivider(tone: .rule)
                        .padding(.vertical, RegentSpacing.xxxs)

                case .table(let header, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow {
                                ForEach(header.indices, id: \.self) { col in
                                    Text(header[col])
                                        .font(.regentSemiBold(13, relativeTo: .footnote))
                                        .foregroundStyle(.regentText)
                                        .padding(.horizontal, RegentSpacing.sm)
                                        .padding(.vertical, RegentSpacing.xs)
                                }
                            }
                            ForEach(rows.indices, id: \.self) { row in
                                RegentDivider(tone: .rule)
                                GridRow {
                                    ForEach(rows[row].indices, id: \.self) { col in
                                        Text(rows[row][col])
                                            .font(.regentBody(13, relativeTo: .footnote))
                                            .foregroundStyle(Color.regentProse)
                                            .padding(.horizontal, RegentSpacing.sm)
                                            .padding(.vertical, RegentSpacing.xs)
                                    }
                                }
                            }
                        }
                        .regentCard(padding: 0)
                    }
                }
            }
        }
    }
}

private struct CodeBlockCard: View {
    let code: String
    @State private var copied = false
    @State private var copyCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.regentMono(11, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    copyCount += 1
                } label: {
                    HStack(spacing: RegentSpacing.tight) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.regentSemiBold(12, relativeTo: .caption))
                    .foregroundStyle(copied ? Color.regentSuccess : Color.regentChrome)
                    .frame(minHeight: 40)
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .accessibilityLabel(copied ? "Code copied" : "Copy code block")
            }
            .textSelection(.disabled)
            .padding(.horizontal, RegentSpacing.cardInset)
            .overlay(alignment: .bottom) {
                RegentDivider(tone: .border)
            }

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.regentMono(13, relativeTo: .callout))
                    .foregroundStyle(Color.regentProse)
                    .lineSpacing(3)
                    .padding(RegentSpacing.cardInset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .regentCard(padding: 0)
        .sensoryFeedback(.success, trigger: copyCount)
        .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: copied)
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            copied = false
        }
    }
}

private struct DisplayMathCard: View {
    let latex: String

    private var formattedMath: AttributedString {
        let runs = LatexMath.inlineRuns(latex)
        guard !runs.isEmpty else { return AttributedString(latex) }
        var out = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            let style: Font.TextStyle = run.role == .normal ? .body : .caption
            var font: Font = run.monospaced
                ? .system(style, design: .monospaced)
                : .system(style, design: .serif).weight(run.bold ? .semibold : .regular)
            if run.italic && !run.monospaced { font = font.italic() }
            piece.swiftUI.font = font
            if run.role == .sub { piece.swiftUI.baselineOffset = -3.5 }
            if run.role == .sup { piece.swiftUI.baselineOffset = 5 }
            out.append(piece)
        }
        return out
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(formattedMath)
                .foregroundStyle(Color.regentProse)
                .padding(.horizontal, RegentSpacing.content)
                .padding(.vertical, RegentSpacing.sm)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .regentCard(padding: 0)
    }
}
