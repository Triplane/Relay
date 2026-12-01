import Foundation

/// `:name` path segments, as Postman and Bruno write path variables.
nonisolated enum ImportPathVariables {
    private static let pattern = try! NSRegularExpression(pattern: "(?<=/):([A-Za-z_][A-Za-z0-9_.\\-]*)")

    /// Replaces each `:name` path segment with its value from `values`, or with a `{{name}}`
    /// placeholder when it has none. Returns the URL and the names that became placeholders.
    static func substitute(_ url: String, values: [String: String]) -> (url: String, placeholders: [String]) {
        let matches = pattern.matches(in: url, range: NSRange(url.startIndex..., in: url))
        guard !matches.isEmpty else { return (url, []) }

        var result = url
        var placeholders: [String] = []
        for match in matches.reversed() {
            guard let whole = Range(match.range, in: url), let nameRange = Range(match.range(at: 1), in: url) else { continue }
            let name = String(url[nameRange])
            let replacement: String
            if let value = values[name] {
                replacement = value
            } else {
                replacement = "{{\(name)}}"
                placeholders.insert(name, at: 0)
            }
            result.replaceSubrange(whole, with: replacement)
        }
        return (result, placeholders)
    }
}

/// Finds the variables an imported collection uses but doesn't define, for an import warning.
nonisolated enum VariableReferenceScan {
    /// The names, in the order first used, that requests, folder auth and the root auth refer to
    /// and no imported layer defines. `variables` are the collection's (or workspace's), `extra`
    /// anything else the import brings, such as its environments, and `ignoring` names already
    /// warned about another way.
    static func undefinedNames(
        variables: [KeyValuePair],
        extra: [KeyValuePair] = [],
        rootAuth: AuthPolicy,
        items: [CollectionItem],
        requests: [HTTPRequestModel],
        workspaceId: UUID,
        ignoring: Set<String> = []
    ) -> [String] {
        // Environments shadow collection variables, as in Relay.
        let baseLayers = [
            VariableResolver.Layer(scope: .environment(""), variables: extra),
            VariableResolver.Layer(scope: .workspace(""), variables: variables),
        ]
        var undefined: [String] = []
        func note(_ names: [String]) {
            for name in names where !ignoring.contains(name) && !undefined.contains(name) {
                undefined.append(name)
            }
        }
        if case .custom = rootAuth {
            note(VariableResolver(layers: baseLayers).resolveRequest(HTTPRequestModel(auth: rootAuth, workspaceId: workspaceId)).missing)
        }
        func folderLayers(_ folders: [CollectionFolder]) -> [VariableResolver.Layer] {
            folders.reversed().map { VariableResolver.Layer(scope: .folder($0.name), variables: $0.variables) }
        }
        // Folder auth is resolved with the folder's variables and those above it.
        func noteFolderAuth(in items: [CollectionItem], path: [CollectionFolder]) {
            for case .folder(let folder) in items {
                let path = path + [folder]
                if case .custom = folder.auth {
                    let resolver = VariableResolver(layers: folderLayers(path) + baseLayers)
                    note(resolver.resolveRequest(HTTPRequestModel(auth: folder.auth, workspaceId: workspaceId)).missing)
                }
                noteFolderAuth(in: folder.children, path: path)
            }
        }
        noteFolderAuth(in: items, path: [])
        for request in requests {
            // Each request also sees the variables of the folders it's in.
            let folders = folderLayers(items.folderPath(to: request.id) ?? [])
            note(VariableResolver(layers: folders + baseLayers).resolveRequest(request).missing)
        }
        return undefined
    }
}
