import Foundation

/// What the query text before the caret asks to complete: a field of the parent type, an
/// argument, an input field, a value, a `$variable`, a directive, a fragment, a type or a keyword.
/// It walks the selection-set path from the operation's root type, so the schema is needed to know
/// the parent type at the caret. Pure, so it's unit-tested.
nonisolated struct GraphQLCompletionContext: Equatable, Sendable {
    enum ArgumentOwner: Equatable, Sendable {
        case field(parentType: String?, name: String)
        case directive(String)
    }

    enum Kind: Equatable, Sendable {
        /// Outside any definition: `query`, `mutation`, `subscription`, `fragment`.
        case definitionKeyword
        /// A single keyword, such as `on` after a fragment's name.
        case keyword(String)
        /// A field of `parentType`, nil when it isn't known.
        case field(parentType: String?)
        /// An argument of a field or directive, other than those already given.
        case argument(ArgumentOwner, given: [String])
        /// A field of an input object value.
        case inputField(type: String?, given: [String])
        /// A value: enum values, booleans, null and variables.
        case value(expected: GraphQLTypeRef?)
        /// After `$` in a value.
        case variable(expected: GraphQLTypeRef?)
        /// After `@`, at a location such as "FIELD" or "QUERY".
        case directive(location: String)
        /// After `...`: fragment names, and `on` for an inline fragment.
        case fragmentSpread(parentType: String?)
        /// After `on`: types a fragment can apply to, all composite types when `parentType` is nil.
        case typeCondition(parentType: String?)
        /// The type in a variable definition, after `$name:`.
        case variableType
    }

    var kind: Kind
    /// What's been typed of the name being completed, without a `$` or `@`.
    var partial: String
    /// The UTF-16 range the completion replaces, a `$` or `@` included.
    var replacementRange: NSRange
    /// Whether what was just typed asks for completions by itself (a `$`, `@`, `...`, `on`, or an
    /// opening parenthesis or brace), so they can open before a name has been started.
    var isTriggered: Bool

    /// The context at a UTF-16 caret offset, or nil where nothing should be completed: inside a
    /// string or comment, in a number, or while naming something new.
    static func parse(_ text: String, caret: Int, schema: GraphQLSchema?) -> GraphQLCompletionContext? {
        let units = Array(text.utf16.prefix(max(0, caret)))
        let caret = units.count
        var tokens = GraphQLLexer.tokenize(units)

        if let last = tokens.last, last.end == caret {
            switch last.kind {
            case .comment, .unknown:
                return nil
            case .string, .blockString:
                if !last.isTerminated { return nil }
            case .int, .float:
                return nil
            case .name, .punctuator:
                break
            }
        }
        tokens.removeAll { $0.kind == .comment }

        var partial = ""
        var start = caret
        if let last = tokens.last, last.kind == .name, last.end == caret {
            partial = last.text
            start = last.range.location
            tokens.removeLast()
        }
        var sigil: String?
        if let last = tokens.last, last.end == start, last.isPunctuator("$") || last.isPunctuator("@") {
            sigil = last.text
            start = last.range.location
            tokens.removeLast()
        }
        let range = NSRange(location: start, length: caret - start)

        var walker = Walker(schema: schema)
        for token in tokens {
            walker.consume(token)
        }
        guard let (kind, triggered) = walker.kind(sigil: sigil) else { return nil }
        return GraphQLCompletionContext(kind: kind, partial: partial, replacementRange: range, isTriggered: triggered)
    }
}

// MARK: - Walker

