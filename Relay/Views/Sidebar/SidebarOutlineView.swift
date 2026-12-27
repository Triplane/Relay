import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Sidebar actions that need SwiftUI state the outline view doesn't own.
struct SidebarActions {
    var openInNewWindow: (NewWindowRequest) -> Void
    var editCollectionAppearance: (Collection) -> Void
    /// Opens Collection Settings on a collection or folder, at a tab.
    var editItemSettings: (CollectionSettingsTarget, ItemSettingsTab) -> Void
    /// The context menu of a section header (the workspace, Drafts or History).
    var sectionMenuItems: (SidebarSection) -> [OverflowMenuItem]
}

/// The sidebar's collections, drafts and history as an `NSOutlineView`, for native drag and drop
/// between any level of the tree.
///
/// SwiftUI drives it: `SidebarView` builds a `SidebarSnapshot` from app state (so it observes the
/// same things the old `List` did) and every update hands the latest snapshot, selection and
/// expansion to the coordinator, which reconciles the outline view with them.
struct SidebarOutlineView: NSViewRepresentable {
    let snapshot: SidebarSnapshot
    let selectedKey: SidebarNodeKey?
    let expandedSections: Set<String>
    let expandedNodes: Set<UUID>
    /// While a header popover or menu is open, structural reloads wait so they don't tear it down.
    let isInteractionLocked: Bool
    let appState: AppState
    let windowState: WindowState
    let actions: SidebarActions
    let sectionHeader: (SidebarSection) -> AnyView
    /// Stands in for the collections of a workspace that can't be read.
    let unavailableWorkspacePlaceholder: () -> AnyView
    /// The last row of the workspace and Drafts sections.
    let addRow: (SidebarSection) -> AnyView
    /// The bottom bar's top edge in window coordinates. Rows scroll under it and the toolbar.
    var bottomBarTopEdge: CGFloat = 0
    /// Kept in place while hidden, so the list comes back as it was left.
    var isHidden = false
    /// Called when rows start or stop passing under the toolbar.
    var onScrolledUnderToolbarChange: (Bool) -> Void = { _ in }
    /// For its `accentOverride`, which the selection is drawn in.
    @Environment(\.theme) var theme

    func makeCoordinator() -> SidebarOutlineCoordinator {
        SidebarOutlineCoordinator()
    }

    func makeNSView(context: Context) -> SidebarScrollView {
        let outlineView = SidebarNSOutlineView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarColumn"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.floatsGroupRows = false
        // Rows follow System Settings › Appearance › Sidebar icon size; `rowHeight` reports the
        // height for the current choice.
        outlineView.rowSizeStyle = .default
        outlineView.autosaveExpandedItems = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.backgroundColor = .clear
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.autoresizesOutlineColumn = false
        outlineView.registerForDraggedTypes([SidebarDragPayload.pasteboardType, .fileURL])
        outlineView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        outlineView.setAccessibilityIdentifier("sidebar.outline")

        let scrollView = SidebarScrollView()
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.bottomBarTopEdge = bottomBarTopEdge
        scrollView.isListHidden = isHidden
        scrollView.onScrolledUnderToolbarChange = onScrolledUnderToolbarChange

        context.coordinator.attach(outlineView)
        return scrollView
    }

    func updateNSView(_ scrollView: SidebarScrollView, context: Context) {
        scrollView.bottomBarTopEdge = bottomBarTopEdge
        if scrollView.isListHidden != isHidden {
            // So Delete can't reach a row that isn't showing. Left to itself, hiding would pass
            // focus to the next key view, a text field elsewhere in the window, for typing to
            // land in.
            if isHidden, let window = scrollView.window,
               let responder = window.firstResponder as? NSView, responder.isDescendant(of: scrollView) {
                window.makeFirstResponder(nil)
            }
            scrollView.isListHidden = isHidden
        }
        scrollView.onScrolledUnderToolbarChange = onScrolledUnderToolbarChange
        context.coordinator.update(from: self)
    }
}

/// Extends under the toolbar, the bar below it and the bottom bar, insetting its content so the first and last
/// rows rest clear of them while scrolled rows pass beneath (and pick up the edge effect). The top inset
/// follows the column's top accessories directly, in the layout pass that places them, so the rows never
/// lag a frame behind the bar.
final class SidebarScrollView: NSScrollView {
    var bottomBarTopEdge: CGFloat = 0 {
        didSet { if bottomBarTopEdge != oldValue { updateContentInsets() } }
    }
    var onScrolledUnderToolbarChange: (Bool) -> Void = { _ in }
    /// Hides the list and leaves this view showing, because hiding a sidebar's scroll view makes the
    /// toolbar's glass buttons flash. Hidden, it takes no clicks or scrolling, and the list keeps
    /// its scroll position.
    var isListHidden = false {
        didSet {
            documentView?.isHidden = isListHidden
            hasVerticalScroller = !isListHidden
        }
    }

