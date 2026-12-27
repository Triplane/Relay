import Foundation
import Synchronization
import Testing
@testable import Relay

// Updating collections from their specs through `AppState`: undo, read-only workspaces, resets,
// links to spec URLs, the sidebar badge and background checks, MCP and the Agent.

enum SpecFixtures {
    static let v1 = """
    openapi: 3.0.0
    info: { title: Pets, version: '1' }
    servers: [{ url: https://api.example.com }]
    paths:
      /pets:
        get:
          operationId: listPets
          tags: [pets]
          parameters:
            - { name: limit, in: query, schema: { type: integer } }
      /pets/{id}:
        get:
          operationId: getPet
          tags: [pets]
          parameters:
            - { name: id, in: path, required: true, schema: { type: string } }
        delete:
          operationId: deletePet
          tags: [pets]
          parameters:
            - { name: id, in: path, required: true, schema: { type: string } }
    """

    /// `listPets` gains a parameter, `deletePet` is gone and `createPet` is new.
    static let v2 = """
    openapi: 3.0.0
    info: { title: Pets, version: '2' }
    servers: [{ url: https://api.example.com }]
    paths:
      /pets:
        get:
          operationId: listPets
          tags: [pets]
          parameters:
            - { name: limit, in: query, schema: { type: integer } }
            - { name: sort, in: query, schema: { type: string } }
        post:
          operationId: createPet
          tags: [pets]
          requestBody:
            content:
              application/json:
                schema: { type: object }
      /pets/{id}:
        get:
          operationId: getPet
          tags: [pets]
          parameters:
            - { name: id, in: path, required: true, schema: { type: string } }
    """

    /// `v2`, plus an API key header on every operation.
    static let v2WithKey = v2.replacingOccurrences(of: "info: { title: Pets, version: '2' }", with: """
    info: { title: Pets, version: '2' }
    components:
      securitySchemes:
        key: { type: apiKey, in: header, name: X-Api-Key }
        session: { type: apiKey, in: cookie, name: session }
    security: [{ key: [], session: [] }]
    """)

    static func spec(_ text: String, url: URL? = nil) throws -> ImportResult {
        try OpenAPIImporter.importSpec(text, sourceURL: url)
    }
}

/// Records what a test's spec fetcher was asked for, and answers with the text it's given.
final class SpecServer: Sendable {
    struct Fetch: Sendable, Equatable {
        var url: URL
        var etag: String?
        var lastModified: String?
    }

    private let state = Mutex<(text: String, etag: String?, fetches: [Fetch])>(("", nil, []))

    init(text: String, etag: String? = "\"1\"") {
        state.withLock { $0 = (text, etag, []) }
    }

    var fetches: [Fetch] { state.withLock { $0.fetches } }

    func serve(_ text: String, etag: String?) {
        state.withLock { $0.text = text; $0.etag = etag }
    }

    var fetcher: SpecFetching {
        { [self] url, etag, lastModified in
            state.withLock { state in
                state.fetches.append(Fetch(url: url, etag: etag, lastModified: lastModified))
                if let etag, etag == state.etag {
                    return ImportLoader.FetchedText(text: nil, etag: etag, lastModified: nil)
                }
                return ImportLoader.FetchedText(text: state.text, etag: state.etag, lastModified: nil)
            }
        }
    }
}

@MainActor
struct OpenAPIUpdateTests {
    static let specURL = URL(string: "https://api.example.com/openapi.yaml")!

    /// A workspace holding the pets collection imported from `v1` (from `url` when given).
    private func imported(url: URL? = nil) throws -> (AppState, UUID, UUID) {
        let (appState, workspace) = TestAppState.make()
        let spec = try SpecFixtures.spec(SpecFixtures.v1, url: url)
        let plan = ImportPlan.existingWorkspace(spec, workspace: workspace, collectionName: nil)
        let collectionId = try #require(appState.importCollection(plan.collection, requests: plan.requests, into: workspace.id, actionName: "Import"))
        appState.hasLoadedFromDisk = true
        return (appState, workspace.id, collectionId)
    }

    private func requests(in appState: AppState, _ collectionId: UUID) -> [HTTPRequestModel] {
        (appState.collectionPlacement(collectionId)?.collection.items.requestIds() ?? []).compactMap { appState.requests[$0] }
    }

