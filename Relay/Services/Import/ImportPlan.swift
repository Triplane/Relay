import Foundation

/// An import result fitted to its destination: what to insert, and where the imported variables go.
///
/// A new workspace gets the variables as workspace variables, so workspace auth and new drafts can
/// use them. In an existing workspace they go on the imported collection, where they apply to its
/// requests only and shadow the workspace's own variables without changing them.
nonisolated struct ImportPlan: Hashable, Sendable {
    struct VariableRename: Hashable, Sendable {
        let from: String
        let to: String
    }

    /// An imported variable that an environment in the target workspace also defines. The
    /// environment's value wins while it's active.
    struct ShadowedVariable: Hashable, Sendable {
        let key: String
        let environmentNames: [String]
    }

    var collection: Collection
    var requests: [HTTPRequestModel]
    /// The new workspace's variables. Empty for an existing workspace, whose imported variables
    /// are on `collection`.
    var variables: [KeyValuePair]
    /// The new workspace's auth. Existing workspaces keep their own auth.
    var workspaceAuth: AuthPolicy
    var shadowedVariables: [ShadowedVariable]
    /// Environments that came with the import, added to the workspace in the same step.
    var environments: [WorkspaceEnvironment] = []
    /// The imported environment to make active when the workspace has none active.
    var activeEnvironmentId: UUID? = nil

    /// Every variable the import adds, wherever it goes.
    var importedVariables: [KeyValuePair] {
        variables + collection.variables
    }

    /// Imports into a fresh workspace: root auth becomes workspace auth and requests inherit it.
    ///
    /// An import with scripts keeps its variables on the collection instead, since its scripts read
    /// and write them as collection variables (`pm.collectionVariables`).
    static func newWorkspace(_ result: ImportResult, collectionName: String? = nil) -> ImportPlan {
        var collection = result.collection
        collection.name = collectionName?.trimmed.nonEmpty ?? result.collection.name
        collection.source = result.specSource
        var variables = result.variables
        if result.hasScripts {
            collection.variables += variables
            variables = []
        }
        return ImportPlan(
            collection: collection,
            requests: result.requests,
            variables: variables,
            workspaceAuth: result.rootAuth,
            shadowedVariables: [],
            environments: result.environments,
            activeEnvironmentId: result.activeEnvironmentId
        )
    }

    /// Imports into a workspace that may already hold other APIs. The import's root auth goes on
    /// the collection, which its requests inherit from, and the workspace's auth is left alone.
    /// Imported variables go on the collection.
    static func existingWorkspace(_ result: ImportResult, workspace: Workspace, collectionName: String? = nil) -> ImportPlan {
        var collection = result.collection
        collection.name = collectionName?.trimmed.nonEmpty ?? result.collection.name
        collection.source = result.specSource
        collection.variables += result.variables
        collection.auth = result.rootAuth
        let requests = result.requests

        var shadowed: [ShadowedVariable] = []
        var seen: Set<String> = []
        for variable in collection.variables where variable.enabled && seen.insert(variable.key).inserted {
            let environmentNames = workspace.environments
                .filter { $0.variables.contains { $0.enabled && $0.key == variable.key } }
                .map(\.name)
            if !environmentNames.isEmpty {
                shadowed.append(ShadowedVariable(key: variable.key, environmentNames: environmentNames))
            }
        }

        return ImportPlan(
            collection: collection,
            requests: requests,
            variables: [],
            workspaceAuth: workspace.auth,
            shadowedVariables: shadowed,
            environments: uniquelyNamed(result.environments, besides: workspace.environments.map(\.name)),
            activeEnvironmentId: result.activeEnvironmentId
        )
    }

    /// The environments, each renamed "Name 2", "Name 3"… where the workspace already has one of
    /// its name.
    private static func uniquelyNamed(_ environments: [WorkspaceEnvironment], besides existing: [String]) -> [WorkspaceEnvironment] {
        var taken = Set(existing.map { $0.lowercased() })
        return environments.map { environment in
            var environment = environment
            var name = environment.name
            var suffix = 2
            while taken.contains(name.lowercased()) {
                name = "\(environment.name) \(suffix)"
                suffix += 1
            }
            taken.insert(name.lowercased())
            environment.name = name
            return environment
        }
    }

    /// Replaces any character a `{{name}}` token can't contain with `_`.
    static func sanitizedVariableName(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        let scalars = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let sanitized = String(scalars)
        return sanitized.isEmpty ? "value" : sanitized
    }

    /// Rewrites `{{from}}` tokens (with or without spaces inside the braces) to `{{to}}` in text.
    static func rewrite(_ text: String, renames: [VariableRename]) -> String {
        guard text.contains("{{"), !renames.isEmpty else { return text }
        return renames.reduce(text) { text, rename in
            let pattern = #"\{\{\s*"# + NSRegularExpression.escapedPattern(for: rename.from) + #"\s*\}\}"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
            return regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: NSRegularExpression.escapedTemplate(for: "{{\(rename.to)}}")
            )
        }
    }

    /// Rewrites tokens in variable values, which can refer to other variables.
    static func rewrite(_ variables: [KeyValuePair], renames: [VariableRename]) -> [KeyValuePair] {
        guard !renames.isEmpty else { return variables }
        return variables.map { variable in
            var variable = variable
            variable.value = rewrite(variable.value, renames: renames)
            return variable
        }
    }

    /// Rewrites `{{from}}` tokens to `{{to}}` everywhere a request can reference a variable.
    static func rewrite(_ request: HTTPRequestModel, renames: [VariableRename]) -> HTTPRequestModel {
        guard !renames.isEmpty else { return request }
        func replace(_ text: String) -> String {
            rewrite(text, renames: renames)
        }
        func replace(_ pairs: [KeyValuePair]) -> [KeyValuePair] {
            pairs.map { pair in
                var pair = pair
                pair.key = replace(pair.key)
                pair.value = replace(pair.value)
                return pair
            }
        }

        var request = request
        request.url = replace(request.url)
        request.headers = replace(request.headers)
        request.queryParams = replace(request.queryParams)

        switch request.body {
        case .none:
            break
        case .json(let text):
            request.body = .json(replace(text))
        case .formURLEncoded(let pairs):
            request.body = .formURLEncoded(replace(pairs))
        case .multipartFormData(let parts):
            request.body = .multipartFormData(parts.map { part in
                var part = part
                part.name = replace(part.name)
                if !part.isFile { part.value = replace(part.value) }
                return part
            })
        case .raw(let text, let contentType):
            request.body = .raw(replace(text), contentType: replace(contentType))
        case .graphQL(let graphQL):
            request.body = .graphQL(GraphQLBody(
                query: replace(graphQL.query),
                variables: replace(graphQL.variables),
                operationName: replace(graphQL.operationName)
            ))
        }

        if case .webSocket(var config) = request.connection {
            config.subprotocols = config.subprotocols.map(replace)
            config.messages = config.messages.map { message in
                var message = message
                if message.format != .binary { message.body = replace(message.body) }
                return message
            }
            request.connection = .webSocket(config)
        }

        request.auth = request.auth.mapFields { _, value in replace(value) }
        return request
    }
}

private extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
