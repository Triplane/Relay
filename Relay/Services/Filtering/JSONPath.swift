import Foundation

/// A JSONPath query (RFC 9535) over a `JSONDocument`: name, wildcard, index, slice and filter
/// selectors, unions, descendant segments, comparisons, `&&` / `||` / `!`, and the standard
/// functions `length`, `count`, `match`, `search` and `value`.
///
/// It's lenient where that's harmless: the leading `$` may be left out (`store.book` is
/// `$.store.book`), member names may contain `-`, a filter may be written `?(…)` as older
/// implementations do, and a non-singular query in a comparison compares as its only node, or as
/// nothing. Pure and safe off the main actor.
nonisolated struct JSONPath: Sendable {
    nonisolated struct ParseError: Error, Equatable {
        let message: String
        /// Where in the expression it went wrong, counted in characters from 1.
        let column: Int
        /// Whether it went wrong only because the expression ended too soon (`$.a.`, `$[?@.a ==`),
        /// so typing more could make it valid.
        var isIncomplete = false

        /// The message with its column, as the filter bar shows it.
        var summary: String {
            "\(message) (column \(column))"
        }
    }

    let segments: [Segment]

    /// Whether the query names at most one value, using only names and indexes, so its result is
    /// shown as that value rather than a list.
    var isSingular: Bool {
        segments.allSatisfy(\.isSingular)
    }

    init(_ expression: String) throws(ParseError) {
        var parser = Parser(expression)
        segments = try parser.parseQuery()
    }

    /// The nodes the query selects from `root`, in document order.
    func evaluate(_ root: JSONNode) -> [JSONNode] {
        let context = EvaluationContext(root: root)
        return context.apply(segments, to: [root])
    }

    // MARK: - Syntax

    nonisolated enum Segment: Sendable {
        case child([Selector])
        case descendant([Selector])

        var isSingular: Bool {
            guard case .child(let selectors) = self, selectors.count == 1 else { return false }
            switch selectors[0] {
            case .name, .index: return true
            case .wildcard, .slice, .filter: return false
            }
        }
    }

    nonisolated enum Selector: Sendable {
        case name(String)
        case wildcard
        case index(Int)
        case slice(start: Int?, end: Int?, step: Int?)
        case filter(LogicalExpression)
    }

    nonisolated struct Query: Sendable {
        /// Starts at the filter's current node (`@`) rather than the root (`$`).
        let isRelative: Bool
        let segments: [Segment]
    }

    nonisolated indirect enum LogicalExpression: Sendable {
        case or([LogicalExpression])
        case and([LogicalExpression])
        case not(LogicalExpression)
        case comparison(Operand, ComparisonOperator, Operand)
        /// A query that selects anything, or a function that's true or gives a value.
        case test(Operand)
    }

    nonisolated enum ComparisonOperator: String, Sendable {
        case equal = "=="
        case notEqual = "!="
        case less = "<"
        case lessOrEqual = "<="
        case greater = ">"
        case greaterOrEqual = ">="
    }

    nonisolated indirect enum Operand: Sendable {
        case literal(JSONNode.Value)
        case query(Query)
        case function(name: String, arguments: [Operand])
        case logical(LogicalExpression)
    }

    static let functionNames: Set<String> = ["length", "count", "match", "search", "value"]
}

// MARK: - Parser