    private func request(_ appState: AppState, _ collectionId: UUID, operation: String) -> HTTPRequestModel? {
        requests(in: appState, collectionId).first { $0.origin?.operation == operation }
    }

    private func undoing() -> (UndoRegistrar, UndoManager) {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = manager
        return (registrar, manager)
    }

    // MARK: - Undo

    @Test func anUpdateIsOneUndoStepThatRedoesExactly() throws {
        let (appState, _, collectionId) = try imported()
        let (registrar, manager) = undoing()
        let collectionBefore = try #require(appState.collectionPlacement(collectionId)?.collection)
        let requestsBefore = requests(in: appState, collectionId)

        manager.beginUndoGrouping()
        let report = try #require(appState.updateCollection(collectionId, from: SpecFixtures.spec(SpecFixtures.v2), undoWith: registrar))
        manager.endUndoGrouping()
        #expect(report.added.map(\.operation) == ["POST /pets"])
        #expect(report.updated.map(\.operation) == ["GET /pets"])
        #expect(report.deleted.map(\.operation) == ["DELETE /pets/{}"])
        let collectionAfter = try #require(appState.collectionPlacement(collectionId)?.collection)
        let requestsAfter = requests(in: appState, collectionId)
        #expect(requestsAfter.allSatisfy { $0.workspaceId == collectionAfter.items.requestIds().compactMap { appState.requests[$0]?.workspaceId }.first })

        #expect(manager.undoActionName == "Update from OpenAPI Spec")
        manager.undo()
        #expect(appState.collectionPlacement(collectionId)?.collection == collectionBefore)
        #expect(requests(in: appState, collectionId) == requestsBefore)
        #expect(appState.requests[report.added[0].id] == nil)

        manager.redo()
        #expect(appState.collectionPlacement(collectionId)?.collection == collectionAfter)
        #expect(requests(in: appState, collectionId) == requestsAfter)
    }

    @Test func readOnlyWorkspacesArentUpdated() throws {
        let (appState, workspaceId, collectionId) = try imported()
        appState.workspaceFileIssues[workspaceId] = [WorkspaceFileIssue(path: "collections/pets/collection.json", message: "isn't valid JSON")]
        let before = requests(in: appState, collectionId)

        #expect(appState.updateCollection(collectionId, from: try SpecFixtures.spec(SpecFixtures.v2)) == nil)
        #expect(requests(in: appState, collectionId) == before)
        #expect(appState.specUpdateBadge(for: appState.collectionPlacement(collectionId)!.collection, in: workspaceId) == .hidden)
    }

    @Test func theSameSpecAgainChangesNothing() throws {
        let (appState, _, collectionId) = try imported()
        let before = requests(in: appState, collectionId)
        let report = try #require(appState.updateCollection(collectionId, from: try SpecFixtures.spec(SpecFixtures.v1)))
        #expect(report.wasUpToDate)
        #expect(requests(in: appState, collectionId) == before)
    }

    @Test func resettingAnEditedRequestTakesTheSpecsVersionAndUndoes() throws {
        let (appState, _, collectionId) = try imported()
        var edited = try #require(request(appState, collectionId, operation: "GET /pets"))
        edited.url += "?mine=1"
        edited.settings.timeout = 12
        appState.requests[edited.id] = edited
        let spec = try SpecFixtures.spec(SpecFixtures.v2)
        let report = try #require(appState.updateCollection(collectionId, from: spec))
        #expect(report.keptEdited.map(\.id) == [edited.id])
        let kept = try #require(appState.requests[edited.id])
        #expect(kept.queryParams.contains { $0.key == "sort" })

        let (registrar, manager) = undoing()
        manager.beginUndoGrouping()
        #expect(appState.resetRequestsToSpec([edited.id], from: spec, undoWith: registrar) == [edited.id])
        manager.endUndoGrouping()
        let reset = try #require(appState.requests[edited.id])
        #expect(reset.isUnchangedSinceImport)
        #expect(!reset.url.contains("mine"))
        #expect(reset.settings.timeout == 12)

        manager.undo()
        #expect(appState.requests[edited.id] == kept)
    }

