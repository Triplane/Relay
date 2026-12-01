import Foundation

/// The outline of a GraphQL document: its operations, with their variable definitions, and its
/// fragments. Parsed fault-tolerantly, since it runs while the user is typing: unbalanced braces
/// and missing names still give whatever can be read. Pure, so it's unit-tested.
nonisolated struct GraphQLDocument: Equatable, Sendable {
    var operations: [GraphQLOperation]
    var fragments: [GraphQLFragmentDefinition]

    /// The names of the named operations, in document order.
    var namedOperations: [String] {
        operations.compactMap(\.name)
    }

    /// The operation whose text contains a UTF-16 offset, its ends included.
    func operation(at utf16Offset: Int) -> GraphQLOperation? {
        operations.first { $0.range.location <= utf16Offset && utf16Offset <= NSMaxRange($0.range) }
    }

    func operation(named name: String) -> GraphQLOperation? {
        operations.first { $0.name == name }
    }

    func fragment(named name: String) -> GraphQLFragmentDefinition? {
        fragments.first { $0.name == name }
    }

    static func parse(_ text: String) -> GraphQLDocument {
        let units = Array(text.utf16)
        var parser = GraphQLDocumentParser(units: units, tokens: GraphQLLexer.tokenize(units).filter { $0.kind != .comment })
        return parser.parseDocument()
    }
}

nonisolated struct GraphQLOperation: Equatable, Sendable {
    var name: String?
    var type: GraphQLOperationType
    var variables: [GraphQLVariableDefinition]
    /// The UTF-16 range from the operation's first token to its closing brace, or to the end of
    /// the document when it isn't closed.
    var range: NSRange

    func variable(named name: String) -> GraphQLVariableDefinition? {
        variables.first { $0.name == name }
    }
}

nonisolated struct GraphQLVariableDefinition: Equatable, Sendable {
    /// The name without its `$`.
    var name: String
    /// The type as written, without whitespace, such as `[ID!]!`.
    var typeText: String
    var type: GraphQLTypeRef?
    /// The default value as GraphQL text, such as `"EMPIRE"` or `10`.
    var defaultValue: String?
}

nonisolated struct GraphQLFragmentDefinition: Equatable, Sendable {
    var name: String
    var typeCondition: String?
    var range: NSRange
}

