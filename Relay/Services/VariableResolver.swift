import Foundation

/// Resolves `{{name}}` mustache-style variable tokens against a layered set of variables.
///
/// Layers are checked highest priority first: for a request that's its folders (innermost
/// first), the workspace's active environment, its collection, the workspace, then globals. The
/// first layer that defines a name wins. Disabled rows and rows with empty keys are excluded; an
/// empty value is a valid substitution that produces an empty string. A value still sealed by
/// `FieldCipher` (encrypted on another Mac) is missing, and it still shadows lower layers so the
/// wrong scope's value is never sent in its place.
///
/// Token syntax: `{{name}}`, with optional whitespace inside the braces. Variable names may
/// contain letters, digits, underscore, dot, and hyphen, and may start with `$`.
///
/// Values are expanded recursively, so `baseUrl = https://{{host}}` works, and nested tokens are
/// looked up from the top of the chain like any other. A name whose expansion refers back to
/// itself, nests deeper than `maximumDepth`, or grows past `maximumExpansionLength` is treated as
/// missing and its token is left as written.
///
/// Below every layer are Postman's dynamic variables (`{{$guid}}`, `{{$randomEmail}}`; see
/// `DynamicVariableCatalog`). They're never missing. With `.generated` values each occurrence gets
/// a fresh value, including those reached through another variable; with `.literal` (previews,
/// code export, cache keys) their tokens are left as written.
nonisolated struct VariableResolver {
    /// What dynamic variables become.
    enum DynamicValues {
        /// Left as written, so previews and keys built from the result stay stable.
        case literal
        /// A fresh value per occurrence, for a send.
        case generated(DynamicVariableEnvironment)

        var isLiteral: Bool {
            if case .literal = self { true } else { false }
        }
    }

    /// Whether `other` resolves every token as this one does: the same variables, and dynamic
    /// variables both left literal or both generated. Generated values can't be compared, and
    /// differ on every use anyway.
    func resolvesLike(_ other: VariableResolver) -> Bool {
        entries == other.entries && dynamicValues.isLiteral == other.dynamicValues.isLiteral
    }

    enum Scope: Equatable, Hashable {
        /// A folder's variables, by folder name, with its collection's colour for display.
        case folder(String, colorName: String? = nil)
        /// The workspace's active environment, by name, with the workspace's name for display.
        case environment(String, workspaceName: String = "")
        /// The request's collection, by name, with its icon and colour for display.
        case collection(String, iconName: String? = nil, colorName: String? = nil)
        /// The workspace's own variables, by workspace name (empty when unknown).
        case workspace(String)
        case global
        /// Values a script set with `pm.variables.set` for the send in progress.
        case scriptLocal
        /// One of Postman's dynamic variables, generated when the request is sent.
        case dynamic
    }

    /// Where a layer's variables are edited.
    enum Location: Hashable {
        case folder(UUID)
        case collection(UUID)
        case environment(workspaceId: UUID, environmentId: UUID)
        case workspace(UUID)
        case global
    }

    /// One scope's variables.
    struct Layer: Equatable {
        var scope: Scope
        var variables: [KeyValuePair]
        var location: Location? = nil
    }

    struct Match: Equatable {
        let range: NSRange
        let name: String
        /// The fully expanded value; for a dynamic variable, its catalog example.
        let value: String
        /// The layer that defines `name`.
        let scope: Scope
        /// Whether `value` holds a secret's value: the variable is secret, or one it refers to is.
        var isSecret = false
    }

    static let maximumDepth = 10
    static let maximumExpansionLength = 1_000_000

    private struct Entry: Equatable {
        /// The value as written, or `nil` when it's defined but locked (still sealed).
        let value: String?
        let isSecret: Bool
        let scope: Scope
        let location: Location?
    }

    private let entries: [String: Entry]
    let dynamicValues: DynamicValues

    /// `layers` are ordered highest priority first.
    init(layers: [Layer], dynamicValues: DynamicValues = .literal) {
        var entries: [String: Entry] = [:]
        for layer in layers {
            for (key, lookup) in Self.buildLookup(from: layer.variables) where entries[key] == nil {
                entries[key] = Entry(value: lookup.value, isSecret: lookup.isSecret, scope: layer.scope, location: layer.location)
            }
        }
        self.entries = entries
        self.dynamicValues = dynamicValues
    }

    init(workspaceVariables: [KeyValuePair], globalVariables: [KeyValuePair]) {
        self.init(layers: [
            Layer(scope: .workspace(""), variables: workspaceVariables),
            Layer(scope: .global, variables: globalVariables, location: .global)
        ])
    }

    private static func buildLookup(from pairs: [KeyValuePair]) -> [String: (value: String?, isSecret: Bool)] {
        var dict: [String: (value: String?, isSecret: Bool)] = [:]
        for pair in pairs where pair.enabled {
            let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            // Last-write-wins for duplicate keys.
            // A secret without a value on this Mac is missing, but still shadows lower layers.
            dict[key] = (pair.isValueMissing ? nil : pair.value, pair.secret)
        }
        return dict
    }

    /// `{{ name }}` matcher. Captures the variable name. Tolerates surrounding whitespace.
    static let pattern: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"\{\{\s*(\$?[A-Za-z0-9_.\-]+)\s*\}\}"#)
    }()

    /// Resolve a single string. Unknown tokens are left literal and reported in `missing`, along
    /// with names missing from inside the values of known ones.
    func resolve(_ input: String) -> (output: String, missing: [String]) {
        var expander = Expander(entries: entries)
        let result = expander.substitute(input, stack: [])
        guard case .generated(let environment) = dynamicValues else { return (result.output, result.missing) }
        // Expansion leaves dynamic tokens as written (and memoises values holding them), so each
        // occurrence is generated here, once the text is final.
        let output = DynamicVariableGenerator.fill(result.output, skipping: Set(entries.keys), environment: environment)
        return (output, result.missing)
    }

    /// Returns resolved variable occurrences and their effective source. Unknown tokens are
    /// intentionally omitted because they have no expansion to preview.
    func matches(in input: String) -> [Match] {
        guard !input.isEmpty else { return [] }
        let nsInput = input as NSString
        let inputRange = NSRange(location: 0, length: nsInput.length)
        var expander = Expander(entries: entries)

        return Self.pattern.matches(in: input, range: inputRange).compactMap { regexMatch in
            let name = nsInput.substring(with: regexMatch.range(at: 1))
            if entries[name] == nil, let dynamic = DynamicVariableCatalog.entry(named: name) {
                return Match(range: regexMatch.range, name: name, value: dynamic.example, scope: .dynamic)
            }
            guard let scope = entries[name]?.scope,
                  case .expanded(let expansion) = expander.expand(name, stack: []) else { return nil }
            return Match(
                range: regexMatch.range,
                name: name,
                value: expansion.value,
                scope: scope,
                isSecret: expansion.containsSecret
            )
        }
    }

    /// Finds the resolved token containing a UTF-16 character offset.
    func match(atUTF16Offset offset: Int, in input: String) -> Match? {
        matches(in: input).first { match in
            offset >= match.range.location && offset < NSMaxRange(match.range)
        }
    }

    /// A variable as a request sees it: the value that wins, and where it comes from.
    struct Variable: Equatable, Identifiable {
        let name: String
        /// The value as written.
        let rawValue: String?
        /// The fully expanded value; nil when it's locked or can't be expanded (a cycle, or too
        /// deep or long).
        let value: String?
        let scope: Scope
        /// Where it's edited, when known.
        let location: Location?
        /// Whether it's a secret without a value on this Mac.
        let isLocked: Bool

        var id: String { name }
    }

    /// Every variable in scope, sorted by name, each with the value from its highest-priority layer.
    func variables() -> [Variable] {
        var expander = Expander(entries: entries)
        return entries.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
            let entry = entries[name]!
            let value: String? = if case .expanded(let expansion) = expander.expand(name, stack: []) {
                expansion.value
            } else {
                nil
            }
            return Variable(
                name: name,
                rawValue: entry.value,
                value: value,
                scope: entry.scope,
                location: entry.location,
                isLocked: entry.value == nil
            )
        }
    }

    // MARK: - Expansion

    /// Expands tokens for one call, remembering each name's outcome so a value referenced many
    /// times (or fanning out, like `a = {{b}}{{b}}`) is only expanded once.
    private struct Expander {
        struct Expansion {
            let value: String
            /// Names missing from inside the value.
            let missing: [String]
            /// Whether the value holds a secret's value, its own or one it refers to.
            let containsSecret: Bool
        }

        enum Outcome {
            case expanded(Expansion)
            /// Unknown, locked, nested too deep, or too long once expanded.
            case missing
            /// The value refers back to a name that's still being expanded. Every value that
            /// depends on it can't be expanded either.
            case cyclic
        }

        let entries: [String: Entry]
        private var memo: [String: Outcome] = [:]

        init(entries: [String: Entry]) {
            self.entries = entries
        }

        mutating func expand(_ name: String, stack: [String]) -> Outcome {
            if let known = memo[name] { return known }
            guard let entry = entries[name], let raw = entry.value else {
                memo[name] = .missing
                return .missing
            }
            // Not memoised: the same name may be reachable through a shorter chain.
            guard stack.count < VariableResolver.maximumDepth else { return .missing }

            let substituted = substitute(raw, stack: stack + [name])
            let outcome: Outcome = if substituted.cyclic {
                .cyclic
            } else if (substituted.output as NSString).length > VariableResolver.maximumExpansionLength {
                .missing
            } else {
                .expanded(Expansion(
                    value: substituted.output,
                    missing: substituted.missing,
                    containsSecret: entry.isSecret || substituted.containsSecret
                ))
            }
            memo[name] = outcome
            return outcome
        }

        /// Replaces every token in `input`. `stack` holds the names being expanded around it.
        mutating func substitute(_ input: String, stack: [String]) -> (output: String, missing: [String], cyclic: Bool, containsSecret: Bool) {
            guard !input.isEmpty, input.contains("{{") else { return (input, [], false, false) }
            let nsInput = input as NSString
            let range = NSRange(location: 0, length: nsInput.length)
            let matches = VariableResolver.pattern.matches(in: input, range: range)
            guard !matches.isEmpty else { return (input, [], false, false) }

            var result = ""
            var missing: [String] = []
            var cyclic = false
            var containsSecret = false
            var cursor = 0
            for match in matches {
                let fullRange = match.range
                // Append literal text before this match.
                if fullRange.location > cursor {
                    result += nsInput.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
                }
                let name = nsInput.substring(with: match.range(at: 1))
                if entries[name] == nil, DynamicVariableCatalog.contains(name) {
                    // Left as written; `resolve` generates it.
                    result += nsInput.substring(with: fullRange)
                    cursor = NSMaxRange(fullRange)
                    continue
                }
                let outcome: Outcome = stack.contains(name) ? .cyclic : expand(name, stack: stack)
                switch outcome {
                case .expanded(let expansion):
                    result += expansion.value
                    missing += expansion.missing
                    containsSecret = containsSecret || expansion.containsSecret
                case .missing, .cyclic:
                    // Leave the token literal.
                    result += nsInput.substring(with: fullRange)
                    missing.append(name)
                    if case .cyclic = outcome { cyclic = true }
                }
                cursor = fullRange.location + fullRange.length
            }
            if cursor < nsInput.length {
                result += nsInput.substring(with: NSRange(location: cursor, length: nsInput.length - cursor))
            }
            return (result, missing, cyclic, containsSecret)
        }
    }

    // MARK: - Request resolution

    /// Resolve every user-authored string in the request. Returns the resolved request and the
    /// de-duplicated list of variable names that could not be resolved.
    func resolveRequest(_ request: HTTPRequestModel) -> (request: HTTPRequestModel, missing: [String]) {
        var missingSet: Set<String> = []
        var missingOrdered: [String] = []
        func add(_ names: [String]) {
            for name in names where !missingSet.contains(name) {
                missingSet.insert(name)
                missingOrdered.append(name)
            }
        }

        var resolved = request

        let urlResult = resolve(request.url)
        resolved.url = urlResult.output
        add(urlResult.missing)

        let headers = resolveRows(request.headers)
        resolved.headers = headers.rows
        add(headers.missing)

        let queryParams = resolveRows(request.queryParams)
        resolved.queryParams = queryParams.rows
        add(queryParams.missing)

        // A WebSocket's subprotocols go out in its handshake. Its saved messages are resolved
        // when each is sent, against the variables as they are then.
        if var webSocket = request.webSocket, !webSocket.subprotocols.isEmpty {
            webSocket.subprotocols = webSocket.subprotocols.map { subprotocol in
                let result = resolve(subprotocol)
                add(result.missing)
                return result.output
            }
            resolved.webSocket = webSocket
        }

        if request.auth == .custom(.none) {
            resolved.auth = .none
        } else {
            resolved.auth = request.auth.mapFields { _, value in
                let r = resolve(value)
                add(r.missing)
                return r.output
            }
        }

        switch request.body {
        case .none:
            break
        case .json(let json):
            let r = resolve(json)
            resolved.body = .json(r.output)
            add(r.missing)
        case .raw(let text, let contentType):
            let textResult = resolve(text)
            let contentTypeResult = resolve(contentType)
            resolved.body = .raw(textResult.output, contentType: contentTypeResult.output)
            add(textResult.missing)
            add(contentTypeResult.missing)
        case .formURLEncoded(let pairs):
            let form = resolveRows(pairs)
            resolved.body = .formURLEncoded(form.rows)
            add(form.missing)
        case .multipartFormData(let parts):
            let resolvedParts = parts.map { part -> MultipartPart in
                var copy = part
                let nameResult = resolve(part.name)
                copy.name = nameResult.output
                add(nameResult.missing)
                if !part.isFile {
                    let valueResult = resolve(part.value)
                    copy.value = valueResult.output
                    add(valueResult.missing)
                }
                return copy
            }
            resolved.body = .multipartFormData(resolvedParts)
        case .graphQL(let graphQL):
            let query = resolve(graphQL.query)
            let variables = resolve(graphQL.variables)
            let operationName = resolve(graphQL.operationName)
            resolved.body = .graphQL(GraphQLBody(query: query.output, variables: variables.output, operationName: operationName.output))
            add(query.missing)
            add(variables.missing)
            add(operationName.missing)
        }

        return (resolved, missingOrdered)
    }

    /// Header, query or form rows with each enabled row's key and value resolved, and the names
    /// that didn't resolve, each once, in the order they appear. Disabled rows stay as written.
    func resolveRows(_ rows: [KeyValuePair]) -> (rows: [KeyValuePair], missing: [String]) {
        var missing: [String] = []
        var seen: Set<String> = []
        let resolved = rows.map { row -> KeyValuePair in
            guard row.enabled else { return row }
            var copy = row
            let key = resolve(row.key)
            let value = resolve(row.value)
            copy.key = key.output
            copy.value = value.output
            for name in key.missing + value.missing where seen.insert(name).inserted {
                missing.append(name)
            }
            return copy
        }
        return (resolved, missing)
    }

    /// The documentation as the Docs tab's preview shows it, with every field's `{{variables}}`
    /// expanded. Missing ones stay literal, and a tag that expands to nothing is dropped.
    func resolveDocumentation(_ documentation: RequestDocumentation) -> RequestDocumentation {
        var resolved = documentation
        resolved.summary = resolve(documentation.summary).output
        resolved.description = resolve(documentation.description).output
        resolved.operationId = resolve(documentation.operationId).output
        resolved.tags = documentation.tags
            .map { resolve($0).output.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        resolved.externalDocs.url = resolve(documentation.externalDocs.url).output
        resolved.externalDocs.description = resolve(documentation.externalDocs.description).output
        return resolved
    }
}