    private var contentLayoutObservation: NSKeyValueObservation?
    private var accessoryLayoutObserver: NSObjectProtocol?
    private var boundsObserver: NSObjectProtocol?
    private var isScrolledUnderToolbar = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // AppKit only accounts for the titlebar; the bars are split view item accessories.
        automaticallyAdjustsContentInsets = false
        contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateScrolledUnderToolbar() }
        }
    }

    isolated deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
        if let accessoryLayoutObserver {
            NotificationCenter.default.removeObserver(accessoryLayoutObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isListHidden ? nil : super.hitTest(point)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The toolbar's height changes in full screen, without this view's frame changing.
        contentLayoutObservation = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateContentInsets() }
        }
        if let accessoryLayoutObserver {
            NotificationCenter.default.removeObserver(accessoryLayoutObserver)
            self.accessoryLayoutObserver = nil
        }
        if let window {
            // Synchronous (no queue), so the inset changes in the layout pass that moved the bar.
            accessoryLayoutObserver = NotificationCenter.default.addObserver(
                forName: AccessoryContainerView.didLayoutNotification, object: window, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateContentInsets() }
            }
        }
        updateContentInsets()
    }

    override func layout() {
        super.layout()
        updateContentInsets()
    }

    private func updateContentInsets() {
        guard let window else { return }
        let frameInWindow = convert(bounds, to: nil)
        // Measured from the bar rather than `contentLayoutRect`, which the window tab bar shortens
        // although it sits over the other columns, not the sidebar. Without a bar, the toolbar.
        let top = topAccessoriesMinY().map { max(0, frameInWindow.maxY - $0) }
            ?? max(0, frameInWindow.maxY - window.contentLayoutRect.maxY)
        let bottom = max(0, bottomBarTopEdge - frameInWindow.minY)
        let insets = NSEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)

        let previous = contentInsets
        guard !NSEdgeInsetsEqual(previous, insets) else { return }
        let wasAtTop = contentView.bounds.origin.y <= -previous.top
        // The scroller already stays within the content insets.
        contentInsets = insets
        // The insets arrive after the first layout; keep the first row clear of the toolbar.
        if wasAtTop {
            contentView.scroll(to: NSPoint(x: contentView.bounds.origin.x, y: -insets.top))
            reflectScrolledClipView(contentView)
        }
        updateScrolledUnderToolbar()
    }

    /// The bottom edge, in window coordinates, of the lowest top accessory showing in this column.
    private func topAccessoriesMinY() -> CGFloat? {
        guard let item = AppKitIntrospection.enclosingSplitViewItem(of: self) else { return nil }
        return item.topAlignedAccessoryViewControllers
            // An accessory not laid out yet has an empty frame.
            .filter { !$0.isHidden && $0.view.window === window && $0.view.frame.height > 0 }
            .map { $0.view.convert($0.view.bounds, to: nil).minY }
            .min()
    }

    private func updateScrolledUnderToolbar() {
        // Rubber-banding past the top counts as at the top.
        let isScrolled = contentView.bounds.origin.y > -contentInsets.top + 0.5
        guard isScrolled != isScrolledUnderToolbar else { return }
        isScrolledUnderToolbar = isScrolled
        // Layout isn't a safe time to change SwiftUI state.
        DispatchQueue.main.async { [onScrolledUnderToolbarChange] in onScrolledUnderToolbarChange(isScrolled) }
    }
}

/// Adds the sidebar's keyboard handling: Return renames and Delete deletes the selected row.
final class SidebarNSOutlineView: NSOutlineView {
    var onReturn: (() -> Bool)?
    var onDelete: (() -> Bool)?
    /// Work held back until the outline view has finished laying out its rows.
    let pendingIntents = PendingIntents()

    override func layout() {
        super.layout()
        pendingIntents.fulfill(in: self)
    }

    /// The global default behind System Settings › Appearance › Sidebar icon size.
    private nonisolated static let sidebarSizeDefaultsKey = "NSTableViewDefaultSizeMode"
    private var isObservingSidebarSize = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingIntents.viewDidMoveToWindow(self)
        if window != nil, !isObservingSidebarSize {
            UserDefaults.standard.addObserver(self, forKeyPath: Self.sidebarSizeDefaultsKey, options: [], context: nil)
            isObservingSidebarSize = true
        }
    }

    isolated deinit {
        if isObservingSidebarSize {
            UserDefaults.standard.removeObserver(self, forKeyPath: Self.sidebarSizeDefaultsKey)
        }
    }

    // KVO can call from any thread, so this hops to the main queue itself.
    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard keyPath == Self.sidebarSizeDefaultsKey else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        // Row heights come from the delegate, so the table won't re-measure on its own when the
        // sidebar size changes while the app is running.
        DispatchQueue.main.async { [weak self] in
            self?.remeasureRows()
        }
    }

    private func remeasureRows() {
        rowSizeStyle = .default
        noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<numberOfRows))
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if onReturn?() == true { return }
        case kVK_Delete, kVK_ForwardDelete:
            if onDelete?() == true { return }
        default:
            break
        }
        super.keyDown(with: event)
    }

    /// Edit ▸ Delete.
    @objc func delete(_ sender: Any?) {
        _ = onDelete?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(delete(_:)) {
            return selectedRow >= 0
        }
        return super.validateUserInterfaceItem(item)
    }
}

final class SidebarOutlineCoordinator: NSObject {
    private weak var outlineView: SidebarNSOutlineView?
    private var config: SidebarOutlineView?

    private var roots: [SidebarNode] = []
    private var nodes: [SidebarNodeKey: SidebarNode] = [:]
    private var appliedSnapshot: SidebarSnapshot?
    private var lastSelectedKey: SidebarNodeKey?

    /// Set while the coordinator changes the outline view, so the delegate callbacks that causes
    /// aren't mistaken for user actions.
    private var isApplyingUpdate = false
    private var isCollapsing = false

    private var renamingKey: SidebarNodeKey?
    private weak var renamingCell: SidebarCellView?
    /// A row to start renaming once it appears, e.g. a folder that was just created.
    private var pendingRenameKey: SidebarNodeKey?

    private let menuController = OverflowMenuController()
    private lazy var placeholderSizingView = NSHostingView(rootView: AnyView(EmptyView()))