    @Test func twoMacsUpdatingTheSameCopyWriteTheSameFiles() throws {
        /// The files of the requests the update added, which the update alone gave ids.
        func addedFiles() throws -> [String: Data] {
            let (appState, workspace) = TestAppState.make()
            var plan = ImportPlan.existingWorkspace(try SpecFixtures.spec(SpecFixtures.v1), workspace: workspace)
            plan.collection.id = UUID(uuidString: "5B4C7A60-0C4E-4E8C-9D3E-1F4F2A6B7C8D")!
            let collectionId = try #require(appState.importCollection(plan.collection, requests: plan.requests, into: workspace.id, actionName: "Import"))
            let report = try #require(appState.updateCollection(collectionId, from: try SpecFixtures.spec(SpecFixtures.v2)))
            let current = try #require(appState.workspace(withId: workspace.id))
            let projection = try WorkspaceDocuments.project(workspace: current, requests: appState.requests)
            let added = report.added.map { Data($0.id.uuidString.utf8) }
            return projection.files.filter { file in added.contains { file.value.range(of: $0) != nil } }
        }
        let first = try addedFiles()
        let second = try addedFiles()
        #expect(first.count == 1, "\(first.keys.sorted())")
        #expect(first == second, "\(first.keys.sorted()) vs \(second.keys.sorted())")
    }

    // MARK: - Links

    @Test func anImportFromAURLLinksIt() throws {
        let (appState, _, collectionId) = try imported(url: Self.specURL)
        #expect(appState.collectionPlacement(collectionId)?.collection.source?.url == Self.specURL.absoluteString)
    }

    @Test(arguments: [
        "https://user:pass@api.example.com/openapi.yaml",
        "https://api.example.com/openapi.yaml?api_key=abc",
        "https://api.example.com/openapi.yaml?access_token=abc"
    ])
    func aURLHoldingCredentialsIsntLinked(_ text: String) throws {
        let spec = try SpecFixtures.spec(SpecFixtures.v1, url: URL(string: text))
        #expect(spec.specSource?.url == nil)
        #expect(spec.warnings.map(\.kind).contains(.specURLHoldsCredentials))
    }

    @Test func aFragmentIsDropped() {
        #expect((try? SpecURLPolicy.linkableURL("https://a.example/spec.json#x").get()) == "https://a.example/spec.json")
        #expect((try? SpecURLPolicy.linkableURL("ftp://a.example/spec.json").get()) == nil)
    }

    // MARK: - Badge

    @Test func theBadgeFollowsWhatThisMacFetched() throws {
        let (appState, workspaceId, collectionId) = try imported(url: Self.specURL)
        func badge() -> SpecUpdateBadge {
            appState.specUpdateBadge(for: appState.collectionPlacement(collectionId)!.collection, in: workspaceId)
        }
        let digest = try #require(appState.collectionPlacement(collectionId)?.collection.source?.digest)

        // Never fetched on this Mac.
        #expect(badge() == .available)
        appState.specURLChecks[collectionId] = SpecURLCheck(url: Self.specURL.absoluteString, digest: digest)
        #expect(badge() == .hidden)
        appState.specURLChecks[collectionId] = SpecURLCheck(url: Self.specURL.absoluteString, digest: "changed")
        #expect(badge() == .available)
        appState.specURLChecks[collectionId] = SpecURLCheck(url: "https://elsewhere.example/spec.yaml", digest: digest)
        #expect(badge() == .available)
        appState.specFetches.insert(collectionId)
        #expect(badge() == .fetching)
        appState.workspaceFileIssues[workspaceId] = [WorkspaceFileIssue(path: "x.json", message: "isn't valid JSON")]
        #expect(badge() == .hidden)
    }

    @Test func clickingTheBadgeWithAnUnchangedSpecAppliesNothing() async throws {
        let (appState, _, collectionId) = try imported(url: Self.specURL)
        let server = SpecServer(text: SpecFixtures.v1)
        appState.environment.specFetcher = server.fetcher
        let before = requests(in: appState, collectionId)

        let outcome = await appState.updateCollectionFromSpecURL(collectionId)
        guard case .upToDate = outcome else { Issue.record("expected up to date, got \(outcome)"); return }
        #expect(requests(in: appState, collectionId) == before)
        #expect(server.fetches.map(\.etag) == [nil])
        #expect(appState.specURLChecks[collectionId]?.digest == SpecSource.digest(ofSpecText: SpecFixtures.v1))
        #expect(appState.specUpdateBadge(for: appState.collectionPlacement(collectionId)!.collection, in: appState.workspaces[0].id) == .hidden)
    }

