import Foundation
import Testing
@testable import Relay

/// The sidebar's rows, including the filter field's behaviour.
@MainActor
struct SidebarSnapshotBuilderTests {
    private let fixture = CollectionFixture()

    private func build(filter: String = "", history: [HistoryEntry] = [], showsAllHistory: Bool = false, draftIds: [UUID]? = nil) -> SidebarSnapshot {
        SidebarSnapshotBuilder.build(
            workspace: fixture.appState.workspace(withId: fixture.workspaceId),
            requests: fixture.appState.requests,
            draftIds: draftIds ?? fixture.appState.draftIds,
            history: history,
            showsAllHistory: showsAllHistory,
            filter: filter
        )
    }

    private func keys(_ snapshot: SidebarSnapshot, under key: SidebarNodeKey) -> [SidebarNodeKey]? {
        snapshot.find(key)?.value.children.map(\.key)
    }

    @Test func mirrorsTheTreeAndOmitsEmptyHistory() {
        let snapshot = build()
        #expect(snapshot.sections.map(\.key) == [.section(.workspace), .section(.drafts)])
        #expect(keys(snapshot, under: .section(.workspace)) == [
            .collection(fixture.collectionId), .collection(fixture.otherCollectionId), .addRow(.workspace),
        ])
        #expect(keys(snapshot, under: .folder(fixture.folderId)) == [
            .request(fixture.firstNestedId), .request(fixture.secondNestedId), .folder(fixture.innerFolderId),
        ])
        #expect(keys(snapshot, under: .section(.drafts)) == [.draft(fixture.draftAId), .draft(fixture.draftBId), .addRow(.drafts)])
        #expect(snapshot.find(.request(fixture.deepId))?.parent == .folder(fixture.innerFolderId))
        #expect(!snapshot.isFiltering)
    }

    @Test func emptySectionsShowOnlyTheirAddRows() {
        fixture.appState.workspaces[0].collections = []
        let snapshot = build(draftIds: [])
        #expect(keys(snapshot, under: .section(.workspace)) == [.addRow(.workspace)])
        #expect(keys(snapshot, under: .section(.drafts)) == [.addRow(.drafts)])
    }

    @Test func unavailableWorkspaceShowsItsPlaceholderWithoutAnAddRow() {
        fixture.appState.workspaces[0].collections = []
        let snapshot = SidebarSnapshotBuilder.build(
            workspace: fixture.appState.workspace(withId: fixture.workspaceId),
            requests: fixture.appState.requests,
            draftIds: [],
            history: [],
            filter: "",
            workspaceUnavailable: true
        )
        #expect(keys(snapshot, under: .section(.workspace)) == [.placeholder(.workspace)])
        #expect(keys(snapshot, under: .section(.drafts)) == [.addRow(.drafts)])
    }

    @Test func requestMatchKeepsItsAncestorsOnly() {
        let snapshot = build(filter: "deep")
        #expect(snapshot.isFiltering)
        #expect(keys(snapshot, under: .section(.workspace)) == [.collection(fixture.collectionId), .addRow(.workspace)])
        #expect(keys(snapshot, under: .collection(fixture.collectionId)) == [.folder(fixture.folderId)])
        #expect(keys(snapshot, under: .folder(fixture.folderId)) == [.folder(fixture.innerFolderId)])
        // The add rows stay last while filtering.
        #expect(keys(snapshot, under: .section(.drafts)) == [.addRow(.drafts)])
    }

    @Test func foldersTakeTheirCollectionsColor() {
        fixture.appState.workspaces[0].collections[0].colorName = "green"
        let snapshot = build()
        #expect(snapshot.find(.folder(fixture.folderId))?.value.colorName == "green")
        #expect(snapshot.find(.folder(fixture.innerFolderId))?.value.colorName == "green")
    }

    @Test func folderOrCollectionNameMatchKeepsEverythingInside() {
        let folderMatch = build(filter: "users")
        #expect(keys(folderMatch, under: .folder(fixture.folderId))?.count == 3)

        let collectionMatch = build(filter: "API")
        #expect(keys(collectionMatch, under: .collection(fixture.collectionId))?.count == 2)
    }

    @Test func historyIsLimitedUntilShowMore() {
        let history = (0..<25).map { HistoryEntry(request: HTTPRequestModel(url: "https://example.com/\($0)", workspaceId: fixture.workspaceId)) }
        let limited = keys(build(history: history), under: .section(.history))
        #expect(limited == history.prefix(SidebarSnapshotBuilder.historyLimit).map { .history($0.id) } + [.showMore(.history)])

        let all = keys(build(history: history, showsAllHistory: true), under: .section(.history))
        #expect(all == history.map { .history($0.id) })

        // Exactly the limit needs no "Show More" row.
        let atLimit = Array(history.prefix(SidebarSnapshotBuilder.historyLimit))
        #expect(keys(build(history: atLimit), under: .section(.history)) == atLimit.map { .history($0.id) })
    }

    @Test func historyFilterSearchesEveryEntry() {
        let history = (0..<25).map { HistoryEntry(request: HTTPRequestModel(url: "https://example.com/\($0)", workspaceId: fixture.workspaceId)) }
        #expect(keys(build(filter: "com/19", history: history), under: .section(.history)) == [.history(history[19].id)])
        // Past the limit, but filtering finds it.
        #expect(keys(build(filter: "com/23", history: history), under: .section(.history)) == [.history(history[23].id)])
    }

    @Test func titlesFollowRequestEdits() {
        fixture.appState.requests[fixture.topLevelId]?.name = "Renamed"
        #expect(build().find(.request(fixture.topLevelId))?.value.title == "Renamed")
    }

    @Test func moveDestinationsDisableCurrentParentAndOwnSubtree() {
        let collections = fixture.appState.workspace(withId: fixture.workspaceId)?.collections ?? []

        let forFolder = SidebarMoveDestinations.entries(for: .folder(fixture.folderId), collections: collections, draftCount: 2)
        #expect(forFolder.map(\.title) == ["API", "Users", "Admin", "Other"])
        #expect(forFolder.map(\.isEnabled) == [false, false, false, true])
        #expect(forFolder.map(\.depth) == [0, 1, 2, 0])

        let forRequest = SidebarMoveDestinations.entries(for: .request(fixture.deepId), collections: collections, draftCount: 2)
        #expect(forRequest.map(\.title) == ["API", "Users", "Admin", "Other", "Drafts"])
        #expect(forRequest.map(\.isEnabled) == [true, true, false, true, true])
        #expect(forRequest.last?.destination == .drafts(index: 2))

        let forDraft = SidebarMoveDestinations.entries(for: .draft(fixture.draftAId), collections: collections, draftCount: 2)
        #expect(!forDraft.contains { $0.kind == .drafts })
    }
}