    private var appState: AppState? { config?.appState }
    private var windowState: WindowState? { config?.windowState }
    /// The theme's accent override, which the rows draw their selection in.
    private var accentOverride: NSColor?
    /// The theme the cells were last given.
    private var appliedTheme: Theme?

    func attach(_ outlineView: SidebarNSOutlineView) {
        self.outlineView = outlineView
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClicked(_:))
        outlineView.onReturn = { [weak self] in self?.renameSelectedRow() ?? false }
        outlineView.onDelete = { [weak self] in self?.deleteSelectedRow() ?? false }
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
    }

    // MARK: - Updates

    func update(from config: SidebarOutlineView) {
        self.config = config
        guard let outlineView else { return }

        // Cells made before the theme changed keep whatever they were configured with until told
        // otherwise; the snapshot doesn't change with the theme, so they aren't remade.
        if config.theme != appliedTheme {
            appliedTheme = config.theme
            accentOverride = config.theme.accentOverride
            let theme = config.theme
            outlineView.enumerateAvailableRowViews { rowView, _ in
                (rowView as? SidebarRowView)?.accentOverride = theme.accentOverride
                if let state = (rowView.view(atColumn: 0) as? SidebarCellView)?.state {
                    state.emphasizedForeground = theme.accentForeground
                    state.theme = theme
                }
            }
        }

        if config.snapshot != appliedSnapshot {
            if config.isInteractionLocked || renamingKey != nil {
                // Keep rows (and any popover or text field anchored in them) in place, but let
                // titles and badges follow edits.
                updateContentOnly(config.snapshot)
            } else {
                apply(config.snapshot, to: outlineView)
            }
        }
        applyExpansion()
        applySelection()
        beginPendingRename()
    }

    private func apply(_ snapshot: SidebarSnapshot, to outlineView: NSOutlineView) {
        let previous = appliedSnapshot
        var changedParents: [SidebarNode] = []
        var seen = Set<SidebarNodeKey>()

        func build(_ value: SidebarNodeValue, parent: SidebarNode?) -> SidebarNode {
            var content = value
            content.children = []
            let node: SidebarNode
            if let existing = nodes[value.key] {
                node = existing
                if node.content != content {
                    node.content = content
                    // A placeholder's view (and height) depends on its content.
                    if case .placeholder = value.key, let parent { changedParents.append(parent) }
                }
            } else {
                node = SidebarNode(value: content)
                nodes[value.key] = node
            }
            seen.insert(value.key)
            node.parent = parent
            let oldChildKeys = node.children.map(\.key)
            node.children = value.children.map { build($0, parent: node) }
            if oldChildKeys != node.children.map(\.key) {
                changedParents.append(node)
            }
            return node
        }

        let oldRootKeys = roots.map(\.key)
        roots = snapshot.sections.map { build($0, parent: nil) }
        nodes = nodes.filter { seen.contains($0.key) }
        appliedSnapshot = snapshot

        isApplyingUpdate = true
        defer { isApplyingUpdate = false }
        if previous == nil || previous?.workspaceId != snapshot.workspaceId || oldRootKeys != roots.map(\.key) {
            outlineView.reloadData()
        } else {
            let changed = Set(changedParents.map(ObjectIdentifier.init))
            for node in changedParents where !hasAncestor(of: node, in: changed) {
                outlineView.reloadItem(node, reloadChildren: true)
            }
        }
    }

    private func hasAncestor(of node: SidebarNode, in set: Set<ObjectIdentifier>) -> Bool {
        var current = node.parent
        while let ancestor = current {
            if set.contains(ObjectIdentifier(ancestor)) { return true }
            current = ancestor.parent
        }
        return false
    }

    /// Updates titles and badges of rows that already exist, without changing the tree.
    private func updateContentOnly(_ snapshot: SidebarSnapshot) {
        func visit(_ values: [SidebarNodeValue]) {
            for value in values {
                if let node = nodes[value.key] {
                    var content = value
                    content.children = []
                    if node.content != content { node.content = content }
                }
                visit(value.children)
            }
        }
        visit(snapshot.sections)
    }

    private func isExpanded(_ key: SidebarNodeKey) -> Bool {
        guard let config else { return false }
        switch key.expansionKey {
        case .section(let name): return config.expandedSections.contains(name)
        case .node(let id): return config.snapshot.isFiltering || config.expandedNodes.contains(id)
        case nil: return false
        }
    }

    private func applyExpansion() {
        guard let outlineView else { return }
        isApplyingUpdate = true
        defer { isApplyingUpdate = false }

        func walk(_ nodes: [SidebarNode]) {
            for node in nodes where node.key.isExpandable {
                if isExpanded(node.key) {
                    if !outlineView.isItemExpanded(node) { outlineView.expandItem(node) }
                    walk(node.children)
                } else if outlineView.isItemExpanded(node) {
                    outlineView.collapseItem(node)
                }
            }
        }
        walk(roots)
    }

    private func applySelection() {
        guard let outlineView, let config else { return }
        let key = config.selectedKey
        defer { lastSelectedKey = key }

        isApplyingUpdate = true
        defer { isApplyingUpdate = false }

        guard let key, let node = nodes[key] else {
            if outlineView.selectedRow >= 0 { outlineView.deselectAll(nil) }
            return
        }

        var row = outlineView.row(forItem: node)
        if row < 0, key != lastSelectedKey {
            // Newly selected elsewhere (e.g. a new request, or "Open in New Window"): reveal it.
            reveal(node)
            row = outlineView.row(forItem: node)
        }
        guard row >= 0 else { return }
        if outlineView.selectedRow != row {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        if key != lastSelectedKey {
            outlineView.scrollRowToVisible(row)
        }
    }

    /// Expands every ancestor of a node, recording the expansion in app state.
    private func reveal(_ node: SidebarNode) {
        var ancestors: [SidebarNode] = []
        var current = node.parent
        while let ancestor = current {
            ancestors.insert(ancestor, at: 0)
            current = ancestor.parent
        }
        for ancestor in ancestors {
            setExpanded(ancestor.key, true)
            outlineView?.expandItem(ancestor)
        }
    }

    private func setExpanded(_ key: SidebarNodeKey, _ expanded: Bool) {
        guard let windowState else { return }
        switch key.expansionKey {
        case .section(let name):
            if expanded { windowState.expandedSidebarSections.insert(name) } else { windowState.expandedSidebarSections.remove(name) }
        case .node(let id):
            // Filtering shows every folder open without changing what's remembered.
            guard config?.snapshot.isFiltering != true else { return }
            if windowState.isSidebarNodeExpanded(id) != expanded { windowState.setSidebarNodeExpanded(id, expanded: expanded) }
        case nil:
            break
        }
    }

    // MARK: - Actions

    @objc private func doubleClicked(_ sender: Any?) {
        guard let outlineView, let node = outlineView.item(atRow: outlineView.clickedRow) as? SidebarNode,
              node.key.isExpandable, !node.key.isSection else { return }
        if outlineView.isItemExpanded(node) {
            outlineView.collapseItem(node)
        } else {
            outlineView.expandItem(node)
        }
    }

    private var selectedNode: SidebarNode? {
        guard let outlineView, outlineView.selectedRow >= 0 else { return nil }
        return outlineView.item(atRow: outlineView.selectedRow) as? SidebarNode
    }

    private func renameSelectedRow() -> Bool {
        guard renamingKey == nil, let node = selectedNode, canRename(node.key) else { return false }
        beginRename(node.key)
        return true
    }

    private func deleteSelectedRow() -> Bool {
        guard renamingKey == nil, let node = selectedNode else { return false }
        delete(node.key)
        return true
    }

    private func delete(_ key: SidebarNodeKey) {
        guard let appState, let windowState else { return }
        let undo = windowState.undoRegistrar
        switch key {
        case .collection(let id):
            guard let workspaceId = windowState.workspaceId else { return }
            appState.deleteCollection(id, in: workspaceId, undoWith: undo)
        case .folder(let id):
            appState.deleteFolder(id, undoWith: undo)
        case .request(let id):
            if windowState.currentRequestId == id { windowState.currentRequestId = nil }
            appState.deleteRequest(id, undoWith: undo)
        case .draft(let id):
            if windowState.currentRequestId == id { windowState.currentRequestId = nil }
            appState.deleteDraft(id, undoWith: undo)
        case .history(let id):
            if windowState.viewingHistoryEntryId == id {
                windowState.viewingHistoryEntryId = nil
                windowState.currentRequestId = nil
            }
            appState.deleteHistoryEntry(id, undoWith: undo)
        case .section, .placeholder, .addRow, .showMore:
            return
        }
        windowState.clearSelectionIfMissing()
    }

    /// Creates a folder or request inside a collection or folder and shows it.
    private func create(_ kind: CreatedItemKind, in parent: ItemParent) {
        guard let appState, let windowState else { return }
        let parentId: UUID = switch parent {
        case .collection(let id), .folder(let id): id
        }
        switch kind {
        case .folder:
            guard let folderId = appState.createFolder(in: parent, undoWith: windowState.undoRegistrar) else { return }
            windowState.setSidebarNodeExpanded(parentId, expanded: true)
            pendingRenameKey = .folder(folderId)
        case .request, .webSocket:
            let requestKind: HTTPRequestModel.Kind = kind == .webSocket ? .webSocket : .http
            guard let requestId = appState.createRequest(in: parent, kind: requestKind, undoWith: windowState.undoRegistrar) else { return }
            windowState.setSidebarNodeExpanded(parentId, expanded: true)
            windowState.selectRequest(requestId)
            if requestKind == .webSocket { windowState.selectedRequestTab = .body }
        }
    }

    private enum CreatedItemKind { case folder, request, webSocket }

    private func move(_ id: UUID, to destination: ItemDestination) {
        guard let appState, let windowState else { return }
        appState.moveItem(id, to: destination, undoWith: windowState.undoRegistrar)
        revealDestination(destination)
    }

    private func revealDestination(_ destination: ItemDestination) {
        guard let windowState else { return }
        switch destination {
        case .collection(let id, _), .folder(let id, _):
            windowState.setSidebarNodeExpanded(id, expanded: true)
            if case .folder(let id, _) = destination, let node = nodes[.folder(id)] {
                // Ancestors of a folder that was collapsed need opening too.
                var current = node.parent
                while let ancestor = current, let ancestorId = ancestor.key.id {
                    windowState.setSidebarNodeExpanded(ancestorId, expanded: true)
                    current = ancestor.parent
                }
            }
        case .drafts:
            windowState.expandedSidebarSections.insert(SidebarSection.drafts.rawValue)
        }
    }

    // MARK: - Renaming

    private func canRename(_ key: SidebarNodeKey) -> Bool {
        switch key {
        case .collection, .folder, .request, .draft: true
        default: false
        }
    }

    private func currentName(of key: SidebarNodeKey) -> String? {
        guard let appState else { return nil }
        switch key {
        case .collection(let id):
            return windowState?.workspace?.collections.first { $0.id == id }?.name
        case .folder(let id):
            return appState.collectionItem(withId: id)?.name
        case .request(let id), .draft(let id):
            return appState.requests[id]?.name
        default:
            return nil
        }
    }

    private func isDraftKey(_ key: SidebarNodeKey) -> Bool {
        if case .draft = key { return true }
        return false
    }

    /// Starts renaming a row: now if its cell is laid out, once it is if the cell is new, or once
    /// the row appears if it isn't in the outline view yet.
    private func beginRename(_ key: SidebarNodeKey) {
        guard let outlineView, currentName(of: key) != nil else { return }
        if isWorkspaceReadOnly, isInWorkspaceTree(key) { return }
        pendingRenameKey = key
        guard let node = nodes[key], case let row = outlineView.row(forItem: node), row >= 0,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView else {
            return
        }
        outlineView.scrollRowToVisible(row)
        // The field lies over the title, which is placed when the cell's content is laid out.
        cell.whenContentLaidOut(.beginRename) { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.startRename(key, in: cell)
        }
    }

    private func startRename(_ key: SidebarNodeKey, in cell: SidebarCellView) {
        guard pendingRenameKey == key, renamingKey == nil, let outlineView, let node = nodes[key],
              let name = currentName(of: key), case let row = outlineView.row(forItem: node), row >= 0,
              outlineView.row(for: cell) == row else { return }
        pendingRenameKey = nil
        renamingKey = key
        renamingCell = cell
        // An unnamed request shows a fallback title (its URL or "Untitled"); keep it visible as a hint.
        let placeholder = name.isEmpty ? node.content.title : nil
        cell.beginEditing(name, placeholder: placeholder, delegate: self)
    }

    /// Starts a rename that was waiting for its row, such as a folder that was just created.
    private func beginPendingRename() {
        guard let key = pendingRenameKey, renamingKey == nil, let node = nodes[key],
              let outlineView, outlineView.row(forItem: node) >= 0 else { return }
        beginRename(key)
    }

    private func finishRename(commit: Bool, applyingDeferredUpdates: Bool = true) {
        guard let key = renamingKey, let cell = renamingCell else { return }
        let text = cell.renameField?.stringValue ?? ""
        renamingKey = nil
        renamingCell = nil
        cell.endEditing()
        outlineView?.window?.makeFirstResponder(outlineView)

        if commit { commitRename(key, to: text) }
        // Apply anything that was held back while the field was open.
        if applyingDeferredUpdates, let config { update(from: config) }
    }

    private func commitRename(_ key: SidebarNodeKey, to text: String) {
        guard let appState, let windowState, let oldName = currentName(of: key) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? oldName : trimmed
        guard name != oldName else { return }
        let undo = windowState.undoRegistrar

        switch key {
        case .collection(let id):
            guard let workspaceId = windowState.workspaceId else { return }
            appState.renameCollection(id, in: workspaceId, to: name, undoWith: undo)
        case .folder(let id):
            appState.renameFolder(id, to: name, undoWith: undo)
        case .request(let id), .draft(let id):
            guard var request = appState.requests[id] else { return }
            let oldRequest = request
            request.name = name
            request.updatedAt = Date()
            appState.updateRequest(request, oldValue: oldRequest, actionName: "Rename Request", undoWith: undo)
        default:
            break
        }
    }
}

