import Foundation
import Yams

/// A JSON/YAML value that keeps object keys in document order, so imported paths, properties and
/// examples appear in the same order as the source. This is the app's shared document tree: every
/// importer parses into it and the exporters write from it. It's the only file that imports Yams.
nonisolated indirect enum DocumentValue: Hashable, Sendable {
    case null
    case bool(Bool)
    /// Numbers keep their lexical form so `openapi: 3.0` and `version: 1.10` survive unchanged.
    case number(String)
    case string(String)
    case array([DocumentValue])
    case object(DocumentObject)

    subscript(key: String) -> DocumentValue? {
        objectValue?[key]
    }

    var objectValue: DocumentObject? {
        if case .object(let object) = self { return object }
        return nil
    }

    var arrayValue: [DocumentValue]? {
        if case .array(let array) = self { return array }
        return nil
    }

    var stringValue: String? {
        if case .string(let string) = self { return string }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let bool) = self { return bool }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let lexical) = self { return Self.double(fromLexical: lexical) }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// The text of a scalar as it would appear in a URL or header; nil for arrays and objects.
    var scalarText: String? {
        switch self {
        case .null: ""
        case .bool(let bool): bool ? "true" : "false"
        case .number(let lexical): Self.jsonNumber(fromLexical: lexical) ?? lexical
        case .string(let string): string
        case .array, .object: nil
        }
    }
}

/// An object whose keys keep their document order, with constant-time lookup.
nonisolated struct DocumentObject: Hashable, Sendable {
    struct Entry: Hashable, Sendable {
        let key: String
        var value: DocumentValue
    }

    private(set) var entries: [Entry]
    private var index: [String: Int]

    init(_ pairs: [(String, DocumentValue)] = []) {
        entries = []
        index = [:]
        entries.reserveCapacity(pairs.count)
        for (key, value) in pairs {
            self[key] = value
        }
    }

    var keys: [String] { entries.map(\.key) }
    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    /// Setting an existing key replaces its value in place; a new key is appended.
    subscript(key: String) -> DocumentValue? {
        get { index[key].map { entries[$0].value } }
        set {
            if let newValue {
                if let position = index[key] {
                    entries[position].value = newValue
                } else {
                    index[key] = entries.count
                    entries.append(Entry(key: key, value: newValue))
                }
            } else if let position = index.removeValue(forKey: key) {
                entries.remove(at: position)
                for (offset, entry) in entries.enumerated().dropFirst(position) {
                    index[entry.key] = offset
                }
            }
        }
    }

    static func == (lhs: DocumentObject, rhs: DocumentObject) -> Bool {
        lhs.entries == rhs.entries
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(entries)
    }
}

// MARK: - Parsing

