import Foundation
import Testing
@testable import Relay

/// Auth set on collections and folders, between request auth and workspace auth.
@MainActor
struct CollectionAuthTests {
    private let fixture = CollectionFixture()

    private var appState: AppState { fixture.appState }

    private func setUpEveryLevel() {
        appState.globals = GlobalSettings(auth: .bearer(token: "global"))
        appState.setAuth(of: .workspace(fixture.workspaceId), to: .bearer(token: "workspace"))
        appState.setAuth(of: .collection(fixture.collectionId), to: .bearer(token: "collection"))
        appState.setAuth(of: .folder(fixture.folderId), to: .bearer(token: "users"))
        appState.setAuth(of: .folder(fixture.innerFolderId), to: .bearer(token: "admin"))
    }

    private func effective(_ id: UUID) -> EffectiveAuth {
        appState.effectiveAuth(for: id)
    }

    // MARK: Precedence

    @Test func theInnermostLevelThatSetsAuthWins() {
        setUpEveryLevel()

        #expect(effective(fixture.deepId) == EffectiveAuth(auth: .bearer(token: "admin"), source: .folder, owner: .folder(fixture.innerFolderId)))
        #expect(effective(fixture.firstNestedId).auth == .bearer(token: "users"))
        #expect(effective(fixture.topLevelId) == EffectiveAuth(auth: .bearer(token: "collection"), source: .collection, owner: .collection(fixture.collectionId)))
    }

    @Test func inheritingLevelsAreSkipped() {
        setUpEveryLevel()
        appState.setAuth(of: .folder(fixture.innerFolderId), to: .inherit)
        appState.setAuth(of: .folder(fixture.folderId), to: .inherit)
        #expect(effective(fixture.deepId).auth == .bearer(token: "collection"))

        appState.setAuth(of: .collection(fixture.collectionId), to: .inherit)
        #expect(effective(fixture.deepId).source == .workspace)

        appState.setAuth(of: .workspace(fixture.workspaceId), to: .inherit)
        #expect(effective(fixture.deepId).source == .global)
    }

    @Test func requestAuthBeatsEveryLevel() {
        setUpEveryLevel()
        var deep = appState.requests[fixture.deepId]!
        deep.auth = .basic(username: "me", password: "pw")
        appState.requests[deep.id] = deep

        #expect(effective(fixture.deepId) == EffectiveAuth(auth: .basic(username: "me", password: "pw"), source: .request, owner: .request(fixture.deepId)))
    }

    @Test func aFolderSetToNoAuthTurnsAuthOffBelowIt() {
        setUpEveryLevel()
        appState.setAuth(of: .folder(fixture.folderId), to: .none)
        appState.setAuth(of: .folder(fixture.innerFolderId), to: .inherit)

        #expect(effective(fixture.deepId) == EffectiveAuth(auth: .none, source: .none, owner: .folder(fixture.folderId)))
        let context = appState.authInheritanceContext(for: appState.requests[fixture.deepId]!)
        #expect(context.activeOwner == .folder(fixture.folderId))
    }

    @Test func draftsSkipFoldersAndCollections() {
        setUpEveryLevel()
        let draft = HTTPRequestModel(name: "Draft", workspaceId: fixture.workspaceId)
        appState.requests[draft.id] = draft
        appState.draftIds.append(draft.id)

        #expect(effective(draft.id).auth == .bearer(token: "workspace"))
        #expect(appState.authLevels(for: draft).map(\.owner) == [.globals, .workspace(fixture.workspaceId), .request(draft.id)])
    }

    @Test func movingARequestChangesItsAuth() {
        setUpEveryLevel()
        #expect(appState.moveItem(fixture.topLevelId, to: .folder(fixture.innerFolderId, index: 0)))

        #expect(effective(fixture.topLevelId).auth == .bearer(token: "admin"))
    }

    // MARK: Inheritance chains