// MARK: - Data Source

extension SidebarOutlineCoordinator: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return roots.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else { return roots[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.key.isExpandable ?? false
    }

    // MARK: Drag and Drop

    /// Whether the window's workspace is read-only (files it can't read), so its tree can't be
    /// changed from here. Drafts and history still can.
    private var isWorkspaceReadOnly: Bool {
        guard let appState, let windowState else { return false }
        return appState.isWorkspaceReadOnly(windowState.workspaceId)
    }

    private func isInWorkspaceTree(_ key: SidebarNodeKey) -> Bool {
        switch key {
        case .collection, .folder, .request: true
        default: false
        }
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard renamingKey == nil, config?.snapshot.isFiltering == false,
              let node = item as? SidebarNode, let dragItem = SidebarDragItem(key: node.key) else { return nil }
        if isWorkspaceReadOnly, isInWorkspaceTree(node.key) { return nil }
        return SidebarDragPayload(item: dragItem).pasteboardItem
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if let payload = SidebarDragPayload(pasteboard: info.draggingPasteboard) {
            // A read-only workspace's tree takes nothing; drafts can still be reordered.
            if isWorkspaceReadOnly, (item as? SidebarNode).map({ $0.key != .section(.drafts) && !isDraftKey($0.key) }) ?? true {
                return []
            }
            guard let resolution = resolveDrop(payload.item, item: item, index: index, info: info),
                  let target = nodes[resolution.targetKey] else { return [] }
            outlineView.setDropItem(target, dropChildIndex: resolution.targetIndex)
            if case .copy = resolution.operation { return .copy }
            return .move
        }

        if let urls = droppedFileURLs(info), let url = urls.first,
           ImportLoader.isSupportedFile(url) || WorkspaceFolderPanels.isWorkspaceFolder(url) || WorkspaceFolderPanels.isCollectionFolder(url),
           windowState?.isPresentingSheet == false {
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        }
        return []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if let payload = SidebarDragPayload(pasteboard: info.draggingPasteboard) {
            // Resolve again: the drop's target was retargeted to exactly what this resolves to,
            // and state may have changed in another window while dragging.
            guard let resolution = resolveDrop(payload.item, item: item, index: index, info: info),
                  let appState, let windowState else { return false }
            let undo = windowState.undoRegistrar
            switch resolution.operation {
            case .move(let id, let destination):
                guard appState.moveItem(id, to: destination, undoWith: undo) else { return false }
                revealDestination(destination)
            case .copy(let id, let destination):
                guard let copyId = appState.copyItem(id, to: destination, undoWith: undo) else { return false }
                revealDestination(destination)
                if appState.requests[copyId] != nil { windowState.selectRequest(copyId) }
            case .moveCollection(let id, let index):
                return appState.moveCollection(id, to: index, undoWith: undo)
            }
            return true
        }

        if let urls = droppedFileURLs(info) {
            return windowState?.handleDroppedFiles(urls) ?? false
        }
        return false
    }

