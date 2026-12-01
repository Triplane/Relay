import Foundation
import Testing
@testable import Relay

struct WorkspaceFileLayoutTests {
    private typealias Layout = WorkspaceFileLayout

    // MARK: - Slugs

    @Test func slugsAreKebabCase() {
        #expect(Layout.slug("List Refunds", fallback: "request") == "list-refunds")
        #expect(Layout.slug("  Create   a Charge!! ", fallback: "request") == "create-a-charge")
        #expect(Layout.slug("GET /users/{id}", fallback: "request") == "get-users-id")
        #expect(Layout.slug("v2.0 API", fallback: "request") == "v2-0-api")
    }

    @Test func slugsFoldToASCII() {
        #expect(Layout.slug("Café Crème", fallback: "request") == "cafe-creme")
        #expect(Layout.slug("Straße", fallback: "request") == "strasse")
        #expect(Layout.slug("Ærøskøbing", fallback: "request") == "aeroskobing")
        let cyrillic = Layout.slug("Привет", fallback: "request")
        #expect(!cyrillic.isEmpty)
        #expect(cyrillic.allSatisfy { $0.isASCII })
        #expect(cyrillic != "request")
    }

    @Test func slugsDropSeparatorsAndLeadingDots() {
        #expect(Layout.slug("a/b:c", fallback: "request") == "a-b-c")
        #expect(Layout.slug(".hidden", fallback: "request") == "hidden")
        #expect(Layout.slug("..", fallback: "folder") == "folder")
    }

    @Test func slugsFallBackWhenEmpty() {
        #expect(Layout.slug("", fallback: "request") == "request")
        #expect(Layout.slug("🙂🙂", fallback: "environment") == "environment")
        #expect(Layout.slug("---", fallback: "collection") == "collection")
    }

    @Test func slugsAreCappedWithoutATrailingHyphen() {
        let long = String(repeating: "abcd ", count: 30)
        let slug = Layout.slug(long, fallback: "request")
        #expect(slug.count <= Layout.maximumSlugLength)
        #expect(!slug.hasSuffix("-"))
        #expect(slug.hasPrefix("abcd-abcd"))

        let exact = String(repeating: "a", count: 100)
        #expect(Layout.slug(exact, fallback: "request").count == Layout.maximumSlugLength)
    }

    // MARK: - Sibling Names

    private func siblings(_ names: [String]) -> [Layout.Sibling] {
        names.map { Layout.Sibling(id: UUID(), name: $0, fallback: "request") }
    }

    @Test func clashesGetSuffixesWithoutRegardToCase() {
        let list = siblings(["Users", "users", "USERS"])
        let names = Layout.names(for: list, previous: [:])
        #expect(list.map { names[$0.id] } == ["users", "users-2", "users-3"])
    }

    @Test func reservedStemsAreSkipped() {
        let list = siblings(["Folder", "Collection", "folder"])
        let names = Layout.names(for: list, previous: [:], reserved: Layout.reservedRequestStems)
        #expect(list.map { names[$0.id] } == ["folder-2", "collection-2", "folder-3"])
    }

    @Test func unchangedNamesKeepTheirComponent() {
        let list = siblings(["Users"])
        // Renamed by hand on disk: the entity's name is the same, so the file stays.
        let previous = [list[0].id: Layout.Record(component: "People", name: "Users", order: 0)]
        #expect(Layout.names(for: list, previous: previous)[list[0].id] == "People")
    }

    @Test func aRenameTakesTheNewSlug() {
        let list = siblings(["Customers"])
        let previous = [list[0].id: Layout.Record(component: "users", name: "Users", order: 0)]
        #expect(Layout.names(for: list, previous: previous)[list[0].id] == "customers")
    }

    @Test func keptComponentsWinOverFreshOnes() {
        // The kept `users` is claimed first, so the new sibling named "Users" is the one suffixed,
        // whatever their order.
        let list = siblings(["Users", "Users"])
        let previous = [list[1].id: Layout.Record(component: "users", name: "Users", order: 1)]
        let names = Layout.names(for: list, previous: previous)
        #expect(names[list[1].id] == "users")
        #expect(names[list[0].id] == "users-2")
    }

    @Test func aKeptComponentThatClashesWithAReservedStemIsRenamed() {
        let list = siblings(["Folder"])
        let previous = [list[0].id: Layout.Record(component: "folder", name: "Folder", order: 0)]
        let names = Layout.names(for: list, previous: previous, reserved: Layout.reservedRequestStems)
        #expect(names[list[0].id] == "folder-2")
    }

    @Test func renamingAFolderMovesItsFilesWithoutRenamingThem() throws {
        var (workspace, requests) = WorkspaceFolderFixtures.simpleWorkspace(requestNames: ["One"])
        let requestId = workspace.collections[0].items[0].id
        workspace.collections[0].items = [.folder(CollectionFolder(name: "Old", children: [.request(id: requestId)]))]
        let first = try WorkspaceDocuments.project(workspace: workspace, requests: requests)
        #expect(first.files["collections/main/old/one.json"] != nil)

        guard case .folder(var folder) = workspace.collections[0].items[0] else { Issue.record("no folder"); return }
        folder.name = "New Name"
        workspace.collections[0].items = [.folder(folder)]
        let second = try WorkspaceDocuments.project(workspace: workspace, requests: requests, previous: first.records)
        #expect(second.files["collections/main/new-name/folder.json"] != nil)
        #expect(second.files["collections/main/new-name/one.json"] != nil)
        #expect(second.files["collections/main/old/one.json"] == nil)
        _ = requests
    }

    // MARK: - Order

    @Test func ordersAreIndicesForNewSiblings() {
        #expect(Layout.orders(previous: [nil, nil, nil]) == [0, 1, 2])
        #expect(Layout.orders(previous: []) == [])
    }

    @Test func ordersKeepAnIncreasingRun() {
        // Hand-edited orders that still increase are kept as they are.
        #expect(Layout.orders(previous: [10, 20, 30]) == [10, 20, 30])
    }

    @Test func movingOneSiblingRewritesOnlyItsOrder() {
        // [0, 1, 2, 3] with the last moved to the front.
        #expect(Layout.orders(previous: [3, 0, 1, 2]) == [-1, 0, 1, 2])
        // Moved to the end.
        #expect(Layout.orders(previous: [1, 2, 3, 0]) == [1, 2, 3, 4])
    }

    @Test func newSiblingsFillGaps() {
        #expect(Layout.orders(previous: [0, nil, 5]) == [0, 1, 5])
        #expect(Layout.orders(previous: [nil, 4]) == [3, 4])
        #expect(Layout.orders(previous: [2, nil, nil]) == [2, 3, 4])
    }

    @Test func ordersFallBackToRenumberingWithoutRoom() {
        // Moving 0 between 2 and 3 leaves no integer between them.
        #expect(Layout.orders(previous: [1, 2, 0, 3]) == [0, 1, 2, 3])
    }

    @Test func duplicateOrdersAreRenumbered() {
        let orders = Layout.orders(previous: [1, 1, 1])
        #expect(orders == orders.sorted())
        #expect(Set(orders).count == 3)
    }

    @Test func documentLocations() {
        #expect(Layout.isDocumentLocation("relay-workspace.json"))
        #expect(Layout.isDocumentLocation("environments/staging.json"))
        #expect(Layout.isDocumentLocation("collections/a/b.json"))
        #expect(!Layout.isDocumentLocation("README.json"))
        #expect(!Layout.isDocumentLocation("package.json"))
    }
}
