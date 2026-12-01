import Foundation
import Testing
@testable import Relay

/// One workspace with an "API" collection containing nested folders, plus an empty "Other"
/// collection and two drafts:
///
///     API
///       Top
///       Users/
///         First
///         Second
///         Admin/
///           Deep
///     Other
///     (drafts) Draft A, Draft B
@MainActor
struct CollectionFixture {
    let appState: AppState
    let workspaceId: UUID
    let collectionId: UUID
    let otherCollectionId: UUID
    let folderId: UUID
    let innerFolderId: UUID
    let topLevelId: UUID
    let firstNestedId: UUID
    let secondNestedId: UUID
    let deepId: UUID
    let draftAId: UUID
    let draftBId: UUID
    let undoManager: UndoManager
    let registrar: UndoRegistrar

    init() {
        let workspaceId = UUID()
        let topLevel = HTTPRequestModel(name: "Top", workspaceId: workspaceId)
        let firstNested = HTTPRequestModel(name: "First", workspaceId: workspaceId)
        let secondNested = HTTPRequestModel(name: "Second", workspaceId: workspaceId)
        let deep = HTTPRequestModel(name: "Deep", workspaceId: workspaceId)
        let draftWorkspaceId = UUID()
        let draftA = HTTPRequestModel(name: "Draft A", workspaceId: draftWorkspaceId)
        let draftB = HTTPRequestModel(name: "Draft B", workspaceId: draftWorkspaceId)
        let folderId = UUID()
        let innerFolderId = UUID()
        let collection = Collection(name: "API", items: [
            .request(id: topLevel.id),
            .folder(id: folderId, name: "Users", children: [
                .request(id: firstNested.id),
                .request(id: secondNested.id),
                .folder(id: innerFolderId, name: "Admin", children: [.request(id: deep.id)])
            ])
        ])
        let other = Collection(name: "Other")
        let workspace = Workspace(id: workspaceId, name: "Main", collections: [collection, other])

        let appState = AppState(persistsChanges: false)
        appState.workspaces = [workspace]
        appState.requests = [
            topLevel.id: topLevel,
            firstNested.id: firstNested,
            secondNested.id: secondNested,
            deep.id: deep,
            draftA.id: draftA,
            draftB.id: draftB
        ]
        appState.draftIds = [draftA.id, draftB.id]

        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let registrar = UndoRegistrar()
        registrar.undoManager = undoManager

        self.appState = appState
        self.workspaceId = workspaceId
        self.collectionId = collection.id
        self.otherCollectionId = other.id
        self.folderId = folderId
        self.innerFolderId = innerFolderId
        self.topLevelId = topLevel.id
        self.firstNestedId = firstNested.id
        self.secondNestedId = secondNested.id
        self.deepId = deep.id
        self.draftAId = draftA.id
        self.draftBId = draftB.id
        self.undoManager = undoManager
        self.registrar = registrar
    }

    /// The "API" collection's items.
    var items: [CollectionItem] {
        appState.workspaces[0].collections.first { $0.id == collectionId }!.items
    }

    /// The "Other" collection's items.
    var otherItems: [CollectionItem] {
        appState.workspaces[0].collections.first { $0.id == otherCollectionId }!.items
    }

    func children(of folderId: UUID) -> [CollectionItem]? {
        items.children(ofFolder: folderId) ?? otherItems.children(ofFolder: folderId)
    }

    func referencedIds() -> [UUID] {
        items.requestIds()
    }

    /// Runs an action as one undo group.
    func perform(_ action: () -> Void) {
        undoManager.beginUndoGrouping()
        action()
        undoManager.endUndoGrouping()
    }

    /// Every request model is referenced exactly once across all trees and drafts, and every
    /// reference has a model.
    func expectConsistent(sourceLocation: SourceLocation = #_sourceLocation) {
        let treeIds = appState.workspaces.flatMap { $0.collections.flatMap { $0.items.requestIds() } }
        let allIds = treeIds + appState.draftIds
        #expect(Set(allIds).count == allIds.count, "a request is referenced twice", sourceLocation: sourceLocation)
        #expect(Set(allIds) == Set(appState.requests.keys), "references and models differ", sourceLocation: sourceLocation)
    }
}
