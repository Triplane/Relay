import SwiftUI

/// The Relay Help window: the docs site's pages, with a sidebar of topics and search.
struct HelpView: View {
    var body: some View {
        if let library = HelpLibrary.bundled {
            HelpBrowserView(library: library)
        } else {
            ContentUnavailableView("Help Isn't Available", systemImage: "questionmark.circle")
        }
    }
}

private struct HelpBrowserView: View {
    let library: HelpLibrary

    @Environment(HelpNavigation.self) private var navigation
    @State private var controller: HelpWebController
    @State private var selection: String?
    @State private var expandedRows: Set<String> = []
    @State private var query = ""
    @State private var results: [HelpLibrary.Page] = []

    init(library: HelpLibrary) {
        self.library = library
        _controller = State(initialValue: HelpWebController(library: library))
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 360)
        } detail: {
            HelpWebView(controller: controller)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button(action: controller.goBack) {
                            Image(systemName: "chevron.backward")
                        }
                        .disabled(!controller.canGoBack)
                        .help("Back")
                        .accessibilityLabel("Back")
                        .accessibilityIdentifier("help-back")
                        .keyboardShortcut("[", modifiers: .command)

                        Button(action: controller.goForward) {
                            Image(systemName: "chevron.forward")
                        }
                        .disabled(!controller.canGoForward)
                        .help("Forward")
                        .accessibilityLabel("Forward")
                        .accessibilityIdentifier("help-forward")
                        .keyboardShortcut("]", modifiers: .command)
                    }
                }
        }
        .navigationTitle("Relay Help")
        .searchable(text: $query, placement: .toolbar, prompt: "Search")
        .onAppear {
            selection = navigation.destination ?? library.pages.first?.id
            consumeDestination()
        }
        .onChange(of: navigation.destination) { consumeDestination() }
        .onChange(of: query) { results = HelpSearch.results(for: query, in: library) }
        .onChange(of: selection) { _, id in
            guard let id else { return }
            controller.show(page: id)
            expandedRows.formUnion(library.rowsToExpand(for: id))
        }
        // Links in a page, and going back and forward.
        .onChange(of: controller.currentPageID) { _, id in
            if let id { selection = id }
        }
    }

    private func consumeDestination() {
        guard let id = navigation.destination else { return }
        selection = id
        navigation.consume(id)
    }

    /// `List` selection is optional, but a page is always showing, so clicking empty space in the
    /// sidebar keeps it selected.
    private var selectionBinding: Binding<String?> {
        Binding {
            selection
        } set: { id in
            if let id { selection = id }
        }
    }

    private var sidebar: some View {
        List(selection: selectionBinding) {
            if isSearching {
                ForEach(results) { page in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(page.title)
                        Text(page.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .tag(page.id)
                }
            } else {
                ForEach(library.sections) { section in
                    Section {
                        ForEach(section.items) { item in
                            HelpSidebarRow(item: item, expandedRows: $expandedRows)
                        }
                    } header: {
                        if let title = section.title {
                            Text(title)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if isSearching && results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .accessibilityIdentifier("help-sidebar")
    }
}

private struct HelpSidebarRow: View {
    let item: HelpLibrary.Item
    @Binding var expandedRows: Set<String>

    var body: some View {
        if let children = item.children {
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(children) { child in
                    HelpSidebarRow(item: child, expandedRows: $expandedRows)
                }
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        Text(item.title)
            .tag(item.page)
            .accessibilityIdentifier("help-row-\(item.page)")
    }

    private var isExpanded: Binding<Bool> {
        Binding {
            expandedRows.contains(item.page)
        } set: { isExpanded in
            if isExpanded {
                expandedRows.insert(item.page)
            } else {
                expandedRows.remove(item.page)
            }
        }
    }
}

/// Connects the Help menu's search field once a window can open the Help window.
struct HelpMenuSearchRegistration: ViewModifier {
    let appDelegate: RelayAppDelegate
    let navigation: HelpNavigation

    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            guard !RunEnvironment.isRunningTests else { return }
            let openWindow = openWindow
            appDelegate.registerHelpMenuSearch { [navigation] id in
                navigation.show(page: id)
                openWindow(id: "help")
            }
        }
    }
}
