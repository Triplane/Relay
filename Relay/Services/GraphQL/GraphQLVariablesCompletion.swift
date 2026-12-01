import Foundation

/// Autocomplete for the JSON variables editor: the selected operation's variable names as keys,
/// input object fields inside nested objects, and enum values, booleans and null for values. It
/// scans the text leniently, so invalid JSON and unquoted `{{tokens}}` don't stop it. Pure, so
/// it's unit-tested.
nonisolated enum GraphQLVariablesCompletion {
    static func complete(
        _ text: String,
        caret: Int,
        operation: GraphQLOperation?,
        schema: GraphQLSchema?,
        explicit: Bool
    ) -> GraphQLCompletionResult? {
        let all = Array(text.utf16)
        let caret = min(max(0, caret), all.count)
        var scanner = Scanner(units: Array(all[..<caret]), operation: operation, schema: schema)
        guard let position = scanner.scan(),
              explicit || !position.partial.isEmpty || position.inString else { return nil }
        let nextIsQuote = caret < all.count && all[caret] == 0x22

        let items: [ScriptCompletionItem]
        switch position.slot {
        case .key(let container, let given):
            items = keys(in: container, operation: operation, schema: schema)
                .filter { !given.contains($0.name) }
                .map { key in
                    let insertText = position.inString
                        ? key.name + (nextIsQuote ? "" : "\": ")
                        : "\"\(key.name)\": "
                    return ScriptCompletionItem(label: key.name, detail: key.type?.description, insertText: insertText, caretOffset: 0, summary: key.summary)
                }
        case .value(let type):
            items = values(of: type, schema: schema, inString: position.inString, nextIsQuote: nextIsQuote)
        }

        let ranked = rank(items, partial: position.partial)
        guard !ranked.isEmpty else { return nil }
        return GraphQLCompletionResult(items: ranked, replacementRange: NSRange(location: position.start, length: caret - position.start))
    }

    private struct Key {
        var name: String
        var type: GraphQLTypeRef?
        var summary: String?
    }

    private static func keys(in container: Container, operation: GraphQLOperation?, schema: GraphQLSchema?) -> [Key] {
        switch container {
        case .variables:
            return (operation?.variables ?? []).map { variable in
                Key(name: variable.name, type: variable.type, summary: variable.defaultValue.map { "Defaults to \($0)." })
            }
        case .typed(let type):
            guard let type, let inputType = schema?.type(named: type.namedType), inputType.kind == .inputObject else { return [] }
            return inputType.inputFields.map { Key(name: $0.name, type: $0.type, summary: $0.description) }
        }
    }

    private static func values(of type: GraphQLTypeRef?, schema: GraphQLSchema?, inString: Bool, nextIsQuote: Bool) -> [ScriptCompletionItem] {
        guard let type, type.listItem == nil else { return [] }
        var items: [ScriptCompletionItem] = []
        if let enumType = schema?.type(named: type.namedType), enumType.kind == .enumeration {
            items += enumType.enumValues.filter { !$0.isDeprecated }.map { value in
                let insertText = inString ? value.name + (nextIsQuote ? "" : "\"") : "\"\(value.name)\""
                return ScriptCompletionItem(label: value.name, detail: type.namedType, insertText: insertText, caretOffset: 0, summary: value.description)
            }
        }
        guard !inString else { return items }
        if type.namedType == "Boolean" {
            items += ["true", "false"].map { ScriptCompletionItem(label: $0, detail: "Boolean", insertText: $0, caretOffset: 0) }
        }
        if !type.isNonNull {
            items.append(ScriptCompletionItem(label: "null", detail: nil, insertText: "null", caretOffset: 0, summary: "No value."))
        }
        return items
    }

    private static func rank(_ items: [ScriptCompletionItem], partial: String) -> [ScriptCompletionItem] {
        guard !partial.isEmpty else { return items }
        let lower = partial.lowercased()
        let prefix = items.filter { $0.label.lowercased().hasPrefix(lower) }
        let contains = items.filter { !$0.label.lowercased().hasPrefix(lower) && $0.label.lowercased().contains(lower) }
        return prefix + contains
    }

    // MARK: - Scanning

    /// What an object's keys are: the operation's variables at the top level, or an input type's
    /// fields below it.
    enum Container: Equatable {
        case variables
        case typed(GraphQLTypeRef?)
    }

    struct Position {
        enum Slot {
            case key(Container, given: [String])
            case value(GraphQLTypeRef?)
        }

        var slot: Slot
        var partial: String
        /// Where the replaced text starts: after an opening quote, or at a bare word.
        var start: Int
        var inString: Bool
    }

    /// Follows the JSON's nesting up to the caret, tolerating anything it doesn't understand.
    private struct Scanner {
        enum ObjectState {
            case key
            case colon
            case value
            case afterValue
        }

        struct Frame {
            var isObject: Bool
            var container: Container = .variables
            var given: [String] = []
            var key: String?
            var state = ObjectState.key
            /// An array's item type.
            var itemType: GraphQLTypeRef?
        }

        let units: [UInt16]
        let operation: GraphQLOperation?
        let schema: GraphQLSchema?
        var stack: [Frame] = []
        var index = 0

        init(units: [UInt16], operation: GraphQLOperation?, schema: GraphQLSchema?) {
            self.units = units
            self.operation = operation
            self.schema = schema
        }

        /// The type a value in the innermost container should have.
        private var valueType: GraphQLTypeRef? {
            guard let frame = stack.last else { return nil }
            guard frame.isObject else { return frame.itemType }
            guard let key = frame.key else { return nil }
            switch frame.container {
            case .variables:
                return operation?.variable(named: key)?.type
            case .typed(let type):
                guard let type else { return nil }
                return schema?.type(named: type.namedType)?.inputFields.first { $0.name == key }?.type
            }
        }

        /// What the caret is completing, or nil when it's somewhere nothing can be completed.
        mutating func scan() -> Position? {
            let count = units.count
            while index < count {
                let unit = units[index]
                switch unit {
                case 0x20, 0x09, 0x0A, 0x0D:
                    index += 1
                case 0x22: // "
                    let start = index
                    index += 1
                    var closed = false
                    while index < count {
                        if units[index] == 0x5C {
                            index += 2
                        } else if units[index] == 0x22 {
                            closed = true
                            break
                        } else if units[index] == 0x0A {
                            break
                        } else {
                            index += 1
                        }
                    }
                    guard closed || index < count else {
                        return position(partialFrom: start + 1, inString: true)
                    }
                    let end = min(index, count)
                    let content = String(utf16CodeUnits: Array(units[(start + 1)..<end]), count: end - start - 1)
                    if closed { index += 1 }
                    word(content)
                case 0x7B: // {
                    if index + 1 < count, units[index + 1] == 0x7B {
                        // An unquoted {{token}} is a value.
                        guard let close = findTokenEnd(after: index + 2) else { return nil }
                        index = close
                        valueDone()
                    } else {
                        let container: Container = stack.isEmpty ? .variables : .typed(valueType)
                        valueStarted()
                        stack.append(Frame(isObject: true, container: container))
                        index += 1
                    }
                case 0x5B: // [
                    let type = valueType
                    valueStarted()
                    stack.append(Frame(isObject: false, itemType: type?.listItem ?? type?.nullable))
                    index += 1
                case 0x7D, 0x5D: // } ]
                    if !stack.isEmpty { stack.removeLast() }
                    index += 1
                case 0x3A: // :
                    if !stack.isEmpty, stack[stack.count - 1].isObject {
                        stack[stack.count - 1].state = .value
                    }
                    index += 1
                case 0x2C: // ,
                    if !stack.isEmpty, stack[stack.count - 1].isObject {
                        stack[stack.count - 1].state = .key
                        stack[stack.count - 1].key = nil
                    }
                    index += 1
                default:
                    guard Self.isWordCharacter(unit) else {
                        index += 1
                        continue
                    }
                    let start = index
                    while index < count, Self.isWordCharacter(units[index]) { index += 1 }
                    if index == count {
                        return position(partialFrom: start, inString: false)
                    }
                    word(String(utf16CodeUnits: Array(units[start..<index]), count: index - start))
                }
            }
            return position(partialFrom: count, inString: false)
        }

        /// A string or bare word: a key where a key goes, otherwise a value.
        private mutating func word(_ text: String) {
            guard !stack.isEmpty, stack[stack.count - 1].isObject else { return }
            if stack[stack.count - 1].state == .key {
                stack[stack.count - 1].key = text
                stack[stack.count - 1].given.append(text)
                stack[stack.count - 1].state = .colon
            } else {
                valueDone()
            }
        }

        private mutating func valueStarted() {
            valueDone()
        }

        private mutating func valueDone() {
            guard !stack.isEmpty, stack[stack.count - 1].isObject, stack[stack.count - 1].state == .value else { return }
            stack[stack.count - 1].state = .afterValue
        }

        private func findTokenEnd(after start: Int) -> Int? {
            var index = start
            while index + 1 < units.count {
                if units[index] == 0x7D, units[index + 1] == 0x7D { return index + 2 }
                index += 1
            }
            return nil
        }

        private func position(partialFrom start: Int, inString: Bool) -> Position? {
            guard let frame = stack.last else { return nil }
            let count = units.count
            let partial = String(utf16CodeUnits: Array(units[start..<count]), count: count - start)
            guard partial.utf16.allSatisfy({ GraphQLLexer.isNameContinue($0) }),
                  !(partial.utf16.first.map(GraphQLLexer.isDigit) ?? false) else { return nil }
            let slot: Position.Slot
            if frame.isObject {
                switch frame.state {
                case .key: slot = .key(frame.container, given: frame.given)
                case .value: slot = .value(valueType)
                case .colon, .afterValue: return nil
                }
            } else {
                slot = .value(frame.itemType)
            }
            return Position(slot: slot, partial: partial, start: start, inString: inString)
        }

        private static func isWordCharacter(_ unit: UInt16) -> Bool {
            GraphQLLexer.isNameContinue(unit) || unit == 0x2D || unit == 0x2B || unit == 0x2E
        }
    }
}