    private func resolveDrop(_ dragItem: SidebarDragItem, item: Any?, index: Int, info: any NSDraggingInfo) -> SidebarDropResolution? {
        guard let config, let appState else { return nil }
        let mask = info.draggingSourceOperationMask
        return SidebarDropResolver.resolve(
            item: dragItem,
            proposedParent: (item as? SidebarNode)?.key,
            proposedIndex: index,
            wantsCopy: !mask.contains(.move) && mask.contains(.copy),
            snapshot: config.snapshot,
            collections: windowState?.workspace?.collections ?? [],
            draftIds: appState.draftIds
        )
    }

    private func droppedFileURLs(_ info: any NSDraggingInfo) -> [URL]? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.isEmpty == false ? urls : nil
    }
}

// MARK: - Delegate

extension SidebarOutlineCoordinator: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode, let config else { return nil }
        let cell = outlineView.makeView(withIdentifier: SidebarCellView.identifier, owner: self) as? SidebarCellView ?? SidebarCellView()
        if let renamingCell, cell === renamingCell {
            // The row being renamed scrolled away and its cell is being reused: keep the edit. The
            // updates held back while it was open wait until the outline view has finished
            // laying out its rows, rather than reloading rows while it's making them.
            finishRename(commit: true, applyingDeferredUpdates: false)
            if let outlineView = outlineView as? SidebarNSOutlineView {
                outlineView.pendingIntents.request(.reconcile, of: outlineView) { [weak self] in
                    guard let self, let config = self.config else { return }
                    self.update(from: config)
                }
            }
        }
        cell.dragImageContent = nil
        cell.state.emphasizedForeground = config.theme.accentForeground
        cell.state.theme = config.theme
        let content: AnyView
        switch node.key {
        case .section(let section):
            content = config.sectionHeader(section)
        case .placeholder:
            content = config.unavailableWorkspacePlaceholder()
        case .addRow(let section):
            content = config.addRow(section)
        case .showMore(let section):
            content = AnyView(SidebarShowMoreRow(title: node.content.title, section: section))
        default:
            let state = cell.state
            content = AnyView(SidebarItemRow(node: node, state: state))
            cell.dragImageContent = { AnyView(SidebarItemRow(node: node, state: SidebarCellState())) }
        }
        cell.configure(AnyView(SidebarCellContent(
            state: cell.state,
            content: AnyView(content.environment(config.appState).environment(config.windowState).environment(cell.state))
        )))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = SidebarRowView()
        rowView.accentOverride = accentOverride
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? SidebarNode, let config, node.key == .placeholder(.workspace) else {
            return outlineView.rowHeight
        }
        placeholderSizingView.rootView = config.unavailableWorkspacePlaceholder()
        let width = max(outlineView.bounds.width - outlineView.indentationPerLevel, 200)
        placeholderSizingView.frame.size = NSSize(width: width, height: 1000)
        return max(outlineView.rowHeight, placeholderSizingView.fittingSize.height)
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.key.isSection ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? SidebarNode)?.key.isSelectable ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard let node = item as? SidebarNode, node.key.isSelectable else { return nil }
        return node.content.title
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingUpdate, !isCollapsing, let outlineView, let windowState, let appState else { return }
        guard let node = selectedNode else {
            // A collapse hides the selected row without the user deselecting it.
            if let key = config?.selectedKey, let node = nodes[key], outlineView.row(forItem: node) < 0 { return }
            windowState.viewingHistoryEntryId = nil
            windowState.currentRequestId = nil
            return
        }
        switch node.key {
        case .request(let id), .draft(let id):
            windowState.selectRequest(id)
        case .history(let id):
            if let entry = appState.history.first(where: { $0.id == id }) {
                windowState.selectHistoryEntry(entry)
            }
        default:
            break
        }
    }

    func outlineViewItemWillCollapse(_ notification: Notification) {
        isCollapsing = true
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        isCollapsing = false
        guard !isApplyingUpdate, let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        setExpanded(node.key, false)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isApplyingUpdate, let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        setExpanded(node.key, true)
    }
}

