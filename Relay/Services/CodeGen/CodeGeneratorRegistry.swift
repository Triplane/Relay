import Foundation
import Observation

/// The set of code generators available to the request preview: the ones Relay ships, plus any the
/// user has written.
///
/// Both kinds are the same type running in the same runtime, and a user generator whose manifest
/// claims a built-in's `id` shadows it. That makes "fork the built-in cURL generator" fall out of
/// the design with no special machinery — saving an edited built-in keeps its id, and deleting the
/// file restores the original.
///
/// A user generator's file is named after its manifest's `id`: saving renames the file when the
/// `id` changes, so the two stay in step and one file never claims another's id.
@Observable
final class CodeGeneratorRegistry {
    /// Bundled generator resources carry this prefix. Xcode's synchronized folders flatten
    /// resources into `Contents/Resources`, so a naming convention stands in for a subdirectory.
    nonisolated static let bundledPrefix = "relaygen-"

    private(set) var generators: [CodeGenerator] = []
    /// Generators that couldn't be loaded, for the settings pane to list. A broken generator is
    /// skipped, never fatal — the app must still launch with a half-written script on disk.
    private(set) var loadIssues: [LoadIssue] = []

    /// A generator file that didn't load, and why.
    nonisolated struct LoadIssue: Identifiable, Hashable, Sendable {
        /// The file's name, such as "my-generator.js".
        var fileName: String
        /// The user file's name without `.js`, for saving and deleting it; nil for a built-in.
        var storageId: String?
        /// Nil when the file couldn't be read.
        var source: String?
        var message: String

        var id: String { storageId.map { "user/\($0)" } ?? "built-in/\(fileName)" }
    }

    /// Why a save or duplicate was refused.
    nonisolated enum SaveError: LocalizedError, Equatable {
        case invalidId(String)
        case idInUse(String)
        case copyKeepsId(String)

        var errorDescription: String? {
            switch self {
            case .invalidId(let id):
                "“\(id)” isn't a valid generator ID. Use letters, digits, “.”, “_” and “-”."
            case .idInUse(let id):
                "Another generator file already uses the ID “\(id)”."
            case .copyKeepsId(let name):
                "Couldn't give the copy of “\(name)” a new ID. Duplicate its file and change the id in its manifest."
            }
        }
    }

    /// A user generator as it comes off disk: its file name without `.js`, and its source, nil
    /// when the file couldn't be read.
    typealias UserSource = (id: String, source: String?, url: URL?)

    /// Exposed so callers can run scripts off the main actor; the runtime blocks its caller while a
    /// script runs.
    let runtime: ScriptRuntime
    /// Where user generators come from. Injectable so tests can exercise the merge rules without
    /// writing into the user's real generators folder.
    private let loadUserSources: @Sendable () async -> [UserSource]
    /// Where saved user generators go, by file name without `.js`. Injectable for the same reason
    /// as `loadUserSources`.
    private let persistUserSource: @Sendable (_ id: String, _ source: String) async throws -> Void
    /// Deletes a user generator's file, by file name without `.js`.
    private let removeUserSource: @Sendable (_ id: String) async throws -> Void

    init(
        runtime: ScriptRuntime = .shared,
        loadUserSources: (@Sendable () async -> [UserSource])? = nil,
        persistUserSource: (@Sendable (_ id: String, _ source: String) async throws -> Void)? = nil,
        removeUserSource: (@Sendable (_ id: String) async throws -> Void)? = nil
    ) {
        self.runtime = runtime
        self.loadUserSources = loadUserSources ?? {
            let loaded = (try? await StorageService.shared.loadAllGenerators()) ?? []
            return loaded.map { (id: $0.id, source: $0.source, url: Optional($0.url)) }
        }
        self.persistUserSource = persistUserSource ?? { id, source in
            try await StorageService.shared.saveGenerator(id: id, source: source)
        }
        self.removeUserSource = removeUserSource ?? { id in
            try await StorageService.shared.deleteGenerator(id: id)
        }
    }

    /// The generators that export `kind` of request, in load order.
    func generators(for kind: CodeGenerator.Kind) -> [CodeGenerator] {
        generators.filter { $0.manifest.kind == kind }
    }

