import Foundation
import Testing
@testable import Relay

struct ImportPlanTests {
    private static let spec = """
    openapi: 3.0.0
    info: { title: Swagger Petstore, version: '1' }
    servers: [{ url: https://petstore.example.com }]
    security: [{ bearerAuth: [] }]
    paths:
      /pets/{petId}:
        get:
          parameters: [{ name: petId, in: path, required: true }]
        post:
          security: [{ key: [] }]
          requestBody:
            content:
              application/json: { example: { token: '{{bearerToken}}' } }
    components:
      securitySchemes:
        bearerAuth: { type: http, scheme: bearer }
        key: { type: apiKey, in: query, name: api_key }
    """

    private func result() throws -> ImportResult {
        try OpenAPIImporter.importSpec(Self.spec)
    }

    @Test func newWorkspaceKeepsVariablesOnTheCollectionWhenItHasScripts() throws {
        var result = try result()
        result.requests[0].scripts = ScriptSet(postResponse: "pm.collectionVariables.set('a', 1);")

        let plan = ImportPlan.newWorkspace(result)

        #expect(plan.variables.isEmpty)
        #expect(plan.collection.variables == result.variables)
        #expect(plan.importedVariables == result.variables)
    }

    @Test func newWorkspaceKeepsEverythingAndUsesRootAuth() throws {
        let result = try result()

        let plan = ImportPlan.newWorkspace(result, collectionName: "  Pets  ")

        #expect(plan.collection.name == "Pets")
        #expect(plan.variables == result.variables)
        #expect(plan.workspaceAuth == .bearer(token: "{{bearerToken}}"))
        #expect(plan.requests == result.requests)
        #expect(plan.collection.variables.isEmpty)
        #expect(plan.shadowedVariables.isEmpty)
    }

    @Test func existingWorkspacePutsVariablesAndRootAuthOnTheCollection() throws {
        let result = try result()
        let workspace = Workspace(name: "Mine", auth: .basic(username: "me", password: "pw"))

        let plan = ImportPlan.existingWorkspace(result, workspace: workspace)

        #expect(plan.collection.name == "Swagger Petstore")
        #expect(plan.variables.isEmpty)
        #expect(plan.collection.variables.map(\.key) == ["baseUrl", "bearerToken", "apiKey"])
        #expect(plan.importedVariables.map(\.key) == ["baseUrl", "bearerToken", "apiKey"])
        #expect(plan.workspaceAuth == workspace.auth)
        #expect(plan.collection.auth == .bearer(token: "{{bearerToken}}"))
        #expect(plan.requests[0].auth == .inherit)
        #expect(plan.requests[1].auth == .custom(.apiKey(APIKeyAuth(key: "api_key", value: "{{apiKey}}", placement: .query))))
    }

    @Test func existingWorkspaceKeepsNamesThatClashWithWorkspaceVariables() throws {
        let result = try result()
        let workspace = Workspace(name: "Mine", variables: [
            KeyValuePair(key: "bearerToken", value: "someone-elses-token")
        ])

        let plan = ImportPlan.existingWorkspace(result, workspace: workspace)

        // The collection's own value shadows the workspace's for its requests only.
        #expect(plan.collection.variables.map(\.key) == ["baseUrl", "bearerToken", "apiKey"])
        #expect(plan.collection.auth == .bearer(token: "{{bearerToken}}"))
        #expect(plan.requests[1].auth == .custom(.apiKey(APIKeyAuth(key: "api_key", value: "{{apiKey}}", placement: .query))))
        #expect(plan.shadowedVariables.isEmpty)
    }

