import Foundation
import Testing
@testable import Relay

/// `OpenAPISync`: each row of the update rules, matching, ids and the collection level.
struct OpenAPISyncTests {
    static let v1 = """
    openapi: 3.0.3
    info: { title: Petstore, version: '1' }
    servers: [{ url: https://api.example.com }]
    paths:
      /pets:
        get:
          tags: [pet]
          operationId: listPets
          summary: List pets
          parameters:
            - { name: limit, in: query, schema: { type: integer } }
        post:
          tags: [pet]
          operationId: createPet
          summary: Create a pet
          requestBody:
            content:
              application/json:
                example: { name: Rex }
      /pets/{petId}:
        get:
          tags: [pet]
          operationId: showPet
          summary: Show a pet
          parameters:
            - { name: petId, in: path, required: true, schema: { type: string } }
      /store:
        get:
          tags: [store]
          operationId: getStore
          summary: Store
    """

    /// The spec with `replacements` applied to its text.
    static func spec(_ text: String = v1, _ replacements: [(String, String)] = []) throws -> ImportResult {
        let changed = replacements.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        return try OpenAPIImporter.importSpec(changed)
    }

    /// A collection as importing `text` into an existing workspace makes it.
    static func imported(_ text: String = v1) throws -> (collection: Collection, requests: [UUID: HTTPRequestModel]) {
        let result = try spec(text)
        let plan = ImportPlan.existingWorkspace(result, workspace: Workspace(name: "Tests"))
        var collection = plan.collection
        collection.source = SpecSource(digest: result.specDigest!)
        return (collection, Dictionary(uniqueKeysWithValues: plan.requests.map { ($0.id, $0) }))
    }

    static func request(named name: String, in collection: Collection, _ requests: [UUID: HTTPRequestModel]) -> HTTPRequestModel? {
        collection.items.requestIds().compactMap { requests[$0] }.first { $0.name == name }
    }

    /// The requests after `outcome`, by id.
    static func requests(after outcome: OpenAPISync.Outcome, from requests: [UUID: HTTPRequestModel]) -> [UUID: HTTPRequestModel] {
        var result = requests.merging(outcome.changedRequests) { $1 }
        for id in outcome.deletedRequestIds { result.removeValue(forKey: id) }
        return result
    }

    // MARK: Rules table

    @Test func anUnchangedSpecChangesNothing() throws {
        let (collection, requests) = try Self.imported()
        let outcome = OpenAPISync.apply(try Self.spec(), to: collection, requests: requests, specDigest: "d")

        #expect(outcome.changedRequests.isEmpty)
        #expect(outcome.deletedRequestIds.isEmpty)
        #expect(!outcome.report.hasChanges)
        #expect(outcome.collection.items == collection.items)
        #expect(outcome.report.summary == "Petstore is up to date.")
    }

    @Test func anUnchangedRequestFollowsTheSpec() throws {
        var (collection, requests) = try Self.imported()
        let list = try #require(Self.request(named: "List pets", in: collection, requests))
        // User-owned fields survive an update.
        requests[list.id]?.scripts = ScriptSet(preRequest: "console.log(1)")
        requests[list.id]?.settings.timeout = 5

        let v2 = try Self.spec(Self.v1, [("summary: List pets", "summary: List all pets"), ("name: limit", "name: max")])
        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        let updated = try #require(outcome.changedRequests[list.id])
        #expect(updated.name == "List all pets")
        #expect(updated.queryParams.map(\.key) == ["max"])
        #expect(updated.scripts.preRequest == "console.log(1)")
        #expect(updated.settings.timeout == 5)
        #expect(updated.isUnchangedSinceImport)
        #expect(outcome.report.updated.map(\.id) == [list.id])
        #expect(outcome.collection.items == collection.items)
    }