    /// The generators of `kind` grouped for the picker, ordered by each group's lowest `order`.
    /// The ungrouped section (built-ins with an empty `group`, such as Raw) sorts first.
    func groups(for kind: CodeGenerator.Kind) -> [(name: String, generators: [CodeGenerator])] {
        let grouped = Dictionary(grouping: generators(for: kind)) { $0.manifest.group }
        return grouped
            .map { name, members in
                (name: name, generators: members.sorted { lhs, rhs in
                    lhs.manifest.order == rhs.manifest.order
                        ? lhs.manifest.name < rhs.manifest.name
                        : lhs.manifest.order < rhs.manifest.order
                })
            }
            .sorted { lhs, rhs in
                let lhsOrder = lhs.generators.first?.manifest.order ?? 0
                let rhsOrder = rhs.generators.first?.manifest.order ?? 0
                return lhsOrder == rhsOrder ? lhs.name < rhs.name : lhsOrder < rhsOrder
            }
    }

    /// Runs `generator` off the main actor: the runtime blocks its caller while the script runs.
    func generate(_ generator: CodeGenerator, for request: ExportRequest) async throws -> CodeGenerationResult {
        let runtime = runtime
        return try await Task.detached(priority: .userInitiated) {
            try runtime.generate(generator, request: request)
        }.value
    }

    subscript(id: String) -> CodeGenerator? {
        generators.first { $0.id == id }
    }

    /// The names (without `.js`) of every user generator file, loaded or not.
    var userFileIds: Set<String> {
        Set(generators.compactMap(\.storageId) + loadIssues.compactMap(\.storageId))
    }

    /// `base`, or `base-2`, `base-3`… — the first id no loaded generator or user file uses.
    func uniqueId(startingFrom base: String) -> String {
        let files = userFileIds
        var candidate = base
        var suffix = 2
        while self[candidate] != nil || files.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    /// Generator ids double as file names, so they are limited to a safe character set.
    nonisolated static func isValidId(_ id: String) -> Bool {
        id.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._\-]{0,63}/#) != nil
    }

    /// Whether `id` names a file directly inside the generators folder. Looser than `isValidId`,
    /// so a file named by hand can still be saved and deleted.
    nonisolated static func isSafeFileStem(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix(".") && !id.contains("/") && !id.contains(":") && !id.contains("\0")
    }

    // MARK: - Loading

    func load() async {
        var issues: [LoadIssue] = []
        var byId: [String: CodeGenerator] = [:]
        var order: [String] = []

        func insert(_ generator: CodeGenerator) {
            if byId[generator.id] == nil { order.append(generator.id) }
            byId[generator.id] = generator
        }

        for (id, source) in Self.bundledSources() {
            let fileName = "\(Self.bundledPrefix)\(id).js"
            do {
                let manifest = try runtime.manifest(for: source, id: id)
                insert(CodeGenerator(manifest: manifest, source: source, isBuiltIn: true, fileURL: nil))
            } catch let error as CodeGeneratorError {
                issues.append(LoadIssue(fileName: fileName, source: source, message: error.message))
            } catch {
                issues.append(LoadIssue(fileName: fileName, source: source, message: error.localizedDescription))
            }
        }

        // Loaded second so a user script shadows the built-in sharing its id.
        var userGenerators: [CodeGenerator] = []
        for entry in await loadUserSources() {
            let fileName = "\(entry.id).js"
            guard let source = entry.source else {
                issues.append(LoadIssue(fileName: fileName, storageId: entry.id, message: "The file couldn't be read as UTF-8 text."))
                continue
            }
            do {
                let manifest = try runtime.manifest(for: source, id: entry.id)
                userGenerators.append(CodeGenerator(
                    manifest: manifest,
                    source: source,
                    isBuiltIn: false,
                    fileURL: entry.url,
                    storageId: entry.id
                ))
            } catch let error as CodeGeneratorError {
                issues.append(LoadIssue(fileName: fileName, storageId: entry.id, source: source, message: error.message))
            } catch {
                issues.append(LoadIssue(fileName: fileName, storageId: entry.id, source: source, message: error.localizedDescription))
            }
        }

        // Two files claiming one id: the file named after it wins, else the first by name.
        let claims = Dictionary(grouping: userGenerators, by: \.id)
        for generator in userGenerators {
            let rivals = claims[generator.id] ?? []
            let winner = rivals.first { $0.storageId == generator.id } ?? rivals[0]
            if winner.storageId == generator.storageId {
                insert(generator)
            } else {
                issues.append(LoadIssue(
                    fileName: "\(generator.storageId ?? generator.id).js",
                    storageId: generator.storageId,
                    source: generator.source,
                    message: "Declares the id “\(generator.id)”, which “\(winner.storageId ?? generator.id).js” already uses."
                ))
            }
        }

        let loaded = order.compactMap { byId[$0] }
        await MainActor.run {
            self.generators = loaded
            self.loadIssues = issues
        }
    }