    @Test func clickingTheBadgeWithANewSpecUpdates() async throws {
        let (appState, _, collectionId) = try imported(url: Self.specURL)
        appState.environment.specFetcher = SpecServer(text: SpecFixtures.v2).fetcher
        let (registrar, manager) = undoing()
        manager.beginUndoGrouping()
        let outcome = await appState.updateCollectionFromSpecURL(collectionId, undoWith: registrar)
        manager.endUndoGrouping()
        guard case .updated(let update) = outcome else { Issue.record("expected an update, got \(outcome)"); return }
        #expect(update.report.added.count == 1)
        #expect(appState.collectionPlacement(collectionId)?.collection.source?.digest == SpecSource.digest(ofSpecText: SpecFixtures.v2))
        #expect(manager.canUndo)
    }

    // MARK: - Background checks

    @Test func backgroundChecksAreConditionalSpacedAndNeverApply() async throws {
        let (appState, workspaceId, collectionId) = try imported(url: Self.specURL)
        let server = SpecServer(text: SpecFixtures.v1, etag: "\"1\"")
        let clock = Mutex(Date(timeIntervalSince1970: 1_000_000))
        appState.environment.specFetcher = server.fetcher
        appState.environment.now = { clock.withLock { $0 } }
        appState.environment.preferences = { var p = AppState.Preferences.current(); p.checksSpecsInBackground = true; return p }()

        // No record: never contacted.
        appState.checkLinkedSpecsInBackground(in: workspaceId)
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.fetches.isEmpty)

        // The user's first fetch makes the record.
        _ = await appState.updateCollectionFromSpecURL(collectionId)
        #expect(server.fetches.count == 1)