    @Test func levelsRunFromGlobalsDownToTheItem() {
        let levels = appState.authLevels(for: .folder(fixture.innerFolderId)).map(\.owner)

        #expect(levels == [
            .globals,
            .workspace(fixture.workspaceId),
            .collection(fixture.collectionId),
            .folder(fixture.folderId),
            .folder(fixture.innerFolderId)
        ])
    }

    @Test func inheritedAuthLeavesOutTheItemItself() {
        setUpEveryLevel()

        #expect(appState.inheritedAuth(for: .folder(fixture.innerFolderId)).auth == .bearer(token: "users"))
        #expect(appState.inheritedAuth(for: .folder(fixture.folderId)).auth == .bearer(token: "collection"))
        #expect(appState.inheritedAuth(for: .collection(fixture.collectionId)).auth == .bearer(token: "workspace"))
        #expect(appState.inheritedAuth(for: .workspace(fixture.workspaceId)).auth == .bearer(token: "global"))
        #expect(appState.authInheritanceContext(for: .globals) == nil)
    }

    @Test func folderLevelsCarryTheCollectionsColor() {
        appState.workspaces[0].collections[0].colorName = "green"

        let folder = appState.authLevels(for: .folder(fixture.folderId)).last
        #expect(folder?.name == "Users")
        #expect(folder?.colorName == "green")
    }

    // MARK: Editing

    @Test func collectionAndFolderAuthUndoAndRedo() {
        fixture.perform { appState.setAuth(of: .collection(fixture.collectionId), to: .bearer(token: "c"), undoWith: fixture.registrar) }
        fixture.perform { appState.setAuth(of: .folder(fixture.folderId), to: .none, undoWith: fixture.registrar) }
        #expect(appState.authPolicy(of: .folder(fixture.folderId)) == AuthPolicy.none)

        fixture.undoManager.undo()
        #expect(appState.authPolicy(of: .folder(fixture.folderId)) == .inherit)
        #expect(fixture.undoManager.undoActionName == "Edit Collection Auth")
        fixture.undoManager.undo()
        #expect(appState.authPolicy(of: .collection(fixture.collectionId)) == .inherit)

        fixture.undoManager.redo()
        fixture.undoManager.redo()
        #expect(appState.authPolicy(of: .collection(fixture.collectionId)) == .bearer(token: "c"))
        #expect(appState.authPolicy(of: .folder(fixture.folderId)) == AuthPolicy.none)
    }

    @Test func settingTheSameAuthRecordsNothing() {
        appState.setAuth(of: .folder(fixture.folderId), to: .inherit, undoWith: fixture.registrar)
        #expect(!fixture.undoManager.canUndo)
    }

    @Test func copiedFoldersKeepTheirAuth() throws {
        appState.setAuth(of: .folder(fixture.innerFolderId), to: .bearer(token: "admin"))

        let copyId = try #require(appState.copyItem(fixture.innerFolderId, to: .collection(fixture.otherCollectionId, index: 0)))

        #expect(appState.authPolicy(of: .folder(copyId)) == .bearer(token: "admin"))
    }

    @Test func folderAuthResolvesVariablesFromTheRequestsScope() {
        appState.setVariables(at: .folder(fixture.innerFolderId), to: [KeyValuePair(key: "token", value: "from-admin")])
        appState.setAuth(of: .folder(fixture.folderId), to: .bearer(token: "{{token}}"))

        let prepared = appState.preparedRequest(for: appState.requests[fixture.deepId]!)

        #expect(prepared.request.auth == .bearer(token: "from-admin"))
    }

    @Test func scopeLayersStartAtTheFolder() {
        appState.setVariables(at: .folder(fixture.folderId), to: [KeyValuePair(key: "a", value: "users")])
        appState.setVariables(at: .folder(fixture.innerFolderId), to: [KeyValuePair(key: "a", value: "admin")])

        let layers = appState.variableLayers(forScope: .folder(fixture.folderId))

        #expect(VariableResolver(layers: layers).resolve("{{a}}").output == "users")
        #expect(layers.first?.location == .folder(fixture.folderId))
        #expect(layers.contains { $0.location == .collection(fixture.collectionId) })
    }

    // MARK: Coding

    @Test func inheritedAuthIsLeftOutOfTheFile() throws {
        let projection = try WorkspaceDocumentFixtures.project(appState.workspaces[0])
        let text = try #require(WorkspaceDocumentFixtures.text(endingWith: "collection.json", in: projection))
        #expect(!text.contains("\"auth\""))
    }

    @Test func collectionAndFolderAuthRoundTrip() throws {
        appState.setAuth(of: .collection(fixture.collectionId), to: .bearer(token: "c"))
        appState.setAuth(of: .folder(fixture.innerFolderId), to: .none)
        let decoded = try WorkspaceDocumentFixtures.roundTrip(appState.workspaces[0]).workspace.collections[0]

        #expect(decoded.auth == .bearer(token: "c"))
        #expect(decoded.items.item(withId: fixture.innerFolderId)?.folder?.auth == AuthPolicy.none)
        #expect(decoded.items.item(withId: fixture.folderId)?.folder?.auth == .inherit)
    }
}