nonisolated extension DocumentValue {
    /// Limits that keep hostile or broken input from exhausting the stack or memory.
    struct ParseLimits: Sendable {
        var maxBytes = 20 * 1024 * 1024
        var maxDepth = 512
        /// The pre-scan overestimates (indentation counts as depth), so it gets more headroom.
        /// The 64 MB parser stack comfortably handles this many levels.
        var maxEstimatedDepth = 4096
        var maxNodes = 5_000_000
    }

    enum ParseError: Error, Equatable, LocalizedError, Sendable {
        case empty
        case tooLarge
        case tooDeep
        case tooManyNodes
        case unsupportedKey
        case syntax(String)

        var errorDescription: String? {
            switch self {
            case .empty: "The document is empty."
            case .tooLarge: "The document is larger than 20 MB."
            case .tooDeep: "The document is nested too deeply to import."
            case .tooManyNodes: "The document expands to too many values to import. Check for recursive YAML aliases."
            case .unsupportedKey: "The document uses a YAML mapping key that isn't a plain string."
            case .syntax(let message): message
            }
        }
    }

    /// Parses JSON or YAML into an ordered tree. JSON goes through the YAML parser too, so key
    /// order is kept; JSON that libyaml rejects falls back to `JSONSerialization` with sorted keys.
    ///
    /// Parsing runs on a dedicated thread with a large stack because the YAML composer recurses
    /// once per nesting level. The caller is blocked until it finishes, so call this off the main actor.
    ///
    /// The fallback is reported as `ConversionWarning.unorderedJSONKeys`, which importers whose
    /// order lives in arrays (Postman) can ignore.
    static func parse(_ text: String, limits: ParseLimits = ParseLimits()) throws -> (value: DocumentValue, warnings: [ConversionWarning]) {
        guard text.utf8.count <= limits.maxBytes else { throw ParseError.tooLarge }
        guard !text.allSatisfy(\.isWhitespace) else { throw ParseError.empty }
        guard estimatedNestingDepth(of: text) <= limits.maxEstimatedDepth else { throw ParseError.tooDeep }

        return try runWithLargeStack {
            do {
                guard let node = try Yams.compose(yaml: text) else { throw ParseError.empty }
                var converter = NodeConverter(limits: limits)
                return (try converter.convert(node, depth: 0), [])
            } catch let error as ParseError {
                throw error
            } catch {
                let trimmed = text.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
                if trimmed.first == "{" || trimmed.first == "[",
                   let value = try? parseWithJSONSerialization(text, limits: limits) {
                    return (value, [.unorderedJSONKeys])
                }
                throw ParseError.syntax(syntaxMessage(for: error))
            }
        }
    }

    /// A cheap upper bound on how deeply the document nests, checked before the recursive parser
    /// runs. Each line counts its leading indentation and compact `- ` / `? ` indicators, plus the
    /// open flow brackets. Brackets inside strings are counted too, so this only ever overestimates.
    static func estimatedNestingDepth(of text: String) -> Int {
        var maxDepth = 0
        var flowDepth = 0
        var atLineStart = true
        var lineIndent = 0

        for byte in text.utf8 {
            if atLineStart {
                switch byte {
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "-"), UInt8(ascii: "?"):
                    lineIndent += 1
                    maxDepth = max(maxDepth, lineIndent + flowDepth)
                    continue
                default:
                    atLineStart = false
                }
            }

            switch byte {
            case UInt8(ascii: "\n"):
                atLineStart = true
                lineIndent = 0
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                flowDepth += 1
                maxDepth = max(maxDepth, lineIndent + flowDepth)
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                flowDepth = max(0, flowDepth - 1)
            default:
                break
            }
        }

        return maxDepth
    }

    private static func runWithLargeStack<T>(_ work: @escaping () throws -> T) throws -> T {
        nonisolated(unsafe) var result: Result<T, Error>?
        // `work` runs only on the new thread, and this function waits for it to finish.
        nonisolated(unsafe) let work = work
        let semaphore = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = Result { try work() }
            semaphore.signal()
        }
        thread.stackSize = 64 * 1024 * 1024
        thread.name = "Relay OpenAPI Parser"
        // The caller waits for it, so it runs at the caller's priority: a new thread defaults to
        // .default, which would leave a user-interactive caller waiting on lower-priority work.
        thread.qualityOfService = Thread.current.qualityOfService
        thread.start()
        semaphore.wait()
        return try result!.get()
    }

    private static func syntaxMessage(for error: Error) -> String {
        guard let yamlError = error as? YamlError else { return error.localizedDescription }
        switch yamlError {
        case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _):
            return "Couldn't read the document: \(problem) (line \(mark.line), column \(mark.column))."
        case .composer(_, let problem, let mark, _):
            return "Couldn't read the document: \(problem) (line \(mark.line), column \(mark.column))."
        case .duplicatedKeysInMapping(let duplicates, let context):
            return "Couldn't read the document: duplicate key \(duplicates.joined(separator: ", ")) (line \(context.mark.line))."
        default:
            return "Couldn't read the document as JSON or YAML."
        }
    }

    // MARK: JSONSerialization fallback

    private static func parseWithJSONSerialization(_ text: String, limits: ParseLimits) throws -> DocumentValue {
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
        var nodeCount = 0
        return try convertFoundation(object, depth: 0, nodeCount: &nodeCount, limits: limits)
    }

    private static func convertFoundation(_ object: Any, depth: Int, nodeCount: inout Int, limits: ParseLimits) throws -> DocumentValue {
        guard depth <= limits.maxDepth else { throw ParseError.tooDeep }
        nodeCount += 1
        guard nodeCount <= limits.maxNodes else { throw ParseError.tooManyNodes }

        switch object {
        case is NSNull:
            return .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .number(number.stringValue)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(try array.map { try convertFoundation($0, depth: depth + 1, nodeCount: &nodeCount, limits: limits) })
        case let dictionary as [String: Any]:
            let pairs = try dictionary.keys.sorted().map { key in
                (key, try convertFoundation(dictionary[key]!, depth: depth + 1, nodeCount: &nodeCount, limits: limits))
            }
            return .object(DocumentObject(pairs))
        default:
            return .null
        }
    }
}