private nonisolated struct Parser {
    typealias ParseError = JSONPath.ParseError
    typealias Selector = JSONPath.Selector
    typealias Segment = JSONPath.Segment
    typealias Operand = JSONPath.Operand
    typealias LogicalExpression = JSONPath.LogicalExpression

    private let scalars: [Unicode.Scalar]
    private var index = 0
    /// How many characters were put in front of what was typed: a `$`, or `$.`.
    private let prefixLength: Int

    init(_ expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = Array(trimmed.unicodeScalars)
        // A query typed without its root reads as starting at the root.
        var prefix: [Unicode.Scalar] = []
        if let first = scalars.first, first != "$" {
            prefix = first == "." || first == "[" ? ["$"] : ["$", "."]
        }
        self.scalars = prefix + scalars
        self.prefixLength = prefix.count
    }

    private var current: Unicode.Scalar? {
        index < scalars.count ? scalars[index] : nil
    }

    private func peek(_ offset: Int) -> Unicode.Scalar? {
        index + offset < scalars.count ? scalars[index + offset] : nil
    }

    /// An error here, incomplete when it's at the end of the expression unless `isIncomplete` says.
    private func error(_ message: String, isIncomplete: Bool? = nil) -> ParseError {
        ParseError(message: message, column: max(1, index - prefixLength + 1), isIncomplete: isIncomplete ?? (current == nil))
    }

    private func describeCurrent() -> String {
        current.map { "Unexpected “\(Character($0))”" } ?? "Unexpected end"
    }

    private mutating func skipBlanks() {
        while let scalar = current, scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
            index += 1
        }
    }

    private mutating func consume(_ string: String) -> Bool {
        let expected = Array(string.unicodeScalars)
        guard index + expected.count <= scalars.count,
              Array(scalars[index..<index + expected.count]) == expected else { return false }
        index += expected.count
        return true
    }

    mutating func parseQuery() throws(ParseError) -> [Segment] {
        guard consume("$") else { throw error("A query starts with “$”") }
        let segments = try parseSegments()
        skipBlanks()
        guard current == nil else { throw error(describeCurrent()) }
        return segments
    }

    /// Segments up to the first thing that can't continue a query.
    private mutating func parseSegments() throws(ParseError) -> [Segment] {
        var segments: [Segment] = []
        while true {
            let start = index
            skipBlanks()
            if consume("..") {
                if current == "[" {
                    segments.append(.descendant(try parseBracketed()))
                } else if consume("*") {
                    segments.append(.descendant([.wildcard]))
                } else if let name = parseMemberName() {
                    segments.append(.descendant([.name(name)]))
                } else {
                    throw error("Expected a name, “*” or “[” after “..”")
                }
            } else if consume(".") {
                if consume("*") {
                    segments.append(.child([.wildcard]))
                } else if let name = parseMemberName() {
                    segments.append(.child([.name(name)]))
                } else {
                    throw error("Expected a name or “*” after “.”")
                }
            } else if current == "[" {
                segments.append(.child(try parseBracketed()))
            } else {
                index = start
                return segments
            }
        }
    }

    private static func isNameFirst(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || (scalar.value >= 0x80) || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
        isNameFirst(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
    }

    private mutating func parseMemberName() -> String? {
        guard let first = current, Self.isNameFirst(first) else { return nil }
        var name = String.UnicodeScalarView()
        while let scalar = current, Self.isNameCharacter(scalar) {
            name.append(scalar)
            index += 1
        }
        return String(name)
    }

    private mutating func parseBracketed() throws(ParseError) -> [Selector] {
        _ = consume("[")
        var selectors: [Selector] = []
        while true {
            skipBlanks()
            selectors.append(try parseSelector())
            skipBlanks()
            if consume(",") { continue }
            if consume("]") { return selectors }
            throw error("Expected “,” or “]”")
        }
    }

    private mutating func parseSelector() throws(ParseError) -> Selector {
        switch current {
        case "'", "\"":
            return .name(try parseStringLiteral())
        case "*":
            index += 1
            return .wildcard
        case "?":
            index += 1
            skipBlanks()
            return .filter(try parseOr())
        default:
            let start = try parseInteger()
            skipBlanks()
            guard consume(":") else {
                guard let start else { throw error(describeCurrent()) }
                return .index(start)
            }
            skipBlanks()
            let end = try parseInteger()
            skipBlanks()
            var step: Int?
            if consume(":") {
                skipBlanks()
                step = try parseInteger()
            }
            return .slice(start: start, end: end, step: step)
        }
    }

    /// An integer, or nil when there's none here.
    private mutating func parseInteger() throws(ParseError) -> Int? {
        let start = index
        _ = consume("-")
        var digits = ""
        while let scalar = current, ("0"..."9").contains(scalar) {
            digits.unicodeScalars.append(scalar)
            index += 1
        }
        guard !digits.isEmpty else {
            index = start
            return nil
        }
        let text = String(String.UnicodeScalarView(scalars[start..<index]))
        guard let value = Int(text) else { throw error("Number out of range", isIncomplete: false) }
        return value
    }

    private mutating func parseStringLiteral() throws(ParseError) -> String {
        guard let quote = current else { throw error("Expected a string") }
        index += 1
        var value = String.UnicodeScalarView()
        while let scalar = current {
            index += 1
            if scalar == quote { return String(value) }
            guard scalar == "\\" else {
                value.append(scalar)
                continue
            }
            guard let escape = current else { break }
            index += 1
            switch escape {
            case "b": value.append("\u{08}")
            case "f": value.append("\u{0C}")
            case "n": value.append("\n")
            case "r": value.append("\r")
            case "t": value.append("\t")
            case "/", "\\", "'", "\"": value.append(escape)
            case "u":
                var code = try parseHexQuad()
                if (0xD800...0xDBFF).contains(code), current == "\\", peek(1) == "u" {
                    index += 2
                    let low = try parseHexQuad()
                    guard (0xDC00...0xDFFF).contains(low) else { throw error("Invalid surrogate pair") }
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                }
                guard let scalar = Unicode.Scalar(code) else { throw error("Invalid escape") }
                value.append(scalar)
            default:
                throw error("Invalid escape “\\\(Character(escape))”")
            }
        }
        throw error("Unterminated string")
    }

    private mutating func parseHexQuad() throws(ParseError) -> UInt32 {
        var code: UInt32 = 0
        for _ in 0..<4 {
            guard let scalar = current, let digit = Character(scalar).hexDigitValue else {
                throw error("Expected four hex digits")
            }
            code = code << 4 | UInt32(digit)
            index += 1
        }
        return code
    }

    // MARK: Filters

    private mutating func parseOr() throws(ParseError) -> LogicalExpression {
        var operands = [try parseAnd()]
        while true {
            skipBlanks()
            guard consume("||") else { break }
            skipBlanks()
            operands.append(try parseAnd())
        }
        return operands.count == 1 ? operands[0] : .or(operands)
    }

    private mutating func parseAnd() throws(ParseError) -> LogicalExpression {
        var operands = [try parseBasic()]
        while true {
            skipBlanks()
            guard consume("&&") else { break }
            skipBlanks()
            operands.append(try parseBasic())
        }
        return operands.count == 1 ? operands[0] : .and(operands)
    }

    private mutating func parseBasic() throws(ParseError) -> LogicalExpression {
        if current == "!", peek(1) != "=" {
            index += 1
            skipBlanks()
            return .not(try parseBasic())
        }
        if consume("(") {
            skipBlanks()
            let expression = try parseOr()
            skipBlanks()
            guard consume(")") else { throw error("Expected “)”") }
            return expression
        }
        let left = try parseOperand()
        skipBlanks()
        if let comparison = parseComparisonOperator() {
            skipBlanks()
            let right = try parseOperand()
            return .comparison(left, comparison, right)
        }
        guard case .literal = left else { return .test(left) }
        throw error("Expected a comparison after a literal")
    }

    private mutating func parseComparisonOperator() -> JSONPath.ComparisonOperator? {
        for comparison in [JSONPath.ComparisonOperator.equal, .notEqual, .lessOrEqual, .greaterOrEqual, .less, .greater]
            where consume(comparison.rawValue) {
            return comparison
        }
        return nil
    }

    private mutating func parseOperand() throws(ParseError) -> Operand {
        guard let scalar = current else { throw error("Unexpected end") }
        switch scalar {
        case "@", "$":
            index += 1
            return .query(JSONPath.Query(isRelative: scalar == "@", segments: try parseSegments()))
        case "'", "\"":
            return .literal(.string(try parseStringLiteral()))
        case "-", "0"..."9":
            return .literal(.number(try parseNumberLiteral()))
        default:
            if consume("true") { return .literal(.bool(true)) }
            if consume("false") { return .literal(.bool(false)) }
            if consume("null") { return .literal(.null) }
            if ("a"..."z").contains(scalar) {
                return try parseFunction()
            }
            throw error(describeCurrent())
        }
    }

    private mutating func parseNumberLiteral() throws(ParseError) -> Double {
        let start = index
        _ = consume("-")
        func digits() -> Int {
            var count = 0
            while let scalar = current, ("0"..."9").contains(scalar) {
                index += 1
                count += 1
            }
            return count
        }
        guard digits() > 0 else { throw error("Expected a number") }
        if current == ".", let next = peek(1), ("0"..."9").contains(next) {
            index += 1
            _ = digits()
        }
        if current == "e" || current == "E" {
            index += 1
            _ = consume("+") || consume("-")
            guard digits() > 0 else { throw error("Expected an exponent") }
        }
        guard let value = Double(String(String.UnicodeScalarView(scalars[start..<index]))) else {
            throw error("Invalid number")
        }
        return value
    }

    private mutating func parseFunction() throws(ParseError) -> Operand {
        let start = index
        var name = String.UnicodeScalarView()
        while let scalar = current, ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_" {
            name.append(scalar)
            index += 1
        }
        let functionName = String(name)
        guard consume("(") else {
            // A name running to the end is a function or `true` still being typed.
            let isIncomplete = current == nil
            index = start
            throw error(describeCurrent(), isIncomplete: isIncomplete)
        }
        guard JSONPath.functionNames.contains(functionName) else {
            index = start
            throw error("Unknown function “\(functionName)”")
        }
        var arguments: [Operand] = []
        skipBlanks()
        if !consume(")") {
            while true {
                skipBlanks()
                if current == "!" || current == "(" {
                    arguments.append(.logical(try parseBasic()))
                } else {
                    arguments.append(try parseOperand())
                }
                skipBlanks()
                if consume(",") { continue }
                guard consume(")") else { throw error("Expected “,” or “)”") }
                break
            }
        }
        let expected = functionName == "match" || functionName == "search" ? 2 : 1
        guard arguments.count == expected else {
            index = start
            throw error("“\(functionName)” takes \(expected == 1 ? "one argument" : "two arguments")")
        }
        return .function(name: functionName, arguments: arguments)
    }
}

