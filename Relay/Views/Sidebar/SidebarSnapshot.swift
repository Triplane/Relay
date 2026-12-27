import Foundation

/// The sidebar's top-level sections.
nonisolated enum SidebarSection: String, Hashable, Sendable, CaseIterable {
    case workspace, drafts, history
}

/// Identifies a sidebar row. Stable across rebuilds, so the outline view keeps the same item object
/// (and its expansion and selection) for the same row.
nonisolated enum SidebarNodeKey: Hashable, Sendable {
    case section(SidebarSection)
    case collection(UUID)
    case folder(UUID)
    case request(UUID)
    case draft(UUID)
    case history(UUID)
    /// Stands in for an unavailable workspace's collections, explaining why it can't be shown.
    case placeholder(SidebarSection)
    /// Ends the workspace and Drafts sections: New Collection and New Draft.
    case addRow(SidebarSection)
    /// Ends a section that's showing only its first rows; clicking it shows the rest.
    case showMore(SidebarSection)

    var id: UUID? {
        switch self {
        case .collection(let id), .folder(let id), .request(let id), .draft(let id), .history(let id): id
        case .section, .placeholder, .addRow, .showMore: nil
        }
    }

    var isExpandable: Bool {
        switch self {
        case .section, .collection, .folder: true
        default: false
        }
    }

    /// Rows that open something in the editor.
    var isSelectable: Bool {
        switch self {
        case .request, .draft, .history: true
        default: false
        }
    }

    /// The key `expandedSidebarSections` / `expandedSidebarNodes` tracks this row's expansion by.
    var expansionKey: SidebarExpansionKey? {
        switch self {
        case .section(let section): .section(section.rawValue)
        case .collection(let id), .folder(let id): .node(id)
        default: nil
        }
    }
}

nonisolated enum SidebarExpansionKey: Hashable, Sendable {
    case section(String)
    case node(UUID)
}

/// One row's content and its children, as plain values so a rebuild can be compared to the last.
nonisolated struct SidebarNodeValue: Equatable, Sendable {
    var key: SidebarNodeKey
    var title: String
    /// The request's method or protocol badge; nil for rows that aren't requests.
    var badge: RequestBadge?
    var colorName: String?
    var iconName: String?
    /// The request has an open connection.
    var isConnected = false
    /// A collection's Update badge, for a spec URL with a newer spec (`AppState.specUpdateBadge`).
    var specUpdate: SpecUpdateBadge = .hidden
    var children: [SidebarNodeValue] = []

    /// Everything but the children, to tell content changes from structural ones.
    func hasSameContent(as other: SidebarNodeValue) -> Bool {
        key == other.key && title == other.title && badge == other.badge
            && colorName == other.colorName && iconName == other.iconName && isConnected == other.isConnected
            && specUpdate == other.specUpdate
    }
}

nonisolated struct SidebarSnapshot: Equatable, Sendable {
    var workspaceId: UUID?
    var sections: [SidebarNodeValue]
    var isFiltering: Bool

    /// The value for a key anywhere in the snapshot, with its parent's key (nil for sections).
    func find(_ key: SidebarNodeKey) -> (value: SidebarNodeValue, parent: SidebarNodeKey?)? {
        func search(_ nodes: [SidebarNodeValue], parent: SidebarNodeKey?) -> (SidebarNodeValue, SidebarNodeKey?)? {
            for node in nodes {
                if node.key == key { return (node, parent) }
                if let found = search(node.children, parent: node.key) { return found }
            }
            return nil
        }
        return search(sections, parent: nil)
    }
}

/// Builds the sidebar's rows from app state, applying the filter field.
enum SidebarSnapshotBuilder {
    /// History rows shown until the window's "Show More" row is clicked.
    static let historyLimit = 20

    static func build(
        workspace: Workspace?,
        requests: [UUID: HTTPRequestModel],
        draftIds: [UUID],
        history: [HistoryEntry],
        showsAllHistory: Bool = false,
        filter: String,
        connectedIds: Set<UUID> = [],
        specBadges: [UUID: SpecUpdateBadge] = [:],
        workspaceUnavailable: Bool = false
    ) -> SidebarSnapshot {
        let isFiltering = !filter.isEmpty
        var sections: [SidebarNodeValue] = []

        if let workspace {
            var collections = workspace.collections.compactMap {
                collectionNode($0, requests: requests, filter: filter, connectedIds: connectedIds, specUpdate: specBadges[$0.id] ?? .hidden)
            }
            if workspaceUnavailable {
                // Explains why instead of offering to create a collection.
                collections = [SidebarNodeValue(key: .placeholder(.workspace), title: "unavailable")]
            } else {
                collections.append(SidebarNodeValue(key: .addRow(.workspace), title: "New Collection"))
            }
            sections.append(SidebarNodeValue(key: .section(.workspace), title: workspace.name, children: collections))
        }

        var drafts: [SidebarNodeValue] = draftIds.compactMap { id in
            guard let draft = requests[id], fuzzyMatch(draft.sidebarTitle(isDraft: true), filter: filter) else { return nil }
            return SidebarNodeValue(key: .draft(id), title: draft.sidebarTitle(isDraft: true), badge: RequestBadge(draft), isConnected: connectedIds.contains(id))
        }
        drafts.append(SidebarNodeValue(key: .addRow(.drafts), title: "New Draft"))
        sections.append(SidebarNodeValue(key: .section(.drafts), title: "Drafts", children: drafts))

        if !history.isEmpty {
            let matches = history.filter { fuzzyMatch($0.request.url, filter: filter) }
            let isLimited = !showsAllHistory && matches.count > historyLimit
            var entries = (isLimited ? Array(matches.prefix(historyLimit)) : matches)
                .map { SidebarNodeValue(key: .history($0.id), title: $0.request.url, badge: RequestBadge($0.request)) }
            if isLimited {
                entries.append(SidebarNodeValue(key: .showMore(.history), title: "Show More"))
            }
            sections.append(SidebarNodeValue(key: .section(.history), title: "History", children: entries))
        }

        return SidebarSnapshot(workspaceId: workspace?.id, sections: sections, isFiltering: isFiltering)
    }