    @Test func anEditedRequestKeepsItsEditsAndGainsNewRows() throws {
        var (collection, requests) = try Self.imported()
        let list = try #require(Self.request(named: "List pets", in: collection, requests))
        requests[list.id]?.url = "http://localhost:8080/pets"

        let v2 = try Self.spec(Self.v1, [
            ("summary: List pets", "summary: List all pets"),
            ("- { name: limit, in: query, schema: { type: integer } }",
             "- { name: limit, in: query, schema: { type: integer } }\n        - { name: sort, in: query, schema: { type: string } }\n        - { name: X-Region, in: header, required: true, schema: { type: string } }"),
        ])
        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        let kept = try #require(outcome.changedRequests[list.id])
        #expect(kept.url == "http://localhost:8080/pets")
        #expect(kept.name == "List pets")
        #expect(kept.queryParams.map(\.key) == ["limit", "sort"])
        #expect(kept.queryParams.last?.enabled == false)
        #expect(kept.headers.map(\.key) == ["X-Region"])
        #expect(kept.headers.last?.enabled == true)
        #expect(!kept.isUnchangedSinceImport)
        #expect(outcome.report.keptEdited.map(\.id) == [list.id])
        #expect(outcome.report.hasKeptRequests)

        // Applying the same spec again leaves it alone.
        let after = Self.requests(after: outcome, from: requests)
        let again = OpenAPISync.apply(v2, to: outcome.collection, requests: after, specDigest: "d")
        #expect(again.changedRequests.isEmpty)
        #expect(!again.report.hasKeptRequests)
    }

    @Test func anEditedRequestIsLeftAloneWhenItsOperationDidntChange() throws {
        var (collection, requests) = try Self.imported()
        let list = try #require(Self.request(named: "List pets", in: collection, requests))
        requests[list.id]?.url = "http://localhost:8080/pets"
        let v2 = try Self.spec(Self.v1, [("summary: Store", "summary: The store")])

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        #expect(outcome.changedRequests[list.id] == nil)
        #expect(outcome.report.updated.map(\.name) == ["The store"])
        #expect(outcome.report.keptEdited.isEmpty)
    }

    @Test func aNewOperationGoesInItsTagsFolder() throws {
        let (collection, requests) = try Self.imported()
        let v2 = try Self.spec(Self.v1 + """

          /pets/{petId}/photos:
            get:
              tags: [pet]
              summary: Photos
          /owners:
            get:
              tags: [owner]
              summary: Owners
            post:
              tags: [owner]
              summary: Add owner
          /health:
            get:
              summary: Health
        """)
        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        #expect(outcome.report.added.map(\.name) == ["Photos", "Owners", "Add owner", "Health"])
        let folders = outcome.collection.items.compactMap(\.folder)
        #expect(folders.map(\.name) == ["pet", "store", "owner"])
        let all = Self.requests(after: outcome, from: requests)
        #expect(folders[0].children.requestIds().compactMap { all[$0]?.name }.last == "Photos")
        #expect(folders[2].children.requestIds().compactMap { all[$0]?.name } == ["Owners", "Add owner"])
        #expect(folders[2].id == OpenAPISync.folderId(forTag: "owner", in: collection.id))
        // Untagged operations go at the top level.
        if case .request(let id) = outcome.collection.items.last {
            #expect(all[id]?.name == "Health")
        } else {
            Issue.record("Expected Health at the end of the collection")
        }
    }

