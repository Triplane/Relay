import Foundation

/// Reindents HTML for the response inspector's Pretty mode, so a minified page reads as a tree.
///
/// This is a tolerant tokenizer with a few of HTML's implied end tags (`li`, `p`, table parts,
/// `option`), not a conforming tree builder, and it only changes whitespace: every tag, comment and
/// character of text is kept, runs of whitespace in text collapse to one space, and whitespace
/// inside start tags collapses outside quoted values. Text and inline elements share a line, an
/// element short enough stays on one line, `pre` and `textarea` are kept verbatim, and script and
/// style contents are only re-indented.
///
/// It runs in time linear in the input, checks for cancellation as it goes and is safe off the main
/// actor; callers run it there for anything but small bodies.
nonisolated enum HTMLFormatter {
    /// Larger documents are left as they are.
    static let maximumInputBytes = 8 * 1024 * 1024
    /// Documents nested deeper than this are left as they are, which also bounds the printer's
    /// recursion on a background thread's small stack.
    static let maximumDepth = 256
    /// The longest element, in bytes of its own text, kept on one line.
    static let lineWidth = 120

    /// `html` re-indented, or nil when it's too large or too deeply nested to format, or the current
    /// task is cancelled first.
    static func format(_ html: String) -> String? {
        guard html.utf8.count <= maximumInputBytes else { return nil }
        var parser = HTMLTreeParser(bytes: Array(html.utf8))
        guard parser.parse() else { return nil }
        var printer = HTMLTreePrinter(nodes: parser.nodes, store: parser.store)
        guard let output = printer.print() else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    /// Elements that flow with the text around them rather than starting a line.
    fileprivate static let inlineElements: Set<String> = [
        "a", "abbr", "acronym", "b", "bdi", "bdo", "big", "br", "button", "cite", "code", "data",
        "del", "dfn", "em", "font", "i", "img", "input", "ins", "kbd", "label", "mark", "meter",
        "output", "progress", "q", "rp", "rt", "ruby", "s", "samp", "small", "span", "strike",
        "strong", "sub", "sup", "time", "tt", "u", "var", "wbr",
    ]

    fileprivate static let voidElements: Set<String> = [
        "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input",
        "keygen", "link", "meta", "param", "source", "track", "wbr",
    ]

    /// Elements whose content is text up to their end tag, re-indented but otherwise kept.
    fileprivate static let rawTextElements: Set<String> = [
        "script", "style", "xmp", "iframe", "noembed", "noframes",
    ]

    /// Elements whose whitespace matters, kept verbatim from start tag to end tag.
    fileprivate static let verbatimElements: Set<String> = ["pre", "textarea", "listing"]

    /// Start tags that close an open `p`.
    fileprivate static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "dd", "details", "dialog", "dir",
        "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hgroup", "hr", "li", "listing", "main", "menu", "nav", "ol", "p",
        "pre", "search", "section", "summary", "table", "ul", "xmp",
    ]

    /// Elements a `p` isn't closed across.
    fileprivate static let paragraphScope: Set<String> = [
        "applet", "button", "caption", "html", "marquee", "object", "table", "td", "template", "th",
    ]
}

// MARK: - Tree

private nonisolated struct HTMLNode {
    enum Kind {
        /// An element, or the document root at index 0.
        case element
        /// Text with its whitespace collapsed.
        case text
        /// A comment, doctype, stray end tag or verbatim element, printed on its own line as it was.
        case markup
    }

    var kind: Kind
    /// The lowercased tag name of an element.
    var name = ""
    /// The text, the markup, or an element's normalised start tag, as a range of the store.
    var bytes: Range<Int>
    var endTag: Range<Int>?
    /// The content of a raw text element such as `script`.
    var rawContent: Range<Int>?
    /// Indices of the children, which always come after their parent.
    var children: [Int] = []
}

