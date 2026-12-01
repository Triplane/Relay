import AppKit
import SwiftUI

// MARK: - Highlighting

/// Light syntax coloring for agent code: strings and numbers, keywords, and the names of functions
/// being called. It reads any C-like language well enough, and needs no grammar.
nonisolated enum AgentCodeHighlighter {
    nonisolated enum Kind: Hashable, Sendable {
        case plain
        /// A string or a number.
        case literal
        case keyword
        /// A name followed by an opening parenthesis.
        case function
    }

    nonisolated struct Token: Hashable, Sendable {
        var text: String
        var kind: Kind
    }

    static let keywords: Set<String> = [
        "import", "from", "export", "default", "async", "function", "const", "let", "var", "await",
        "return", "if", "else", "for", "while", "new", "throw", "try", "catch", "null", "true",
        "false", "undefined",
    ]

    /// Tried in order: strings, numbers, keywords, then a name followed by "(". `NSRegularExpression`
    /// is immutable and safe to share across threads.
    private nonisolated static let pattern = try! NSRegularExpression(
        pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`[^`]*`|\b\d+(?:\.\d+)?\b|\b(?:"#
            + keywords.sorted().joined(separator: "|")
            + #")\b|[A-Za-z_$][\w$]*(?=\s*\()"#
    )

    static func tokens(in line: String) -> [Token] {
        var tokens: [Token] = []
        var last = line.startIndex
        let matches = pattern.matches(in: line, range: NSRange(line.startIndex..., in: line))
        for match in matches {
            guard let range = Range(match.range, in: line) else { continue }
            if range.lowerBound > last {
                tokens.append(Token(text: String(line[last..<range.lowerBound]), kind: .plain))
            }
            tokens.append(Token(text: String(line[range]), kind: kind(of: line[range])))
            last = range.upperBound
        }
        if last < line.endIndex {
            tokens.append(Token(text: String(line[last...]), kind: .plain))
        }
        return tokens
    }

    private static func kind(of token: Substring) -> Kind {
        guard let first = token.first else { return .plain }
        if "\"'`".contains(first) || first.isNumber { return .literal }
        return keywords.contains(String(token)) ? .keyword : .function
    }
}

// MARK: - Code Block

/// A code panel for the Agent sidebar: a header with the file's name and a Copy button (or a diff's
/// added and removed counts), over line-numbered code, or a unified diff whose added and removed
/// rows are tinted, barred and numbered in green and red, with what changed within them
/// highlighted. Long lines wrap.
struct AgentCodeBlock: View {
    let snippet: AgentCodeSnippet

    @Environment(\.theme) private var theme
    @State private var confirmation = CheckmarkConfirmation()
    @State private var isCopyHovered = false

