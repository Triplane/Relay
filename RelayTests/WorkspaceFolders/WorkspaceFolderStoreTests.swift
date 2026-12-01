import Foundation
import Testing
@testable import Relay

struct WorkspaceFolderStoreTests {
    private typealias Fixtures = WorkspaceFolderFixtures

    /// A store with `workspace` saved once in Relay's storage.
    private func savedStore(_ workspace: Workspace, _ requests: [UUID: HTTPRequestModel]) async throws -> (store: WorkspaceFolderStore, root: URL, base: URL) {
        let (store, base) = Fixtures.makeStore()
        let root = store.relayStoredRoot(for: workspace.id)
        let result = try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: 0)
        #expect(result == .saved)
        return (store, root, base)
    }

    private func save(_ store: WorkspaceFolderStore, _ workspace: Workspace, _ requests: [UUID: HTTPRequestModel], root: URL, generation: Int = 0) async throws -> WorkspaceFolderStore.SaveResult {
        try await store.save(workspace, requests: requests, newRoot: root, isRelayStored: true, generation: generation)
    }

    /// Sets every file's modification date to one long past, so a rewrite shows as a later date
    /// without waiting out the file system's date resolution, and returns the dates.
    private func backdate(_ root: URL) throws -> [String: Date] {
        let past = Date(timeIntervalSinceReferenceDate: 0)
        for path in Fixtures.files(in: root).keys {
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: root.appendingPathComponent(path).path)
        }
        return Fixtures.modificationDates(in: root)
    }

    @Test func aSaveWithNoChangesWritesNothing() async throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let (store, root, _) = try await savedStore(workspace, requests)
        let dates = try backdate(root)
        #expect(try await save(store, workspace, requests, root: root) == .unchanged)
        #expect(Fixtures.modificationDates(in: root) == dates)
    }

    @Test func editingOneRequestWritesOneFile() async throws {
        var (workspace, requests) = Fixtures.richWorkspace()
        let (store, root, _) = try await savedStore(workspace, requests)
        let before = Fixtures.files(in: root)
        let dates = try backdate(root)

        let chargeId = workspace.collections[0].items[0].id
        requests[chargeId]?.url = "https://api.example.com/v2/charges"
        #expect(try await save(store, workspace, requests, root: root) == .saved)

        let after = Fixtures.files(in: root)
        let changed = after.filter { before[$0.key] != $0.value }.map(\.key)
        #expect(changed == ["collections/payments/create-charge.json"])
        let rewritten = Fixtures.modificationDates(in: root).filter { dates[$0.key] != $0.value }.map(\.key)
        #expect(rewritten == ["collections/payments/create-charge.json"])
        _ = workspace
    }

    @Test func aRenameWritesTheNewFileAndDeletesTheOld() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["Old Name"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let id = workspace.collections[0].items[0].id
        requests[id]?.name = "New Name"
        #expect(try await save(store, workspace, requests, root: root) == .saved)
        let paths = Set(Fixtures.files(in: root).keys)
        #expect(paths.contains("collections/main/new-name.json"))
        #expect(!paths.contains("collections/main/old-name.json"))
        workspace.name = "Renamed"
        #expect(try await save(store, workspace, requests, root: root) == .saved)
        #expect(Set(Fixtures.files(in: root).keys).count == paths.count)
    }

    @Test func aFileRelayHasntLoadedIsNeverDeleted() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One", "Two"])
        let (store, root, _) = try await savedStore(workspace, requests)
        // Arrived from a pull after the save: a document Relay hasn't read.
        let pulled = #"{"id": "\#(UUID().uuidString)", "name": "Pulled", "method": "GET", "url": "", "headers": [], "queryParams": [], "body": {"none": {}}}"#
        try Fixtures.write(pulled, to: "collections/main/pulled.json", in: root)
        try Fixtures.write("notes", to: "README.md", in: root)

        // Deleting a request in Relay deletes its file and nothing else.
        let removed = workspace.collections[0].items.removeLast().id
        requests[removed] = nil
        #expect(try await save(store, workspace, requests, root: root) == .saved)
        let paths = Set(Fixtures.files(in: root).keys)
        #expect(paths.contains("collections/main/pulled.json"))
        #expect(paths.contains("README.md"))
        #expect(!paths.contains("collections/main/two.json"))
    }

    @Test func aFileChangedOnDiskStopsTheSave() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One", "Two"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let external = Fixtures.text(Fixtures.files(in: root)["collections/main/one.json"]).replacingOccurrences(of: "https://example.com/One", with: "https://changed.example.com")
        try Fixtures.write(external, to: "collections/main/one.json", in: root)

        // Relay edits that file too, and another: nothing at all is written.
        let one = workspace.collections[0].items[0].id
        let two = workspace.collections[0].items[1].id
        requests[one]?.url = "https://relay.example.com/one"
        requests[two]?.url = "https://relay.example.com/two"
        workspace.name = "Changed in Relay"
        let before = Fixtures.files(in: root)
        #expect(try await save(store, workspace, requests, root: root) == .changedOnDisk)
        #expect(Fixtures.files(in: root) == before)
        #expect(await store.hasChangesOnDisk(workspace.id))
    }

    @Test func aDeletedFileThatChangedOnDiskStopsTheSave() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One", "Two"])
        let (store, root, _) = try await savedStore(workspace, requests)
        try Fixtures.write(#"{"edited": true}"#, to: "collections/main/two.json", in: root)
        let removed = workspace.collections[0].items.removeLast().id
        requests[removed] = nil
        #expect(try await save(store, workspace, requests, root: root) == .changedOnDisk)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("collections/main/two.json").path))
    }

    @Test func aNewPathThatExistsOnDiskStopsTheSave() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        try Fixtures.write("{}", to: "collections/main/two.json", in: root)
        let request = HTTPRequestModel(name: "Two", workspaceId: workspace.id)
        requests[request.id] = request
        workspace.collections[0].items.append(.request(id: request.id))
        #expect(try await save(store, workspace, requests, root: root) == .changedOnDisk)
        #expect(Fixtures.text(Fixtures.files(in: root)["collections/main/two.json"]) == "{}")
    }

    @Test func emptyDirectoriesAreRemoved() async throws {
        var (workspace, requests) = Fixtures.richWorkspace()
        let (store, root, _) = try await savedStore(workspace, requests)
        // Remove the Refunds folder (and its nested folder) and the Streams collection.
        let refunds = try #require(workspace.collections[0].items[1].folder)
        workspace.collections[0].items.remove(at: 1)
        for id in refunds.children.flatMap({ [$0.id] + ($0.folder?.children.map(\.id) ?? []) }) { requests[id] = nil }
        requests[workspace.collections[1].items[0].id] = nil
        workspace.collections.remove(at: 1)
        // A Finder file doesn't keep a directory alive.
        try Fixtures.write("", to: "collections/payments/refunds/.DS_Store", in: root)

        #expect(try await save(store, workspace, requests, root: root) == .saved)
        let fileManager = FileManager.default
        #expect(!fileManager.fileExists(atPath: root.appendingPathComponent("collections/payments/refunds").path))
        #expect(!fileManager.fileExists(atPath: root.appendingPathComponent("collections/streams").path))
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("collections/payments/collection.json").path))
    }

    @Test func aSaveFromBeforeAReloadIsSkipped() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let load = await store.load(id: workspace.id, root: root, isRelayStored: true)
        #expect(load.generation > 0)
        workspace.name = "Stale"
        #expect(try await save(store, workspace, requests, root: root, generation: 0) == .skipped)
        #expect(try await save(store, workspace, requests, root: root, generation: load.generation) == .saved)
        _ = requests
    }

    @Test func secretsAreWrittenToTheStoreOnSave() async throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let (store, _, _) = try await savedStore(workspace, requests)
        guard case .entries(let entries) = store.secretStore.read(LocalSecretStore.name(for: workspace.id)) else {
            Issue.record("secrets unreadable")
            return
        }
        #expect(entries["variable/workspace/apiToken"] == "workspace-secret-value")
    }

    // MARK: - Loading

    @Test func loadingRoundTripsThroughDisk() async throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let (store, root, base) = try await savedStore(workspace, requests)
        // A fresh store, as after relaunch.
        let relaunched = WorkspaceFolderStore(
            relayStorageURL: base.appendingPathComponent("workspaces", isDirectory: true),
            secretsURL: base.appendingPathComponent("secrets", isDirectory: true),
            cipher: FieldCipher(keyStore: InMemorySecretStore())
        )
        #expect(await relaunched.relayStoredWorkspaceIds() == [workspace.id])
        _ = store
        // Another key: secrets are missing, but the workspace loads.
        guard case .loaded(let assembled) = await relaunched.load(id: workspace.id, root: root, isRelayStored: true).outcome else {
            Issue.record("didn't load")
            return
        }
        #expect(assembled.workspace.name == workspace.name)
        #expect(assembled.requests.count == requests.count)
        #expect(assembled.workspace.variables.first { $0.key == "apiToken" }?.isValueMissing == true)
    }

    @Test func aFolderWithAnotherWorkspaceIsUnavailable() async throws {
        let (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let outcome = await store.load(id: UUID(), root: root, isRelayStored: false).outcome
        guard case .unavailable(let reason) = outcome else { Issue.record("should be unavailable"); return }
        #expect(reason == .differentWorkspace)
    }

    @Test func aMissingFolderIsUnavailable() async throws {
        let (store, base) = Fixtures.makeStore()
        let outcome = await store.load(id: UUID(), root: base.appendingPathComponent("gone"), isRelayStored: false).outcome
        guard case .unavailable(.folderMissing(let path)) = outcome else { Issue.record("should be missing"); return }
        #expect(path?.hasSuffix("gone") == true)
    }

    // MARK: - Changes On Disk

    @Test func ownWritesAreNotChangesButExternalEditsAre() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        #expect(!(await store.hasChangesOnDisk(workspace.id)))
        workspace.name = "Renamed"
        #expect(try await save(store, workspace, requests, root: root) == .saved)
        #expect(!(await store.hasChangesOnDisk(workspace.id)))

        // Stray files, hidden files and other types aren't changes.
        try Fixtures.write("{}", to: "notes.json", in: root)
        try Fixtures.write("{}", to: ".git/config.json", in: root)
        try Fixtures.write("x", to: "collections/main/notes.txt", in: root)
        #expect(!(await store.hasChangesOnDisk(workspace.id)))

        // A new request file is.
        let pulled = #"{"id": "\#(UUID().uuidString)", "name": "Pulled", "method": "GET", "url": "", "headers": [], "queryParams": [], "body": {"none": {}}}"#
        try Fixtures.write(pulled, to: "collections/main/pulled.json", in: root)
        #expect(await store.hasChangesOnDisk(workspace.id))
        _ = requests
    }

    @Test func anEditedFileIsAChange() async throws {
        let (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let edited = Fixtures.text(Fixtures.files(in: root)["relay-workspace.json"]).replacingOccurrences(of: "Simple", with: "Edited")
        try Fixtures.write(edited, to: "relay-workspace.json", in: root)
        #expect(await store.hasChangesOnDisk(workspace.id))
    }

    // MARK: - Moving

    @Test func relocatingWritesTheFolderAndLeavesTheOldCopyForTheCaller() async throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let (store, root, _) = try await savedStore(workspace, requests)
        let target = Fixtures.temporaryDirectory().appendingPathComponent("relay", isDirectory: true)

        let leftover = try await store.relocate(workspace, requests: requests, to: target, isRelayStored: false)
        #expect(Fixtures.files(in: target) == Fixtures.files(in: root))
        #expect(await store.location(of: workspace.id) == .init(root: target, isRelayStored: false))

        let unwrapped = try #require(leftover)
        await store.removeLeftover(unwrapped)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        // Secrets stay with the workspace id.
        #expect(store.secretStore.read(LocalSecretStore.name(for: workspace.id)) != .entries([:]))
        #expect(!(await store.hasChangesOnDisk(workspace.id)))
    }

    @Test func relocatingRefusesAFolderThatIsntEmpty() async throws {
        let (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let target = Fixtures.temporaryDirectory()
        try Fixtures.write("hello", to: "main.swift", in: target)
        await #expect(throws: WorkspaceFolderStore.RelocationError.folderNotEmpty) {
            try await store.relocate(workspace, requests: requests, to: target, isRelayStored: false)
        }
        #expect(FileManager.default.fileExists(atPath: root.path))

        // Hidden files don't count.
        let hidden = Fixtures.temporaryDirectory()
        try Fixtures.write("", to: ".DS_Store", in: hidden)
        #expect(store.isEmptyFolder(hidden))
    }

    @Test func relocatingOntoTheSameWorkspaceBringsItUpToDate() async throws {
        var (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        let target = Fixtures.temporaryDirectory()
        _ = try await store.relocate(workspace, requests: requests, to: target, isRelayStored: false)
        // Back into Relay (as Move Back does), then forward again onto the same folder.
        _ = try await store.relocate(workspace, requests: requests, to: root, isRelayStored: true, allowingSameWorkspace: true)
        workspace.name = "Changed"
        await #expect(throws: WorkspaceFolderStore.RelocationError.folderNotEmpty) {
            try await store.relocate(workspace, requests: requests, to: target, isRelayStored: false)
        }
        _ = try await store.relocate(workspace, requests: requests, to: target, isRelayStored: false, allowingSameWorkspace: true)
        #expect(Fixtures.text(Fixtures.files(in: target)["relay-workspace.json"]).contains("Changed"))

        // A folder with another workspace is still refused.
        let other = Fixtures.simpleWorkspace(requestNames: ["Two"])
        await #expect(throws: WorkspaceFolderStore.RelocationError.folderNotEmpty) {
            try await store.relocate(other.workspace, requests: other.requests, to: target, isRelayStored: false, allowingSameWorkspace: true)
        }
    }

    @Test func deletingARelayStoredWorkspaceRemovesItsFilesAndSecrets() async throws {
        let (workspace, requests) = Fixtures.richWorkspace()
        let (store, root, _) = try await savedStore(workspace, requests)
        await store.deleteRelayStored(workspace.id)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(store.secretStore.read(LocalSecretStore.name(for: workspace.id)) == .entries([:]))
        #expect(await store.trackedWorkspaces()[workspace.id] == nil)
    }

    @Test func deletingKeepsFilesRelayDidntWrite() async throws {
        let (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, root, _) = try await savedStore(workspace, requests)
        try Fixtures.write("{}", to: "collections/main/pulled.json", in: root)
        await store.deleteRelayStored(workspace.id)
        #expect(Set(Fixtures.files(in: root).keys) == ["collections/main/pulled.json"])
    }

    @Test func forgettingLeavesAFolderAlone() async throws {
        let (workspace, requests) = Fixtures.simpleWorkspace(requestNames: ["One"])
        let (store, base) = Fixtures.makeStore()
        let folder = Fixtures.temporaryDirectory()
        #expect(try await store.save(workspace, requests: requests, newRoot: folder, isRelayStored: false, generation: 0) == .saved)
        let before = Fixtures.files(in: folder)
        await store.forget(workspace.id)
        #expect(Fixtures.files(in: folder) == before)
        #expect(await store.trackedWorkspaces().isEmpty)
        _ = base
    }
}
