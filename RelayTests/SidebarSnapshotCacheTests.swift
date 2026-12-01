import Foundation
import Testing
@testable import Relay

/// The sidebar reuses its last snapshot while no row changes.
@MainActor
struct SidebarSnapshotCacheTests {
    @MainActor
    private struct Fixture {
        var workspace: Workspace
        var requests: [UUID: HTTPRequestModel]
        let requestId: UUID
        let cache = SidebarSnapshotCache()

        init() {
            let request = HTTPRequestModel(name: "List Users", url: "https://api.example.com/users", workspaceId: UUID())
            workspace = Workspace(name: "Tests", collections: [Collection(name: "API", items: [.request(id: request.id)])])
            requests = [request.id: request]
            requestId = request.id
        }

        func snapshot(filter: String = "") -> SidebarSnapshot {
            cache.snapshot(
                workspace: workspace, requests: requests, draftIds: [], history: [],
                showsAllHistory: false, filter: filter, connectedIds: [], workspaceUnavailable: false
            )
        }
    }

    @Test func editsNoRowShowsReuseTheSnapshot() {
        var fixture = Fixture()
        let first = fixture.snapshot()

        // A named request's URL, headers and body aren't shown in the sidebar.
        fixture.requests[fixture.requestId]?.url = "https://api.example.com/users?page=2"
        fixture.requests[fixture.requestId]?.headers = [KeyValuePair(key: "Accept", value: "application/json")]
        #expect(fixture.snapshot() == first)
        #expect(fixture.cache.buildCount == 1)
    }

    @Test func changesToARowRebuild() {
        var fixture = Fixture()
        _ = fixture.snapshot()

        fixture.requests[fixture.requestId]?.name = "All Users"
        #expect(fixture.snapshot().find(.request(fixture.requestId))?.value.title == "All Users")
        fixture.requests[fixture.requestId]?.method = .post
        _ = fixture.snapshot()
        _ = fixture.snapshot(filter: "zzz")
        fixture.workspace.collections[0].name = "Renamed"
        _ = fixture.snapshot(filter: "zzz")
        #expect(fixture.cache.buildCount == 5)
    }

    @Test func anUnnamedRequestsURLIsItsTitle() {
        var fixture = Fixture()
        fixture.requests[fixture.requestId]?.name = ""
        _ = fixture.snapshot()

        fixture.requests[fixture.requestId]?.url = "https://api.example.com/teams"
        #expect(fixture.snapshot().find(.request(fixture.requestId))?.value.title.contains("teams") == true)
        #expect(fixture.cache.buildCount == 2)
    }
}