    @Test func aRemovedOperationIsDeletedUnlessEdited() throws {
        var (collection, requests) = try Self.imported()
        let store = try #require(Self.request(named: "Store", in: collection, requests))
        let create = try #require(Self.request(named: "Create a pet", in: collection, requests))
        requests[create.id]?.body = .json(#"{"name":"Fido"}"#)

        let withoutStore = Self.v1.components(separatedBy: "  /store:")[0]
        let v2 = try Self.spec(withoutStore, [("    post:\n      tags: [pet]\n      operationId: createPet\n      summary: Create a pet\n      requestBody:\n        content:\n          application/json:\n            example: { name: Rex }\n", "")])
        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        #expect(outcome.deletedRequestIds == [store.id])
        #expect(outcome.report.deleted.map(\.name) == ["Store"])
        #expect(outcome.report.keptRemoved.map(\.id) == [create.id])
        #expect(outcome.collection.items.requestIds().contains(create.id))
        #expect(!outcome.collection.items.requestIds().contains(store.id))
    }

    @Test func handMadeRequestsAreNeverTouched() throws {
        var (collection, requests) = try Self.imported()
        let mine = HTTPRequestModel(name: "Mine", url: "{{baseUrl}}/pets", workspaceId: UUID())
        requests[mine.id] = mine
        collection.items.append(.request(id: mine.id))
        let v2 = try Self.spec(Self.v1, [("summary: List pets", "summary: Everything")])

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        #expect(outcome.changedRequests[mine.id] == nil)
        #expect(!outcome.deletedRequestIds.contains(mine.id))
        #expect(outcome.collection.items.requestIds().contains(mine.id))
    }

    // MARK: Matching

    @Test func aRenamedPathParameterIsTheSameOperation() throws {
        let (collection, requests) = try Self.imported()
        let show = try #require(Self.request(named: "Show a pet", in: collection, requests))
        let v2 = try Self.spec(Self.v1, [("/pets/{petId}:", "/pets/{id}:"), ("name: petId", "name: id")])

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        #expect(outcome.changedRequests[show.id]?.url == "{{baseUrl}}/pets/{{id}}")
        #expect(outcome.report.added.isEmpty)
        #expect(outcome.report.deleted.isEmpty)
    }

    @Test func aMovedOperationIsFoundByItsOperationId() throws {
        let (collection, requests) = try Self.imported()
        let show = try #require(Self.request(named: "Show a pet", in: collection, requests))
        let v2 = try Self.spec(Self.v1, [("/pets/{petId}:", "/animals/{petId}:")])

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        let moved = try #require(outcome.changedRequests[show.id])
        #expect(moved.url == "{{baseUrl}}/animals/{{petId}}")
        #expect(moved.origin?.operation == "GET /animals/{}")
        #expect(outcome.report.added.isEmpty)
        #expect(outcome.report.deleted.isEmpty)
    }

    @Test func specRequestMatchesByKeyThenOperationId() throws {
        let (collection, requests) = try Self.imported()
        let show = try #require(Self.request(named: "Show a pet", in: collection, requests))
        let v2 = try Self.spec(Self.v1, [("/pets/{petId}:", "/animals/{petId}:")])

        #expect(OpenAPISync.specRequest(for: show, in: v2)?.url == "{{baseUrl}}/animals/{{petId}}")
        let handMade = HTTPRequestModel(name: "x", workspaceId: UUID())
        #expect(OpenAPISync.specRequest(for: handMade, in: v2) == nil)
    }

    // MARK: Ids

    @Test func addedIdsAreTheSameOnEveryMac() throws {
        let (collection, requests) = try Self.imported()
        let v2 = try Self.spec(Self.v1 + "\n  /owners:\n    get:\n      tags: [owner]\n      summary: Owners\n")

        let first = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")
        let second = OpenAPISync.apply(try Self.spec(Self.v1 + "\n  /owners:\n    get:\n      tags: [owner]\n      summary: Owners\n"),
                                       to: collection, requests: requests, specDigest: "d")

        #expect(first.collection.items == second.collection.items)
        #expect(Set(first.changedRequests.keys) == Set(second.changedRequests.keys))
        #expect(first.changedRequests.keys.first == OpenAPISync.requestId(for: "GET /owners", in: collection.id))
    }

    @Test func aRepeatedOperationFallsBackToANewId() throws {
        let (collection, requests) = try Self.imported()
        let v2 = try Self.spec(Self.v1 + """

          /things/{a}:
            get: { summary: First thing }
          /things/{b}:
            get: { summary: Second thing }
        """)
        let fixed = UUID()

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d", makeId: { fixed })

        #expect(Set(outcome.report.added.map(\.id)) == [OpenAPISync.requestId(for: "GET /things/{}", in: collection.id), fixed])
        #expect(outcome.report.warnings.map(\.kind).contains(.duplicateOperations(["GET /things/{}"])))
    }

    @Test func aTakenIdIsntReused() throws {
        let (collection, requests) = try Self.imported()
        let v2 = try Self.spec(Self.v1 + "\n  /owners:\n    get:\n      summary: Owners\n")
        let derived = OpenAPISync.requestId(for: "GET /owners", in: collection.id)
        let fixed = UUID()

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d",
                                        context: .init(takenIds: [derived]), makeId: { fixed })

        #expect(outcome.report.added.map(\.id) == [fixed])
    }