    /// A collection's row, or nil if the filter hides it. A collection whose name matches keeps
    /// everything in it.
    private static func collectionNode(_ collection: Collection, requests: [UUID: HTTPRequestModel], filter: String, connectedIds: Set<UUID>, specUpdate: SpecUpdateBadge) -> SidebarNodeValue? {
        let matchesName = fuzzyMatch(collection.name, filter: filter)
        let children = itemNodes(collection.items, requests: requests, filter: matchesName ? "" : filter, colorName: collection.colorName, connectedIds: connectedIds)
        guard matchesName || !children.isEmpty else { return nil }
        return SidebarNodeValue(
            key: .collection(collection.id),
            title: collection.name,
            colorName: collection.colorName,
            iconName: collection.iconName,
            specUpdate: specUpdate,
            children: children
        )
    }

    /// Rows for a list of collection items. A folder whose name matches keeps everything in it; a
    /// folder with matching descendants keeps just those. Requests without a model are skipped.
    /// Folders take their collection's colour.
    private static func itemNodes(_ items: [CollectionItem], requests: [UUID: HTTPRequestModel], filter: String, colorName: String?, connectedIds: Set<UUID>) -> [SidebarNodeValue] {
        items.compactMap { item in
            switch item {
            case .request(let id):
                guard let request = requests[id], fuzzyMatch(request.sidebarTitle(isDraft: false), filter: filter) else { return nil }
                return SidebarNodeValue(key: .request(id), title: request.sidebarTitle(isDraft: false), badge: RequestBadge(request), isConnected: connectedIds.contains(id))
            case .folder(let folder):
                let matchesName = fuzzyMatch(folder.name, filter: filter)
                let childNodes = itemNodes(folder.children, requests: requests, filter: matchesName ? "" : filter, colorName: colorName, connectedIds: connectedIds)
                guard matchesName || !childNodes.isEmpty else { return nil }
                return SidebarNodeValue(key: .folder(folder.id), title: folder.name, colorName: colorName, children: childNodes)
            }
        }
    }
}

/// The last snapshot and what it was built from. `SidebarView.body` runs for any change to
/// `AppState.requests`, typing in the URL bar included, but most of those change no row: a named
/// request's URL, headers or body aren't shown. Requests count here only as each row's title and
/// badge, so such a change compares equal and the last snapshot is returned without rebuilding or
/// re-filtering the tree.
final class SidebarSnapshotCache {
    struct Row: Equatable {
        var title: String
        var badge: RequestBadge
    }

    /// Everything a snapshot is built from, with requests reduced to what their rows show.
    struct Inputs: Equatable {
        var workspace: Workspace?
        var rows: [UUID: Row]
        var draftIds: [UUID]
        /// History entries don't change once recorded, so their ids stand for them.
        var historyIds: [UUID]
        var showsAllHistory: Bool
        var filter: String
        var connectedIds: Set<UUID>
        var specBadges: [UUID: SpecUpdateBadge]
        var workspaceUnavailable: Bool
    }

    private var inputs: Inputs?
    private var snapshot: SidebarSnapshot?
    /// How many times a snapshot was actually built, for tests.
    private(set) var buildCount = 0

    func snapshot(
        workspace: Workspace?,
        requests: [UUID: HTTPRequestModel],
        draftIds: [UUID],
        history: [HistoryEntry],
        showsAllHistory: Bool,
        filter: String,
        connectedIds: Set<UUID>,
        specBadges: [UUID: SpecUpdateBadge] = [:],
        workspaceUnavailable: Bool
    ) -> SidebarSnapshot {
        var rows: [UUID: Row] = [:]
        let draftSet = Set(draftIds)
        for id in (workspace?.collections.flatMap { $0.items.requestIds() } ?? []) + draftIds {
            guard let request = requests[id] else { continue }
            rows[id] = Row(title: request.sidebarTitle(isDraft: draftSet.contains(id)), badge: RequestBadge(request))
        }
        let inputs = Inputs(
            workspace: workspace,
            rows: rows,
            draftIds: draftIds,
            historyIds: history.map(\.id),
            showsAllHistory: showsAllHistory,
            filter: filter,
            connectedIds: connectedIds,
            specBadges: specBadges,
            workspaceUnavailable: workspaceUnavailable
        )
        if inputs == self.inputs, let snapshot { return snapshot }
        let built = SidebarSnapshotBuilder.build(
            workspace: workspace,
            requests: requests,
            draftIds: draftIds,
            history: history,
            showsAllHistory: showsAllHistory,
            filter: filter,
            connectedIds: connectedIds,
            specBadges: specBadges,
            workspaceUnavailable: workspaceUnavailable
        )
        self.inputs = inputs
        snapshot = built
        buildCount += 1
        return built
    }
}

/// Returns true if all characters in `filter` appear in `text` in order (case-insensitive).
func fuzzyMatch(_ text: String, filter: String) -> Bool {
    guard !filter.isEmpty else { return true }
    let text = text.lowercased()
    let filter = filter.lowercased()
    var textIndex = text.startIndex
    var filterIndex = filter.startIndex

    while textIndex < text.endIndex && filterIndex < filter.endIndex {
        if text[textIndex] == filter[filterIndex] {
            filterIndex = filter.index(after: filterIndex)
        }
        textIndex = text.index(after: textIndex)
    }
    return filterIndex == filter.endIndex
}