// MARK: - Evaluation

private nonisolated final class EvaluationContext {
    let root: JSONNode
    private var regularExpressions: [String: NSRegularExpression?] = [:]
    private var visited = 0

    init(root: JSONNode) {
        self.root = root
    }

    /// What an operand evaluates to: a value, nothing (a query that selects nothing, or a function
    /// given the wrong type), a list of nodes, or true or false.
    enum Result {
        case value(JSONNode.Value)
        case nothing
        case nodes([JSONNode])
        case logical(Bool)
    }

    private var isCancelled: Bool {
        visited += 1
        return visited & 0xFFF == 0 && Task.isCancelled
    }

    func apply(_ segments: [JSONPath.Segment], to nodes: [JSONNode]) -> [JSONNode] {
        var nodes = nodes
        for segment in segments {
            var next: [JSONNode] = []
            switch segment {
            case .child(let selectors):
                for node in nodes {
                    for selector in selectors {
                        next.append(contentsOf: select(selector, from: node))
                    }
                }
            case .descendant(let selectors):
                for node in nodes {
                    for descendant in descendants(of: node) {
                        for selector in selectors {
                            next.append(contentsOf: select(selector, from: descendant))
                        }
                    }
                }
            }
            if Task.isCancelled { return [] }
            nodes = next
        }
        return nodes
    }

    /// `node` and everything inside it, each before what it holds.
    private func descendants(of node: JSONNode) -> [JSONNode] {
        var result: [JSONNode] = []
        var stack = [node]
        while let next = stack.popLast() {
            if isCancelled { return [] }
            result.append(next)
            stack.append(contentsOf: next.children.reversed())
        }
        return result
    }

    private func select(_ selector: JSONPath.Selector, from node: JSONNode) -> [JSONNode] {
        switch selector {
        case .name(let name):
            guard case .object(let members) = node.value,
                  let member = members.first(where: { $0.key == name }) else { return [] }
            return [member.node]
        case .wildcard:
            return node.children
        case .index(let index):
            guard case .array(let elements) = node.value else { return [] }
            let resolved = index < 0 ? elements.count + index : index
            return elements.indices.contains(resolved) ? [elements[resolved]] : []
        case .slice(let start, let end, let step):
            guard case .array(let elements) = node.value else { return [] }
            return Self.slice(elements, start: start, end: end, step: step ?? 1)
        case .filter(let expression):
            return node.children.filter { isTrue(expression, current: $0) }
        }
    }

    /// RFC 9535's array slice.
    static func slice<Element>(_ elements: [Element], start: Int?, end: Int?, step: Int) -> [Element] {
        let length = elements.count
        guard step != 0, length > 0 else { return [] }
        func normalize(_ index: Int) -> Int { index >= 0 ? index : length + index }
        var result: [Element] = []
        if step > 0 {
            let lower = min(max(normalize(start ?? 0), 0), length)
            let upper = min(max(normalize(end ?? length), 0), length)
            var index = lower
            while index < upper {
                result.append(elements[index])
                index += step
            }
        } else {
            let upper = min(max(start.map(normalize) ?? length - 1, -1), length - 1)
            let lower = min(max(end.map(normalize) ?? -1, -1), length - 1)
            var index = upper
            while lower < index {
                result.append(elements[index])
                index += step
            }
        }
        return result
    }

    // MARK: Filters

    private func isTrue(_ expression: JSONPath.LogicalExpression, current: JSONNode) -> Bool {
        switch expression {
        case .or(let operands):
            return operands.contains { isTrue($0, current: current) }
        case .and(let operands):
            return operands.allSatisfy { isTrue($0, current: current) }
        case .not(let operand):
            return !isTrue(operand, current: current)
        case .comparison(let left, let comparison, let right):
            return compare(value(evaluate(left, current: current)), comparison, value(evaluate(right, current: current)))
        case .test(let operand):
            switch evaluate(operand, current: current) {
            case .nodes(let nodes): return !nodes.isEmpty
            case .logical(let isTrue): return isTrue
            case .value: return true
            case .nothing: return false
            }
        }
    }

    private func evaluate(_ operand: JSONPath.Operand, current: JSONNode) -> Result {
        switch operand {
        case .literal(let value):
            return .value(value)
        case .query(let query):
            return .nodes(apply(query.segments, to: [query.isRelative ? current : root]))
        case .logical(let expression):
            return .logical(isTrue(expression, current: current))
        case .function(let name, let arguments):
            let values = arguments.map { evaluate($0, current: current) }
            switch name {
            case "length":
                switch value(values[0]) {
                case .value(.string(let string)): return .value(.number(Double(string.unicodeScalars.count)))
                case .value(.array(let elements)): return .value(.number(Double(elements.count)))
                case .value(.object(let members)): return .value(.number(Double(members.count)))
                default: return .nothing
                }
            case "count":
                guard case .nodes(let nodes) = values[0] else { return .nothing }
                return .value(.number(Double(nodes.count)))
            case "value":
                return value(values[0])
            case "match", "search":
                guard case .value(.string(let string)) = value(values[0]),
                      case .value(.string(let pattern)) = value(values[1]),
                      let regex = regularExpression(pattern, anchored: name == "match") else { return .logical(false) }
                let range = NSRange(string.startIndex..., in: string)
                return .logical(regex.firstMatch(in: string, range: range) != nil)
            default:
                return .nothing
            }
        }
    }

    /// A query's nodes as a single value: its only node's, or nothing.
    private func value(_ result: Result) -> Result {
        switch result {
        case .nodes(let nodes): nodes.count == 1 ? .value(nodes[0].value) : .nothing
        case .logical, .value, .nothing: result
        }
    }

    private func regularExpression(_ pattern: String, anchored: Bool) -> NSRegularExpression? {
        let key = (anchored ? "^" : "~") + pattern
        if let cached = regularExpressions[key] { return cached }
        let source = anchored ? "^(?:\(pattern))$" : pattern
        let regex = try? NSRegularExpression(pattern: source)
        regularExpressions[key] = regex
        return regex
    }

    private func compare(_ left: Result, _ comparison: JSONPath.ComparisonOperator, _ right: Result) -> Bool {
        switch comparison {
        case .equal: return equals(left, right)
        case .notEqual: return !equals(left, right)
        case .less: return lessThan(left, right)
        case .lessOrEqual: return lessThan(left, right) || equals(left, right)
        case .greater: return lessThan(right, left)
        case .greaterOrEqual: return lessThan(right, left) || equals(left, right)
        }
    }

    private func equals(_ left: Result, _ right: Result) -> Bool {
        switch (left, right) {
        case (.nothing, .nothing): return true
        case (.value(let a), .value(let b)): return Self.equals(a, b)
        case (.logical(let a), .logical(let b)): return a == b
        default: return false
        }
    }

    private func lessThan(_ left: Result, _ right: Result) -> Bool {
        switch (left, right) {
        case (.value(.number(let a)), .value(.number(let b))):
            return a < b
        case (.value(.string(let a)), .value(.string(let b))):
            return a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars)
        default:
            return false
        }
    }

    static func equals(_ a: JSONNode.Value, _ b: JSONNode.Value) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case (.bool(let x), .bool(let y)): return x == y
        case (.number(let x), .number(let y)): return x == y
        case (.string(let x), .string(let y)): return x.unicodeScalars.elementsEqual(y.unicodeScalars)
        case (.array(let x), .array(let y)):
            return x.count == y.count && zip(x, y).allSatisfy { equals($0.value, $1.value) }
        case (.object(let x), .object(let y)):
            guard x.count == y.count else { return false }
            return x.allSatisfy { member in
                y.contains { $0.key == member.key && equals($0.node.value, member.node.value) }
            }
        default: return false
        }
    }
}
