import Foundation

/// Suggestions for a filter expression as it's typed, JSONPath for JSON and XPath for XML and
/// HTML, drawn from the body being filtered: the names that can follow the path before the caret,
/// worked out by evaluating that path, and the language's functions. The filter bar shows the
/// selected one as ghost text after the caret and all of them in a list. Pure and safe off the
/// main actor.
nonisolated enum FilterCompletion {
    struct Item: Sendable, Equatable {
        /// What the list shows.
        var label: String
        var insertText: String
        /// The UTF-16 range of the expression `insertText` replaces. It ends at the caret.
        var replacementRange: NSRange
        /// A function's parameters, shown after its label.
        var parameters: String?
        /// Shown at the row's trailing edge: a member's value as sent, or an element's text.
        var detail: String?
        /// A function's one-sentence description.
        var summary: String?
        /// How far back from the end of `insertText` the caret goes, to land between a function's
        /// parentheses.
        var caretOffset = 0
    }

    /// The most suggestions offered at once.
    static let maximumItems = 100

    /// The rest of `item` after what's typed, to show after the caret: nil unless the caret is at
    /// the end of `text` and `item` continues what it replaces as typed.
    static func ghostText(for item: Item, in text: String, caret: Int) -> String? {
        let units = Array(text.utf16)
        let range = item.replacementRange
        guard caret == units.count, !units.isEmpty, NSMaxRange(range) == caret, range.location >= 0 else { return nil }
        let typed = units[range.location..<caret]
        let insert = Array(item.insertText.utf16)
        guard insert.count > typed.count, insert.starts(with: typed) else { return nil }
        return String(decoding: insert[typed.count...], as: UTF16.self)
    }

    /// The candidates `partial` could be the start of: names that start with it as typed, then in
    /// any case, then names containing it, each group in the candidates' order. A name the same as
    /// `partial` is left out, as there's nothing to add to it.
    static func ranked<Candidate>(_ candidates: [Candidate], by name: (Candidate) -> String, matching partial: String) -> [Candidate] {
        guard !partial.isEmpty else { return candidates }
        var exact: [Candidate] = []
        var caseless: [Candidate] = []
        var containing: [Candidate] = []
        for candidate in candidates {
            let candidateName = name(candidate)
            if candidateName == partial { continue }
            if candidateName.hasPrefix(partial) {
                exact.append(candidate)
            } else if candidateName.range(of: partial, options: [.caseInsensitive, .anchored]) != nil {
                caseless.append(candidate)
            } else if candidateName.range(of: partial, options: .caseInsensitive) != nil {
                containing.append(candidate)
            }
        }
        return exact + caseless + containing
    }

    /// A function of the expression language, offered where an expression can start.
    struct Function: Sendable {
        let name: String
        /// Such as "(string, pattern)", or "()" for one that takes none.
        let parameters: String
        let summary: String

        func item(replacing range: NSRange) -> Item {
            let takesArguments = parameters != "()"
            return Item(
                label: name,
                insertText: name + "()",
                replacementRange: range,
                parameters: parameters,
                summary: summary,
                caretOffset: takesArguments ? 1 : 0
            )
        }
    }

    /// Up to `limit` characters of `text` on one line, with an ellipsis when cut.
    static func preview(_ text: String, limit: Int = 40) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = trimmed.prefix { !$0.isNewline }
        guard line.count > limit || line.count < trimmed.count else { return String(line) }
        return String(line.prefix(limit)) + "…"
    }

    /// The brackets and string literals in the text before the caret, read once from the start.
    struct Scan {
        let units: [UInt16]
        /// The `[`s still open at the end, outermost first.
        private(set) var openBrackets: [Int] = []
        /// Where each closed `]`'s `[` is.
        private(set) var openingBracket: [Int: Int] = [:]
        /// Where a string literal still open at the end starts.
        private(set) var openQuote: Int?

        /// `backslashEscapes` is true for JSONPath, whose strings escape with a backslash; XPath's
        /// strings have no escapes.
        init(_ units: [UInt16], backslashEscapes: Bool) {
            self.units = units
            var quote: UInt16?
            var escaped = false
            for (index, unit) in units.enumerated() {
                if let open = quote {
                    if escaped {
                        escaped = false
                    } else if backslashEscapes, unit == Unit.backslash {
                        escaped = true
                    } else if unit == open {
                        quote = nil
                        openQuote = nil
                    }
                    continue
                }
                switch unit {
                case Unit.apostrophe, Unit.quotationMark:
                    quote = unit
                    openQuote = index
                case Unit.leftBracket:
                    openBrackets.append(index)
                case Unit.rightBracket:
                    if let open = openBrackets.popLast() {
                        openingBracket[index] = open
                    }
                default:
                    break
                }
            }
        }

        /// Where the path ending at `end` starts: back over what `continuesPath` accepts and whole
        /// bracketed selectors or predicates.
        func pathStart(endingAt end: Int, continuesPath: (UInt16) -> Bool) -> Int {
            var index = end
            while index > 0 {
                let unit = units[index - 1]
                if unit == Unit.rightBracket, let open = openingBracket[index - 1] {
                    index = open
                } else if continuesPath(unit) {
                    index -= 1
                } else {
                    break
                }
            }
            return index
        }

        /// The innermost `[` that's open at `index` and still open at the end.
        func enclosingBracket(of index: Int) -> Int? {
            openBrackets.last { $0 < index }
        }

        /// Where the run of characters that `isNameUnit` accepts, ending at the end, starts.
        func partialStart(isNameUnit: (UInt16) -> Bool) -> Int {
            var start = units.count
            while start > 0, isNameUnit(units[start - 1]) {
                start -= 1
            }
            return start
        }

        func string(_ range: Range<Int>) -> String {
            String(decoding: units[range], as: UTF16.self)
        }
    }

    enum Unit {
        static let dollar = UInt16(UInt8(ascii: "$"))
        static let at = UInt16(UInt8(ascii: "@"))
        static let dot = UInt16(UInt8(ascii: "."))
        static let star = UInt16(UInt8(ascii: "*"))
        static let slash = UInt16(UInt8(ascii: "/"))
        static let colon = UInt16(UInt8(ascii: ":"))
        static let question = UInt16(UInt8(ascii: "?"))
        static let leftBracket = UInt16(UInt8(ascii: "["))
        static let rightBracket = UInt16(UInt8(ascii: "]"))
        static let apostrophe = UInt16(UInt8(ascii: "'"))
        static let quotationMark = UInt16(UInt8(ascii: "\""))
        static let backslash = UInt16(UInt8(ascii: "\\"))
        static let space = UInt16(UInt8(ascii: " "))
        static let tab = UInt16(UInt8(ascii: "\t"))

        static func isLetter(_ unit: UInt16) -> Bool {
            (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
        }

        static func isDigit(_ unit: UInt16) -> Bool {
            (0x30...0x39).contains(unit)
        }
    }
}