/// Converts a composed YAML tree using YAML 1.2 core-schema typing: only plain scalars are typed,
/// so quoted values and YAML 1.1 words like `yes`/`on` stay strings.
nonisolated private struct NodeConverter {
    let limits: DocumentValue.ParseLimits
    var nodeCount = 0

    init(limits: DocumentValue.ParseLimits) {
        self.limits = limits
    }

    mutating func convert(_ node: Node, depth: Int) throws -> DocumentValue {
        guard depth <= limits.maxDepth else { throw DocumentValue.ParseError.tooDeep }
        nodeCount += 1
        guard nodeCount <= limits.maxNodes else { throw DocumentValue.ParseError.tooManyNodes }

        switch node {
        case .scalar(let scalar):
            return Self.typedScalar(scalar)
        case .sequence(let sequence):
            var values: [DocumentValue] = []
            values.reserveCapacity(sequence.count)
            for child in sequence {
                values.append(try convert(child, depth: depth + 1))
            }
            return .array(values)
        case .mapping(let mapping):
            return .object(try convertMapping(mapping, depth: depth))
        case .alias:
            // The composer substitutes anchored nodes for aliases, so this shouldn't occur.
            return .null
        }
    }

    private mutating func convertMapping(_ mapping: Node.Mapping, depth: Int) throws -> DocumentObject {
        var object = DocumentObject()
        var merged: [DocumentObject] = []

        for (keyNode, valueNode) in mapping {
            guard case .scalar(let keyScalar) = keyNode else { throw DocumentValue.ParseError.unsupportedKey }
            if keyScalar.string == "<<", keyScalar.style == .plain || keyScalar.style == .any {
                // YAML merge key: the mapping (or list of mappings) supplies defaults for this one.
                switch valueNode {
                case .mapping(let source):
                    merged.append(try convertMapping(source, depth: depth + 1))
                case .sequence(let sources):
                    for case .mapping(let source) in sources {
                        merged.append(try convertMapping(source, depth: depth + 1))
                    }
                default:
                    break
                }
                continue
            }
            object[keyScalar.string] = try convert(valueNode, depth: depth + 1)
        }

        guard !merged.isEmpty else { return object }
        var result = DocumentObject()
        for source in merged {
            for entry in source.entries where result[entry.key] == nil && object[entry.key] == nil {
                result[entry.key] = entry.value
            }
        }
        for entry in object.entries {
            result[entry.key] = entry.value
        }
        return result
    }

    static func typedScalar(_ scalar: Node.Scalar) -> DocumentValue {
        let text = scalar.string
        guard scalar.style == .plain || scalar.style == .any else { return .string(text) }
        if scalar.tag.rawValue == Tag.Name.str.rawValue { return .string(text) }

        switch text {
        case "", "~", "null", "Null", "NULL":
            return .null
        case "true", "True", "TRUE":
            return .bool(true)
        case "false", "False", "FALSE":
            return .bool(false)
        default:
            break
        }

        if isCoreNumber(text) {
            return .number(text)
        }
        return .string(text)
    }

    // Matching never mutates a Regex, so sharing these across threads is safe.
    nonisolated(unsafe) private static let integerPattern = #/[-+]?[0-9]+|0o[0-7]+|0x[0-9a-fA-F]+/#
    nonisolated(unsafe) private static let floatPattern = #/[-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?|[-+]?\.(inf|Inf|INF)|\.(nan|NaN|NAN)/#

    private static func isCoreNumber(_ text: String) -> Bool {
        guard let first = text.first, first.isNumber || first == "-" || first == "+" || first == "." else { return false }
        return text.wholeMatch(of: integerPattern) != nil || text.wholeMatch(of: floatPattern) != nil
    }
}

// MARK: - JSON output

nonisolated extension DocumentValue {
    /// Ordered JSON, two-space indented when pretty, used for request body examples.
    func jsonString(pretty: Bool = true) -> String {
        var output = ""
        write(to: &output, pretty: pretty, indent: 0)
        return output
    }

    private func write(to output: inout String, pretty: Bool, indent: Int) {
        switch self {
        case .null:
            output += "null"
        case .bool(let bool):
            output += bool ? "true" : "false"
        case .number(let lexical):
            if let json = Self.jsonNumber(fromLexical: lexical) {
                output += json
            } else {
                Self.writeString(lexical, to: &output)
            }
        case .string(let string):
            Self.writeString(string, to: &output)
        case .array(let values):
            guard !values.isEmpty else {
                output += "[]"
                return
            }
            output += "["
            for (offset, value) in values.enumerated() {
                if offset > 0 { output += "," }
                if pretty { output += "\n" + String(repeating: "  ", count: indent + 1) }
                value.write(to: &output, pretty: pretty, indent: indent + 1)
            }
            if pretty { output += "\n" + String(repeating: "  ", count: indent) }
            output += "]"
        case .object(let object):
            guard !object.isEmpty else {
                output += "{}"
                return
            }
            output += "{"
            for (offset, entry) in object.entries.enumerated() {
                if offset > 0 { output += "," }
                if pretty { output += "\n" + String(repeating: "  ", count: indent + 1) }
                Self.writeString(entry.key, to: &output)
                output += pretty ? ": " : ":"
                entry.value.write(to: &output, pretty: pretty, indent: indent + 1)
            }
            if pretty { output += "\n" + String(repeating: "  ", count: indent) }
            output += "}"
        }
    }

    private static func writeString(_ string: String, to output: inout String) {
        output += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }

    // Matching never mutates a Regex, so sharing it across threads is safe.
    nonisolated(unsafe) private static let jsonNumberPattern = #/-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]+)?/#

    /// The JSON spelling of a YAML number, or nil when it has none (`.inf`, `.nan`).
    static func jsonNumber(fromLexical lexical: String) -> String? {
        if lexical.wholeMatch(of: jsonNumberPattern) != nil { return lexical }
        guard let value = double(fromLexical: lexical), value.isFinite else { return nil }
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }

    static func double(fromLexical lexical: String) -> Double? {
        var text = lexical
        var sign = 1.0
        if text.hasPrefix("+") {
            text.removeFirst()
        } else if text.hasPrefix("-") {
            sign = -1
            text.removeFirst()
        }
        if text.hasPrefix("0x"), let value = Int64(text.dropFirst(2), radix: 16) { return sign * Double(value) }
        if text.hasPrefix("0o"), let value = Int64(text.dropFirst(2), radix: 8) { return sign * Double(value) }
        switch text.lowercased() {
        case ".inf": return sign * .infinity
        case ".nan": return .nan
        default: break
        }
        if text.hasPrefix(".") { text = "0" + text }
        if text.hasSuffix(".") { text += "0" }
        return Double(text).map { sign * $0 }
    }
}

