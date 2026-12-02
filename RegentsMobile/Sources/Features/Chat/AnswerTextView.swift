import RegentsCore
import SwiftUI
import UIKit

/// Native iOS port of Cloak's pure-Swift `AnswerText` renderer:
/// headings, paragraphs, nested lists, quotes, rules, pipe tables, fenced code blocks
/// with 1-tap Copy confirmation, and currency-safe inline/display LaTeX math.
/// Never auto-opens external links or loads remote images.
struct AnswerTextView: View {
    let text: String

    private var segments: [RenderedSegment] {
        let blocks = Markdown.blocks(text).map { $0.map(Self.spans) }
        return Self.buildSegments(blocks)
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
                    piece.swiftUI.backgroundColor = Color.regentSurfaceElevated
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

    private static func buildSegments(_ blocks: [Markdown.Block<AttributedString>]) -> [RenderedSegment] {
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
                case 1: .regentSemiBold(20, relativeTo: .title2)
                case 2: .regentSemiBold(18, relativeTo: .title3)
                default: .regentSemiBold(16, relativeTo: .headline)
                }
                styled.swiftUI.font = font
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
                result.append(.quote(buildSegments(inner)))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments.indices, id: \.self) { idx in
                switch segments[idx] {
                case .prose(let text):
                    Text(text)
                        .font(.regentBody(15))
                        .foregroundStyle(Color.regentText)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                case .code(let code):
                    CodeBlockCard(code: code)

                case .math(let latex):
                    DisplayMathCard(latex: latex)

                case .quote(let inner):
                    SegmentsStack(segments: inner)
                        .foregroundStyle(Color.regentTextMuted)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color.regentBorder)
                                .frame(width: 3)
                        }

                case .rule:
                    Divider()
                        .overlay(Color.regentBorder.opacity(0.6))
                        .padding(.vertical, 2)

                case .table(let header, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow {
                                ForEach(header.indices, id: \.self) { col in
                                    Text(header[col])
                                        .font(.regentSemiBold(13, relativeTo: .footnote))
                                        .foregroundStyle(Color.regentText)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                }
                            }
                            ForEach(rows.indices, id: \.self) { row in
                                Divider().overlay(Color.regentBorder.opacity(0.6))
                                GridRow {
                                    ForEach(rows[row].indices, id: \.self) { col in
                                        Text(rows[row][col])
                                            .font(.regentBody(13, relativeTo: .footnote))
                                            .foregroundStyle(Color.regentText)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                    }
                                }
                            }
                        }
                        .background(Color.regentSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.regentBorder.opacity(0.7), lineWidth: 1)
                        )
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
                    HStack(spacing: 5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .symbolEffect(.bounce, value: reduceMotion ? 0 : copyCount)
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.regentMedium(12, relativeTo: .caption))
                    .foregroundStyle(copied ? Color.regentSuccess : Color.regentAccent)
                    .frame(minHeight: 40)
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .accessibilityLabel(copied ? "Code copied" : "Copy code block")
            }
            .textSelection(.disabled)
            .padding(.horizontal, 12)
            .background(Color.regentSurfaceElevated)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.regentMono(13, relativeTo: .callout))
                    .foregroundStyle(Color.regentText)
                    .lineSpacing(3)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.regentSurface)
        .clipShape(RoundedRectangle(cornerRadius: RegentRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: RegentRadius.card)
                .strokeBorder(Color.regentBorder, lineWidth: 0.75)
        }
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
                .foregroundStyle(Color.regentText)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .background(Color.regentSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.regentBorder.opacity(0.6), lineWidth: 1)
        )
    }
}
