import Foundation

/// Completions for a position in a GraphQL editor.
nonisolated struct GraphQLCompletionResult: Equatable, Sendable {
    var items: [ScriptCompletionItem]
    /// The UTF-16 range an accepted completion replaces.
    var replacementRange: NSRange
}

/// Autocomplete for the query editor, drawn from the schema and the document itself: fields,
/// arguments, input fields, enum values, fragments, directives, types, keywords and declared
/// `$variables`. Pure, so it's unit-tested.
nonisolated enum GraphQLCompletion {
    /// Completions at a UTF-16 caret offset, or nil when there are none. `explicit` is true when
    /// the user asked for completions rather than typing; otherwise they need a typed name or a
    /// trigger such as `$`, `@`, `...` or `(`.
    static func complete(_ text: String, caret: Int, schema: GraphQLSchema?, explicit: Bool) -> GraphQLCompletionResult? {
        guard let context = GraphQLCompletionContext.parse(text, caret: caret, schema: schema),
              explicit || !context.partial.isEmpty || context.isTriggered else { return nil }
        let document = GraphQLDocument.parse(text)
        let items = suggestions(for: context, schema: schema, document: document, caret: caret)
        return items.isEmpty ? nil : GraphQLCompletionResult(items: items, replacementRange: context.replacementRange)
    }

    /// The ranked suggestions for a context.
    static func suggestions(
        for context: GraphQLCompletionContext,
        schema: GraphQLSchema?,
        document: GraphQLDocument,
        caret: Int
    ) -> [ScriptCompletionItem] {
        let candidates: [Candidate]
        switch context.kind {
        case .definitionKeyword:
            candidates = definitionKeywords(schema: schema)
        case .keyword(let keyword):
            candidates = [Candidate(keyword: keyword, summary: keywordSummaries[keyword])]
        case .field(let parentType):
            candidates = fields(of: parentType, schema: schema)
        case .argument(let owner, let given):
            candidates = arguments(of: owner, schema: schema).filter { !given.contains($0.name) }.map(Candidate.init(inputValue:))
        case .inputField(let type, let given):
            let fields = type.flatMap { schema?.type(named: $0) }?.inputFields ?? []
            candidates = fields.filter { !given.contains($0.name) }.map(Candidate.init(inputValue:))
        case .value(let expected):
            candidates = values(of: expected, schema: schema) + variables(document.operation(at: caret), expected: expected)
        case .variable(let expected):
            candidates = variables(document.operation(at: caret), expected: expected)
        case .directive(let location):
            candidates = directives(at: location, schema: schema)
        case .fragmentSpread(let parentType):
            candidates = fragments(in: document, parentType: parentType, schema: schema)
                + [Candidate(keyword: "on", summary: keywordSummaries["on"])]
        case .typeCondition(let parentType):
            candidates = typeConditions(for: parentType, schema: schema)
        case .variableType:
            let types = schema?.namedTypes ?? GraphQLSchema.builtInScalarNames.compactMap { GraphQLSchema.builtInScalars[$0] }
            candidates = types.filter(\.isInput).map(Candidate.init(type:))
        }
        return rank(candidates, partial: context.partial)
    }

    // MARK: - Candidates

    /// A suggestion with what it's matched on (its name, without a `$` or `@`).
    struct Candidate {
        var key: String
        var item: ScriptCompletionItem
        var isDeprecated = false

        init(key: String, item: ScriptCompletionItem, isDeprecated: Bool = false) {
            self.key = key
            self.item = item
            self.isDeprecated = isDeprecated
        }

        init(keyword: String, summary: String?) {
            self.init(key: keyword, item: ScriptCompletionItem(label: keyword, detail: "keyword", insertText: keyword + " ", caretOffset: 0, summary: summary))
        }

        init(inputValue value: GraphQLInputValue) {
            var summary = value.description
            if let defaultValue = value.defaultValue {
                summary = [summary, "Defaults to \(defaultValue)."].compactMap { $0 }.joined(separator: " ")
            }
            self.init(key: value.name, item: ScriptCompletionItem(
                label: value.name,
                detail: value.type.description,
                insertText: value.name + ": ",
                caretOffset: 0,
                summary: summary
            ))
        }

        init(type: GraphQLNamedType) {
            self.init(key: type.name, item: ScriptCompletionItem(
                label: type.name,
                detail: GraphQLCompletion.kindName(type.kind),
                insertText: type.name,
                caretOffset: 0,
                summary: type.description
            ))
        }
    }

    static let keywordSummaries = [
        "query": "Starts a query, which reads data.",
        "mutation": "Starts a mutation, which changes data.",
        "subscription": "Starts a subscription, which receives events.",
        "fragment": "Starts a named fragment, a selection reusable with ...Name.",
        "on": "Starts an inline fragment that applies to one type."
    ]

    private static func definitionKeywords(schema: GraphQLSchema?) -> [Candidate] {
        var keywords = ["query"]
        if schema == nil || schema?.mutationType != nil { keywords.append("mutation") }
        if schema == nil || schema?.subscriptionType != nil { keywords.append("subscription") }
        keywords.append("fragment")
        return keywords.map { Candidate(keyword: $0, summary: keywordSummaries[$0]) }
    }

    private static func fields(of parentType: String?, schema: GraphQLSchema?) -> [Candidate] {
        guard let parentType, let type = schema?.type(named: parentType), type.isComposite else { return [] }
        var candidates = type.fields.map { field -> Candidate in
            var summary = field.description
            if field.isDeprecated {
                summary = [summary, "Deprecated: \(field.deprecationReason ?? "No longer supported.")"].compactMap { $0 }.joined(separator: " ")
            }
            let parameters = field.args.isEmpty
                ? nil
                : "(" + field.args.map { "\($0.name): \($0.type.description)" }.joined(separator: ", ") + "): " + field.type.description
            return Candidate(
                key: field.name,
                item: ScriptCompletionItem(
                    label: field.name,
                    detail: field.isDeprecated ? "\(field.type.description) (deprecated)" : field.type.description,
                    insertText: field.name,
                    caretOffset: 0,
                    summary: summary ?? (parameters == nil ? field.type.description : nil),
                    parameters: parameters
                ),
                isDeprecated: field.isDeprecated
            )
        }
        candidates.append(Candidate(key: "__typename", item: ScriptCompletionItem(
            label: "__typename",
            detail: "String!",
            insertText: "__typename",
            caretOffset: 0,
            summary: "The name of the object's type."
        )))
        return candidates
    }

    private static func arguments(of owner: GraphQLCompletionContext.ArgumentOwner, schema: GraphQLSchema?) -> [GraphQLInputValue] {
        switch owner {
        case .field(let parentType, let name):
            guard let parentType else { return [] }
            return schema?.type(named: parentType)?.field(named: name)?.args ?? []
        case .directive(let name):
            return (schema?.allDirectives ?? GraphQLSchema.builtInDirectives).first { $0.name == name }?.args ?? []
        }
    }

    private static func values(of expected: GraphQLTypeRef?, schema: GraphQLSchema?) -> [Candidate] {
        guard let expected else { return [] }
        var candidates: [Candidate] = []
        let type = schema?.type(named: expected.namedType)
        let isList = expected.listItem != nil
        if !isList, type?.kind == .enumeration {
            candidates += (type?.enumValues ?? []).map { value in
                var summary = value.description
                if value.isDeprecated {
                    summary = [summary, "Deprecated: \(value.deprecationReason ?? "No longer supported.")"].compactMap { $0 }.joined(separator: " ")
                }
                return Candidate(
                    key: value.name,
                    item: ScriptCompletionItem(label: value.name, detail: expected.namedType, insertText: value.name, caretOffset: 0, summary: summary),
                    isDeprecated: value.isDeprecated
                )
            }
        }
        if !isList, expected.namedType == "Boolean" {
            candidates += ["true", "false"].map {
                Candidate(key: $0, item: ScriptCompletionItem(label: $0, detail: "Boolean", insertText: $0, caretOffset: 0))
            }
        }
        if !expected.isNonNull {
            candidates.append(Candidate(key: "null", item: ScriptCompletionItem(label: "null", detail: nil, insertText: "null", caretOffset: 0, summary: "No value.")))
        }
        return candidates
    }

    /// The operation's declared variables, those whose type fits `expected` first.
    private static func variables(_ operation: GraphQLOperation?, expected: GraphQLTypeRef?) -> [Candidate] {
        let variables = operation?.variables ?? []
        let candidates = variables.map { variable in
            Candidate(key: variable.name, item: ScriptCompletionItem(
                label: "$" + variable.name,
                detail: variable.typeText.isEmpty ? nil : variable.typeText,
                insertText: "$" + variable.name,
                caretOffset: 0,
                summary: variable.defaultValue.map { "Defaults to \($0)." }
            ))
        }
        guard let expected else { return candidates }
        let fits = { (candidate: Candidate) -> Bool in
            operation?.variable(named: candidate.key)?.type?.namedType == expected.namedType
        }
        return candidates.filter(fits) + candidates.filter { !fits($0) }
    }

    private static func directives(at location: String, schema: GraphQLSchema?) -> [Candidate] {
        (schema?.allDirectives ?? GraphQLSchema.builtInDirectives)
            .filter { $0.locations.isEmpty || $0.locations.contains(location) }
            .map { directive in
                let required = directive.args.first(where: \.isRequired)
                let insertText = required.map { "@\(directive.name)(\($0.name): )" } ?? "@" + directive.name
                let parameters = directive.args.isEmpty
                    ? nil
                    : "(" + directive.args.map { "\($0.name): \($0.type.description)" }.joined(separator: ", ") + ")"
                return Candidate(key: directive.name, item: ScriptCompletionItem(
                    label: "@" + directive.name,
                    detail: "directive",
                    insertText: insertText,
                    caretOffset: required == nil ? 0 : 1,
                    summary: directive.description,
                    parameters: parameters
                ))
            }
    }

    private static func fragments(in document: GraphQLDocument, parentType: String?, schema: GraphQLSchema?) -> [Candidate] {
        document.fragments
            .filter { fragment in
                guard let schema, let parentType, let condition = fragment.typeCondition else { return true }
                return schema.fragment(on: condition, appliesTo: parentType)
            }
            .map { fragment in
                Candidate(key: fragment.name, item: ScriptCompletionItem(
                    label: fragment.name,
                    detail: fragment.typeCondition.map { "on \($0)" },
                    insertText: fragment.name,
                    caretOffset: 0,
                    summary: nil
                ))
            }
    }

    /// The types a fragment inside `parentType` can be on: the type itself, the interfaces and
    /// unions it belongs to, or an abstract type's members. All composite types without a parent.
    private static func typeConditions(for parentType: String?, schema: GraphQLSchema?) -> [Candidate] {
        guard let schema else { return [] }
        guard let parentType, let parent = schema.type(named: parentType) else {
            return schema.namedTypes.filter(\.isComposite).map(Candidate.init(type:))
        }
        var names: [String] = []
        switch parent.kind {
        case .object:
            names = [parent.name] + parent.interfaces
                + schema.namedTypes.filter { $0.kind == .union && $0.possibleTypes.contains(parent.name) }.map(\.name)
        case .interface:
            names = [parent.name] + parent.possibleTypes.sorted()
        case .union:
            names = parent.possibleTypes.sorted()
        default:
            return []
        }
        var seen = Set<String>()
        return names
            .filter { seen.insert($0).inserted }
            .compactMap { schema.type(named: $0) }
            .map(Candidate.init(type:))
    }

    static func kindName(_ kind: GraphQLNamedType.Kind) -> String {
        switch kind {
        case .scalar: "scalar"
        case .object: "type"
        case .interface: "interface"
        case .union: "union"
        case .enumeration: "enum"
        case .inputObject: "input"
        }
    }

    // MARK: - Ranking

    /// Prefix matches first (case-sensitive, then not), then other matches, keeping catalog order
    /// and putting deprecated suggestions last.
    static func rank(_ candidates: [Candidate], partial: String) -> [ScriptCompletionItem] {
        let current = candidates.filter { !$0.isDeprecated }
        let deprecated = candidates.filter(\.isDeprecated)
        return (rankGroup(current, partial: partial) + rankGroup(deprecated, partial: partial)).map(\.item)
    }

    private static func rankGroup(_ candidates: [Candidate], partial: String) -> [Candidate] {
        guard !partial.isEmpty else { return candidates }
        let lower = partial.lowercased()
        let exactPrefix = candidates.filter { $0.key.hasPrefix(partial) }
        let loosePrefix = candidates.filter { !$0.key.hasPrefix(partial) && $0.key.lowercased().hasPrefix(lower) }
        let contains = candidates.filter { !$0.key.lowercased().hasPrefix(lower) && $0.key.lowercased().contains(lower) }
        return exactPrefix + loosePrefix + contains
    }
}