    // MARK: Collection level

    @Test func variablesAreAddedButNeverChanged() throws {
        var (collection, requests) = try Self.imported()
        collection.variables = collection.variables.map { variable in
            var variable = variable
            if variable.key == "baseUrl" { variable.value = "http://localhost:8080" }
            return variable
        }
        let v2 = try Self.spec(Self.v1, [
            ("servers: [{ url: https://api.example.com }]",
             "servers: [{ url: https://v2.example.com }]\nsecurity: [{ token: [] }]\ncomponents:\n  securitySchemes:\n    token: { type: http, scheme: bearer }"),
        ])

        let outcome = OpenAPISync.apply(v2, to: collection, requests: requests, specDigest: "d")

        #expect(outcome.report.variablesAdded == ["bearerToken"])
        #expect(outcome.collection.variables.first { $0.key == "baseUrl" }?.value == "http://localhost:8080")
        #expect(outcome.collection.variables.first { $0.key == "bearerToken" }?.secret == true)
        let kinds = outcome.report.warnings.map(\.kind)
        #expect(kinds.contains(.changedServerURL("https://v2.example.com")))
        #expect(kinds.contains(.changedRootSecurity))
        #expect(outcome.collection.auth == collection.auth)
    }

    @Test func variablesDefinedAboveTheCollectionArentAdded() throws {
        var (collection, requests) = try Self.imported()
        collection.variables = []

        let outcome = OpenAPISync.apply(try Self.spec(), to: collection, requests: requests, specDigest: "d",
                                        context: .init(inheritedVariableKeys: ["baseUrl"], inheritedBaseURL: "https://api.example.com"))

        #expect(outcome.report.variablesAdded.isEmpty)
        #expect(!outcome.report.warnings.map(\.kind).contains(.changedServerURL("https://api.example.com")))
        #expect(!outcome.report.warnings.map(\.kind).contains(.changedRootSecurity))
    }

    @Test func theSourceDigestAndLinkAreUpdated() throws {
        let (collection, requests) = try Self.imported()

        let outcome = OpenAPISync.apply(try Self.spec(), to: collection, requests: requests, specDigest: "new",
                                        link: .url("https://example.com/openapi.json"))

        #expect(outcome.collection.source == SpecSource(url: "https://example.com/openapi.json", digest: "new"))
        let relinked = OpenAPISync.apply(try Self.spec(), to: outcome.collection, requests: requests, specDigest: "newer", link: .path("api/openapi.yaml"))
        #expect(relinked.collection.source == SpecSource(path: "api/openapi.yaml", digest: "newer"))
    }

    // MARK: Reset

    @Test func resetTakesTheSpecsVersionAndKeepsTheRest() throws {
        var (collection, requests) = try Self.imported()
        let list = try #require(Self.request(named: "List pets", in: collection, requests))
        requests[list.id]?.url = "http://localhost/pets"
        requests[list.id]?.scripts = ScriptSet(postResponse: "test()")
        let edited = try #require(requests[list.id])
        #expect(!edited.isUnchangedSinceImport)

        let v2 = try Self.spec(Self.v1, [("summary: List pets", "summary: List all pets")])
        let reset = try #require(OpenAPISync.reset(edited, to: v2))

        #expect(reset.id == list.id)
        #expect(reset.url == "{{baseUrl}}/pets")
        #expect(reset.name == "List all pets")
        #expect(reset.scripts.postResponse == "test()")
        #expect(reset.isUnchangedSinceImport)
    }

    @Test func theSummaryCountsWhatChanged() {
        let request = HTTPRequestModel(name: "A", workspaceId: UUID())
        var report = OpenAPISyncReport(collectionName: "Petstore")
        report.added = [.init(request), .init(request), .init(request)]
        report.updated = Array(repeating: .init(request), count: 5)
        report.deleted = [.init(request)]
        #expect(report.summary == "Updated Petstore: 3 added, 5 updated, 1 deleted.")
        #expect(report.noticeMessage == "Petstore updated")
    }
}