// MARK: - Completer

/// A response body parsed once for completing filter expressions over it, kept while the filter
/// bar is open. `@unchecked Sendable` because `XMLDocument` isn't, and is only used under `lock`.
nonisolated final class FilterCompleter: @unchecked Sendable {
    /// Larger bodies get only the language's functions: parsing one for completions takes a while
    /// and holds several times its size.
    static let maximumBodyBytes = 16 * 1024 * 1024

    let kind: ResponseFilter.Kind
    let body: Data
    private let json: JSONDocument?
    private let xml: XMLDocument?
    private let lock = NSLock()

    /// Parses `body`, or returns nil if the current task is cancelled first. A body that doesn't
    /// parse gets only the language's functions.
    init?(kind: ResponseFilter.Kind, body: Data) {
        self.kind = kind
        self.body = body
        guard body.count <= Self.maximumBodyBytes else {
            json = nil
            xml = nil
            return
        }
        switch kind {
        case .jsonPath:
            do {
                json = try JSONDocument(data: body)
            } catch .cancelled {
                return nil
            } catch {
                json = nil
            }
            xml = nil
        case .xPath(let isHTML):
            json = nil
            xml = try? XMLDocument(data: body, options: isHTML ? [.documentTidyHTML] : [])
        }
        guard !Task.isCancelled else { return nil }
    }

    /// Suggestions for `text` with the caret at the UTF-16 offset `caret`.
    func items(for text: String, caret: Int) -> [FilterCompletion.Item] {
        switch kind {
        case .jsonPath:
            return JSONPathCompletion.items(for: text, caret: caret, document: json)
        case .xPath:
            lock.lock()
            defer { lock.unlock() }
            return XPathCompletion.items(for: text, caret: caret, document: xml)
        }
    }
}