    @Test func existingWorkspaceReportsVariablesEnvironmentsAlsoDefine() throws {
        let result = try result()
        let workspace = Workspace(name: "Mine", environments: [
            WorkspaceEnvironment(name: "Staging", variables: [KeyValuePair(key: "baseUrl", value: "https://staging")]),
            WorkspaceEnvironment(name: "Prod", variables: [
                KeyValuePair(key: "baseUrl", value: "https://prod"),
                KeyValuePair(key: "apiKey", value: "x", enabled: false)
            ])
        ])

        let plan = ImportPlan.existingWorkspace(result, workspace: workspace)

        #expect(plan.shadowedVariables == [.init(key: "baseUrl", environmentNames: ["Staging", "Prod"])])
    }

    @Test func postmanIntoAnExistingWorkspacePutsAuthOnTheCollection() throws {
        let result = try PostmanImporter.importCollection(#"""
        {
          "info": { "name": "Shop API" },
          "auth": { "type": "bearer", "bearer": [{ "key": "token", "value": "{{token}}" }] },
          "item": [
            { "name": "List", "request": { "method": "GET", "url": "{{baseUrl}}/items" } },
            { "name": "Keyed", "request": { "method": "GET", "url": "{{baseUrl}}/keyed", "auth": { "type": "apikey", "apikey": [
                { "key": "key", "value": "X-Key" }, { "key": "value", "value": "{{token}}" }
            ] } } }
          ],
          "variable": [{ "key": "baseUrl", "value": "https://shop.example.com" }, { "key": "token", "value": "" }]
        }
        """#)
        let workspace = Workspace(name: "Mine", variables: [KeyValuePair(key: "token", value: "mine")])

        let plan = ImportPlan.existingWorkspace(result, workspace: workspace)

        #expect(plan.collection.variables.map(\.key) == ["baseUrl", "token"])
        #expect(plan.collection.auth == .bearer(token: "{{token}}"))
        #expect(plan.requests[0].auth == .inherit)
        #expect(plan.requests[1].auth == .custom(.apiKey(APIKeyAuth(key: "X-Key", value: "{{token}}"))))
    }

    @MainActor
    @Test func unsupportedCollectionAuthDoesntPickUpTheWorkspacesAuth() throws {
        let result = try PostmanImporter.importCollection(#"""
        {
          "info": { "name": "Edge API" },
          "auth": { "type": "edgegrid", "edgegrid": [] },
          "item": [{ "name": "List", "request": { "method": "GET", "url": "https://edge.example.com/items" } }]
        }
        """#)
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Mine", auth: .bearer(token: "mine"))
        appState.workspaces = [workspace]

        let plan = ImportPlan.existingWorkspace(result, workspace: workspace)
        let collectionId = try #require(appState.importCollection(plan.collection, requests: plan.requests, into: workspace.id, actionName: "Import"))
        let collection = try #require(appState.workspace(withId: workspace.id)?.collections.first { $0.id == collectionId })
        let requestId = try #require(collection.items.requestIds().first)

        #expect(collection.auth == AuthPolicy.none)
        #expect(appState.appliedAuth(for: try #require(appState.requests[requestId])) == AuthPolicy.none)
    }

    @Test func rewriteHandlesSpacesValuesAndEveryRequestField() {
        let renames = [ImportPlan.VariableRename(from: "api key", to: "api_key")]
        #expect(ImportPlan.rewrite("a {{ api key }} b {{api key}}", renames: renames) == "a {{api_key}} b {{api_key}}")
        #expect(ImportPlan.rewrite([KeyValuePair(key: "x", value: "{{api key}}")], renames: renames).first?.value == "{{api_key}}")

        let request = HTTPRequestModel(
            method: .post,
            body: .multipartFormData([MultipartPart(name: "{{api key}}", value: "v")]),
            workspaceId: UUID()
        )
        guard case .multipartFormData(let parts) = ImportPlan.rewrite(request, renames: renames).body else {
            Issue.record("Expected a multipart body")
            return
        }
        #expect(parts.first?.name == "{{api_key}}")
    }
}

extension ImportPlanTests {
    @Test func plansCarryImportedEnvironments() throws {
        let result = try OpenCollectionImporter.importCollection(OpenCollectionImporterTests.sampleCollection)

        let fresh = ImportPlan.newWorkspace(result)
        #expect(fresh.environments == result.environments)
        #expect(fresh.activeEnvironmentId == result.activeEnvironmentId)

        let workspace = Workspace(name: "Mine", environments: [WorkspaceEnvironment(name: "local"), WorkspaceEnvironment(name: "Local 2")])
        let existing = ImportPlan.existingWorkspace(result, workspace: workspace)
        #expect(existing.environments.map(\.name) == ["Local 3", "Production"])
        #expect(existing.environments.map(\.id) == result.environments.map(\.id))
    }
}

@MainActor
struct ImportAppStateTests {
    @MainActor
    private struct Fixture {
        let appState = AppState(persistsChanges: false)
        let workspace: Workspace
        let undoManager = UndoManager()
        let registrar = UndoRegistrar()
        let result: ImportResult
        /// A main window showing `workspace`.
        let window: WindowState

        init() throws {
            workspace = Workspace(name: "Main", variables: [KeyValuePair(key: "existing", value: "1")])
            appState.workspaces = [workspace]
            window = WindowState(appState: appState, workspaceId: workspace.id)
            undoManager.groupsByEvent = false
            registrar.undoManager = undoManager
            result = try OpenAPIImporter.importSpec(OpenAPIImporterTests.petstoreYAML)
        }

        func perform<T>(_ action: () -> T) -> T {
            undoManager.beginUndoGrouping()
            defer { undoManager.endUndoGrouping() }
            return action()
        }
    }

    private static func requestIds(in items: [CollectionItem]) -> [UUID] {
        items.flatMap { item -> [UUID] in
            switch item {
            case .request(let id): [id]
            case .folder(let folder): requestIds(in: folder.children)
            }
        }
    }

    @Test func importWorkspaceInsertsWorkspaceAndRequestsAndSelectsIt() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.newWorkspace(fixture.result)
        let workspace = Workspace(name: "Petstore", collections: [plan.collection], variables: plan.variables, auth: plan.workspaceAuth)

        let workspaceId = fixture.appState.importWorkspace(workspace, requests: plan.requests, selectingIn: fixture.window, actionName: "Import")

        #expect(workspaceId == workspace.id)
        #expect(fixture.window.workspaceId == workspaceId)
        let inserted = try #require(fixture.appState.workspaces.last)
        #expect(inserted.collections.first?.items == plan.collection.items)
        #expect(inserted.auth == .bearer(token: "{{bearerToken}}"))
        for id in Self.requestIds(in: plan.collection.items) {
            #expect(fixture.appState.requests[id]?.workspaceId == workspaceId)
        }
    }

    @Test func importWorkspaceUndoRedoRestoresSameIdentity() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.newWorkspace(fixture.result)
        let workspace = Workspace(name: "Petstore", collections: [plan.collection], variables: plan.variables)

        let workspaceId = fixture.perform {
            fixture.appState.importWorkspace(workspace, requests: plan.requests, selectingIn: fixture.window, actionName: "Import", undoWith: fixture.registrar)
        }
        let insertedRequests = fixture.appState.requests

        fixture.undoManager.undo()
        #expect(fixture.appState.workspaces.map(\.id) == [fixture.workspace.id])
        #expect(fixture.window.workspaceId == fixture.workspace.id)
        #expect(fixture.appState.requests.isEmpty)

        fixture.undoManager.redo()
        #expect(fixture.appState.workspaces.map(\.id) == [fixture.workspace.id, workspaceId])
        #expect(fixture.window.workspaceId == workspaceId)
        #expect(fixture.appState.requests == insertedRequests)
    }

    @Test func importWorkspaceWithoutAWindowSwitchesNoWindow() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.newWorkspace(fixture.result)

        fixture.appState.importWorkspace(Workspace(name: "Petstore", collections: [plan.collection]),
                                         requests: plan.requests, selectingIn: nil, actionName: "Import")

        #expect(fixture.window.workspaceId == fixture.workspace.id)
        #expect(fixture.appState.workspaces.count == 2)
    }

    @Test func importCollectionAddsCollectionRequestsAndVariables() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.existingWorkspace(fixture.result, workspace: fixture.workspace)

        let collectionId = try #require(fixture.appState.importCollection(
            plan.collection, requests: plan.requests, into: fixture.workspace.id, actionName: "Import"
        ))

        let workspace = fixture.appState.workspaces[0]
        #expect(workspace.collections.map(\.id) == [collectionId])
        #expect(workspace.variables.map(\.key) == ["existing"])
        #expect(workspace.collections[0].variables.map(\.key) == ["baseUrl", "bearerToken", "apiKey"])
        #expect(fixture.appState.requests.count == plan.requests.count)
        #expect(fixture.appState.requests.values.allSatisfy { $0.workspaceId == fixture.workspace.id })
    }

    @Test func importCollectionUndoLeavesWorkspaceVariablesAlone() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.existingWorkspace(fixture.result, workspace: fixture.workspace)

        let collectionId = fixture.perform {
            fixture.appState.importCollection(plan.collection, requests: plan.requests,
                                              into: fixture.workspace.id, actionName: "Import", undoWith: fixture.registrar)
        }
        // An unrelated edit (not registered for undo) after the import.
        fixture.appState.setVariables(at: .workspace(fixture.workspace.id), to: [KeyValuePair(key: "later", value: "x")])

        fixture.undoManager.undo()
        #expect(fixture.appState.workspaces[0].collections.isEmpty)
        #expect(fixture.appState.workspaces[0].variables.map(\.key) == ["later"])
        #expect(fixture.appState.requests.isEmpty)

        fixture.undoManager.redo()
        #expect(fixture.appState.workspaces[0].collections.map(\.id) == [collectionId])
        #expect(fixture.appState.workspaces[0].collections[0].variables.map(\.key) == ["baseUrl", "bearerToken", "apiKey"])
        #expect(fixture.appState.workspaces[0].variables.map(\.key) == ["later"])
        #expect(fixture.appState.requests.count == plan.requests.count)
    }

    @Test func postmanImportIsOneUndoStepWithItsOwnName() throws {
        let fixture = try Fixture()
        let result = try PostmanImporter.importCollection(PostmanImporterTests.sampleCollection)
        let plan = ImportPlan.newWorkspace(result)
        let workspace = Workspace(name: result.title, collections: [plan.collection], variables: plan.variables, auth: plan.workspaceAuth)

        let workspaceId = fixture.perform {
            fixture.appState.importWorkspace(workspace, requests: plan.requests, selectingIn: nil, actionName: result.actionName, undoWith: fixture.registrar)
        }

        #expect(fixture.undoManager.undoActionName == "Import Postman Collection")
        let inserted = try #require(fixture.appState.workspaces.first { $0.id == workspaceId })
        #expect(inserted.auth == .bearer(token: "{{token}}"))
        #expect(fixture.appState.requests.count == 4)

        fixture.undoManager.undo()
        #expect(fixture.appState.workspaces.map(\.id) == [fixture.workspace.id])
        #expect(fixture.appState.requests.isEmpty)
    }

    @Test func importCollectionIntoUnknownWorkspaceFails() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.newWorkspace(fixture.result)

        #expect(fixture.appState.importCollection(plan.collection, requests: plan.requests, into: UUID(), actionName: "Import") == nil)
        #expect(fixture.appState.requests.isEmpty)
    }

    @Test func importReplacesCollidingIdsWithoutOverwritingExistingRequests() throws {
        let fixture = try Fixture()
        let plan = ImportPlan.newWorkspace(fixture.result)
        let collidingId = plan.requests[0].id
        let existing = HTTPRequestModel(id: collidingId, name: "Existing", workspaceId: fixture.workspace.id)
        fixture.appState.requests[collidingId] = existing

        let collectionId = try #require(fixture.appState.importCollection(plan.collection, requests: plan.requests, into: fixture.workspace.id, actionName: "Import"))

        #expect(fixture.appState.requests[collidingId] == existing)
        let collection = try #require(fixture.appState.workspaces[0].collections.first { $0.id == collectionId })
        let ids = Self.requestIds(in: collection.items)
        #expect(!ids.contains(collidingId))
        #expect(ids.count == plan.requests.count)
        #expect(ids.allSatisfy { fixture.appState.requests[$0] != nil })
    }

    @Test func openCollectionImportIntoAWorkspaceAddsItsEnvironmentsInOneUndoStep() throws {
        let fixture = try Fixture()
        let result = try OpenCollectionImporter.importCollection(OpenCollectionImporterTests.sampleCollection)
        let plan = ImportPlan.existingWorkspace(result, workspace: fixture.workspace)

        let collectionId = fixture.perform {
            fixture.appState.importCollection(
                plan.collection,
                requests: plan.requests,
                environments: plan.environments,
                activatingEnvironment: plan.activeEnvironmentId,
                into: fixture.workspace.id,
                actionName: result.actionName,
                undoWith: fixture.registrar
            )
        }

        #expect(fixture.undoManager.undoActionName == "Import OpenCollection")
        #expect(fixture.appState.workspaces[0].environments.map(\.name) == ["Local", "Production"])
        #expect(fixture.appState.activeEnvironmentIds[fixture.workspace.id] == plan.activeEnvironmentId)

        fixture.undoManager.undo()
        #expect(fixture.appState.workspaces[0].collections.isEmpty)
        #expect(fixture.appState.workspaces[0].environments.isEmpty)
        #expect(fixture.appState.activeEnvironmentIds[fixture.workspace.id] == nil)

        fixture.undoManager.redo()
        #expect(fixture.appState.workspaces[0].collections.map(\.id) == [collectionId])
        #expect(fixture.appState.workspaces[0].environments.map(\.name) == ["Local", "Production"])
        #expect(fixture.appState.activeEnvironmentIds[fixture.workspace.id] == plan.activeEnvironmentId)
    }

    @Test func importedEnvironmentsDontReplaceTheActiveOne() throws {
        let fixture = try Fixture()
        let ownId = try #require(fixture.appState.createEnvironment(in: fixture.workspace.id, name: "Mine"))
        let result = try OpenCollectionImporter.importCollection(OpenCollectionImporterTests.sampleCollection)
        let plan = ImportPlan.existingWorkspace(result, workspace: fixture.appState.workspaces[0])

        fixture.appState.importCollection(
            plan.collection,
            requests: plan.requests,
            environments: plan.environments,
            activatingEnvironment: plan.activeEnvironmentId,
            into: fixture.workspace.id,
            actionName: "Import"
        )

        #expect(fixture.appState.workspaces[0].environments.map(\.name) == ["Mine", "Local", "Production"])
        #expect(fixture.appState.activeEnvironmentIds[fixture.workspace.id] == ownId)
    }

    @Test func openCollectionImportAsANewWorkspaceActivatesItsDefaultEnvironment() throws {
        let fixture = try Fixture()
        let result = try OpenCollectionImporter.importCollection(OpenCollectionImporterTests.sampleCollection)
        let plan = ImportPlan.newWorkspace(result)
        let workspace = Workspace(name: result.title, collections: [plan.collection], variables: plan.variables, environments: plan.environments, auth: plan.workspaceAuth)

        let workspaceId = fixture.perform {
            fixture.appState.importWorkspace(workspace, requests: plan.requests, activatingEnvironment: plan.activeEnvironmentId,
                                             selectingIn: nil, actionName: result.actionName, undoWith: fixture.registrar)
        }

        let inserted = try #require(fixture.appState.workspaces.first { $0.id == workspaceId })
        #expect(inserted.environments.map(\.name) == ["Local", "Production"])
        #expect(fixture.appState.activeEnvironment(in: inserted)?.name == "Production")
    }
}