/// Follows the document's nesting token by token: definitions at the top, then selection sets,
/// arguments, object and list values, and variable definitions.
private nonisolated struct Walker {
    enum SpreadState: Equatable {
        case none
        /// After `...`.
        case dots
        /// After `... on`.
        case on
        /// After `... on Type`.
        case typeCondition(String)
        /// After `...Name`, a fragment spread.
        case fragmentName
    }

    enum VariablePhase: Equatable {
        case name
        case type
        case defaultValue
        case directives
    }

    enum TopState: Equatable {
        case start
        case operation(GraphQLOperationType)
        case fragmentName
        case fragmentOn
        case fragmentType
        case fragment(typeCondition: String)
    }

    struct Frame {
        enum Kind: Equatable {
            case selectionSet
            case arguments
            case objectValue
            case listValue
            case variableDefinitions
        }

        var kind: Kind
        /// A selection set's parent type, or an object value's input type.
        var typeName: String?
        var owner: GraphQLCompletionContext.ArgumentOwner?
        /// An argument list's arguments, or an input object's fields.
        var inputs: [GraphQLInputValue] = []
        var given: [String] = []
        /// The key before a `:`, in arguments and object values.
        var key: String?
        /// Whether a value comes next, after `:` (or `=` in a variable definition).
        var expectsValue = false
        /// The type of the value that comes next; a list's item type.
        var valueType: GraphQLTypeRef?

        var lastField: String?
        var aliasPending = false
        var spread = SpreadState.none

        var variablePhase = VariablePhase.name
        var typeText = ""
    }

    let schema: GraphQLSchema?
    var stack: [Frame] = []
    var top = TopState.start
    var previous: GraphQLToken?
    var beforePrevious: GraphQLToken?

    init(schema: GraphQLSchema?) {
        self.schema = schema
    }

    /// Whether the last two tokens were `@name`, so a `(` opens the directive's arguments.
    private var afterDirectiveName: Bool {
        guard let previous, let beforePrevious else { return false }
        return previous.kind == .name && beforePrevious.isPunctuator("@") && beforePrevious.end == previous.range.location
    }

    private var afterDirectiveSigil: Bool {
        previous?.isPunctuator("@") == true
    }

    mutating func consume(_ token: GraphQLToken) {
        defer {
            beforePrevious = previous
            previous = token
        }
        // Closers pop up to the frame they close, so a missing bracket doesn't derail the rest.
        if token.isPunctuator(")") {
            close(where: { $0 == .arguments || $0 == .variableDefinitions })
            return
        }
        if token.isPunctuator("}") {
            close(where: { $0 == .selectionSet || $0 == .objectValue })
            return
        }
        if token.isPunctuator("]"), stack.last?.kind != .variableDefinitions {
            close(where: { $0 == .listValue })
            return
        }
        if token.isPunctuator("("), afterDirectiveName, let name = previous?.text {
            let directive = (schema?.allDirectives ?? GraphQLSchema.builtInDirectives).first { $0.name == name }
            push(Frame(kind: .arguments, owner: .directive(name), inputs: directive?.args ?? []))
            return
        }

        guard let frame = stack.last else {
            consumeTopLevel(token)
            return
        }
        switch frame.kind {
        case .selectionSet: consumeSelection(token)
        case .arguments, .objectValue: consumeKeyed(token)
        case .listValue: consumeValue(token, expected: frame.valueType)
        case .variableDefinitions: consumeVariableDefinition(token)
        }
    }

    private mutating func push(_ frame: Frame) {
        stack.append(frame)
    }

    private mutating func close(where matches: (Frame.Kind) -> Bool) {
        guard let index = stack.lastIndex(where: { matches($0.kind) }) else { return }
        let closed = stack[index].kind
        stack.removeSubrange(index...)
        if stack.isEmpty {
            // Closing the outermost selection set ends the definition.
            if closed == .selectionSet { top = .start }
        } else {
            markValueComplete()
        }
    }

    /// The enclosing frame's value is finished, such as after a nested object closes.
    private mutating func markValueComplete() {
        guard !stack.isEmpty else { return }
        if stack[stack.count - 1].kind == .arguments || stack[stack.count - 1].kind == .objectValue {
            stack[stack.count - 1].expectsValue = false
            stack[stack.count - 1].key = nil
        }
    }

    // MARK: Top level

    private mutating func consumeTopLevel(_ token: GraphQLToken) {
        if token.isPunctuator("{") {
            let parent: String? = switch top {
            case .operation(let type): rootTypeName(type)
            case .fragment(let condition): condition
            case .start: rootTypeName(.query)
            default: nil
            }
            push(Frame(kind: .selectionSet, typeName: parent))
            return
        }
        if token.isPunctuator("("), case .operation = top {
            push(Frame(kind: .variableDefinitions))
            return
        }
        guard token.kind == .name, !afterDirectiveSigil else { return }
        switch top {
        case .start:
            if let type = GraphQLOperationType(rawValue: token.text) {
                top = .operation(type)
            } else if token.text == "fragment" {
                top = .fragmentName
            }
        case .fragmentName:
            top = .fragmentOn
        case .fragmentOn:
            if token.text == "on" { top = .fragmentType }
        case .fragmentType:
            top = .fragment(typeCondition: token.text)
        case .operation, .fragment:
            break
        }
    }

    private func rootTypeName(_ type: GraphQLOperationType) -> String? {
        guard let schema else { return nil }
        return schema.rootType(for: type)?.name
    }

    // MARK: Selection sets

    private mutating func consumeSelection(_ token: GraphQLToken) {
        let index = stack.count - 1
        if token.isPunctuator("...") {
            stack[index].spread = .dots
            stack[index].lastField = nil
            stack[index].aliasPending = false
        } else if token.kind == .name {
            // A directive's name doesn't change what the selection is about.
            guard !afterDirectiveSigil else { return }
            switch stack[index].spread {
            case .dots:
                stack[index].spread = token.text == "on" ? .on : .fragmentName
            case .on:
                stack[index].spread = .typeCondition(token.text)
            default:
                if stack[index].aliasPending {
                    stack[index].aliasPending = false
                } else {
                    stack[index].spread = .none
                }
                stack[index].lastField = token.text
            }
        } else if token.isPunctuator(":") {
            stack[index].aliasPending = stack[index].lastField != nil
        } else if token.isPunctuator("(") {
            let fieldName = stack[index].lastField ?? ""
            let parent = stack[index].typeName
            let field = parent.flatMap { schema?.type(named: $0)?.field(named: fieldName) }
            push(Frame(kind: .arguments, owner: .field(parentType: parent, name: fieldName), inputs: field?.args ?? []))
        } else if token.isPunctuator("{") {
            let frame = stack[index]
            let child: String?
            switch frame.spread {
            case .typeCondition(let condition):
                child = condition
            case .dots:
                child = frame.typeName
            default:
                child = frame.lastField.flatMap { fieldType(named: $0, in: frame.typeName)?.namedType }
            }
            stack[index].lastField = nil
            stack[index].spread = .none
            stack[index].aliasPending = false
            push(Frame(kind: .selectionSet, typeName: child))
        }
    }

    private func fieldType(named name: String, in parent: String?) -> GraphQLTypeRef? {
        guard let parent, let schema else { return nil }
        if name == "__typename" { return .nonNull(.named("String")) }
        return schema.type(named: parent)?.field(named: name)?.type
    }

    // MARK: Arguments and object values

    private mutating func consumeKeyed(_ token: GraphQLToken) {
        let index = stack.count - 1
        if stack[index].expectsValue {
            consumeValue(token, expected: stack[index].valueType)
            return
        }
        if token.kind == .name {
            stack[index].key = token.text
        } else if token.isPunctuator(":"), let key = stack[index].key {
            stack[index].given.append(key)
            stack[index].valueType = stack[index].inputs.first { $0.name == key }?.type
            stack[index].expectsValue = true
        } else if token.isPunctuator("{") {
            push(Frame(kind: .objectValue))
        } else if token.isPunctuator("[") {
            push(Frame(kind: .listValue))
        }
    }

    /// A token where a value is expected, of type `expected`.
    private mutating func consumeValue(_ token: GraphQLToken, expected: GraphQLTypeRef?) {
        let index = stack.count - 1
        let isList = stack[index].kind == .listValue
        if token.isPunctuator("{") {
            if !isList { stack[index].expectsValue = false }
            let typeName = expected?.namedType
            let inputType = typeName.flatMap { schema?.type(named: $0) }
            push(Frame(kind: .objectValue, typeName: typeName, inputs: inputType?.inputFields ?? []))
        } else if token.isPunctuator("[") {
            if !isList { stack[index].expectsValue = false }
            push(Frame(kind: .listValue, valueType: expected?.listItem ?? expected?.nullable))
        } else if token.isPunctuator("$") {
            // The variable's name follows.
        } else if token.kind != .punctuator, !isList {
            stack[index].expectsValue = false
            stack[index].key = nil
            if stack[index].kind == .variableDefinitions {
                stack[index].variablePhase = .directives
            }
        }
    }

    // MARK: Variable definitions

    private mutating func consumeVariableDefinition(_ token: GraphQLToken) {
        let index = stack.count - 1
        if stack[index].variablePhase == .defaultValue, stack[index].expectsValue {
            consumeValue(token, expected: stack[index].valueType)
            return
        }
        if token.isPunctuator("$") {
            stack[index].variablePhase = .name
            stack[index].typeText = ""
            stack[index].expectsValue = false
        } else if token.isPunctuator(":"), stack[index].variablePhase == .name {
            stack[index].variablePhase = .type
            stack[index].typeText = ""
        } else if stack[index].variablePhase == .type,
                  token.kind == .name || token.isPunctuator("[") || token.isPunctuator("]") || token.isPunctuator("!") {
            stack[index].typeText += token.text
        } else if token.isPunctuator("=") {
            stack[index].variablePhase = .defaultValue
            stack[index].valueType = GraphQLTypeRef.parse(stack[index].typeText)
            stack[index].expectsValue = true
        } else if token.isPunctuator("@") {
            stack[index].variablePhase = .directives
        }
    }

    // MARK: Result

    /// The context at the end of the consumed tokens, and whether it was triggered.
    func kind(sigil: String?) -> (GraphQLCompletionContext.Kind, Bool)? {
        if sigil == "@" {
            guard let location = directiveLocation else { return nil }
            return (.directive(location: location), true)
        }
        guard let frame = stack.last else {
            guard sigil == nil else { return nil }
            switch top {
            case .start: return (.definitionKeyword, false)
            case .fragmentOn: return (.keyword("on"), false)
            case .fragmentType: return (.typeCondition(parentType: nil), true)
            case .operation, .fragmentName, .fragment: return nil
            }
        }
        if sigil == "$" {
            guard let expected = valuePosition else { return nil }
            return (.variable(expected: expected), true)
        }
        let afterOpener = previous?.isPunctuator("(") == true || previous?.isPunctuator("{") == true
        let afterColon = previous?.isPunctuator(":") == true
        switch frame.kind {
        case .selectionSet:
            switch frame.spread {
            case .dots: return (.fragmentSpread(parentType: frame.typeName), true)
            case .on: return (.typeCondition(parentType: frame.typeName), true)
            default: return (.field(parentType: frame.typeName), false)
            }
        case .arguments:
            if frame.expectsValue { return (.value(expected: frame.valueType), afterColon) }
            return (.argument(frame.owner ?? .field(parentType: nil, name: ""), given: frame.given), afterOpener)
        case .objectValue:
            if frame.expectsValue { return (.value(expected: frame.valueType), afterColon) }
            return (.inputField(type: frame.typeName, given: frame.given), afterOpener)
        case .listValue:
            return (.value(expected: frame.valueType), false)
        case .variableDefinitions:
            switch frame.variablePhase {
            case .type:
                let last = previous
                guard last?.isPunctuator(":") == true || last?.isPunctuator("[") == true else { return nil }
                return (.variableType, afterColon)
            case .defaultValue where frame.expectsValue:
                return (.value(expected: frame.valueType), false)
            default:
                return nil
            }
        }
    }

    /// The expected type when the caret is where a value goes, wrapped so an unknown type (nil
    /// inside) can be told apart from not being at a value at all (nil outside).
    private var valuePosition: GraphQLTypeRef?? {
        guard let frame = stack.last else { return nil }
        switch frame.kind {
        case .arguments, .objectValue:
            return frame.expectsValue ? .some(frame.valueType) : nil
        case .listValue:
            return .some(frame.valueType)
        case .variableDefinitions:
            return frame.variablePhase == .defaultValue && frame.expectsValue ? .some(frame.valueType) : nil
        case .selectionSet:
            return nil
        }
    }

    private var directiveLocation: String? {
        guard let frame = stack.last else {
            switch top {
            case .operation(let type): return type.rawValue.uppercased()
            case .fragment: return "FRAGMENT_DEFINITION"
            default: return nil
            }
        }
        switch frame.kind {
        case .selectionSet:
            switch frame.spread {
            case .fragmentName: return "FRAGMENT_SPREAD"
            case .dots, .typeCondition: return "INLINE_FRAGMENT"
            case .on: return nil
            case .none: return frame.lastField == nil ? nil : "FIELD"
            }
        case .variableDefinitions:
            return frame.variablePhase == .name ? nil : "VARIABLE_DEFINITION"
        default:
            return nil
        }
    }
}
