import Foundation
import Testing
@testable import Relay

/// A read-only workspace (one with unreadable files) is refused by the model, not just the UI:
/// every public mutator leaves it as it was and registers nothing.
@MainActor
struct ReadOnlyWorkspaceTests {
    @Test func everyMutatorLeavesAReadOnlyWorkspaceAlone() {
        let fixture = CollectionFixture()
        let appState = fixture.appState
        let environmentId = appState.createEnvironment(in: fixture.workspaceId, name: "Staging")!
        appState.workspaceFileIssues[fixture.workspaceId] = [WorkspaceFileIssue(path: "x.json", message: "Broken")]
        let workspaces = appState.workspaces
        let requests = appState.requests
        let undo = fixture.registrar
        let workspace = appState.workspaces[0]
        var edited = requests[fixture.topLevelId]!
        edited.url = "https://changed.example.com"

        let mutations: [(String, () -> Void)] = [
            ("renameWorkspace", { appState.renameWorkspace(workspace, to: "Renamed", undoWith: undo) }),
            ("updateCollectionAppearance", { appState.updateCollectionAppearance(fixture.collectionId, in: fixture.workspaceId, name: "X", colorName: "red", iconName: nil, undoWith: undo) }),
            ("renameCollection", { appState.renameCollection(fixture.collectionId, in: fixture.workspaceId, to: "X", undoWith: undo) }),
            ("deleteCollection", { appState.deleteCollection(fixture.collectionId, in: fixture.workspaceId, undoWith: undo) }),
            ("createCollection", { appState.createCollection(in: fixture.workspaceId, name: "New") }),
            ("deleteRequest", { appState.deleteRequest(fixture.topLevelId, undoWith: undo) }),
            ("updateRequest", { appState.updateRequest(edited) }),
            ("updateRequest(oldValue:)", { appState.updateRequest(edited, oldValue: requests[fixture.topLevelId]!, actionName: "Edit", undoWith: undo) }),
            ("createRequest", { _ = appState.createRequest(in: .collection(fixture.collectionId), undoWith: undo) }),
            ("createFolder", { appState.createFolder(in: .collection(fixture.collectionId), undoWith: undo) }),
            ("renameFolder", { appState.renameFolder(fixture.folderId, to: "X", undoWith: undo) }),
            ("deleteFolder", { appState.deleteFolder(fixture.folderId, undoWith: undo) }),
            ("moveItem", { appState.moveItem(fixture.topLevelId, to: .drafts(index: 0), undoWith: undo) }),
            ("copyItem", { _ = appState.copyItem(fixture.topLevelId, to: .collection(fixture.otherCollectionId, index: 0), undoWith: undo) }),
            ("setAuth", { appState.setAuth(of: .collection(fixture.collectionId), to: .bearer(token: "t"), undoWith: undo) }),
            ("setRequestSettings", { appState.setRequestSettings(of: .workspace(fixture.workspaceId), to: RequestSettings(timeout: 3), undoWith: undo) }),
            ("setScripts", { appState.setScripts(of: .request(fixture.topLevelId), to: ScriptSet(preRequest: "1"), undoWith: undo) }),
            ("setVariables", { appState.setVariables(at: .folder(fixture.folderId), to: [KeyValuePair(key: "a", value: "b")], undoWith: undo) }),
            ("setCertificates", { appState.setCertificates(CertificateSettings(trustedCertificates: [TrustedCertificate(name: "CA", der: Data([1]))]), of: .workspace(fixture.workspaceId), undoWith: undo) }),
            ("createEnvironment", { _ = appState.createEnvironment(in: fixture.workspaceId, undoWith: undo) }),
            ("duplicateEnvironment", { _ = appState.duplicateEnvironment(environmentId, in: fixture.workspaceId, undoWith: undo) }),
            ("renameEnvironment", { appState.renameEnvironment(environmentId, in: fixture.workspaceId, to: "X", undoWith: undo) }),
            ("deleteEnvironment", { appState.deleteEnvironment(environmentId, in: fixture.workspaceId, undoWith: undo) }),
            ("setEnvironmentVariables", { appState.setEnvironmentVariables(environmentId, in: fixture.workspaceId, to: [KeyValuePair(key: "a", value: "b")], undoWith: undo) }),
            ("addEnvironment", { _ = appState.addEnvironment(WorkspaceEnvironment(name: "Imported"), to: fixture.workspaceId, actionName: "Import", undoWith: undo) }),
        ]
        for (name, mutate) in mutations {
            // In a group, so a mutator that wrongly registers fails here rather than throwing.
            fixture.perform(mutate)
            #expect(appState.workspaces == workspaces, "\(name) changed the workspace")
            #expect(appState.requests == requests, "\(name) changed a request")
            #expect(undo.pendingStepCount == 0, "\(name) registered an undo step")
        }
    }

    @Test func draftsStayWritable() {
        let fixture = CollectionFixture()
        fixture.appState.workspaceFileIssues[fixture.workspaceId] = [WorkspaceFileIssue(path: "x.json", message: "Broken")]
        var draft = fixture.appState.requests[fixture.draftAId]!
        draft.url = "https://draft.example.com"
        fixture.appState.updateRequest(draft)
        #expect(fixture.appState.requests[fixture.draftAId]?.url == "https://draft.example.com")
    }

    @Test func updatingAnUnknownRequestAddsNothing() {
        let fixture = CollectionFixture()
        let count = fixture.appState.requests.count
        fixture.appState.updateRequest(HTTPRequestModel(workspaceId: UUID()))
        #expect(fixture.appState.requests.count == count)
    }
}