    nonisolated static func bundledSources() -> [(id: String, source: String)] {
        guard let urls = Bundle.main.urls(forResourcesWithExtension: "js", subdirectory: nil) else {
            return []
        }
        return urls
            .filter { $0.lastPathComponent.hasPrefix(bundledPrefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                let id = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: bundledPrefix, with: "")
                return (id: id, source: source)
            }
    }

    // MARK: - Mutating user generators

    /// Saves `source` as a user generator in the file named after its manifest's `id`, replacing
    /// the user file `storageId` (renaming it when the `id` changed). A source whose manifest
    /// can't be read is saved as it is, to `storageId` or else `fallbackId`, and then appears in
    /// `loadIssues`. `fallbackId` is also the id of a manifest that declares none, as at load.
    /// Returns the id saved under.
    @discardableResult
    func save(source: String, fallbackId: String, replacing storageId: String? = nil) async throws -> String {
        let previousId = storageId.flatMap { stem in generators.first { $0.storageId == stem }?.id }
        let target: String
        if let manifest = try? runtime.manifest(for: source, id: storageId ?? fallbackId) {
            target = manifest.id
            guard Self.isValidId(target) else { throw SaveError.invalidId(target) }
            if target != storageId, userFileIds.contains(target) { throw SaveError.idInUse(target) }
        } else {
            target = storageId ?? fallbackId
        }

        // Written before the old file goes, so a failed rename never loses the generator.
        try await persistUserSource(target, source)
        if let storageId, storageId != target {
            try await removeUserSource(storageId)
        }
        runtime.invalidate(id: target)
        if let previousId { runtime.invalidate(id: previousId) }
        await load()
        return target
    }

    /// Removes a user generator's file, by its name without `.js`. When it was shadowing a
    /// built-in, the built-in comes back.
    func delete(storageId: String) async throws {
        let previousId = generators.first { $0.storageId == storageId }?.id
        try await removeUserSource(storageId)
        if let previousId { runtime.invalidate(id: previousId) }
        await load()
    }

    /// Saves a copy of `generator` under a new id, named "<name> Copy". Returns the copy's id.
    @discardableResult
    func duplicate(_ generator: CodeGenerator) async throws -> String {
        let id = uniqueId(startingFrom: "\(generator.id)-copy")
        let source = Self.duplicateSource(generator.source, newId: id, newName: "\(generator.manifest.name) Copy")
        // A manifest the override can't change (a frozen object, say) would keep the original's
        // id, and the copy would replace it.
        guard (try? runtime.manifest(for: source, id: id))?.id == id else {
            throw SaveError.copyKeepsId(generator.manifest.name)
        }
        return try await save(source: source, fallbackId: id)
    }

    /// Introduces the statement `duplicateSource` appends.
    nonisolated static let copyOverrideComment = "// The copy's own id and name."

    /// `source` with a statement appended that gives its manifest `newId` and `newName`, however
    /// the manifest was written. The manifest object is changed in place rather than reassigned,
    /// since a `const manifest` can't be. Duplicating a copy replaces its override rather than
    /// adding another.
    nonisolated static func duplicateSource(_ source: String, newId: String, newName: String) -> String {
        var base = source
        if let marker = base.range(of: "\n\n" + copyOverrideComment + "\n", options: .backwards) {
            let tail = base[marker.upperBound...]
            if tail.hasPrefix("Object.assign(manifest, {"),
               tail.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").count == 1 {
                base = String(base[..<marker.lowerBound])
            }
        }
        while base.hasSuffix("\n") { base.removeLast() }
        return base + "\n\n" + copyOverrideComment + "\n"
            + "Object.assign(manifest, { id: \(javaScriptLiteral(newId)), name: \(javaScriptLiteral(newName)) });\n"
    }

    /// `string` as a JavaScript string literal (JSON's, which JavaScript reads the same way).
    private nonisolated static func javaScriptLiteral(_ string: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(string), let literal = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return literal
    }

    // MARK: - Generating

    func generate(id: String, request: ExportRequest) throws -> CodeGenerationResult {
        guard let generator = self[id] else {
            throw CodeGeneratorError.invalidManifest("no generator named “\(id)”")
        }
        return try runtime.generate(generator, request: request)
    }
}
