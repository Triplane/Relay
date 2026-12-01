import CryptoKit
import Foundation

/// Reads and writes workspace folders: Relay's own, under `Application Support/Relay/workspaces/
/// <workspace-uuid>/`, and folders the user chose. `StorageService` keeps everything else.
///
/// The store remembers what it last read or wrote for each file of each workspace (`Tracked.files`).
/// A save writes only files whose bytes differ from that and deletes only files it knows the
/// workspace no longer has, so saving with nothing changed writes nothing and a file Relay hasn't
/// loaded, such as one that just arrived from a pull, is never deleted. Before writing it checks
/// that every file it's about to replace or delete is still what it last saw; if anything changed
/// outside Relay, it writes nothing and reports `.changedOnDisk`, so the workspace is reloaded and
/// what's on disk wins.
actor WorkspaceFolderStore {
    /// `Application Support/Relay/workspaces`, where Relay-stored workspaces live.
    nonisolated let relayStorageURL: URL
    nonisolated let secretStore: LocalSecretStore

    private struct Tracked {
        var root: URL
        var isRelayStored: Bool
        /// Each document's digest as last read or written, by relative path.
        var files: [String: SHA256.Digest]
        var records: [UUID: WorkspaceFileLayout.Record]
        /// The secret store's entries as last read or written; nil while its file can't be read,
        /// so it's never overwritten.
        var secrets: [String: String]?
        /// False while the workspace has files that can't be read, or can't be shown at all.
        var isWritable: Bool
        /// Bumped by every load, so a save of what was in memory before a reload is refused.
        var generation = 0
    }

    private var tracked: [UUID: Tracked] = [:]
    private var lastGeneration = 0
    private let fileManager = FileManager.default

    init(relayStorageURL: URL, secretsURL: URL, cipher: FieldCipher) {
        self.relayStorageURL = relayStorageURL
        self.secretStore = LocalSecretStore(directory: secretsURL, cipher: cipher)
    }

    nonisolated func relayStoredRoot(for id: UUID) -> URL {
        relayStorageURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // MARK: - Loading

    nonisolated enum LoadOutcome: Sendable {
        case loaded(WorkspaceDocuments.AssembledWorkspace)
        case unavailable(WorkspaceUnavailability)
    }

    /// A load's outcome and its generation, which saves of what it loaded pass back.
    nonisolated struct Load: Sendable {
        var outcome: LoadOutcome
        var generation: Int
    }

    /// The ids of the Relay-stored workspaces on disk: directories under `relayStorageURL` named
    /// by a UUID.
    func relayStoredWorkspaceIds() -> [UUID] {
        guard let contents = try? fileManager.contentsOfDirectory(at: relayStorageURL, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return contents.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return UUID(uuidString: url.lastPathComponent)
        }
    }

    /// Reads a workspace's folder and starts tracking it. `id` is the workspace Relay expects
    /// there; a folder holding another is unavailable.
    func load(id: UUID, root: URL, isRelayStored: Bool) -> Load {
        lastGeneration += 1
        var entry = Tracked(root: root, isRelayStored: isRelayStored, files: [:], records: [:], secrets: nil, isWritable: false, generation: lastGeneration)
        defer { tracked[id] = entry }
        return Load(outcome: assemble(id: id, into: &entry), generation: entry.generation)
    }

    private func assemble(id: UUID, into entry: inout Tracked) -> LoadOutcome {
        let root = entry.root
        let isRelayStored = entry.isRelayStored
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .unavailable(.folderMissing(path: isRelayStored ? nil : root.path))
        }
        let files = readDocuments(in: root)
        let secrets = secretStore.read(LocalSecretStore.name(for: id))
        if case .entries(let entries) = secrets { entry.secrets = entries }

        switch WorkspaceDocuments.assemble(files: files, secrets: entry.secrets ?? [:]) {
        case .unavailable(let reason):
            return .unavailable(reason)
        case .workspace(let assembled):
            guard assembled.workspace.id == id else { return .unavailable(.differentWorkspace) }
            for path in assembled.documentPaths {
                if let data = files[path] { entry.files[path] = SHA256.hash(data: data) }
            }
            entry.records = assembled.records
            entry.isWritable = assembled.issues.isEmpty
            return .loaded(assembled)
        }
    }

    /// The workspace document of a folder that isn't open yet: what Open Workspace… checks.
    func readHeader(at root: URL) -> Result<WorkspaceDocumentHeader, WorkspaceUnavailability> {
        let url = root.appendingPathComponent(WorkspaceFileLayout.workspaceFile)
        return WorkspaceDocuments.readWorkspaceDocument(try? Data(contentsOf: url))
    }

    /// Keeps a workspace from being written, for problems found outside the folder (a request id
    /// another workspace already uses).
    func markReadOnly(_ id: UUID) {
        tracked[id]?.isWritable = false
    }

    // MARK: - Saving

    nonisolated enum SaveResult: Equatable, Sendable {
        /// Nothing differed from what's on disk.
        case unchanged
        case saved
        /// Read-only or unavailable, so not written.
        case skipped
        /// A file Relay was about to replace or delete changed outside Relay. Nothing was written;
        /// the workspace should be reloaded.
        case changedOnDisk
    }

    /// Saves a workspace as loaded at `generation`. One the store hasn't seen yet (just created, or
    /// restored by undo) goes to `newRoot`. A workspace reloaded since `generation` isn't written:
    /// what's in memory predates the reload.
    func save(_ workspace: Workspace, requests: [UUID: HTTPRequestModel], newRoot: URL, isRelayStored: Bool, generation: Int) throws -> SaveResult {
        var entry = tracked[workspace.id] ?? newEntry(for: workspace.id, root: newRoot, isRelayStored: isRelayStored, generation: generation)
        guard entry.isWritable, entry.generation == generation else { return .skipped }

        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests, previous: entry.records)
        var writes: [(path: String, data: Data, digest: SHA256.Digest)] = []
        for (path, data) in projection.files {
            let digest = SHA256.hash(data: data)
            if entry.files[path] != digest { writes.append((path, data, digest)) }
        }
        let deletes = entry.files.keys.filter { projection.files[$0] == nil }

        // Check everything first, so a change on disk stops the whole save rather than half of it.
        for write in writes where digest(of: write.path, in: entry.root) != entry.files[write.path] {
            return .changedOnDisk
        }
        for path in deletes {
            if let onDisk = digest(of: path, in: entry.root), onDisk != entry.files[path] { return .changedOnDisk }
        }

        // Written before anything is deleted, so a rename is never missing from disk.
        for write in writes.sorted(by: { $0.path < $1.path }) {
            let url = entry.root.appendingPathComponent(write.path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write.data.write(to: url, options: .atomic)
            entry.files[write.path] = write.digest
        }
        for path in deletes {
            try? fileManager.removeItem(at: entry.root.appendingPathComponent(path))
            entry.files[path] = nil
            removeEmptyDirectories(above: path, in: entry.root)
        }
        entry.records = projection.records
        let secretsChanged = entry.secrets != nil && entry.secrets != projection.secrets
        if secretsChanged {
            try secretStore.write(projection.secrets, to: LocalSecretStore.name(for: workspace.id))
            entry.secrets = projection.secrets
        }
        tracked[workspace.id] = entry
        return writes.isEmpty && deletes.isEmpty && !secretsChanged ? .unchanged : .saved
    }

    private func newEntry(for id: UUID, root: URL, isRelayStored: Bool, generation: Int) -> Tracked {
        var entry = Tracked(root: root, isRelayStored: isRelayStored, files: [:], records: [:], secrets: nil, isWritable: true, generation: generation)
        if case .entries(let entries) = secretStore.read(LocalSecretStore.name(for: id)) { entry.secrets = entries }
        return entry
    }

    // MARK: - Changes On Disk

    /// Whether any of the workspace's documents differ from what Relay last read or wrote, or a new
    /// one has appeared: a change made outside Relay. A workspace that's unavailable counts as
    /// changed whenever its folder does, so it's tried again.
    func hasChangesOnDisk(_ id: UUID) -> Bool {
        guard let entry = tracked[id] else { return false }
        let files = readDocuments(in: entry.root)
        // The documents an assembly reads, exactly: a stray file the workspace doesn't use isn't a
        // change.
        guard case .workspace(let assembled) = WorkspaceDocuments.assemble(files: files) else {
            return !entry.files.isEmpty
        }
        var current: [String: SHA256.Digest] = [:]
        for path in assembled.documentPaths {
            if let data = files[path] { current[path] = SHA256.hash(data: data) }
        }
        return current != entry.files
    }

    /// The tracked workspaces and whether each is Relay-stored.
    func trackedWorkspaces() -> [UUID: Bool] {
        tracked.mapValues(\.isRelayStored)
    }

    nonisolated struct Location: Sendable, Equatable {
        var root: URL
        var isRelayStored: Bool
    }

    func location(of id: UUID) -> Location? {
        tracked[id].map { Location(root: $0.root, isRelayStored: $0.isRelayStored) }
    }

    // MARK: - Moving And Removing

    /// Whether a folder can take a workspace: it doesn't exist yet, or holds nothing but hidden
    /// files.
    nonisolated func isEmptyFolder(_ url: URL) -> Bool {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
            return !FileManager.default.fileExists(atPath: url.path)
        }
        return contents.allSatisfy { $0.hasPrefix(".") }
    }

    nonisolated enum RelocationError: LocalizedError, Equatable {
        case folderNotEmpty
        case unreadableFiles

        var errorDescription: String? {
            switch self {
            case .folderNotEmpty: "The folder isn't empty."
            case .unreadableFiles: "The folder has files Relay can't read."
            }
        }
    }

    /// Writes the whole workspace to `root`, which must be empty, and tracks it there from now on.
    /// A Relay-stored copy it leaves is deleted; a user's folder it leaves is left alone.
    ///
    /// With `allowingSameWorkspace`, `root` may instead already hold this workspace (as it does
    /// when undo or redo moves it back to where it just was): what's there is brought up to date
    /// like any save.
    @discardableResult
    func relocate(_ workspace: Workspace, requests: [UUID: HTTPRequestModel], to root: URL, isRelayStored: Bool, allowingSameWorkspace: Bool = false) throws -> Leftover? {
        let previous = tracked[workspace.id]
        // A Relay-stored copy is deleted only once the caller has recorded the new location.
        let leftover = previous.flatMap { $0.isRelayStored && $0.root != root ? Leftover(root: $0.root, files: $0.files) : nil }
        guard isEmptyFolder(root) else {
            guard allowingSameWorkspace, case .success(let header) = readHeader(at: root), header.id == workspace.id else {
                throw RelocationError.folderNotEmpty
            }
            let generation = previous?.generation ?? 0
            var entry = Tracked(root: root, isRelayStored: isRelayStored, files: [:], records: [:], secrets: nil, isWritable: false, generation: generation)
            guard case .loaded = assemble(id: workspace.id, into: &entry), entry.isWritable else {
                throw RelocationError.unreadableFiles
            }
            tracked[workspace.id] = entry
            _ = try save(workspace, requests: requests, newRoot: root, isRelayStored: isRelayStored, generation: generation)
            return leftover
        }
        let projection = try WorkspaceDocuments.project(workspace: workspace, requests: requests, previous: previous?.records ?? [:])
        var entry = Tracked(root: root, isRelayStored: isRelayStored, files: [:], records: projection.records, secrets: previous?.secrets, isWritable: true, generation: previous?.generation ?? 0)
        do {
            for (path, data) in projection.files.sorted(by: { $0.key < $1.key }) {
                let url = root.appendingPathComponent(path)
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                entry.files[path] = SHA256.hash(data: data)
            }
        } catch {
            // Don't leave half a workspace behind in the new folder.
            for path in entry.files.keys {
                try? fileManager.removeItem(at: root.appendingPathComponent(path))
                removeEmptyDirectories(above: path, in: root)
            }
            throw error
        }
        if previous == nil, case .entries(let entries) = secretStore.read(LocalSecretStore.name(for: workspace.id)) {
            entry.secrets = entries
        }
        if entry.secrets != nil, entry.secrets != projection.secrets {
            try secretStore.write(projection.secrets, to: LocalSecretStore.name(for: workspace.id))
            entry.secrets = projection.secrets
        }
        tracked[workspace.id] = entry
        return leftover
    }

    /// The Relay-stored copy a move left behind.
    nonisolated struct Leftover: Sendable {
        fileprivate var root: URL
        fileprivate var files: [String: SHA256.Digest]
    }

    /// Deletes what a move left in Relay's storage, once the new location is recorded.
    func removeLeftover(_ leftover: Leftover) {
        deleteKnownFiles(in: leftover.root, files: leftover.files)
    }

    /// Stops tracking a workspace whose folder is the user's: Relay leaves it and its secrets alone,
    /// so opening the folder again brings both back.
    func forget(_ id: UUID) {
        tracked[id] = nil
    }

    /// Deletes a Relay-stored workspace's files (only those Relay wrote or read, and only while
    /// they're unchanged) and its secrets, and stops tracking it.
    func deleteRelayStored(_ id: UUID) {
        guard let entry = tracked.removeValue(forKey: id), entry.isRelayStored else { return }
        deleteKnownFiles(of: entry)
        secretStore.remove(LocalSecretStore.name(for: id))
    }

    /// Moves a Relay-stored workspace's folder to the Trash, whatever it holds: for one that can't
    /// be read at all, which only the user can decide to throw away.
    func trashRelayStored(_ id: UUID) throws {
        let root = relayStoredRoot(for: id)
        tracked[id] = nil
        if fileManager.fileExists(atPath: root.path) {
            try fileManager.trashItem(at: root, resultingItemURL: nil)
        }
        secretStore.remove(LocalSecretStore.name(for: id))
    }

    private func deleteKnownFiles(of entry: Tracked) {
        deleteKnownFiles(in: entry.root, files: entry.files)
    }

    private func deleteKnownFiles(in root: URL, files: [String: SHA256.Digest]) {
        for (path, known) in files where digest(of: path, in: root) == known {
            try? fileManager.removeItem(at: root.appendingPathComponent(path))
            removeEmptyDirectories(above: path, in: root)
        }
        if isEmptyFolder(root) {
            try? fileManager.removeItem(at: root)
        }
    }

    // MARK: - Copies

    /// Reads a workspace folder once, without tracking it, with this Mac's secrets for that
    /// workspace: what Import → Relay Workspace… copies.
    func readWorkspaceCopy(at root: URL) -> Result<WorkspaceDocuments.AssembledWorkspace, WorkspaceUnavailability> {
        guard isDirectory(root) else { return .failure(.folderMissing(path: root.path)) }
        let header: WorkspaceDocumentHeader
        switch readHeader(at: root) {
        case .success(let value): header = value
        case .failure(let reason): return .failure(reason)
        }
        switch WorkspaceDocuments.assemble(files: readDocuments(in: root), secrets: secrets(of: header.id)) {
        case .workspace(let assembled): return .success(assembled)
        case .unavailable(let reason): return .failure(reason)
        }
    }

    /// Reads one collection's directory once, without tracking it: what Import → Relay
    /// Collection… copies. `workspaceId` is the workspace the directory belongs to, when known, so
    /// its secrets on this Mac come along.
    func readCollectionCopy(at root: URL, secretsOf workspaceId: UUID?) -> Result<WorkspaceDocuments.AssembledCollection, WorkspaceUnavailability> {
        guard isDirectory(root) else { return .failure(.folderMissing(path: root.path)) }
        let secrets = workspaceId.map(secrets(of:)) ?? [:]
        switch WorkspaceDocuments.assembleCollection(files: readDocuments(in: root, isCollection: true), secrets: secrets) {
        case .collection(let assembled): return .success(assembled)
        case .unavailable(let reason): return .failure(reason)
        }
    }

    private func secrets(of workspaceId: UUID) -> [String: String] {
        if case .entries(let entries) = secretStore.read(LocalSecretStore.name(for: workspaceId)) { return entries }
        return [:]
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: - Files

    private func digest(of path: String, in root: URL) -> SHA256.Digest? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(path)) else { return nil }
        return SHA256.hash(data: data)
    }

    /// Every `.json` file under `root` at a place a document can be, by relative path: anywhere in a
    /// collection's directory (`isCollection`), only the document locations in a workspace folder.
    /// Hidden files and directories (`.git`, editors' temporary files) and other file types are
    /// skipped.
    private func readDocuments(in root: URL, isCollection: Bool = false) -> [String: Data] {
        var files: [String: Data] = [:]
        for path in documentPaths(in: root, isCollection: isCollection) {
            if let data = try? Data(contentsOf: root.appendingPathComponent(path)) { files[path] = data }
        }
        return files
    }

    private func documentPaths(in root: URL, isCollection: Bool) -> [String] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        var paths: [String] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == WorkspaceFileLayout.fileExtension,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let relative = String(path.dropFirst(rootPath.count + 1))
            if isCollection || WorkspaceFileLayout.isDocumentLocation(relative) { paths.append(relative) }
        }
        return paths
    }

    /// Removes the directories above `path` that are left empty (or hold only hidden files such as
    /// `.DS_Store`), up to but not including `root`.
    private func removeEmptyDirectories(above path: String, in root: URL) {
        var components = path.split(separator: "/").dropLast()
        while !components.isEmpty {
            let url = root.appendingPathComponent(components.joined(separator: "/"), isDirectory: true)
            guard let contents = try? fileManager.contentsOfDirectory(atPath: url.path),
                  contents.allSatisfy({ $0.hasPrefix(".") }) else { return }
            try? fileManager.removeItem(at: url)
            components = components.dropLast()
        }
    }
}
