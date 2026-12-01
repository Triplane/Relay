import AppKit
import Observation

/// Asks the single Help window to show a page. Transient, like `WorkspaceManagerNavigation`.
@Observable
final class HelpNavigation {
    private(set) var destination: String?

    func show(page id: String) {
        destination = id
    }

    func consume(_ id: String) {
        guard destination == id else { return }
        destination = nil
    }
}

/// Lists help pages in the search field AppKit adds to the Help menu. AppKit calls this off the main
/// thread and passes back the items it was given, here page ids.
final class HelpMenuSearchHandler: NSObject, NSUserInterfaceItemSearching {
    private let open: @MainActor (String) -> Void

    init(open: @escaping @MainActor (String) -> Void) {
        self.open = open
    }

    nonisolated func searchForItems(
        withSearch searchString: String,
        resultLimit: Int,
        matchedItemHandler handleMatchedItems: @escaping ([Any]) -> Void
    ) {
        let pages = HelpLibrary.bundled.map { HelpSearch.results(for: searchString, in: $0, limit: resultLimit) } ?? []
        handleMatchedItems(pages.map(\.id))
    }

    nonisolated func localizedTitles(forItem item: Any) -> [String] {
        guard let id = item as? String, let page = HelpLibrary.bundled?.page(id: id) else { return [] }
        return [page.title]
    }

    nonisolated func performAction(forItem item: Any) {
        guard let id = item as? String else { return }
        Task { @MainActor in
            open(id)
        }
    }
}