/// Walks the tokens of a document, definition by definition.
private nonisolated struct GraphQLDocumentParser {
    let units: [UInt16]
    let tokens: [GraphQLToken]
    var index = 0

    init(units: [UInt16], tokens: [GraphQLToken]) {
        self.units = units
        self.tokens = tokens
    }

    private var current: GraphQLToken? {
        index < tokens.count ? tokens[index] : nil
    }

    mutating func parseDocument() -> GraphQLDocument {
        var operations: [GraphQLOperation] = []
        var fragments: [GraphQLFragmentDefinition] = []
        while let token = current {
            if token.isPunctuator("{") {
                let end = skipSelectionSet()
                operations.append(GraphQLOperation(name: nil, type: .query, variables: [], range: range(from: token.range.location, to: end)))
            } else if token.kind == .name, let type = GraphQLOperationType(rawValue: token.text) {
                operations.append(parseOperation(type: type, start: token.range.location))
            } else if token.isName("fragment") {
                if let fragment = parseFragment(start: token.range.location) {
                    fragments.append(fragment)
                }
            } else {
                index += 1
            }
        }
        return GraphQLDocument(operations: operations, fragments: fragments)
    }

    private mutating func parseOperation(type: GraphQLOperationType, start: Int) -> GraphQLOperation {
        index += 1
        var name: String?
        if let token = current, token.kind == .name, !startsDefinition(at: index) {
            name = token.text
            index += 1
        }
        var variables: [GraphQLVariableDefinition] = []
        if let token = current, token.isPunctuator("(") {
            variables = parseVariableDefinitions()
        }
        skipDirectives()
        var end = tokens[max(0, index - 1)].end
        if let token = current, token.isPunctuator("{") {
            end = skipSelectionSet()
        }
        return GraphQLOperation(name: name, type: type, variables: variables, range: range(from: start, to: end))
    }

    private mutating func parseFragment(start: Int) -> GraphQLFragmentDefinition? {
        index += 1
        guard let nameToken = current, nameToken.kind == .name, !startsDefinition(at: index) else { return nil }
        index += 1
        var typeCondition: String?
        if let token = current, token.isName("on") {
            index += 1
            if let token = current, token.kind == .name, !startsDefinition(at: index) {
                typeCondition = token.text
                index += 1
            }
        }
        skipDirectives()
        var end = tokens[max(0, index - 1)].end
        if let token = current, token.isPunctuator("{") {
            end = skipSelectionSet()
        }
        return GraphQLFragmentDefinition(name: nameToken.text, typeCondition: typeCondition, range: range(from: start, to: end))
    }

    /// Reads `($a: Int = 1, $b: [ID!]! @dir)`, stopping at the closing parenthesis or anything
    /// that can't be part of the definitions.
    private mutating func parseVariableDefinitions() -> [GraphQLVariableDefinition] {
        index += 1
        var variables: [GraphQLVariableDefinition] = []
        while let token = current {
            if token.isPunctuator(")") {
                index += 1
                break
            }
            if token.isPunctuator("{") || startsDefinition(at: index) { break }
            guard token.isPunctuator("$") else {
                index += 1
                continue
            }
            index += 1
            guard let nameToken = current, nameToken.kind == .name, nameToken.range.location == token.end else { continue }
            index += 1
            var typeText = ""
            if let colon = current, colon.isPunctuator(":") {
                index += 1
                while let typeToken = current,
                      typeToken.kind == .name || typeToken.isPunctuator("[") || typeToken.isPunctuator("]") || typeToken.isPunctuator("!") {
                    if typeToken.kind == .name, !typeText.isEmpty, !typeText.hasSuffix("[") { break }
                    typeText += typeToken.text
                    index += 1
                }
            }
            var defaultValue: String?
            if let equals = current, equals.isPunctuator("=") {
                index += 1
                defaultValue = readValueText()
            }
            skipDirectives()
            variables.append(GraphQLVariableDefinition(
                name: nameToken.text,
                typeText: typeText,
                type: GraphQLTypeRef.parse(typeText),
                defaultValue: defaultValue
            ))
        }
        return variables
    }

    /// The source text of one value: a scalar, an enum value, or a balanced list or object.
    private mutating func readValueText() -> String? {
        guard let first = current else { return nil }
        if first.isPunctuator("[") || first.isPunctuator("{") {
            var depth = 0
            var last = first
            while let token = current {
                if token.isPunctuator("[") || token.isPunctuator("{") { depth += 1 }
                if token.isPunctuator("]") || token.isPunctuator("}") { depth -= 1 }
                if token.isPunctuator(")") && depth > 0 { break }
                last = token
                index += 1
                if depth == 0 { break }
            }
            return text(from: first.range.location, to: last.end)
        }
        if first.isPunctuator("$") {
            index += 1
            if let name = current, name.kind == .name {
                index += 1
                return text(from: first.range.location, to: name.end)
            }
            return "$"
        }
        guard first.kind != .punctuator else { return nil }
        index += 1
        return first.text
    }

    private mutating func skipDirectives() {
        while let token = current, token.isPunctuator("@") {
            index += 1
            if let name = current, name.kind == .name { index += 1 }
            if let open = current, open.isPunctuator("(") {
                skipBalanced(open: "(", close: ")")
            }
        }
    }

    /// Skips a balanced `( … )`, stopping early at a brace so a missing `)` doesn't swallow the
    /// selection set.
    private mutating func skipBalanced(open: String, close: String) {
        var depth = 0
        while let token = current {
            if token.isPunctuator(open) { depth += 1 }
            if token.isPunctuator(close) {
                depth -= 1
                if depth == 0 {
                    index += 1
                    return
                }
            }
            if startsDefinition(at: index) { return }
            index += 1
        }
    }

    /// Skips a selection set from its opening brace and returns the offset after its closing
    /// brace, or the end of the text when it isn't closed. A definition keyword at the start of a
    /// line ends an unclosed selection set, so an operation still being typed doesn't swallow the
    /// ones after it.
    private mutating func skipSelectionSet() -> Int {
        var depth = 0
        var end = units.count
        while let token = current {
            if depth > 0, startsDefinition(at: index) {
                end = tokens[index - 1].end
                return end
            }
            if token.isPunctuator("{") { depth += 1 }
            if token.isPunctuator("}") {
                depth -= 1
                if depth == 0 {
                    index += 1
                    return token.end
                }
            }
            index += 1
        }
        return end
    }

    /// Whether `token` is `query`, `mutation`, `subscription` or `fragment` at the very start of
    /// a line, followed by something that begins a definition.
    private func startsDefinition(at position: Int) -> Bool {
        guard position < tokens.count else { return false }
        let token = tokens[position]
        guard token.kind == .name,
              GraphQLOperationType(rawValue: token.text) != nil || token.text == "fragment" else { return false }
        let location = token.range.location
        guard location == 0 || units[location - 1] == 0x0A || units[location - 1] == 0x0D else { return false }
        guard position + 1 < tokens.count else { return true }
        let next = tokens[position + 1]
        return next.kind == .name || next.isPunctuator("{") || next.isPunctuator("(") || next.isPunctuator("@")
    }

    private func text(from start: Int, to end: Int) -> String {
        String(utf16CodeUnits: Array(units[start..<end]), count: end - start)
    }

    private func range(from start: Int, to end: Int) -> NSRange {
        NSRange(location: start, length: max(0, end - start))
    }
}