    private static let maximumWidth: CGFloat = 420
    /// From the header's sides to its icon and its trailing label.
    private static let headerInset: CGFloat = 10
    /// The Copy button's label inside its highlight. The header inset less this is 4pt, the space
    /// above and below the highlight.
    private static let copyLabelPadding: CGFloat = 6
    nonisolated static let fontSize: CGFloat = 12.5
    /// The space between lines that gives code a line height of 1.65 times its size.
    static let leading: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        return max(0, fontSize * 1.65 - NSLayoutManager().defaultLineHeight(for: font))
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle()
                .fill(theme.cardBorder)
                .frame(height: 1)
            lines
                .padding(.vertical, 12)
        }
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
        .codePanelChrome()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.agent.code")
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AgentChatStyle.mutedInk)
                    .accessibilityHidden(true)
                if let title = snippet.title {
                    Text(verbatim: title)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            switch snippet.content {
            case .code(let code):
                copyButton(code)
            case .diff(let before, let after):
                let diff = AgentToolPresentation.rendered(before: before, after: after)
                AgentDiffCounts(added: diff.added, removed: diff.removed, spacing: 8)
                    .font(.system(size: 12, design: .monospaced))
            }
        }
        // The icon and the trailing label (Copy's text or the diff counts) sit the same distance
        // in from their edges.
        .padding(.horizontal, Self.headerInset)
        // Leaves 4pt above and below the 24pt Copy button's highlight.
        .frame(height: 32)
    }

    private func copyButton(_ code: String) -> some View {
        let isConfirming = confirmation.isShowing
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            confirmation.trigger()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isConfirming ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: isConfirming ? .bold : .regular))
                Text(isConfirming ? "Copied" : "Copy")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(copyForeground(isConfirming: isConfirming))
            .padding(.horizontal, Self.copyLabelPadding)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle())
        .onHover { isCopyHovered = $0 }
        // Out by its label's padding, so its label lines up with the diff counts and its
        // highlight is 4pt from the header's trailing edge, as from its top and bottom.
        .padding(.trailing, -Self.copyLabelPadding)
        .accessibilityLabel(isConfirming ? "Copied" : "Copy Code")
        .accessibilityIdentifier("sidebar.agent.code.copy")
    }

    private func copyForeground(isConfirming: Bool) -> AnyShapeStyle {
        if isConfirming { return AnyShapeStyle(AgentChatStyle.added) }
        return isCopyHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(AgentChatStyle.mutedInk)
    }

    @ViewBuilder
    private var lines: some View {
        let palette = AgentCodePalette(keyword: Color(nsColor: theme.controlAccentColor.badgeForeground))
        VStack(alignment: .leading, spacing: 0) {
            switch snippet.content {
            case .code(let code):
                ForEach(Array(Self.lines(of: code).enumerated()), id: \.offset) { index, line in
                    let split = Self.splittingIndentation([AgentCodeDiffRow.Piece(text: line)])
                    AgentCodeRow(
                        number: index + 1,
                        tone: .context,
                        indentation: split.columns,
                        text: palette.text(split.pieces)
                    )
                }
            case .diff(let before, let after):
                ForEach(Array(AgentToolPresentation.rendered(before: before, after: after).rows.enumerated()), id: \.offset) { _, row in
                    AgentCodeDiffLine(row: row)
                }
            }
        }
        .modifier(AgentCodeListStyle())
    }

    /// The code's lines, without the empty one after a final line break.
    static func lines(of code: String) -> [String] {
        var lines = code.components(separatedBy: "\n")
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        return lines
    }

    /// A row's leading indentation in columns (a tab counts as four), and its pieces without it. The
    /// row draws the indentation as an inset rather than as text, so a line too long to fit wraps
    /// under its own code (a hanging indent) instead of leaving its indentation alone on a line:
    /// `Text` breaks after leading spaces, even no-break ones. Copy copies the code as written.
    static func splittingIndentation(
        _ pieces: [AgentCodeDiffRow.Piece]
    ) -> (columns: Int, pieces: [AgentCodeDiffRow.Piece]) {
        guard var first = pieces.first, !first.isChanged else { return (0, pieces) }
        let indentation = first.text.prefix { $0 == " " || $0 == "\t" }
        guard !indentation.isEmpty, indentation.count < first.text.count || pieces.count > 1 else {
            return (0, pieces)
        }
        first.text.removeFirst(indentation.count)
        var rest = pieces
        rest[0] = first
        return (indentation.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }, rest)
    }

    /// The width of one column of code.
    static let columnWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        return (" " as NSString).size(withAttributes: [.font: font]).width
    }()

}

/// The font and color of a list of code rows, over the gutter's rule.
struct AgentCodeListStyle: ViewModifier {
    var gutterWidth = AgentCodeRow.gutterWidth

    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            // The gutter's rule, under the rows so a tinted row covers it.
            .background(alignment: .leading) {
                Rectangle()
                    .fill(theme.cardBorder)
                    .frame(width: 1)
                    .padding(.leading, gutterWidth)
            }
            .font(.system(size: AgentCodeBlock.fontSize, design: .monospaced))
            .foregroundStyle(.secondary)
    }
}

/// One row of a unified diff, in the code block and the diff window.
struct AgentCodeDiffLine: View {
    let row: AgentCodeDiffRow
    var gutterWidth = AgentCodeRow.gutterWidth

    @Environment(\.theme) private var theme

    var body: some View {
        let palette = AgentCodePalette(keyword: Color(nsColor: theme.controlAccentColor.badgeForeground))
        let split = AgentCodeBlock.splittingIndentation(row.pieces)
        AgentCodeRow(
            number: row.gutterNumber,
            tone: row.tone,
            indentation: split.columns,
            text: palette.text(split.pieces),
            gutterWidth: gutterWidth
        )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let prefix = switch row.tone {
        case .added: "Added"
        case .removed: "Removed"
        case .context: "Unchanged"
        }
        let line = row.gutterNumber.map { ", line \($0)" } ?? ""
        return "\(prefix)\(line): \(row.text)"
    }
}

struct AgentCodeRow: View {
    static let gutterWidth: CGFloat = 20
    private static let barWidth: CGFloat = 3
    private static let numberFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    let number: Int?
    let tone: AgentToolDiff.Tone
    /// Columns of leading indentation, drawn as an inset that wrapped lines keep too.
    let indentation: Int
    let text: Text
    var gutterWidth = Self.gutterWidth