private nonisolated enum Byte {
    static let lessThan = UInt8(ascii: "<")
    static let greaterThan = UInt8(ascii: ">")
    static let slash = UInt8(ascii: "/")
    static let bang = UInt8(ascii: "!")
    static let question = UInt8(ascii: "?")
    static let equals = UInt8(ascii: "=")
    static let doubleQuote = UInt8(ascii: "\"")
    static let singleQuote = UInt8(ascii: "'")
    static let space = UInt8(ascii: " ")
    static let tab = UInt8(ascii: "\t")
    static let newline = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == space || byte == newline || byte == tab || byte == carriageReturn || byte == 0x0C
    }

    static func isLetter(_ byte: UInt8) -> Bool {
        (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z")
    }

    static func lowercased(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }
}

// MARK: - Parser

private nonisolated struct HTMLTreeParser {
    let bytes: [UInt8]
    private(set) var nodes = [HTMLNode(kind: .element, bytes: 0..<0)]
    /// Normalised tags, collapsed text and copied markup, which nodes point into.
    private(set) var store: [UInt8] = []
    private var stack = [0]
    private var index = 0
    private var isTooDeep = false

    init(bytes: [UInt8]) {
        self.bytes = bytes
        store.reserveCapacity(bytes.count)
    }

    /// Builds the tree, returning false when cancelled or nested too deeply.
    mutating func parse() -> Bool {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        var steps = 0
        while index < bytes.count, !isTooDeep {
            steps += 1
            if steps & 1023 == 0, Task.isCancelled { return false }

            if bytes[index] == Byte.lessThan, consumeMarkup() { continue }
            var end = index + 1
            while end < bytes.count, bytes[end] != Byte.lessThan { end += 1 }
            appendText(index..<end, to: stack[stack.count - 1])
            index = end
        }
        return !isTooDeep
    }

    private func byte(at position: Int) -> UInt8 {
        position < bytes.count ? bytes[position] : 0
    }

    private func matches(_ literal: String, at position: Int) -> Bool {
        let utf8 = literal.utf8
        guard position + utf8.count <= bytes.count else { return false }
        return zip(bytes[position...], utf8).allSatisfy { $0 == $1 }
    }

    /// The position just past the next `literal` at or after `position`, or the end of the input.
    private func offset(after literal: String, from position: Int) -> Int {
        let first = literal.utf8.first!
        var position = position
        while position < bytes.count {
            if bytes[position] == first, matches(literal, at: position) { return position + literal.utf8.count }
            position += 1
        }
        return bytes.count
    }

    /// Consumes the tag, comment or declaration at `index`, or returns false if the `<` there
    /// starts text.
    private mutating func consumeMarkup() -> Bool {
        let next = byte(at: index + 1)
        if next == Byte.bang {
            let markupEnd = if matches("<!--", at: index) {
                offset(after: "-->", from: index + 4)
            } else if matches("<![CDATA[", at: index) {
                offset(after: "]]>", from: index + 9)
            } else {
                offset(after: ">", from: index + 2)
            }
            appendMarkup(index..<markupEnd)
            return true
        }
        if next == Byte.question {
            appendMarkup(index..<offset(after: ">", from: index + 2))
            return true
        }
        if next == Byte.slash {
            if Byte.isLetter(byte(at: index + 2)) {
                consumeEndTag()
            } else {
                appendMarkup(index..<offset(after: ">", from: index + 2))
            }
            return true
        }
        if Byte.isLetter(next) {
            consumeStartTag()
            return true
        }
        return false
    }

    private mutating func consumeStartTag() {
        let tagSourceStart = index
        var position = index + 1
        let nameStart = position
        while position < bytes.count, !Byte.isSpace(bytes[position]),
              bytes[position] != Byte.slash, bytes[position] != Byte.greaterThan {
            position += 1
        }
        let nameRange = nameStart..<position
        let tagStart = store.count
        store.append(Byte.lessThan)
        store.append(contentsOf: bytes[nameRange])

        var isClosed = false
        var isSelfClosing = false
        var spaceBeforeEnd = false
        while position < bytes.count {
            let current = bytes[position]
            if Byte.isSpace(current) {
                spaceBeforeEnd = true
                position += 1
                continue
            }
            if current == Byte.greaterThan {
                isClosed = true
                position += 1
                break
            }
            if current == Byte.slash {
                position += 1
                if byte(at: position) == Byte.greaterThan {
                    isClosed = true
                    isSelfClosing = true
                    position += 1
                    break
                }
                continue
            }

            // An attribute name; its first character may be `=`.
            let attributeStart = position
            position += 1
            while position < bytes.count, !Byte.isSpace(bytes[position]), bytes[position] != Byte.slash,
                  bytes[position] != Byte.greaterThan, bytes[position] != Byte.equals {
                position += 1
            }
            store.append(Byte.space)
            store.append(contentsOf: bytes[attributeStart..<position])
            spaceBeforeEnd = false

            var valueStart = position
            while valueStart < bytes.count, Byte.isSpace(bytes[valueStart]) { valueStart += 1 }
            guard byte(at: valueStart) == Byte.equals else { continue }
            valueStart += 1
            while valueStart < bytes.count, Byte.isSpace(bytes[valueStart]) { valueStart += 1 }

            var valueEnd = valueStart
            let quote = byte(at: valueStart)
            if quote == Byte.doubleQuote || quote == Byte.singleQuote {
                valueEnd += 1
                while valueEnd < bytes.count, bytes[valueEnd] != quote { valueEnd += 1 }
                guard valueEnd < bytes.count else { break }
                valueEnd += 1
            } else {
                while valueEnd < bytes.count, !Byte.isSpace(bytes[valueEnd]), bytes[valueEnd] != Byte.greaterThan {
                    valueEnd += 1
                }
            }
            store.append(Byte.equals)
            store.append(contentsOf: bytes[valueStart..<valueEnd])
            position = valueEnd
        }

        guard isClosed else {
            // The input ends inside the tag: show what's there.
            store.removeLast(store.count - tagStart)
            appendMarkup(tagSourceStart..<bytes.count)
            return
        }
        if isSelfClosing {
            if spaceBeforeEnd { store.append(Byte.space) }
            store.append(Byte.slash)
        }
        store.append(Byte.greaterThan)
        index = position

        let name = Self.lowercasedName(bytes[nameRange])
        closeImpliedElements(before: name)

        if HTMLFormatter.verbatimElements.contains(name), !isSelfClosing {
            store.removeLast(store.count - tagStart)
            let (_, closeEnd) = closingTag(of: name, from: index)
            appendMarkup(tagSourceStart..<closeEnd)
            return
        }

        let parent = stack[stack.count - 1]
        let id = add(HTMLNode(kind: .element, name: name, bytes: tagStart..<store.count), to: parent)
        if isSelfClosing || HTMLFormatter.voidElements.contains(name) { return }

        if HTMLFormatter.rawTextElements.contains(name) || name == "title" {
            let (contentEnd, closeEnd) = closingTag(of: name, from: index)
            if name == "title" {
                appendText(index..<contentEnd, to: id)
            } else {
                let contentStart = store.count
                store.append(contentsOf: bytes[index..<contentEnd])
                nodes[id].rawContent = contentStart..<store.count
            }
            if contentEnd < bytes.count {
                nodes[id].endTag = storeEndTag(nameBytes: bytes[(contentEnd + 2)..<(contentEnd + 2 + nameRange.count)])
            }
            index = closeEnd
            return
        }

        guard stack.count < HTMLFormatter.maximumDepth else {
            isTooDeep = true
            return
        }
        stack.append(id)
    }

    private mutating func consumeEndTag() {
        let tagSourceStart = index
        var position = index + 2
        let nameStart = position
        while position < bytes.count, !Byte.isSpace(bytes[position]),
              bytes[position] != Byte.slash, bytes[position] != Byte.greaterThan {
            position += 1
        }
        let nameRange = nameStart..<position
        let end = offset(after: ">", from: position)
        index = end

        let name = Self.lowercasedName(bytes[nameRange])
        guard bytes[end - 1] == Byte.greaterThan,
              let depth = stack.lastIndex(where: { nodes[$0].name == name }), depth > 0 else {
            // Unterminated, or closing nothing that's open: keep it visible.
            appendMarkup(tagSourceStart..<end)
            return
        }
        nodes[stack[depth]].endTag = storeEndTag(nameBytes: bytes[nameRange])
        stack.removeSubrange(depth...)
    }

    /// Where the content of a raw text or verbatim element ends, and where its end tag ends; both
    /// are the end of the input if it's never closed.
    private func closingTag(of name: String, from start: Int) -> (contentEnd: Int, closeEnd: Int) {
        let name = Array(name.utf8)
        var position = start
        while position + 1 < bytes.count {
            if bytes[position] == Byte.lessThan, bytes[position + 1] == Byte.slash,
               position + 2 + name.count <= bytes.count,
               zip(bytes[(position + 2)...], name).allSatisfy({ Byte.lowercased($0) == $1 }) {
                let after = byte(at: position + 2 + name.count)
                if after == 0 || after == Byte.slash || after == Byte.greaterThan || Byte.isSpace(after) {
                    return (position, offset(after: ">", from: position + 2 + name.count))
                }
            }
            position += 1
        }
        return (bytes.count, bytes.count)
    }

    /// Closes the elements a start tag named `name` implicitly ends, such as an open `li` before
    /// another `li`, so sloppy markup doesn't drift ever deeper.
    private mutating func closeImpliedElements(before name: String) {
        switch name {
        case "li":
            close(["li"], within: ["ul", "ol", "menu", "table", "template"])
        case "dt", "dd":
            close(["dt", "dd"], within: ["dl", "table", "template"])
        case "tr":
            close(["tr"], within: ["table", "template"])
        case "td", "th":
            close(["td", "th"], within: ["tr", "table", "template"])
        case "thead", "tbody", "tfoot":
            close(["thead", "tbody", "tfoot"], within: ["table", "template"])
        case "option":
            close(["option"], within: ["select", "datalist", "optgroup"])
        case "optgroup":
            close(["optgroup"], within: ["select"])
            close(["option"], within: ["select", "datalist"])
        case "body":
            close(["head"], within: ["html"])
        default:
            break
        }
        if HTMLFormatter.closesParagraph.contains(name) {
            close(["p"], within: HTMLFormatter.paragraphScope)
        }
    }

    /// Pops the innermost open element named in `targets`, and everything inside it, unless an
    /// element named in `boundaries` comes first.
    private mutating func close(_ targets: Set<String>, within boundaries: Set<String>) {
        var depth = stack.count - 1
        while depth > 0 {
            let name = nodes[stack[depth]].name
            if targets.contains(name) {
                stack.removeSubrange(depth...)
                return
            }
            if boundaries.contains(name) { return }
            depth -= 1
        }
    }

    @discardableResult
    private mutating func add(_ node: HTMLNode, to parent: Int) -> Int {
        nodes.append(node)
        nodes[parent].children.append(nodes.count - 1)
        return nodes.count - 1
    }

    private mutating func appendMarkup(_ range: Range<Int>) {
        let start = store.count
        store.append(contentsOf: bytes[range])
        add(HTMLNode(kind: .markup, bytes: start..<store.count), to: stack[stack.count - 1])
        index = range.upperBound
    }

    /// Appends `range` as text with its whitespace collapsed, extending the parent's last child if
    /// that's text just stored.
    private mutating func appendText(_ range: Range<Int>, to parent: Int) {
        var continued: Int?
        if let last = nodes[parent].children.last, nodes[last].kind == .text, nodes[last].bytes.upperBound == store.count {
            continued = last
        }
        let start = continued.map { nodes[$0].bytes.lowerBound } ?? store.count
        var lastWasSpace = continued != nil && store.last == Byte.space
        for byte in bytes[range] {
            if Byte.isSpace(byte) {
                if !lastWasSpace { store.append(Byte.space) }
                lastWasSpace = true
            } else {
                store.append(byte)
                lastWasSpace = false
            }
        }
        if let continued {
            nodes[continued].bytes = start..<store.count
        } else if store.count > start {
            add(HTMLNode(kind: .text, bytes: start..<store.count), to: parent)
        }
    }

    private mutating func storeEndTag(nameBytes: ArraySlice<UInt8>) -> Range<Int> {
        let start = store.count
        store.append(Byte.lessThan)
        store.append(Byte.slash)
        store.append(contentsOf: nameBytes)
        store.append(Byte.greaterThan)
        return start..<store.count
    }

    private static func lowercasedName(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.map(Byte.lowercased), as: UTF8.self)
    }
}