// MARK: - JSONPath

/// Completes a JSONPath expression: member names after `.`, `..`, `[` and `['`, `.name` and array
/// selectors after a whole segment, and within a filter, the members of the elements it tests
/// (`@.name`) and the standard functions.
nonisolated struct JSONPathCompletion {
    typealias Item = FilterCompletion.Item
    typealias Unit = FilterCompletion.Unit

    static let functions: [FilterCompletion.Function] = [
        .init(name: "length", parameters: "(value)", summary: "The length of a string, or the number of elements or members."),
        .init(name: "count", parameters: "(query)", summary: "The number of nodes a query selects."),
        .init(name: "match", parameters: "(string, pattern)", summary: "Whether the whole string matches a regular expression."),
        .init(name: "search", parameters: "(string, pattern)", summary: "Whether the string contains a match for a regular expression."),
        .init(name: "value", parameters: "(query)", summary: "The value of the only node a query selects.")
    ]

    /// Paths are evaluated from at most this many filter elements.
    private static let maximumContexts = 2_000
    /// Members are gathered from at most this many values.
    private static let maximumNodes = 5_000
    /// A descendant segment looks through at most this many values for names.
    private static let maximumDescendants = 50_000

    private let scan: FilterCompletion.Scan
    private let document: JSONDocument?
    private var units: [UInt16] { scan.units }
    private var caret: Int { units.count }

    static func items(for text: String, caret: Int, document: JSONDocument?) -> [Item] {
        let units = Array(text.utf16)
        guard (0...units.count).contains(caret) else { return [] }
        let completion = JSONPathCompletion(
            scan: FilterCompletion.Scan(Array(units[..<caret]), backslashEscapes: true),
            document: document
        )
        return Array(completion.items().prefix(FilterCompletion.maximumItems))
    }

    private func items() -> [Item] {
        if let quote = scan.openQuote {
            return quotedNameItems(quote: quote)
        }
        let start = scan.partialStart(isNameUnit: Self.isNameUnit)
        let partial = scan.string(start..<caret)
        let previous = start > 0 ? units[start - 1] : nil
        switch previous {
        case Unit.dot:
            if start >= 2, units[start - 2] == Unit.dot {
                return descendantItems(base: start - 2, partial: partial, start: start)
            }
            return childItems(base: start - 1, partial: partial, start: start)
        case Unit.leftBracket:
            return bracketItems(base: start - 1, partial: partial, start: start)
        case Unit.dollar, Unit.at, Unit.rightBracket, Unit.star:
            guard partial.isEmpty, let nodes = nodes(endingAt: caret) else { return [] }
            return segmentItems(for: nodes, prefix: "")
        case nil:
            return rootItems(partial: partial)
        case Unit.question, Unit.space, Unit.tab, 0x28, 0x21, 0x2C, 0x3D, 0x3C, 0x3E, 0x26, 0x7C:
            // An expression starts here: after `?`, a space, `(`, `!`, `,` or an operator.
            return filterItems(partial: partial, start: start)
        default:
            return []
        }
    }

    // MARK: Contexts

    /// `['partial`: names to finish the quoted string with.
    private func quotedNameItems(quote: Int) -> [Item] {
        guard quote > 0, units[quote - 1] == Unit.leftBracket, let nodes = nodes(endingAt: quote - 1) else { return [] }
        let mark = Character(Unicode.Scalar(UInt8(units[quote])))
        let range = NSRange(location: quote + 1, length: caret - quote - 1)
        return ranked(members(of: nodes), matching: scan.string(quote + 1..<caret)).map { member in
            Item(
                label: member.key,
                insertText: Self.escaped(member.key, quote: mark) + String(mark) + "]",
                replacementRange: range,
                detail: detail(of: member.node)
            )
        }
    }

    /// `.partial`: the base's members, and its arrays' elements' members as `[*].name`.
    private func childItems(base: Int, partial: String, start: Int) -> [Item] {
        guard let nodes = nodes(endingAt: base) else { return [] }
        let nameRange = NSRange(location: start, length: caret - start)
        let segmentRange = NSRange(location: base, length: caret - base)
        var items = ranked(members(of: nodes), matching: partial).map { member in
            Self.isShorthand(member.key)
                ? Item(label: member.key, insertText: member.key, replacementRange: nameRange, detail: detail(of: member.node))
                : Item(label: member.key, insertText: Self.bracketed(member.key), replacementRange: segmentRange, detail: detail(of: member.node))
        }
        // A name after an array selects nothing, so offer what its elements hold.
        let elements = nodes.flatMap { node -> [JSONNode] in
            if case .array(let elements) = node.value { return elements }
            return []
        }
        items += ranked(members(of: elements), matching: partial).map { member in
            let text = "[*]" + Self.accessor(member.key)
            return Item(label: text, insertText: text, replacementRange: segmentRange, detail: detail(of: member.node))
        }
        return items
    }

    /// `..partial`: the names of every member below the base.
    private func descendantItems(base: Int, partial: String, start: Int) -> [Item] {
        guard let nodes = nodes(endingAt: base) else { return [] }
        let range = NSRange(location: start, length: caret - start)
        return ranked(descendantMembers(of: nodes), matching: partial).map { member in
            Item(
                label: member.key,
                insertText: Self.isShorthand(member.key) ? member.key : Self.bracketed(member.key),
                replacementRange: range,
                detail: detail(of: member.node)
            )
        }
    }

    /// `[partial`: quoted names, and for an array, its selectors.
    private func bracketItems(base: Int, partial: String, start: Int) -> [Item] {
        guard let nodes = nodes(endingAt: base) else { return [] }
        let range = NSRange(location: start, length: caret - start)
        var items = ranked(members(of: nodes), matching: partial).map { member in
            Item(
                label: member.key,
                insertText: "'" + Self.escaped(member.key, quote: "'") + "']",
                replacementRange: range,
                detail: detail(of: member.node)
            )
        }
        if partial.isEmpty, nodes.contains(where: Self.isArray) {
            items += Self.arraySelectors(prefix: "", replacing: range)
        }
        return items
    }

    /// After a whole segment: `.name` for each member and, for an array, its selectors.
    private func segmentItems(for nodes: [JSONNode], prefix: String) -> [Item] {
        let range = NSRange(location: caret, length: 0)
        var items = members(of: nodes).map { member in
            let text = prefix + Self.accessor(member.key)
            return Item(label: text, insertText: text, replacementRange: range, detail: detail(of: member.node))
        }
        if nodes.contains(where: Self.isArray) {
            items += Self.arraySelectors(prefix: prefix + "[", replacing: range)
        }
        return items
    }

    /// At the start, where a query may leave out its `$`: the root's members.
    private func rootItems(partial: String) -> [Item] {
        guard let root = document?.root else { return [] }
        guard !partial.isEmpty else { return segmentItems(for: [root], prefix: "$") }
        let range = NSRange(location: 0, length: caret)
        return ranked(members(of: [root]), matching: partial).map { member in
            let text = Self.isShorthand(member.key) ? member.key : "$" + Self.bracketed(member.key)
            return Item(label: member.key, insertText: text, replacementRange: range, detail: detail(of: member.node))
        }
    }

    /// Where an expression can start within a filter: the tested elements' members as `@.name`,
    /// then the functions.
    private func filterItems(partial: String, start: Int) -> [Item] {
        guard let filter = enclosingFilter(of: start) else { return [] }
        let range = NSRange(location: start, length: caret - start)
        var items: [Item] = []
        if let elements = filterElements(bracket: filter) {
            items = ranked(members(of: elements), matching: partial).map { member in
                let text = "@" + Self.accessor(member.key)
                return Item(label: text, insertText: text, replacementRange: range, detail: detail(of: member.node))
            }
        }
        items += FilterCompletion.ranked(Self.functions, by: \.name, matching: partial).map { $0.item(replacing: range) }
        return items
    }

    // MARK: Evaluation

    /// The values the path ending at `end` selects, or nil when there's no document or the path
    /// doesn't parse.
    private func nodes(endingAt end: Int) -> [JSONNode]? {
        guard let document else { return nil }
        let start = scan.pathStart(endingAt: end) { Self.isNameUnit($0) || $0 == Unit.dot || $0 == Unit.star }
        let contexts: [JSONNode]
        let path = scan.string(start..<end)
        if start > 0, units[start - 1] == Unit.dollar {
            contexts = [document.root]
        } else if start > 0, units[start - 1] == Unit.at {
            // Evaluated from each tested element as if it were the root.
            guard let filter = enclosingFilter(of: start - 1), let elements = filterElements(bracket: filter) else { return nil }
            contexts = elements
        } else if start == 0 {
            // A query that leaves out its `$`, which `JSONPath` reads as starting at the root.
            guard !path.isEmpty else { return [document.root] }
            return (try? JSONPath(path))?.evaluate(document.root)
        } else {
            return nil
        }
        guard let query = try? JSONPath("$" + path) else { return nil }
        var nodes: [JSONNode] = []
        for context in contexts.prefix(Self.maximumContexts) {
            nodes += query.evaluate(context)
            if nodes.count >= Self.maximumNodes { break }
        }
        return nodes
    }

    /// The innermost bracket open at `index`, if it's a filter.
    private func enclosingFilter(of index: Int) -> Int? {
        guard let bracket = scan.enclosingBracket(of: index) else { return nil }
        var next = bracket + 1
        while next < units.count, units[next] == Unit.space || units[next] == Unit.tab {
            next += 1
        }
        return next < units.count && units[next] == Unit.question ? bracket : nil
    }

    /// The values a filter tests: the children of what the path before it selects.
    private func filterElements(bracket: Int) -> [JSONNode]? {
        nodes(endingAt: bracket).map { $0.flatMap(\.children) }
    }

    // MARK: Members

    private struct Member {
        let key: String
        let node: JSONNode
    }

    /// The members of the objects among `nodes`, each name once, in the order first seen.
    private func members(of nodes: [JSONNode]) -> [Member] {
        var seen = Set<String>()
        var members: [Member] = []
        for node in nodes.prefix(Self.maximumNodes) {
            guard case .object(let objectMembers) = node.value else { continue }
            for member in objectMembers where seen.insert(member.key).inserted {
                members.append(Member(key: member.key, node: member.node))
            }
        }
        return members
    }

    /// The members of every object below `nodes`, the shallowest first.
    private func descendantMembers(of nodes: [JSONNode]) -> [Member] {
        var seen = Set<String>()
        var members: [Member] = []
        var queue = nodes
        var index = 0
        while index < queue.count, index < Self.maximumDescendants {
            let node = queue[index]
            index += 1
            switch node.value {
            case .object(let objectMembers):
                for member in objectMembers {
                    if seen.insert(member.key).inserted {
                        members.append(Member(key: member.key, node: member.node))
                    }
                    queue.append(member.node)
                }
            case .array(let elements):
                queue += elements
            case .string, .number, .bool, .null:
                break
            }
        }
        return members
    }

    private func ranked(_ members: [Member], matching partial: String) -> [Member] {
        FilterCompletion.ranked(members, by: \.key, matching: partial)
    }

    /// A value's kind for a container, or a scalar as it was sent.
    private func detail(of node: JSONNode) -> String {
        switch node.value {
        case .object: return "object"
        case .array: return "array"
        case .string, .number, .bool, .null:
            guard let document else { return "" }
            // Enough bytes for the preview, without copying a long string whole.
            let range = node.range.lowerBound..<min(node.range.upperBound, node.range.lowerBound + 256)
            let text = String(decoding: document.bytes[range], as: UTF8.self)
            return FilterCompletion.preview(text + (range.count < node.range.count ? "…" : ""))
        }
    }

    // MARK: Syntax

    private static func arraySelectors(prefix: String, replacing range: NSRange) -> [Item] {
        [
            Item(label: "[*]", insertText: prefix + "*]", replacementRange: range, summary: "Every element."),
            Item(label: "[0]", insertText: prefix + "0]", replacementRange: range, summary: "The first element."),
            Item(label: "[-1]", insertText: prefix + "-1]", replacementRange: range, summary: "The last element."),
            Item(label: "[?…]", insertText: prefix + "?@.", replacementRange: range, summary: "The elements that match a condition.")
        ]
    }

    private static func isArray(_ node: JSONNode) -> Bool {
        if case .array = node.value { return true }
        return false
    }

    /// The characters of a member name written after a dot, as `JSONPath` reads them.
    static func isNameUnit(_ unit: UInt16) -> Bool {
        Unit.isLetter(unit) || Unit.isDigit(unit) || unit == 0x5F || unit == 0x2D || unit >= 0x80
    }

    /// Whether `key` can be written after a dot.
    static func isShorthand(_ key: String) -> Bool {
        guard let first = key.utf16.first, Unit.isLetter(first) || first == 0x5F || first >= 0x80 else { return false }
        return key.utf16.allSatisfy(isNameUnit)
    }

    /// `.key`, or `['key']` for a name that can't follow a dot.
    static func accessor(_ key: String) -> String {
        isShorthand(key) ? "." + key : bracketed(key)
    }

    static func bracketed(_ key: String) -> String {
        "['" + escaped(key, quote: "'") + "']"
    }

    /// `key` for a string literal in `quote`s.
    static func escaped(_ key: String, quote: Character) -> String {
        var result = ""
        for character in key {
            switch character {
            case "\\": result += "\\\\"
            case quote: result += "\\" + String(quote)
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1, scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.append(character)
                }
            }
        }
        return result
    }
}