    /// A gutter wide enough for the longest of these rows' line numbers.
    static func gutterWidth(for rows: [AgentCodeDiffRow]) -> CGFloat {
        let largest = rows.compactMap(\.gutterNumber).max() ?? 0
        let digitWidth = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
        return max(gutterWidth, ceil(CGFloat(String(largest).count) * digitWidth) + 12)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: number.map(String.init) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(numberStyle)
                .frame(width: gutterWidth)
            text
                .lineSpacing(AgentCodeBlock.leading)
                .textRenderer(AgentCodeChangeRenderer(tone: tone))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4 + CGFloat(indentation) * AgentCodeBlock.columnWidth)
                .padding(.trailing, 12)
                .textSelection(.enabled)
        }
        .padding(.vertical, AgentCodeBlock.leading / 2)
        .background(tint)
        .overlay(alignment: .leading) { bar }
    }

    private var numberStyle: AnyShapeStyle {
        switch tone {
        case .added: AnyShapeStyle(AgentChatStyle.added)
        case .removed: AnyShapeStyle(AgentChatStyle.removed)
        case .context: AnyShapeStyle(AgentChatStyle.mutedInk)
        }
    }

    private var tint: Color {
        switch tone {
        case .added: AgentChatStyle.addedTint
        case .removed: AgentChatStyle.removedTint
        case .context: .clear
        }
    }

    @ViewBuilder
    private var bar: some View {
        switch tone {
        case .added:
            Rectangle()
                .fill(Color(nsColor: .systemGreen))
                .frame(width: Self.barWidth)
        case .removed:
            AgentHatch(color: Color(nsColor: .systemRed))
                .frame(width: Self.barWidth)
        case .context:
            EmptyView()
        }
    }
}

/// Diagonal stripes, for a removed row's bar: 1.5pt of color, then 1.5pt of nothing.
private struct AgentHatch: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            // Lines at 45° spaced this far apart vertically are 3pt apart square to their direction.
            let step = 3 * 2.squareRoot()
            var path = Path()
            var y = -size.width
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y + size.width))
                y += step
            }
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            context.stroke(path, with: .color(color), lineWidth: 1.5)
        }
        .accessibilityHidden(true)
    }
}

/// Builds highlighted text. Colors that come from the theme are resolved by the view.
private struct AgentCodePalette {
    let keyword: Color
    private static let literal = Color(nsColor: NSColor.systemOrange.badgeForeground)

    func text(_ pieces: [AgentCodeDiffRow.Piece]) -> Text {
        var text = Text(verbatim: "")
        for piece in pieces {
            var pieceText = Text(verbatim: "")
            for token in AgentCodeHighlighter.tokens(in: piece.text) {
                pieceText = Text("\(pieceText)\(styled(token))")
            }
            if piece.isChanged {
                pieceText = pieceText.customAttribute(AgentCodeChange())
            }
            text = Text("\(text)\(pieceText)")
        }
        // An empty line still takes a line's height.
        return pieces.allSatisfy(\.text.isEmpty) ? Text(verbatim: " ") : text
    }

    private func styled(_ token: AgentCodeHighlighter.Token) -> Text {
        let text = Text(verbatim: token.text)
        return switch token.kind {
        case .plain: text
        case .literal: text.foregroundStyle(Self.literal)
        case .keyword: text.foregroundStyle(keyword)
        case .function: text.foregroundStyle(.primary).fontWeight(.medium)
        }
    }
}

/// Marks the text that changed within an added or removed row.
private struct AgentCodeChange: TextAttribute {}

/// Draws a rounded highlight behind changed text, one per line it wraps onto, as CSS's
/// `box-decoration-break: clone` does. The runs that make up a change (one per syntax color) are
/// merged first, so the highlight is one shape rather than a row of pills.
private struct AgentCodeChangeRenderer: TextRenderer {
    let tone: AgentToolDiff.Tone

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let fill: Color = switch tone {
        case .added: Color(nsColor: .systemGreen).opacity(0.18)
        case .removed: Color(nsColor: .systemRed).opacity(0.18)
        case .context: .clear
        }
        for line in layout {
            if tone != .context {
                for rect in Self.highlightRects(in: line) {
                    context.fill(RoundedRectangle(cornerRadius: 3).path(in: rect), with: .color(fill))
                }
            }
            for run in line {
                context.draw(run)
            }
        }
    }

    private static func highlightRects(in line: Text.Layout.Line) -> [CGRect] {
        var rects: [CGRect] = []
        for run in line where run[AgentCodeChange.self] != nil {
            let rect = run.typographicBounds.rect.insetBy(dx: -1, dy: 0)
            if let last = rects.last, rect.minX <= last.maxX + 0.5 {
                rects[rects.count - 1] = last.union(rect)
            } else {
                rects.append(rect)
            }
        }
        return rects
    }
}