// MARK: - Printer

private nonisolated struct HTMLTreePrinter {
    let nodes: [HTMLNode]
    let store: [UInt8]
    /// A node's length on one line when it can share a line with text, nil when it needs its own.
    private var flowLength: [Int?]
    /// An element's children's length on one line, nil when any of them needs its own.
    private var contentLength: [Int?]
    private var output: [UInt8] = []
    private var steps = 0
    private var isCancelled = false

    init(nodes: [HTMLNode], store: [UInt8]) {
        self.nodes = nodes
        self.store = store
        flowLength = Array(repeating: nil, count: nodes.count)
        contentLength = Array(repeating: nil, count: nodes.count)
        output.reserveCapacity(store.count + store.count / 2)

        // Children come after their parents, so walking backwards visits them first.
        for id in nodes.indices.reversed() {
            let node = nodes[id]
            switch node.kind {
            case .text:
                flowLength[id] = node.bytes.count
            case .markup:
                break
            case .element:
                var content: Int? = 0
                for child in node.children {
                    guard let length = flowLength[child], let sum = content else {
                        content = nil
                        break
                    }
                    content = sum + length
                }
                contentLength[id] = content
                if let content, HTMLFormatter.inlineElements.contains(node.name) {
                    flowLength[id] = node.bytes.count + content + (node.endTag?.count ?? 0)
                }
            }
        }
    }

    /// The document, or nil if the current task is cancelled first.
    mutating func print() -> [UInt8]? {
        writeChildren(of: 0, depth: 0)
        guard !isCancelled else { return nil }
        if output.last == Byte.newline { output.removeLast() }
        return output
    }

    private mutating func writeChildren(of id: Int, depth: Int) {
        let children = nodes[id].children
        var runStart: Int?
        for (position, child) in children.enumerated() {
            if flowLength[child] != nil {
                if runStart == nil { runStart = position }
                continue
            }
            if let start = runStart {
                writeRunLine(children[start..<position], depth: depth)
                runStart = nil
            }
            writeBlock(child, depth: depth)
        }
        if let start = runStart {
            writeRunLine(children[start...], depth: depth)
        }
    }

    private mutating func writeBlock(_ id: Int, depth: Int) {
        steps += 1
        if steps & 1023 == 0, Task.isCancelled { isCancelled = true }
        guard !isCancelled else { return }

        let node = nodes[id]
        guard node.kind == .element else {
            beginLine(depth)
            output.append(contentsOf: store[node.bytes])
            endLine()
            return
        }
        if let raw = node.rawContent {
            writeRawText(node, content: raw, depth: depth)
            return
        }

        let tagsLength = node.bytes.count + (node.endTag?.count ?? 0)
        if let content = contentLength[id], tagsLength + content <= HTMLFormatter.lineWidth {
            beginLine(depth)
            output.append(contentsOf: store[node.bytes])
            writeTrimmedRun(node.children[...])
            if let endTag = node.endTag { output.append(contentsOf: store[endTag]) }
            endLine()
            return
        }

        beginLine(depth)
        output.append(contentsOf: store[node.bytes])
        endLine()
        writeChildren(of: id, depth: depth + 1)
        if let endTag = node.endTag {
            beginLine(depth)
            output.append(contentsOf: store[endTag])
            endLine()
        }
    }

    /// Writes a run of text and inline elements as one line, or nothing if it's only whitespace.
    private mutating func writeRunLine(_ run: ArraySlice<Int>, depth: Int) {
        let lineStart = output.count
        beginLine(depth)
        let contentStart = output.count
        writeTrimmedRun(run)
        if output.count == contentStart {
            output.removeLast(output.count - lineStart)
        } else {
            endLine()
        }
    }

    private mutating func writeTrimmedRun(_ run: ArraySlice<Int>) {
        let start = output.count
        for id in run { writeInline(id) }
        while output.count > start, output.last == Byte.space { output.removeLast() }
        var leading = start
        while leading < output.count, output[leading] == Byte.space { leading += 1 }
        output.removeSubrange(start..<leading)
    }

    private mutating func writeInline(_ id: Int) {
        let node = nodes[id]
        output.append(contentsOf: store[node.bytes])
        guard node.kind == .element else { return }
        for child in node.children { writeInline(child) }
        if let endTag = node.endTag { output.append(contentsOf: store[endTag]) }
    }

    /// Writes a script, style or similar element: on one line if its content is a short line,
    /// otherwise with its lines re-indented one level in.
    private mutating func writeRawText(_ node: HTMLNode, content: Range<Int>, depth: Int) {
        var lines: [Range<Int>] = []
        var lineStart = content.lowerBound
        for position in content where store[position] == Byte.newline {
            lines.append(lineStart..<position)
            lineStart = position + 1
        }
        lines.append(lineStart..<content.upperBound)
        lines = lines.map { trimmingTrailingSpace($0) }
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        while let last = lines.last, last.isEmpty { lines.removeLast() }

        let endTag = node.endTag.map { store[$0] } ?? []
        if lines.count <= 1 {
            let line = lines.first.map { trimmingLeadingSpace($0) } ?? content.lowerBound..<content.lowerBound
            beginLine(depth)
            output.append(contentsOf: store[node.bytes])
            if node.bytes.count + line.count + endTag.count <= HTMLFormatter.lineWidth {
                output.append(contentsOf: store[line])
            } else {
                endLine()
                beginLine(depth + 1)
                output.append(contentsOf: store[line])
                endLine()
                guard !endTag.isEmpty else { return }
                beginLine(depth)
            }
            output.append(contentsOf: endTag)
            endLine()
            return
        }

        let indent = lines.filter { !$0.isEmpty }.map { trimmingLeadingSpace($0).lowerBound - $0.lowerBound }.min() ?? 0
        beginLine(depth)
        output.append(contentsOf: store[node.bytes])
        endLine()
        for line in lines {
            if !line.isEmpty {
                beginLine(depth + 1)
                output.append(contentsOf: store[(line.lowerBound + indent)..<line.upperBound])
            }
            endLine()
        }
        guard !endTag.isEmpty else { return }
        beginLine(depth)
        output.append(contentsOf: endTag)
        endLine()
    }

    private func trimmingTrailingSpace(_ range: Range<Int>) -> Range<Int> {
        var end = range.upperBound
        while end > range.lowerBound, Byte.isSpace(store[end - 1]) { end -= 1 }
        return range.lowerBound..<end
    }

    private func trimmingLeadingSpace(_ range: Range<Int>) -> Range<Int> {
        var start = range.lowerBound
        while start < range.upperBound, Byte.isSpace(store[start]) { start += 1 }
        return start..<range.upperBound
    }

    private mutating func beginLine(_ depth: Int) {
        output.append(contentsOf: repeatElement(Byte.space, count: depth * 2))
    }

    private mutating func endLine() {
        output.append(Byte.newline)
    }
}
