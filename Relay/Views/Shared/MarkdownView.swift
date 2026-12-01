import SwiftUI

/// A Markdown document split into blocks. SwiftUI's `Text` renders inline Markdown (emphasis,
/// code, links) but runs every block together, so blocks are parsed here and each one's inline
/// text is left to `Text`. Covers what API descriptions use: ATX and setext headings, paragraphs,
/// bullet, numbered and task lists, block quotes, fenced and indented code, GitHub tables and
/// thematic breaks. Anything else reads as paragraph text.
nonisolated enum MarkdownBlock: Hashable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([MarkdownListItem])
    case quote(String)
    case code(language: String, text: String)
    case table(header: [String], rows: [[String]])
    case rule

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var parser = MarkdownParser(markdown)
        return parser.parse()
    }
}

nonisolated struct MarkdownListItem: Hashable, Sendable {
    /// "•" for a bullet, the number as written ("1.") for a numbered item, or a box for a task.
    var marker: String
    /// Nesting depth, from the item's indentation.
    var level: Int
    var text: String
}

nonisolated private struct MarkdownParser {
    private let lines: [String]
    private var index = 0

    init(_ markdown: String) {
        lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    mutating func parse() -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        while index < lines.count {
            let line = lines[index]
            if line.isBlank {
                index += 1
            } else if let fence = Self.fence(line) {
                blocks.append(code(fence: fence))
            } else if let heading = Self.atxHeading(line) {
                blocks.append(heading)
                index += 1
            } else if Self.isRule(line) {
                blocks.append(.rule)
                index += 1
            } else if index + 1 < lines.count, let header = Self.tableCells(line),
                      Self.isTableDelimiter(lines[index + 1], columns: header.count) {
                blocks.append(table(header: header))
            } else if Self.quoteContent(line) != nil {
                blocks.append(quote())
            } else if Self.listItem(line) != nil {
                blocks.append(list())
            } else if Self.indentedCodeContent(line) != nil {
                blocks.append(indentedCode())
            } else {
                blocks.append(paragraph())
            }
        }
        return blocks
    }

    // MARK: Blocks

    private mutating func code(fence: (marker: String, language: String)) -> MarkdownBlock {
        index += 1
        var body: [String] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(fence.marker), trimmed.allSatisfy({ $0 == fence.marker.first }) {
                index += 1
                break
            }
            body.append(lines[index])
            index += 1
        }
        return .code(language: fence.language, text: body.joined(separator: "\n"))
    }

    private mutating func indentedCode() -> MarkdownBlock {
        var body: [String] = []
        while index < lines.count {
            if let content = Self.indentedCodeContent(lines[index]) {
                body.append(content)
            } else if lines[index].isBlank {
                body.append("")
            } else {
                break
            }
            index += 1
        }
        while body.last?.isEmpty == true { body.removeLast() }
        return .code(language: "", text: body.joined(separator: "\n"))
    }

    private mutating func table(header: [String]) -> MarkdownBlock {
        index += 2
        var rows: [[String]] = []
        while index < lines.count, !lines[index].isBlank, let cells = Self.tableCells(lines[index]) {
            // Rows are padded or cut to the header's width, as GitHub does.
            rows.append((0..<header.count).map { $0 < cells.count ? cells[$0] : "" })
            index += 1
        }
        return .table(header: header, rows: rows)
    }

    private mutating func quote() -> MarkdownBlock {
        var body: [String] = []
        while index < lines.count, let content = Self.quoteContent(lines[index]) {
            body.append(content)
            index += 1
        }
        return .quote(Self.joinedInline(body))
    }

    private mutating func list() -> MarkdownBlock {
        var items: [MarkdownListItem] = []
        var baseIndent: Int?
        while index < lines.count {
            let line = lines[index]
            if let item = Self.listItem(line) {
                let base = baseIndent ?? item.indent
                baseIndent = base
                items.append(MarkdownListItem(
                    marker: item.marker,
                    level: min(max(0, (item.indent - base) / 2), 4),
                    text: item.text
                ))
                index += 1
            } else if line.isBlank {
                // A blank line ends the list unless another item follows it.
                var next = index + 1
                while next < lines.count, lines[next].isBlank { next += 1 }
                guard next < lines.count, Self.listItem(lines[next]) != nil else { break }
                index = next
            } else if !items.isEmpty, line.leadingSpaces > 0 || !Self.startsBlock(line) {
                // A continuation line belongs to the item above it.
                items[items.count - 1].text += Self.lineBreak(after: items[items.count - 1].text)
                    + line.trimmingCharacters(in: .whitespaces)
                index += 1
            } else {
                break
            }
        }
        return .list(items)
    }

    private mutating func paragraph() -> MarkdownBlock {
        var body: [String] = [lines[index]]
        index += 1
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // A setext underline turns the paragraph so far into a heading.
            if !trimmed.isEmpty, line.leadingSpaces < 4 {
                if trimmed.allSatisfy({ $0 == "=" }) {
                    index += 1
                    return .heading(level: 1, text: Self.joinedInline(body))
                }
                if trimmed.allSatisfy({ $0 == "-" }) {
                    index += 1
                    return .heading(level: 2, text: Self.joinedInline(body))
                }
            }
            if line.isBlank || Self.startsBlock(line) { break }
            body.append(line)
            index += 1
        }
        return .paragraph(Self.joinedInline(body))
    }

    // MARK: Line kinds

    /// Whether the line starts a block that interrupts a paragraph.
    private static func startsBlock(_ line: String) -> Bool {
        fence(line) != nil || atxHeading(line) != nil || isRule(line)
            || quoteContent(line) != nil || listItem(line) != nil
    }

    private static func fence(_ line: String) -> (marker: String, language: String)? {
        guard line.leadingSpaces < 4 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for character in ["`", "~"] {
            let run = trimmed.prefix { String($0) == character }
            if run.count >= 3 {
                let info = trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
                let language = info.split(separator: " ").first.map(String.init) ?? ""
                return (String(run), language)
            }
        }
        return nil
    }

    private static func atxHeading(_ line: String) -> MarkdownBlock? {
        guard line.leadingSpaces < 4 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let level = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // A closing run of #s is decoration.
        if let closing = text.range(of: #"(^|\s)#+$"#, options: .regularExpression) {
            text = String(text[..<closing.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return .heading(level: level, text: text)
    }

    private static func isRule(_ line: String) -> Bool {
        guard line.leadingSpaces < 4 else { return false }
        let characters = line.filter { !$0.isWhitespace }
        guard characters.count >= 3, let first = characters.first, "-*_".contains(first) else { return false }
        return characters.allSatisfy { $0 == first }
    }

    private static func quoteContent(_ line: String) -> String? {
        guard line.leadingSpaces < 4 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(">") else { return nil }
        let content = trimmed.dropFirst()
        return String(content.first == " " ? content.dropFirst() : content)
    }

    private static func listItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let indent = line.leadingSpaces
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        var marker: String
        var rest: Substring

        if let first = trimmed.first, "-*+".contains(first) {
            marker = "•"
            rest = trimmed.dropFirst()
        } else {
            let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count) else { return nil }
            let afterDigits = trimmed.dropFirst(digits.count)
            guard let delimiter = afterDigits.first, delimiter == "." || delimiter == ")" else { return nil }
            marker = "\(digits)\(delimiter)"
            rest = afterDigits.dropFirst()
        }

        // The marker must be followed by a space, or end the line.
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        if marker == "•", text.count >= 3 {
            let box = text.prefix(3).lowercased()
            if box == "[ ]" || box == "[x]" {
                marker = box == "[ ]" ? "☐" : "☑"
                text = text.dropFirst(3).trimmingCharacters(in: .whitespaces)
            }
        }
        return (indent, marker, text)
    }

    private static func indentedCodeContent(_ line: String) -> String? {
        if line.hasPrefix("\t") { return String(line.dropFirst()) }
        if line.hasPrefix("    ") { return String(line.dropFirst(4)) }
        return nil
    }

    /// The cells of a table row, which needs at least one unescaped pipe.
    private static func tableCells(_ line: String) -> [String]? {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), line.leadingSpaces < 4 else { return nil }
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed.removeLast() }

        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in trimmed {
            if escaped {
                cell.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func isTableDelimiter(_ line: String, columns: Int) -> Bool {
        guard let cells = tableCells(line), cells.count == columns else { return false }
        return cells.allSatisfy { cell in
            var cell = Substring(cell)
            if cell.hasPrefix(":") { cell = cell.dropFirst() }
            if cell.hasSuffix(":") { cell = cell.dropLast() }
            return !cell.isEmpty && cell.allSatisfy { $0 == "-" }
        }
    }

    // MARK: Inline text

    /// Lines joined as CommonMark does: a soft break is a space, and a line ending in two spaces
    /// or a backslash is a hard break.
    private static func joinedInline(_ lines: [String]) -> String {
        var text = ""
        for (offset, line) in lines.enumerated() {
            let isLast = offset == lines.count - 1
            var content = line.trimmingCharacters(in: .whitespaces)
            if !isLast, line.hasSuffix("  ") {
                text += content + "\n"
            } else if !isLast, content.hasSuffix("\\") {
                content.removeLast()
                text += content + "\n"
            } else {
                text += content + (isLast ? "" : " ")
            }
        }
        return text
    }

    private static func lineBreak(after text: String) -> String {
        text.isEmpty ? "" : " "
    }
}

private extension StringProtocol {
    nonisolated var isBlank: Bool {
        allSatisfy(\.isWhitespace)
    }

    /// Leading indentation in columns, a tab counting as four.
    nonisolated var leadingSpaces: Int {
        var count = 0
        for character in self {
            if character == " " { count += 1 } else if character == "\t" { count += 4 } else { break }
        }
        return count
    }
}

// MARK: - View

/// Renders Markdown as native text: selectable, with working links.
struct MarkdownView: View {
    private let blocks: [MarkdownBlock]
    private let codeBlock: ((_ language: String, _ code: String) -> AnyView)?

    /// `codeBlock` draws fenced and indented code in place of the plain panel, given the fence's
    /// language (empty when there's none).
    init(_ markdown: String, codeBlock: ((_ language: String, _ code: String) -> AnyView)? = nil) {
        blocks = MarkdownBlock.parse(markdown)
        self.codeBlock = codeBlock
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Self.inline(text)
                .font(Self.headingFont(level))
                .padding(.top, level <= 2 ? 4 : 0)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            Self.inline(text)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 12, alignment: .trailing)
                        Self.inline(item.text)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.level) * 18)
                }
            }
        case .quote(let text):
            Self.inline(text)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(.quaternary)
                        .frame(width: 3)
                }
        case .code(let language, let text) where codeBlock != nil:
            codeBlock?(language, text)
        case .code(_, let text):
            ScrollView(.horizontal) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize()
                    .padding(10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .table(let header, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                            Self.inline(cell).fontWeight(.semibold)
                        }
                    }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Self.inline(cell)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        case .rule:
            Divider()
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.weight(.semibold)
        case 2: .title3.weight(.semibold)
        case 3: .headline
        default: .subheadline.weight(.semibold)
        }
    }

    /// Inline Markdown, or the text as written when it doesn't parse.
    private static func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let attributed = try? AttributedString(markdown: text, options: options) {
            return Text(attributed)
        }
        return Text(verbatim: text)
    }
}
