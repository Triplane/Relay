import Foundation
import Testing
@testable import Relay

/// Repeated undo and redo of one step: each must register exactly one inverse, replay the same
/// ids and never insert anything twice.
@MainActor
struct UndoRedoCycleTests {
    private func cycle(
        _ fixture: CollectionFixture,
        sourceLocation: SourceLocation = #_sourceLocation,
        check: (_ applied: Bool) -> Void
    ) {
        assertUndoRedoCycles(
            registrar: fixture.registrar,
            undoManager: fixture.undoManager,
            sourceLocation: sourceLocation,
            afterEachStep: { fixture.expectConsistent(sourceLocation: sourceLocation) },
            check: check
        )
    }

    private func collectionIds(_ fixture: CollectionFixture) -> [UUID] {
        fixture.appState.workspaces[0].collections.map(\.id)
    }

    @Test func deleteCollection() {
        let fixture = CollectionFixture()
        let original = collectionIds(fixture)
        let nestedIds = fixture.referencedIds()
        fixture.appState.responses[fixture.topLevelId] = HTTPResponseModel(statusCode: 200, requestId: fixture.topLevelId)

        fixture.perform { fixture.appState.deleteCollection(fixture.collectionId, in: fixture.workspaceId, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            let ids = collectionIds(fixture)
            #expect(Set(ids).count == ids.count)
            if applied {
                #expect(ids == [fixture.otherCollectionId])
                #expect(nestedIds.allSatisfy { fixture.appState.requests[$0] == nil })
                #expect(fixture.appState.responses[fixture.topLevelId] == nil)
            } else {
                #expect(ids == original)
                #expect(nestedIds.allSatisfy { fixture.appState.requests[$0] != nil })
                #expect(fixture.appState.responses[fixture.topLevelId] != nil)
            }
        }
    }

    @Test func renameCollection() {
        let fixture = CollectionFixture()
        fixture.perform { fixture.appState.renameCollection(fixture.collectionId, in: fixture.workspaceId, to: "Renamed", undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.workspaces[0].collections[0].name == (applied ? "Renamed" : "API"))
        }
    }

    @Test func updateCollectionAppearance() {
        let fixture = CollectionFixture()
        fixture.perform {
            fixture.appState.updateCollectionAppearance(fixture.collectionId, in: fixture.workspaceId, name: "Styled", colorName: "red", iconName: "star", undoWith: fixture.registrar)
        }

        cycle(fixture) { applied in
            let collection = fixture.appState.workspaces[0].collections[0]
            #expect(collection.name == (applied ? "Styled" : "API"))
            #expect(collection.colorName == (applied ? "red" : nil))
            #expect(collection.iconName == (applied ? "star" : nil))
        }
    }

    @Test func deleteRequest() {
        let fixture = CollectionFixture()
        let original = fixture.items
        fixture.perform { fixture.appState.deleteRequest(fixture.secondNestedId, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.referencedIds().contains(fixture.secondNestedId) == !applied)
            if !applied { #expect(fixture.items == original) }
        }
    }

    @Test func updateRequest() {
        let fixture = CollectionFixture()
        let old = fixture.appState.requests[fixture.topLevelId]!
        var new = old
        new.url = "https://example.com/changed"
        fixture.perform { fixture.appState.updateRequest(new, oldValue: old, actionName: "Change URL", undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.requests[fixture.topLevelId]?.url == (applied ? new.url : old.url))
        }
    }

    @Test func createDraftKeepsItsIdAcrossRedo() {
        let fixture = CollectionFixture()
        var draftId: UUID?
        fixture.perform { draftId = fixture.appState.createDraft(in: fixture.workspaceId, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.draftIds.count == (applied ? 3 : 2))
            #expect(fixture.appState.draftIds.contains(draftId!) == applied)
        }
    }

    @Test func createDraftFromSourceKeepsItsIdAcrossRedo() {
        let fixture = CollectionFixture()
        let source = HTTPRequestModel(url: "https://example.com/source", workspaceId: fixture.workspaceId)
        var draftId: UUID?
        fixture.perform { draftId = fixture.appState.createDraft(from: source, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.draftIds.count == (applied ? 3 : 2))
            #expect(fixture.appState.draftIds.contains(draftId!) == applied)
        }
    }

    @Test func duplicateHistoryEntryKeepsItsIdAcrossRedo() {
        let fixture = CollectionFixture()
        let entry = HistoryEntry(request: HTTPRequestModel(name: "Sent", workspaceId: fixture.workspaceId))
        fixture.appState.history = [entry]
        var duplicateId: UUID?
        fixture.perform { duplicateId = fixture.appState.duplicateHistoryEntry(entry.id, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.draftIds.count == (applied ? 3 : 2))
            #expect(fixture.appState.draftIds.contains(duplicateId!) == applied)
        }
    }

    @Test func deleteDraft() {
        let fixture = CollectionFixture()
        fixture.perform { fixture.appState.deleteDraft(fixture.draftAId, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.draftIds == (applied ? [fixture.draftBId] : [fixture.draftAId, fixture.draftBId]))
        }
    }

    @Test func deleteHistoryEntry() {
        let fixture = CollectionFixture()
        let first = HistoryEntry(request: HTTPRequestModel(name: "First", workspaceId: fixture.workspaceId))
        let second = HistoryEntry(request: HTTPRequestModel(name: "Second", workspaceId: fixture.workspaceId))
        fixture.appState.history = [first, second]
        fixture.perform { fixture.appState.deleteHistoryEntry(first.id, undoWith: fixture.registrar) }

        cycle(fixture) { applied in
            #expect(fixture.appState.history.map(\.id) == (applied ? [second.id] : [first.id, second.id]))
        }
    }
}