// MARK: - XPath

/// Completes an XPath expression: element names after `/` and `//`, attribute names after `@`,
/// and within a predicate or where an expression starts, the names the context holds and the core
/// functions.
nonisolated struct XPathCompletion {
    typealias Item = FilterCompletion.Item
    typealias Unit = FilterCompletion.Unit

    static let functions: [FilterCompletion.Function] = [
        .init(name: "text", parameters: "()", summary: "The node's text."),
        .init(name: "node", parameters: "()", summary: "Any node."),
        .init(name: "count", parameters: "(nodes)", summary: "The number of nodes."),
        .init(name: "contains", parameters: "(string, substring)", summary: "Whether the first string contains the second."),
        .init(name: "starts-with", parameters: "(string, prefix)", summary: "Whether the first string starts with the second."),
        .init(name: "normalize-space", parameters: "(string)", summary: "The string without leading, trailing or repeated spaces."),
        .init(name: "string-length", parameters: "(string)", summary: "The number of characters in the string."),
        .init(name: "substring", parameters: "(string, start, length)", summary: "Part of the string, counting from 1."),
        .init(name: "concat", parameters: "(string, string, …)", summary: "The strings joined together."),
        .init(name: "translate", parameters: "(string, from, to)", summary: "The string with characters replaced."),
        .init(name: "string", parameters: "(value)", summary: "The value as a string."),
        .init(name: "number", parameters: "(value)", summary: "The value as a number."),
        .init(name: "sum", parameters: "(nodes)", summary: "The total of the nodes’ values."),
        .init(name: "not", parameters: "(condition)", summary: "Whether the condition is false."),
        .init(name: "name", parameters: "(node)", summary: "The node’s name."),
        .init(name: "local-name", parameters: "(node)", summary: "The node’s name without its prefix."),
        .init(name: "position", parameters: "()", summary: "The node’s position, counting from 1."),
        .init(name: "last", parameters: "()", summary: "The number of nodes being tested."),
        .init(name: "true", parameters: "()", summary: "True."),
        .init(name: "false", parameters: "()", summary: "False.")
    ]

    /// The node tests offered after `/` with the element names.
    private static let nodeTests = functions.filter { $0.name == "text" || $0.name == "node" }

    private static let maximumContexts = 2_000
    private static let maximumNodes = 5_000
    private static let maximumDescendants = 50_000

    private let scan: FilterCompletion.Scan
    private let document: XMLDocument?
    private var units: [UInt16] { scan.units }
    private var caret: Int { units.count }

    static func items(for text: String, caret: Int, document: XMLDocument?) -> [Item] {
        let units = Array(text.utf16)
        guard (0...units.count).contains(caret) else { return [] }
        let completion = XPathCompletion(
            scan: FilterCompletion.Scan(Array(units[..<caret]), backslashEscapes: false),
            document: document
        )
        return Array(completion.items().prefix(FilterCompletion.maximumItems))
    }

    private func items() -> [Item] {
        guard scan.openQuote == nil else { return [] }
        let start = scan.partialStart(isNameUnit: Self.isNameUnit)
        let partial = scan.string(start..<caret)
        let range = NSRange(location: start, length: caret - start)
        let previous = start > 0 ? units[start - 1] : nil
        switch previous {
        case Unit.at:
            return attributeItems(at: start - 1, partial: partial, range: range)
        case Unit.slash:
            let isDescendant = start >= 2 && units[start - 2] == Unit.slash
            guard let base = nodes(endingAt: isDescendant ? start - 2 : start - 1) else {
                return ranked(Self.nodeTests, partial).map { $0.item(replacing: range) }
            }
            let elements = isDescendant ? descendantElements(of: base) : childElements(of: base)
            return elementItems(elements, partial: partial, range: range)
                + ranked(Self.nodeTests, partial).map { $0.item(replacing: range) }
        case nil, Unit.leftBracket, 0x28, 0x2C, Unit.space, 0x3D, 0x3C, 0x3E, 0x21, 0x7C, 0x2B:
            // An expression starts here: at the start, after `[`, `(`, `,`, a space or an operator.
            return expressionItems(start: start, partial: partial, range: range)
        default:
            return []
        }
    }

    // MARK: Contexts

    /// `@partial`: the attributes of what the step or predicate before it tests.
    private func attributeItems(at index: Int, partial: String, range: NSRange) -> [Item] {
        let nodes: [XMLNode]?
        if index > 0, units[index - 1] == Unit.slash {
            if index > 1, units[index - 2] == Unit.slash {
                nodes = self.nodes(endingAt: index - 2).map { $0 + descendantElements(of: $0) }
            } else {
                nodes = self.nodes(endingAt: index - 1)
            }
        } else if let bracket = scan.enclosingBracket(of: index) {
            nodes = self.nodes(endingAt: bracket)
        } else {
            nodes = nil
        }
        guard let nodes else { return [] }
        return FilterCompletion.ranked(attributes(of: nodes), by: \.name, matching: partial).map { attribute in
            Item(label: attribute.name, insertText: attribute.name, replacementRange: range, detail: attribute.detail)
        }
    }

    /// Where an expression starts: in a predicate, the tested nodes' children and attributes; at
    /// the top level, the root element. Then the functions.
    private func expressionItems(start: Int, partial: String, range: NSRange) -> [Item] {
        var items: [Item] = []
        if let bracket = scan.enclosingBracket(of: start) {
            if let tested = nodes(endingAt: bracket) {
                items = elementItems(childElements(of: tested), partial: partial, range: range)
                items += FilterCompletion.ranked(attributes(of: tested), by: \.name, matching: partial).map { attribute in
                    Item(label: "@" + attribute.name, insertText: "@" + attribute.name, replacementRange: range, detail: attribute.detail)
                }
            }
        } else if let document {
            items = elementItems(childElements(of: [document]), partial: partial, range: range)
        }
        return items + ranked(Self.functions, partial).map { $0.item(replacing: range) }
    }

    // MARK: Evaluation

    /// The nodes the path ending at `end` selects: from the document for an absolute path or one
    /// at the top level, or from each node a predicate tests for a path inside it.
    private func nodes(endingAt end: Int) -> [XMLNode]? {
        guard let document else { return nil }
        let start = scan.pathStart(endingAt: end) { unit in
            Self.isNameUnit(unit) || unit == Unit.slash || unit == Unit.at || unit == Unit.star
                || unit == Unit.dot || unit == Unit.colon
        }
        let path = scan.string(start..<end)
        let contexts: [XMLNode]
        if path.hasPrefix("/") {
            contexts = [document]
        } else if let bracket = scan.enclosingBracket(of: start) {
            guard let tested = nodes(endingAt: bracket) else { return nil }
            contexts = tested
        } else {
            contexts = [document]
        }
        guard !path.isEmpty else { return contexts }
        guard path != "/" else { return [document] }
        var nodes: [XMLNode] = []
        for context in contexts.prefix(Self.maximumContexts) {
            guard let selected = try? context.nodes(forXPath: path) else { return nil }
            nodes += selected
            if nodes.count >= Self.maximumNodes { break }
        }
        return nodes
    }

    // MARK: Names

    private func childElements(of nodes: [XMLNode]) -> [XMLElement] {
        nodes.prefix(Self.maximumNodes).flatMap { node in
            (node.children ?? []).compactMap { $0 as? XMLElement }
        }
    }

    /// Every element below `nodes`, the shallowest first.
    private func descendantElements(of nodes: [XMLNode]) -> [XMLNode] {
        var queue: [XMLNode] = childElements(of: nodes)
        var index = 0
        while index < queue.count, queue.count < Self.maximumDescendants {
            queue += (queue[index].children ?? []).filter { $0.kind == .element }
            index += 1
        }
        return queue
    }

    /// Each element name once, in the order first seen, with a leaf element's text.
    private func elementItems(_ elements: [XMLNode], partial: String, range: NSRange) -> [Item] {
        var seen = Set<String>()
        var named: [(name: String, element: XMLNode)] = []
        for element in elements {
            guard let name = element.name, seen.insert(name).inserted else { continue }
            named.append((name, element))
        }
        return FilterCompletion.ranked(named, by: \.name, matching: partial).map { entry in
            let isLeaf = !(entry.element.children ?? []).contains { $0.kind == .element }
            let text = isLeaf ? entry.element.stringValue.map { FilterCompletion.preview($0) } : nil
            return Item(
                label: entry.name,
                insertText: entry.name,
                replacementRange: range,
                detail: text?.isEmpty == false ? text : nil
            )
        }
    }

    private struct Attribute {
        let name: String
        let detail: String?
    }

    /// The attributes of the elements among `nodes`, each name once, with its first value.
    private func attributes(of nodes: [XMLNode]) -> [Attribute] {
        var seen = Set<String>()
        var attributes: [Attribute] = []
        for node in nodes.prefix(Self.maximumNodes) {
            for attribute in (node as? XMLElement)?.attributes ?? [] {
                guard let name = attribute.name, seen.insert(name).inserted else { continue }
                attributes.append(Attribute(name: name, detail: attribute.stringValue.map { "\"" + FilterCompletion.preview($0) + "\"" }))
            }
        }
        return attributes
    }

    private func ranked(_ functions: [FilterCompletion.Function], _ partial: String) -> [FilterCompletion.Function] {
        FilterCompletion.ranked(functions, by: \.name, matching: partial)
    }

    /// The characters of an element or attribute name, leaving out `.` and `:`, which also
    /// separate steps and axes.
    static func isNameUnit(_ unit: UInt16) -> Bool {
        Unit.isLetter(unit) || Unit.isDigit(unit) || unit == 0x5F || unit == 0x2D || unit >= 0x80
    }
}