// MARK: - Context Menu

extension SidebarOutlineCoordinator: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let outlineView, outlineView.clickedRow >= 0, renamingKey == nil,
              let node = outlineView.item(atRow: outlineView.clickedRow) as? SidebarNode else {
            menu.removeAllItems()
            return
        }
        var items = menuItems(for: node.key)
        if isWorkspaceReadOnly, isInWorkspaceTree(node.key) {
            items = Self.readOnlyItems(items)
        }
        menuController.populate(menu, with: items)
    }

    /// A read-only workspace's items keep only what doesn't change it: opening in a new window,
    /// copying as code, exporting, and the item settings, which show read-only. The rest stay visible but disabled.
    private static func readOnlyItems(_ items: [OverflowMenuItem]) -> [OverflowMenuItem] {
        let allowed: Set<String> = ["Open in New Window", "Copy As", "Edit Variables…", "Edit Auth…", "Edit Scripts…", "Edit Source…", "Export…", "Connect", "Disconnect"]
        return items.map { item in
            guard !item.isSeparator, !allowed.contains(item.title) else { return item }
            var item = item
            item.isEnabled = false
            item.submenu = []
            return item
        }
    }

    /// Connect or Disconnect, first in a WebSocket request's menu; nothing for other requests.
    private func connectionMenuItems(for id: UUID) -> [OverflowMenuItem] {
        guard let appState, let windowState, appState.requests[id]?.kind == .webSocket else { return [] }
        let isConnected = appState.connection(for: id) != nil
        return [
            OverflowMenuItem(
                title: isConnected ? "Disconnect" : "Connect",
                systemImage: isConnected ? "bolt.slash" : "bolt.horizontal",
                isEnabled: isConnected || appState.requests[id]?.url.trimmingCharacters(in: .whitespaces).isEmpty == false
            ) {
                windowState.toggleConnection(id)
            },
            .separator,
        ]
    }

    /// Updating a collection from the OpenAPI spec its requests came from, for a collection with
    /// imported requests (`WindowState+SpecUpdates`).
    private func specMenuItems(for collection: Collection) -> [OverflowMenuItem] {
        guard let appState, let windowState, let config, appState.hasImportedRequests(collection.id) else { return [] }
        let id = collection.id
        // The URL items stay in the submenu, disabled, for a collection without a linked URL.
        let canFetch = collection.source?.url != nil && !appState.specFetches.contains(id)
        var items: [OverflowMenuItem] = [
            .separator,
            .submenu("Update", systemImage: "arrow.triangle.2.circlepath", items: [
                OverflowMenuItem(title: "From OpenAPI Spec…", systemImage: "doc") {
                    windowState.chooseSpecFileAndUpdate(id)
                },
                OverflowMenuItem(title: "From URL", systemImage: "arrow.down.circle", isEnabled: canFetch) {
                    windowState.updateCollectionFromSpecURL(id)
                },
                .separator,
                OverflowMenuItem(title: "Check for Updates", systemImage: "magnifyingglass", isEnabled: canFetch) {
                    windowState.checkSpecForUpdates(id)
                },
            ]),
        ]
        if appState.specFileNeedsAccess(id) {
            items.append(OverflowMenuItem(title: "Allow Access…", systemImage: "lock.open") {
                windowState.allowSpecFileAccess(id)
            })
        }
        items.append(OverflowMenuItem(title: "Edit Source…", systemImage: "link") {
            config.actions.editItemSettings(.collection(id), .settings)
        })
        return items
    }

    private func menuItems(for key: SidebarNodeKey) -> [OverflowMenuItem] {
        guard let appState, let windowState, let config else { return [] }
        let undo = windowState.undoRegistrar

        switch key {
        case .collection(let id):
            guard let collection = windowState.workspace?.collections.first(where: { $0.id == id }) else { return [] }
            return [
                OverflowMenuItem(title: "New Request", systemImage: "plus") { [weak self] in self?.create(.request, in: .collection(id)) },
                OverflowMenuItem(title: "New WebSocket Request", systemImage: "point.3.connected.trianglepath.dotted") { [weak self] in self?.create(.webSocket, in: .collection(id)) },
                OverflowMenuItem(title: "New Folder", systemImage: "folder.badge.plus") { [weak self] in self?.create(.folder, in: .collection(id)) },
                .separator,
                OverflowMenuItem(title: "Rename", systemImage: "pencil") { [weak self] in self?.beginRename(key) },
                OverflowMenuItem(title: "Edit Appearance", systemImage: "paintbrush") { config.actions.editCollectionAppearance(collection) },
                .separator,
                OverflowMenuItem(title: "Edit Variables…", systemImage: "xmark.triangle.circle.square") { config.actions.editItemSettings(.collection(id), .variables) },
                OverflowMenuItem(title: "Edit Auth…", systemImage: "lock") { config.actions.editItemSettings(.collection(id), .auth) },
                OverflowMenuItem(title: "Edit Scripts…", systemImage: "applescript") { config.actions.editItemSettings(.collection(id), .scripts) },
                .separator,
                OverflowMenuItem(title: "Export…", systemImage: "square.and.arrow.up") { windowState.showExport(.collection(id)) },
            ] + specMenuItems(for: collection) + [
                .separator,
                OverflowMenuItem(title: "Delete", systemImage: "trash") { [weak self] in self?.delete(key) },
            ]

        case .folder(let id):
            return [
                OverflowMenuItem(title: "New Request", systemImage: "plus") { [weak self] in self?.create(.request, in: .folder(id)) },
                OverflowMenuItem(title: "New WebSocket Request", systemImage: "point.3.connected.trianglepath.dotted") { [weak self] in self?.create(.webSocket, in: .folder(id)) },
                OverflowMenuItem(title: "New Folder", systemImage: "folder.badge.plus") { [weak self] in self?.create(.folder, in: .folder(id)) },
                .separator,
                OverflowMenuItem(title: "Rename", systemImage: "pencil") { [weak self] in self?.beginRename(key) },
                moveMenu(for: .folder(id), title: "Move To"),
                .separator,
                OverflowMenuItem(title: "Edit Variables…", systemImage: "xmark.triangle.circle.square") { config.actions.editItemSettings(.folder(id), .variables) },
                OverflowMenuItem(title: "Edit Auth…", systemImage: "lock") { config.actions.editItemSettings(.folder(id), .auth) },
                OverflowMenuItem(title: "Edit Scripts…", systemImage: "applescript") { config.actions.editItemSettings(.folder(id), .scripts) },
                .separator,
                OverflowMenuItem(title: "Export…", systemImage: "square.and.arrow.up") { windowState.showExport(.folder(id)) },
                .separator,
                OverflowMenuItem(title: "Delete", systemImage: "trash") { [weak self] in self?.delete(key) },
            ]

        case .request(let id):
            return connectionMenuItems(for: id) + [
                OverflowMenuItem(title: "Open in New Window", systemImage: "macwindow.badge.plus") { config.actions.openInNewWindow(.request(id)) },
                .separator,
                OverflowMenuItem(title: "Rename", systemImage: "pencil") { [weak self] in self?.beginRename(key) },
                .separator,
                OverflowMenuItem(title: "Duplicate", systemImage: "plus.square.on.square") {
                    if let newId = appState.duplicateRequest(id, undoWith: undo) { windowState.selectRequest(newId) }
                },
                copyAsMenu(for: id),
                moveMenu(for: .request(id), title: "Move To"),
                OverflowMenuItem(title: "Convert to Draft", systemImage: "doc.badge.plus") {
                    appState.convertRequestToDraft(id, undoWith: undo)
                },
            ] + (windowState.canResetToSpec(id) ? [
                OverflowMenuItem(title: "Reset to Spec", systemImage: "arrow.uturn.backward") { windowState.resetRequestToSpec(id) },
            ] : []) + [
                .separator,
                OverflowMenuItem(title: "Delete", systemImage: "trash") { [weak self] in self?.delete(key) },
            ]

        case .draft(let id):
            return connectionMenuItems(for: id) + [
                OverflowMenuItem(title: "Open in New Window", systemImage: "macwindow.badge.plus") { config.actions.openInNewWindow(.draft(id)) },
                .separator,
                OverflowMenuItem(title: "Rename", systemImage: "pencil") { [weak self] in self?.beginRename(key) },
                .separator,
                OverflowMenuItem(title: "Duplicate", systemImage: "plus.square.on.square") {
                    if let newId = appState.duplicateRequest(id, undoWith: undo) { windowState.selectRequest(newId) }
                },
                copyAsMenu(for: id),
                moveMenu(for: .draft(id), title: "Save to Collection"),
                .separator,
                OverflowMenuItem(title: "Delete", systemImage: "trash") { [weak self] in self?.delete(key) },
            ]

        case .history(let id):
            return [
                OverflowMenuItem(title: "Open in New Window", systemImage: "macwindow.badge.plus") { config.actions.openInNewWindow(.history(id)) },
                .separator,
                OverflowMenuItem(title: "Duplicate", systemImage: "plus.square.on.square") {
                    if let newId = appState.duplicateHistoryEntry(id, undoWith: undo) { windowState.selectRequest(newId) }
                },
                .separator,
                OverflowMenuItem(title: "Delete", systemImage: "trash") { [weak self] in self?.delete(key) },
            ]

        case .section(let section):
            return config.actions.sectionMenuItems(section)

        case .placeholder, .addRow, .showMore:
            return []
        }
    }

    /// Copies a request or draft as code: every generator for its kind, grouped as in the Preview
    /// panel's format menu.
    private func copyAsMenu(for id: UUID) -> OverflowMenuItem {
        var items: [OverflowMenuItem] = []
        if let appState, let request = appState.requests[id], let kind = CodeGenerator.Kind(request) {
            for group in appState.codeGenerators.groups(for: kind) {
                if !group.name.isEmpty { items.append(.header(group.name)) }
                items += group.generators.map { generator in
                    OverflowMenuItem(title: generator.manifest.name) { [weak self] in self?.copyRequest(id, as: generator) }
                }
            }
        }
        var menu = OverflowMenuItem.submenu("Copy As", systemImage: "doc.on.doc", items: items)
        menu.isEnabled = !items.isEmpty
        return menu
    }

    /// Leaves the clipboard alone when the generator fails, and says why.
    private func copyRequest(_ id: UUID, as generator: CodeGenerator) {
        guard let appState, let request = appState.requests[id] else { return }
        Task {
            do {
                let code = try await appState.generatedCode(for: request, with: generator)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
            } catch {
                let reason = (error as? CodeGeneratorError)?.message ?? error.localizedDescription
                appState.notice = .failure("Couldn’t copy as \(generator.manifest.name). \(reason)")
            }
        }
    }

    private func moveMenu(for item: SidebarDragItem, title: String) -> OverflowMenuItem {
        guard let appState else { return .separator }
        let entries = SidebarMoveDestinations.entries(
            for: item,
            collections: windowState?.workspace?.collections ?? [],
            draftCount: appState.draftIds.count
        )
        var items: [OverflowMenuItem] = []
        for entry in entries {
            if entry.kind == .drafts { items.append(.separator) }
            let systemImage = switch entry.kind {
            case .collection: "square.stack.3d.up"
            case .folder: "folder"
            case .drafts: "doc"
            }
            items.append(OverflowMenuItem(
                title: entry.title,
                systemImage: systemImage,
                isEnabled: entry.isEnabled,
                indentationLevel: entry.depth
            ) { [weak self] in
                self?.move(item.id, to: entry.destination)
            })
        }
        if items.isEmpty {
            items = [OverflowMenuItem(title: "No Collections", isEnabled: false) {}]
        }
        return .submenu(title, systemImage: "arrow.right.square", items: items)
    }
}

// MARK: - Rename Field

extension SidebarOutlineCoordinator: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            finishRename(commit: false)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            finishRename(commit: true)
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Focus moved elsewhere: keep what was typed, as Finder does.
        finishRename(commit: true)
    }
}

private extension SidebarNodeKey {
    var isSection: Bool {
        if case .section = self { return true }
        return false
    }
}