        // Within 15 minutes: nothing.
        clock.withLock { $0 += 60 }
        appState.checkLinkedSpecsInBackground(in: workspaceId)
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.fetches.count == 1)

        // Later: a conditional request; the spec changed, so the badge shows, and nothing applies.
        clock.withLock { $0 += AppState.specCheckSpacing }
        server.serve(SpecFixtures.v2, etag: "\"2\"")
        let before = requests(in: appState, collectionId)
        appState.checkLinkedSpecsInBackground(in: workspaceId)
        #expect(await eventually { server.fetches.count == 2 && appState.specFetches.isEmpty })
        #expect(server.fetches.last?.etag == "\"1\"")
        #expect(requests(in: appState, collectionId) == before)
        #expect(appState.specUpdateBadge(for: appState.collectionPlacement(collectionId)!.collection, in: workspaceId) == .available)

        // A 304 keeps the digest last fetched.
        clock.withLock { $0 += AppState.specCheckSpacing }
        appState.checkLinkedSpecsInBackground(in: workspaceId)
        #expect(await eventually { server.fetches.count == 3 && appState.specFetches.isEmpty })
        #expect(server.fetches.last?.etag == "\"2\"")
        #expect(appState.specURLChecks[collectionId]?.digest == SpecSource.digest(ofSpecText: SpecFixtures.v2))
    }

    @Test func withChecksOffNothingRunsButTheBadgeStillShows() async throws {
        let (appState, workspaceId, collectionId) = try imported(url: Self.specURL)
        let server = SpecServer(text: SpecFixtures.v1)
        appState.environment.specFetcher = server.fetcher
        appState.environment.preferences = { var p = AppState.Preferences.current(); p.checksSpecsInBackground = false; return p }()
        appState.specURLChecks[collectionId] = SpecURLCheck(url: Self.specURL.absoluteString)

        appState.checkLinkedSpecsInBackground(in: workspaceId)
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.fetches.isEmpty)
        #expect(appState.specUpdateBadge(for: appState.collectionPlacement(collectionId)!.collection, in: workspaceId) == .available)
    }

    @Test func checkForUpdatesRecordsWithoutApplying() async throws {
        let (appState, workspaceId, collectionId) = try imported(url: Self.specURL)
        appState.environment.specFetcher = SpecServer(text: SpecFixtures.v2).fetcher
        let before = requests(in: appState, collectionId)

        await appState.checkSpecForUpdates(collectionId)
        #expect(requests(in: appState, collectionId) == before)
        #expect(appState.specURLChecks[collectionId]?.digest == SpecSource.digest(ofSpecText: SpecFixtures.v2))
        #expect(appState.specUpdateBadge(for: appState.collectionPlacement(collectionId)!.collection, in: workspaceId) == .available)
        #expect(appState.notice?.message.contains("changed") == true)
    }

    // MARK: - Spec card

    @Test func settingTheURLIsOneUndoStepAndAddsARecord() throws {
        let (appState, _, collectionId) = try imported()
        let (registrar, manager) = undoing()
        let url = "https://api.example.com/v2/openapi.json"

        manager.beginUndoGrouping()
        #expect((try? appState.setSpecURL(of: collectionId, to: url + "#top", undoWith: registrar).get()) != nil)
        manager.endUndoGrouping()
        #expect(appState.collectionPlacement(collectionId)?.collection.source?.url == url)
        #expect(appState.specURLChecks[collectionId]?.url == url)
        #expect(appState.specURLChecks[collectionId]?.digest == nil)

        manager.undo()
        #expect(appState.collectionPlacement(collectionId)?.collection.source?.url == nil)
        #expect(appState.collectionPlacement(collectionId)?.collection.source?.digest == SpecSource.digest(ofSpecText: SpecFixtures.v1))
    }

    @Test func badURLsAndReadOnlyWorkspacesAreRefused() throws {
        let (appState, workspaceId, collectionId) = try imported()
        func error(_ text: String) -> AppState.SpecSourceError? {
            if case .failure(let error) = appState.setSpecURL(of: collectionId, to: text) { return error }
            return nil
        }
        #expect(error("https://a:b@api.example.com/spec") == .refused(.holdsCredentials))
        #expect(error("file:///tmp/spec.yaml") == .refused(.notHTTP))
        appState.workspaceFileIssues[workspaceId] = [WorkspaceFileIssue(path: "x.json", message: "isn't valid JSON")]
        #expect(error("https://api.example.com/spec") == .readOnly)
        #expect(appState.collectionPlacement(collectionId)?.collection.source?.url == nil)
        #expect(appState.specURLChecks.isEmpty)
    }

    @Test func detachingKeepsTheDigestAndOriginsAndUndoes() throws {
        let (appState, _, collectionId) = try imported(url: Self.specURL)
        appState.specURLChecks[collectionId] = SpecURLCheck(url: Self.specURL.absoluteString, digest: "d")
        let source = appState.collectionPlacement(collectionId)?.collection.source
        let (registrar, manager) = undoing()

        manager.beginUndoGrouping()
        appState.detachFromSpec(collectionId, undoWith: registrar)
        manager.endUndoGrouping()
        let detached = appState.collectionPlacement(collectionId)?.collection.source
        #expect(detached?.url == nil)
        #expect(detached?.digest == source?.digest)
        #expect(requests(in: appState, collectionId).allSatisfy { $0.origin != nil })
        #expect(appState.specURLChecks[collectionId] == nil)

        manager.undo()
        #expect(appState.collectionPlacement(collectionId)?.collection.source == source)
        #expect(appState.specURLChecks[collectionId]?.digest == "d")
    }

    @Test func recordsForMissingCollectionsArePrunedAtLoad() throws {
        let (appState, _, collectionId) = try imported()
        let gone = UUID()
        appState.loadSpecRecords(
            urlChecks: [collectionId.uuidString: SpecURLCheck(url: "https://a.example"), gone.uuidString: SpecURLCheck(url: "https://b.example")],
            files: [gone.uuidString: SpecFileRecord(bookmark: Data(), path: "/tmp/x.yaml")]
        )
        #expect(Set(appState.specURLChecks.keys) == [collectionId])
        #expect(appState.specFileRecords.isEmpty)
    }
}

// MARK: - MCP and the Agent

@MainActor
struct OpenAPIUpdateMCPTests {
    private func importPets(_ fixture: MCPFixture) throws -> UUID {
        let spec = try SpecFixtures.spec(SpecFixtures.v1)
        let plan = ImportPlan.existingWorkspace(spec, workspace: fixture.workspace, collectionName: nil)
        return try #require(fixture.appState.importCollection(plan.collection, requests: plan.requests, into: fixture.workspace.id, actionName: "Import"))
    }

