import Foundation

/// Fills in the variables editor from an operation's variable definitions: one key per variable,
/// in definition order, with its default value or a placeholder for its type. Values already in
/// the editor are kept. Pure, so it's unit-tested.
nonisolated enum GraphQLVariablesTemplate {
    /// How deep input objects are expanded, so recursive input types stay finite.
    static let maximumDepth = 3

    static func make(for operation: GraphQLOperation, schema: GraphQLSchema?, existing: String = "") -> String {
        let current = existingValues(existing)
        let entries = operation.variables.map { variable -> (String, Value) in
            if let value = current?[variable.name] {
                return (variable.name, value)
            }
            if let defaultValue = variable.defaultValue, let value = Value(graphQL: defaultValue) {
                return (variable.name, value)
            }
            return (variable.name, placeholder(for: variable.type, schema: schema, depth: 0))
        }
        return Value.object(entries).render(indent: 0)
    }

    /// A placeholder by type: "" for strings and IDs, 0 for numbers, false for booleans, an enum's
    /// first value, an input object's fields, [] for lists, and null for anything else.
    static func placeholder(for type: GraphQLTypeRef?, schema: GraphQLSchema?, depth: Int) -> Value {
        guard let type else { return .null }
        if type.listItem != nil { return .array([]) }
        switch type.namedType {
        case "String", "ID": return .string("")
        case "Int", "Float": return .number("0")
        case "Boolean": return .bool(false)
        default: break
        }
        guard let named = schema?.type(named: type.namedType) else { return .null }
        switch named.kind {
        case .enumeration:
            return named.enumValues.first(where: { !$0.isDeprecated }).map { .string($0.name) } ?? .null
        case .inputObject:
            guard depth < maximumDepth else { return .object([]) }
            // Required fields, or every field when none is required, so the object isn't empty.
            let required = named.inputFields.filter(\.isRequired)
            let fields = required.isEmpty ? named.inputFields : required
            return .object(fields.map { field in
                if let defaultValue = field.defaultValue, let value = Value(graphQL: defaultValue) {
                    return (field.name, value)
                }
                return (field.name, placeholder(for: field.type, schema: schema, depth: depth + 1))
            })
        default:
            return .null
        }
    }

    private static func existingValues(_ text: String) -> [String: Value]? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object.compactMapValues(Value.init(json:))
    }

    // MARK: - Values

    /// A JSON value that keeps its keys in order, rendered with two-space indentation.
    indirect enum Value: Equatable {
        case null
        case bool(Bool)
        /// The number's JSON text.
        case number(String)
        case string(String)
        case array([Value])
        case object([(String, Value)])

        static func == (lhs: Value, rhs: Value) -> Bool {
            lhs.render(indent: 0) == rhs.render(indent: 0)
        }

        func render(indent: Int) -> String {
            let padding = String(repeating: "  ", count: indent + 1)
            let closing = String(repeating: "  ", count: indent)
            switch self {
            case .null: return "null"
            case .bool(let value): return value ? "true" : "false"
            case .number(let text): return text
            case .string(let text): return Self.quoted(text)
            case .array(let items):
                guard !items.isEmpty else { return "[]" }
                return "[\n" + items.map { padding + $0.render(indent: indent + 1) }.joined(separator: ",\n") + "\n\(closing)]"
            case .object(let entries):
                guard !entries.isEmpty else { return "{}" }
                return "{\n" + entries.map { padding + Self.quoted($0.0) + ": " + $0.1.render(indent: indent + 1) }.joined(separator: ",\n") + "\n\(closing)}"
            }
        }

        static func quoted(_ text: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else {
                return "\"\""
            }
            return String(decoding: data, as: UTF8.self)
        }

        /// A value parsed by `JSONSerialization`, objects with their keys sorted.
        init?(json: Any) {
            switch json {
            case is NSNull:
                self = .null
            case let number as NSNumber:
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    self = .bool(number.boolValue)
                } else if let data = try? JSONSerialization.data(withJSONObject: number, options: [.fragmentsAllowed]) {
                    self = .number(String(decoding: data, as: UTF8.self))
                } else {
                    return nil
                }
            case let string as String:
                self = .string(string)
            case let array as [Any]:
                self = .array(array.compactMap(Value.init(json:)))
            case let object as [String: Any]:
                self = .object(object.keys.sorted().compactMap { key in Value(json: object[key]!).map { (key, $0) } })
            default:
                return nil
            }
        }

        /// A GraphQL value literal, such as a variable's default: enum values become strings.
        init?(graphQL text: String) {
            let tokens = GraphQLLexer.tokenize(text).filter { $0.kind != .comment }
            var index = 0
            guard let value = Self.parse(tokens, &index), index == tokens.count else { return nil }
            self = value
        }

        private static func parse(_ tokens: [GraphQLToken], _ index: inout Int) -> Value? {
            guard index < tokens.count else { return nil }
            let token = tokens[index]
            index += 1
            switch token.kind {
            case .int, .float:
                return .number(token.text)
            case .string:
                guard token.isTerminated,
                      let data = token.text.data(using: .utf8),
                      let string = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String else { return nil }
                return .string(string)
            case .blockString:
                return .string(String(token.text.dropFirst(3).dropLast(3)))
            case .name:
                switch token.text {
                case "true": return .bool(true)
                case "false": return .bool(false)
                case "null": return .null
                default: return .string(token.text)
                }
            case .punctuator where token.text == "[":
                var items: [Value] = []
                while index < tokens.count, !tokens[index].isPunctuator("]") {
                    guard let item = parse(tokens, &index) else { return nil }
                    items.append(item)
                }
                guard index < tokens.count else { return nil }
                index += 1
                return .array(items)
            case .punctuator where token.text == "{":
                var entries: [(String, Value)] = []
                while index < tokens.count, !tokens[index].isPunctuator("}") {
                    guard tokens[index].kind == .name, index + 1 < tokens.count, tokens[index + 1].isPunctuator(":") else { return nil }
                    let key = tokens[index].text
                    index += 2
                    guard let value = parse(tokens, &index) else { return nil }
                    entries.append((key, value))
                }
                guard index < tokens.count else { return nil }
                index += 1
                return .object(entries)
            default:
                return nil
            }
        }
    }
}
