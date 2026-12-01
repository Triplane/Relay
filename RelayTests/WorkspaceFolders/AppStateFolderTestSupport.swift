import Foundation
import Testing
@testable import Relay

/// An `AppState` over its own temporary storage, plus a place for folders the "user" picks
/// (outside that storage), for tests of workspace folders through `AppState`. Saves only reach
/// the temporary storage, so `persists` is safe to leave on.
@MainActor
final class AppStateFolderFixture {
    let root: URL
    /// Relay's own storage.
    let base: URL
    /// Where folders the user picks go.
    let userFolders: URL
    let keys = InMemorySecretStore()
    let persists: Bool
    let watches: Bool
    let connectionDriver: ConnectionDriverFactory?
    private(set) var storage: StorageService
    private(set) var appState: AppState

    init(persists: Bool = true, watches: Bool = false, connectionDriver: ConnectionDriverFactory? = nil) async {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayFolderTests-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        base = root.appendingPathComponent("Relay", isDirectory: true)
        userFolders = root.appendingPathComponent("User", isDirectory: true)
        try? FileManager.default.createDirectory(at: userFolders, withIntermediateDirectories: true)
        self.persists = persists
        self.watches = watches
        self.connectionDriver = connectionDriver
        storage = StorageService(baseURL: base, dataKeyStore: keys)
        appState = Self.makeAppState(storage: storage, persists: persists, watches: watches, connectionDriver: connectionDriver)
        await appState.loadFromDisk()?.value
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private static func makeAppState(storage: StorageService, persists: Bool, watches: Bool, connectionDriver: ConnectionDriverFactory?) -> AppState {
        AppState(
            persistsChanges: persists,
            storage: storage,
            bookmarks: PathBookmarks(),
            watchesFolders: watches,
            environment: .test(connectionDriver: connectionDriver)
        )
    }

    /// The next launch: a new storage instance and `AppState` over the same files and key.
    func relaunch() async {
        appState.folderWatcher?.unwatchAll()
        storage = StorageService(baseURL: base, dataKeyStore: keys)
        appState = Self.makeAppState(storage: storage, persists: persists, watches: watches, connectionDriver: connectionDriver)
        await appState.loadFromDisk()?.value
    }

    var workspaceId: UUID { appState.workspaces[0].id }

    /// Waits until the folder watcher has dealt with everything written to `root` so far: writes a
    /// `.json` file it notices but never reloads for, and waits for a check that started after it
    /// to finish. FSEvents reports in order, so earlier writes have been checked by then.
    func settleWatcher(in root: URL) async -> Bool {
        let mark = appState.folderChecksStarted
        try? write("{}", to: "watcher-sentinel-\(UUID().uuidString).json", in: root)
        return await eventually { self.appState.latestFinishedFolderCheck > mark }
    }

    func relayRoot(of id: UUID) -> URL {
        storage.workspaceFolders.relayStoredRoot(for: id)
    }

    /// A folder the user might pick (not created).
    func userFolder(_ name: String) -> URL {
        userFolders.appendingPathComponent(name, isDirectory: true)
    }

    /// Adds a collection holding requests with these names to a workspace (the first by default)
    /// and saves.
    @discardableResult
    func addCollection(_ name: String, requests names: [String], to workspaceId: UUID? = nil) async -> (collectionId: UUID, requestIds: [UUID]) {
        let workspaceId = workspaceId ?? self.workspaceId
        let collectionId = appState.createCollection(in: workspaceId, name: name)!
        var ids: [UUID] = []
        for requestName in names {
            let id = appState.createRequest(in: .collection(collectionId))!
            appState.requests[id]?.name = requestName
            appState.requests[id]?.url = "https://api.example.com/\(requestName.lowercased())"
            ids.append(id)
        }
        await appState.saveNow()
        return (collectionId, ids)
    }

    // MARK: Files

    func url(_ path: String, in folder: URL) -> URL {
        folder.appendingPathComponent(path)
    }

    func exists(_ path: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(path, in: folder).path)
    }

    func readJSON(_ path: String, in folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url(path, in: folder))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func writeJSON(_ object: [String: Any], to path: String, in folder: URL) throws {
        let target = url(path, in: folder)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: target)
    }

    func write(_ text: String, to path: String, in folder: URL) throws {
        let target = url(path, in: folder)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
    }

    /// The `.json` files under a folder, as sorted relative paths.
    func files(in folder: URL) -> [String] {
        let rootPath = folder.resolvingSymlinksInPath().path
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var paths: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "json" else { continue }
            paths.append(String(url.resolvingSymlinksInPath().path.dropFirst(rootPath.count + 1)))
        }
        return paths.sorted()
    }

    /// Everything in a folder's `.json` files, for checking what was written.
    func allText(in folder: URL) throws -> String {
        try files(in: folder).map { try String(contentsOf: url($0, in: folder), encoding: .utf8) }.joined(separator: "\n")
    }

    /// Writes a workspace's documents to a folder, as another Mac would have.
    func writeWorkspaceFolder(_ workspace: Workspace, requests: [HTTPRequestModel] = [], to folder: URL) throws {
        let projection = try WorkspaceDocuments.project(
            workspace: workspace,
            requests: Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) })
        )
        for (path, data) in projection.files {
            let target = url(path, in: folder)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
    }

    /// A workspace with one collection and request, ready to write with `writeWorkspaceFolder`.
    static func sampleWorkspace(name: String = "Shared", requestName: String = "Ping") -> (Workspace, [HTTPRequestModel]) {
        let id = UUID()
        let request = HTTPRequestModel(name: requestName, url: "https://example.com/ping", workspaceId: id)
        let workspace = Workspace(id: id, name: name, collections: [Collection(name: "API", items: [.request(id: request.id)])])
        return (workspace, [request])
    }
}

/// An undo manager that doesn't need the run loop to close its groups.
@MainActor
func makeTestUndoManager(for window: WindowState) -> UndoManager {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    window.undoRegistrar.undoManager = undoManager
    return undoManager
}

@MainActor
func grouped<Result>(_ undoManager: UndoManager, _ action: () async throws -> Result) async rethrows -> Result {
    undoManager.beginUndoGrouping()
    defer { undoManager.endUndoGrouping() }
    return try await action()
}