    @Test func collectionIdUpdatesInsteadOfImporting() async throws {
        let fixture = await MCPFixture()
        let collectionId = try importPets(fixture)
        let count = fixture.appState.workspace(withId: fixture.workspace.id)?.collections.count

        let result = await fixture.call("import_collection", ["content": .string(SpecFixtures.v2), "collectionId": .string(collectionId.uuidString)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.structured["kind"] == "update")
        #expect(result.structured["upToDate"] == false)
        guard case .array(let added)? = result.structured["added"] else { Issue.record("no added"); return }
        #expect(added.first?["operation"] == "POST /pets")
        #expect(fixture.appState.workspace(withId: fixture.workspace.id)?.collections.count == count)

        let again = await fixture.call("import_openapi", ["spec": .string(SpecFixtures.v2), "collectionId": .string(collectionId.uuidString)])
        #expect(again.structured["upToDate"] == true)
    }

    @Test func onlyImportedCollectionsAndOpenAPISpecsUpdate() async throws {
        let fixture = await MCPFixture()
        let collectionId = try importPets(fixture)
        let plain = try #require(fixture.workspace.collections.first?.id)

        let notImported = await fixture.call("import_collection", ["content": .string(SpecFixtures.v2), "collectionId": .string(plain.uuidString)])
        #expect(notImported.isError)
        let postman = #"{"info":{"name":"P","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},"item":[{"name":"a","request":{"method":"GET","url":"https://a.example"}}]}"#
        let wrongFormat = await fixture.call("import_collection", ["content": .string(postman), "collectionId": .string(collectionId.uuidString)])
        #expect(wrongFormat.isError)

        let otherScope = MCPToolHost(appState: fixture.appState, context: MCPToolContext(scopedWorkspaceId: fixture.otherWorkspace.id, undo: nil, revealsCredentialsInCode: false))
        guard case .result(let scoped) = await otherScope.call(name: "import_collection", arguments: MCPArguments(["content": .string(SpecFixtures.v2), "collectionId": .string(collectionId.uuidString)])) else {
            Issue.record("no result"); return
        }
        #expect(scoped.isError)
    }

    /// MCP downloads through `ImportLoader`, which can't be stubbed, so this checks the update it
    /// runs: linking a URL makes no record, so this Mac's checks wait for the user.
    @Test func linkingAnUpdatesURLAddsNoRecord() async throws {
        let fixture = await MCPFixture()
        let collectionId = try importPets(fixture)
        let server = SpecServer(text: SpecFixtures.v2)
        fixture.appState.environment.specFetcher = server.fetcher
        let spec = try SpecFixtures.spec(SpecFixtures.v2, url: OpenAPIUpdateTests.specURL)
        _ = fixture.appState.updateCollection(collectionId, from: spec, link: .url(OpenAPIUpdateTests.specURL.absoluteString))
        #expect(fixture.appState.collectionPlacement(collectionId)?.collection.source?.url == OpenAPIUpdateTests.specURL.absoluteString)
        #expect(fixture.appState.specURLChecks[collectionId] == nil)
        #expect(server.fetches.isEmpty)
    }

    @Test func anUpdateAddingCredentialRowsNeedsApproval() async throws {
        let fixture = await MCPFixture()
        let collectionId = try importPets(fixture)
        let session = AgentSession(conversation: AgentConversation(title: AgentConversation.untitled, messages: []))
        let host = MCPToolHost(appState: fixture.appState, context: MCPToolContext(scopedWorkspaceId: fixture.workspace.id, undo: nil, revealsCredentialsInCode: false))
        let executor = AgentToolExecutor(host: host, appState: fixture.appState, session: session)

        let plain: [String: JSONValue] = ["content": .string(SpecFixtures.v2), "collectionId": .string(collectionId.uuidString)]
        #expect(executor.specUpdateAddsCredentials(plain) == nil)

        let withKey: [String: JSONValue] = ["content": .string(SpecFixtures.v2WithKey), "collectionId": .string(collectionId.uuidString)]
        let found = try #require(executor.specUpdateAddsCredentials(withKey))
        #expect(!found.added.isEmpty, "\(found.added)")

        let task = Task { await executor.execute(AgentToolCall(id: "1", name: "import_collection", arguments: JSONValue.object(withKey).encodedString()), arguments: withKey) }
        let approvals = { session.conversation.messages.compactMap { message -> AgentApproval? in
            if case .approval(let approval) = message.content { return approval }
            return nil
        } }
        #expect(await eventually { !approvals().isEmpty })
        #expect(approvals().first?.title == "Add Credentials")
        session.answerApproval("1", with: .denied)
        let output = await task.value
        #expect(output.isError)
        #expect(fixture.appState.collectionPlacement(collectionId)?.collection.source?.digest == SpecSource.digest(ofSpecText: SpecFixtures.v1))
    }
}
