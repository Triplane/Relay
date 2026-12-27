import Foundation

/// An export source flattened into a document that stands alone: what the exported collection or
/// folder inherits in Relay is folded into its root, and secrets are taken out. Shared by every
/// format; pure.
///
/// - Variables: the root's own, then those it inherits in Relay's order (enclosing folders
///   innermost first, the environment when the format folds one in, the collection, the
///   workspace), then the global variables the export uses. The first definition of a name wins,
///   as Relay resolves them; an own row that's switched off gives way to an inherited one.
/// - Auth: the root's own, or the auth it inherits when it inherits.
/// - Settings: each field the root sets, else the nearest level above that sets it.
/// - Scripts: for a folder, the scripts of its collection and enclosing folders run before its
///   own, each wrapped in a function so their declarations and `return`s stay their own.
nonisolated struct ExportPlan: Sendable {
    var name: String
    var id: UUID
    var variables: [KeyValuePair]
    /// `.none` or `.custom`: the root never inherits.
    var auth: AuthPolicy
    var scripts: ScriptSet
    var settings: RequestSettings
    var items: [CollectionItem]
    var requests: [UUID: HTTPRequestModel]
    /// The workspace's environments, for formats that carry them.
    var environments: [WorkspaceEnvironment]
    /// The environment the document opens with.
    var defaultEnvironmentName: String?
    var warnings = ConversionWarnings()

    /// `foldsEnvironment` puts `options.environmentId`'s variables into the root's (Postman);
    /// otherwise the plan carries every environment (OpenCollection).
    init(source: ExportSource, options: ExportOptions, foldsEnvironment: Bool) {
        name = source.root.name
        id = source.id
        items = source.items
        requests = source.requests

        var redaction = SecretRedaction(includesSecrets: options.includesSecrets)

        // Variables, highest precedence first.
        var layers: [[KeyValuePair]] = source.ancestors.dropFirst().reversed().map(\.variables)
        var foldedEnvironment: WorkspaceEnvironment?
        if foldsEnvironment, let environmentId = options.environmentId {
            foldedEnvironment = source.environments.first { $0.id == environmentId }
        }
        if let foldedEnvironment { layers.append(foldedEnvironment.variables) }
        if let collection = source.ancestors.first { layers.append(collection.variables) }
        layers.append(source.workspaceVariables)
        var merged = Self.merge(own: source.root.variables, inherited: layers)

        environments = foldsEnvironment ? [] : source.environments
        defaultEnvironmentName = foldsEnvironment ? nil : source.environments.first { $0.id == source.activeEnvironmentId }?.name

        // Global variables, only those the export uses. A global's value can use another global,
        // so this repeats until nothing more is needed.
        let globals = source.globalVariables.filter { $0.enabled && !$0.key.isEmpty }
        var addedGlobals: Set<String> = []
        let check = { (variables: [KeyValuePair], auth: AuthPolicy) in
            VariableReferenceScan.undefinedNames(
                variables: variables,
                extra: (foldsEnvironment ? [] : source.environments.flatMap(\.variables)),
                rootAuth: auth,
                items: source.items,
                requests: Array(source.requests.values),
                workspaceId: UUID()
            )
        }

        // Auth: what the root sends when it inherits.
        let inheritedLevels = [AuthInheritanceLevel(owner: .globals, name: "", policy: source.globalAuth),
                               AuthInheritanceLevel(owner: .workspace(UUID()), name: "", policy: source.workspaceAuth)]
            + source.ancestors.map { AuthInheritanceLevel(owner: .folder(UUID()), name: $0.name, policy: $0.auth) }
            + [AuthInheritanceLevel(owner: .folder(source.id), name: source.root.name, policy: source.root.auth)]
        let effective = inheritedLevels.effectiveAuth.auth
        let rootAuth: AuthPolicy = effective == .none ? .none : .custom(effective)

        for _ in 0..<8 {
            let undefined = check(merged + globals.filter { addedGlobals.contains($0.key) }, rootAuth)
            let needed = globals.filter { undefined.contains($0.key) && !addedGlobals.contains($0.key) }
            guard !needed.isEmpty else { break }
            addedGlobals.formUnion(needed.map(\.key))
        }
        var seenGlobals: Set<String> = []
        for global in globals where addedGlobals.contains(global.key) && seenGlobals.insert(global.key).inserted {
            merged.append(global)
        }

        // Settings: the nearest level that sets each field.
        var settings = source.root.settings
        for level in source.ancestors.reversed().map(\.settings) + [source.workspaceSettings] {
            settings = Self.filling(settings, from: level)
        }
        self.settings = settings

        // Scripts: a folder's enclosing levels run first.
        scripts = source.root.scripts
        let inheritedScripts = source.ancestors.filter { $0.scripts.isEnabled && $0.scripts.hasRunnableScript }
        if !inheritedScripts.isEmpty {
            var combined = ScriptSet()
            for phase in ScriptPhase.allCases {
                var pieces = inheritedScripts
                    .filter { $0.scripts.hasRunnableScript(phase) }
                    .map { Self.wrapped($0.scripts.source(for: phase), from: $0.name) }
                if source.root.scripts.runs(phase) {
                    pieces.append(source.root.scripts.source(for: phase))
                }
                combined.setSource(pieces.joined(separator: "\n\n"), for: phase)
            }
            scripts = combined
            warnings.warn(.mergedInheritedScripts)
        }

        // `origin` and `source` are Relay's own; no format has a place for them.
        if source.hasSpecSource || source.requests.values.contains(where: { $0.origin != nil }) {
            warnings.warn(.droppedSpecLinks)
        }

        // Take the secrets out.
        variables = redaction.variables(merged)
        auth = redaction.auth(rootAuth)
        items = redaction.items(items)
        requests = requests.mapValues { redaction.request($0) }
        environments = environments.map { environment in
            var environment = environment
            environment.variables = redaction.variables(environment.variables)
            return environment
        }
        // A folder's variables outrank the environment in Relay, but the folded ones become
        // collection variables, which a format's environments outrank.
        if !foldsEnvironment, source.isFolder {
            let folderNames = Set((source.ancestors.dropFirst().flatMap(\.variables) + source.root.variables)
                .filter(\.enabled).map(\.key))
            let clashes = Self.orderedUnique(source.environments.flatMap(\.variables)
                .filter { $0.enabled && folderNames.contains($0.key) }.map(\.key))
            if !clashes.isEmpty {
                warnings.warn(.environmentsOverrideVariables(clashes))
            }
        }
        redaction.addWarnings(to: &warnings)
    }

    /// Requests and folders in tree order.
    var requestCount: Int { items.requestIds().count }
    var folderCount: Int { items.folderIds().count }

    /// The names the document uses but doesn't define, for a final warning. `extra` is what the
    /// format defines elsewhere, such as its environments.
    func undefinedVariableNames(extra: [KeyValuePair] = []) -> [String] {
        VariableReferenceScan.undefinedNames(
            variables: variables,
            extra: extra,
            rootAuth: auth,
            items: items,
            requests: items.requestIds().compactMap { requests[$0] },
            workspaceId: UUID()
        ).filter { !$0.hasPrefix("$") }
    }

    /// Adds the warning about variables the document uses but doesn't define.
    mutating func warnAboutUndefinedVariables(extra: [KeyValuePair] = []) {
        let undefined = undefinedVariableNames(extra: extra)
        guard !undefined.isEmpty else { return }
        warnings.warn(.undefinedVariables(undefined, context: .export))
    }

    // MARK: Helpers

    /// `own` rows, then each inherited layer's enabled rows whose names aren't defined yet. An own
    /// row that's switched off is left out when an inherited row defines its name, since Relay
    /// skips it and importers keep only the first row of a name.
    static func merge(own: [KeyValuePair], inherited layers: [[KeyValuePair]]) -> [KeyValuePair] {
        var defined = Set(own.filter { $0.enabled && !$0.key.isEmpty }.map(\.key))
        var added: [KeyValuePair] = []
        for layer in layers {
            for row in layer where row.enabled && !row.key.isEmpty && !defined.contains(row.key) {
                defined.insert(row.key)
                added.append(row)
            }
        }
        let addedNames = Set(added.map(\.key))
        var seenOwn: Set<String> = []
        let kept = own.filter { row in
            if !row.enabled, addedNames.contains(row.key) { return false }
            if row.key.isEmpty { return true }
            return row.enabled ? true : seenOwn.insert(row.key).inserted
        }
        return kept + added
    }

    static func orderedUnique(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }

    static func filling(_ settings: RequestSettings, from level: RequestSettings) -> RequestSettings {
        var settings = settings
        settings.timeout = settings.timeout ?? level.timeout
        settings.followsRedirects = settings.followsRedirects ?? level.followsRedirects
        settings.maximumRedirects = settings.maximumRedirects ?? level.maximumRedirects
        settings.followsOriginalMethod = settings.followsOriginalMethod ?? level.followsOriginalMethod
        settings.keepsAuthorizationAcrossOrigins = settings.keepsAuthorizationAcrossOrigins ?? level.keepsAuthorizationAcrossOrigins
        settings.verifiesCertificates = settings.verifiesCertificates ?? level.verifiesCertificates
        settings.usesProxy = settings.usesProxy ?? level.usesProxy
        return settings
    }

    /// An enclosing level's script as it runs in Relay: in its own async function.
    static func wrapped(_ source: String, from name: String) -> String {
        let label = name.replacingOccurrences(of: "\n", with: " ")
        return "// From \"\(label)\"\n(async function () {\n\(source)\n})();"
    }
}