// MARK: - YAML output

nonisolated extension DocumentValue {
    /// Block-style YAML that `parse` reads back as the same tree, keys in order. Strings that YAML
    /// 1.2 core typing would read as something else (`"true"`, `"1.0"`, `""`), YAML 1.1 words and
    /// js-yaml dates (`yes`, `2024-01-01`, which other readers such as Bruno's type) are double
    /// quoted, and multi-line strings are literal blocks. Ends with a newline.
    func yamlString() throws -> String {
        let node = yamlNode()
        return try Self.runWithLargeStack {
            try Yams.serialize(node: node, indent: 2, width: -1, allowUnicode: true)
        }
    }

    private func yamlNode() -> Node {
        switch self {
        case .null:
            return Node("null", .implicit, .plain)
        case .bool(let bool):
            return Node(bool ? "true" : "false", .implicit, .plain)
        case .number(let lexical):
            return Node(lexical, .implicit, .plain)
        case .string(let string):
            return Node(string, .implicit, Self.yamlStyle(for: string))
        case .array(let values):
            return Node(values.map { $0.yamlNode() }, .implicit, .block)
        case .object(let object):
            let pairs = object.entries.map { entry in
                (Node(entry.key, .implicit, Self.yamlStyle(for: entry.key)), entry.value.yamlNode())
            }
            return Node(pairs, .implicit, .block)
        }
    }

    /// How a string is written so it reads back as the same string. libyaml checks that a plain
    /// or literal scalar is syntactically possible and falls back to quoting when it isn't (leading
    /// spaces, `: `, a `#` comment, control characters), so only typing has to be handled here.
    static func yamlStyle(for string: String) -> Node.Scalar.Style {
        if string.contains("\n") {
            // A literal block can't keep trailing spaces on a line, a carriage return or a
            // leading space on the first line; libyaml doesn't refuse those, so quote them.
            let lines = string.split(separator: "\n", omittingEmptySubsequences: false)
            let blockSafe = !string.contains("\r")
                && !string.hasPrefix(" ")
                && !lines.contains { $0.last == " " || $0.last == "\t" }
                && string.unicodeScalars.allSatisfy { $0 == "\n" || $0 == "\t" || $0.value >= 0x20 }
            return blockSafe ? .literal : .doubleQuoted
        }
        if NodeConverter.typedScalar(Node.Scalar(string, .implicit, .plain)) != .string(string) {
            return .doubleQuoted
        }
        if yaml11Words.contains(string.lowercased()) || string == "<<" || string == "=" {
            return .doubleQuoted
        }
        if looksNumeric(string) { return .doubleQuoted }
        return .any
    }

    private static let yaml11Words: Set<String> = ["y", "n", "yes", "no", "on", "off", "true", "false", "null", "~"]

    /// Starts like a number or date (`1.2.3`, `2024-01-01`, `-5px`, `.5em`), which other YAML
    /// readers may type even where the core schema doesn't.
    private static func looksNumeric(_ string: String) -> Bool {
        let scalars = Array(string.unicodeScalars.prefix(2))
        guard let first = scalars.first else { return false }
        if ("0"..."9").contains(first) { return true }
        guard first == "+" || first == "-" || first == ".", scalars.count > 1 else { return false }
        return ("0"..."9").contains(scalars[1])
    }
}
