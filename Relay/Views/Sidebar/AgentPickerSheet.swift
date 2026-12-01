import SwiftUI

/// A group of rows in an `AgentPickerSheet`, under a heading unless `title` is nil. An item may
/// appear in only one section, since rows are identified by their items' ids.
nonisolated struct AgentPickerSection<Item: Identifiable>: Identifiable {
    var id: String
    var title: String?
    var items: [Item]
}

/// A sheet for choosing one item from a searchable list, shared by the Agent sidebar's History
/// and model picker: a search field over the rows, with no buttons. A click on a row chooses it
/// and closes the sheet; from the field, the arrow keys move the selection, Return chooses it and
/// Escape closes the sheet, as does a click in the window it's attached to.
struct AgentPickerSheet<Item: Identifiable, Row: View, EmptyActions: View, Footer: View>: View {
    let searchPrompt: String
    let items: [Item]
    /// Selected when the sheet opens, if a search for nothing lists it.
    let currentId: Item.ID?
    /// The items that match the search field's text, in the sections and order to list them.
    let sections: ([Item], String) -> [AgentPickerSection<Item>]
    /// Shown when there are no items at all.
    let emptyTitle: String
    let emptySymbol: String
    var emptyDescription: String?
    /// Below the description when there are no items at all, such as a button.
    @ViewBuilder var emptyActions: EmptyActions
    let choose: (Item) -> Void
    /// What a row shows, given whether it's selected.
    @ViewBuilder let row: (Item, Bool) -> Row
    /// The start of the sheet's accessibility ids, such as `sidebar.agent.history`.
    let accessibilityPrefix: String
    /// Under the list, such as a loading line; nothing by default.
    @ViewBuilder var footer: Footer

    init(
        searchPrompt: String,
        items: [Item],
        currentId: Item.ID?,
        sections: @escaping ([Item], String) -> [AgentPickerSection<Item>],
        emptyTitle: String,
        emptySymbol: String,
        emptyDescription: String? = nil,
        @ViewBuilder emptyActions: () -> EmptyActions = { EmptyView() },
        choose: @escaping (Item) -> Void,
        @ViewBuilder row: @escaping (Item, Bool) -> Row,
        accessibilityPrefix: String,
        @ViewBuilder footer: () -> Footer = { EmptyView() }
    ) {
        self.searchPrompt = searchPrompt
        self.items = items
        self.currentId = currentId
        self.sections = sections
        self.emptyTitle = emptyTitle
        self.emptySymbol = emptySymbol
        self.emptyDescription = emptyDescription
        self.emptyActions = emptyActions()
        self.choose = choose
        self.row = row
        self.accessibilityPrefix = accessibilityPrefix
        self.footer = footer()
    }

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedId: Item.ID?
    @State private var focusRequest = true

    private var results: [AgentPickerSection<Item>] {
        sections(items, query)
    }

    /// Every row, in the order the arrow keys move through them.
    private var flattenedResults: [Item] {
        results.flatMap(\.items)
    }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            searchBar
            Divider()
            list(results)
            footer
        }
        .frame(width: 420, height: 440)
        .onAppear {
            let rows = results.flatMap(\.items)
            selectedId = currentId.flatMap { id in rows.first { $0.id == id }?.id } ?? rows.first?.id
        }
        .onChange(of: query) {
            selectedId = flattenedResults.first?.id
        }
        .onChange(of: items.map(\.id)) {
            // The list can fill in while the sheet is open; keep the selection on a row.
            let rows = flattenedResults
            if !rows.contains(where: { $0.id == selectedId }) {
                selectedId = currentId.flatMap { id in rows.first { $0.id == id }?.id } ?? rows.first?.id
            }
        }
        .accessibilityIdentifier("\(accessibilityPrefix).sheet")
        // Like a popover, which these stand in for beside the sidebar.
        .onClickOutsideSheet { dismiss() }
    }

    private var searchBar: some View {
        HStack(spacing: 2) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            InsetTextField(
                searchPrompt,
                text: $query,
                style: .plain,
                focusRequest: focusRequest,
                onFocusRequestFulfilled: { focusRequest = false },
                onSubmit: chooseSelection,
                onCommand: handle
            )
            .accessibilityIdentifier("\(accessibilityPrefix).search")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    @ViewBuilder
    private func list(_ results: [AgentPickerSection<Item>]) -> some View {
        if results.allSatisfy(\.items.isEmpty) {
            Group {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView {
                        Label(emptyTitle, systemImage: emptySymbol)
                    } description: {
                        if let emptyDescription { Text(emptyDescription) }
                    } actions: {
                        emptyActions
                    }
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("\(accessibilityPrefix).empty")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { section in
                            Section {
                                ForEach(section.items) { item in
                                    let isSelected = item.id == selectedId
                                    AgentPickerRow(isSelected: isSelected, choose: { pick(item) }) {
                                        row(item, isSelected)
                                    }
                                    .id(item.id)
                                    .accessibilityIdentifier("\(accessibilityPrefix).row")
                                }
                            } header: {
                                if let title = section.title {
                                    AgentPickerSectionHeader(title: title, isFirst: section.id == results.first?.id)
                                        .accessibilityIdentifier("\(accessibilityPrefix).section")
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: selectedId) { _, id in
                    // With no anchor, it scrolls only as far as it takes to show the row.
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func chooseSelection() {
        if let selection = flattenedResults.first(where: { $0.id == selectedId }) {
            pick(selection)
        }
    }

    private func handle(_ command: InsetTextFieldCommand) -> Bool {
        let ids = flattenedResults.map(\.id)
        let current = selectedId.flatMap { ids.firstIndex(of: $0) }
        switch command {
        case .moveUp:
            guard !ids.isEmpty else { return false }
            selectedId = ids[max((current ?? 0) - 1, 0)]
        case .moveDown:
            guard !ids.isEmpty else { return false }
            selectedId = ids[current.map { min($0 + 1, ids.count - 1) } ?? 0]
        case .cancel:
            // With no Cancel button, nothing else in the sheet answers Escape.
            dismiss()
        }
        return true
    }

    private func pick(_ item: Item) {
        choose(item)
        dismiss()
    }
}

/// A section's heading in an `AgentPickerSheet`: small secondary text, with room above it
/// except at the top of the list.
private struct AgentPickerSectionHeader: View {
    let title: String
    let isFirst: Bool

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.top, isFirst ? 2 : 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row of an `AgentPickerSheet`: the accent fill while selected, a faint one on hover. A click
/// chooses it.
private struct AgentPickerRow<Content: View>: View {
    let isSelected: Bool
    let choose: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            content
                .foregroundStyle(isSelected ? AnyShapeStyle(Color(nsColor: theme.accentForeground)) : AnyShapeStyle(.primary))
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(background, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var background: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(theme.accentColor) }
        return isHovered ? AnyShapeStyle(Color.primary.opacity(0.06)) : AnyShapeStyle(Color.clear)
    }
}

/// Secondary text in an `AgentPickerSheet` row, such as a date or a provider: dimmed, and on the
/// accent while the row is selected.
struct AgentPickerDetail: View {
    let text: String
    let isSelected: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(isSelected ? AnyShapeStyle(Color(nsColor: theme.accentForeground).opacity(0.8)) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .fixedSize()
    }
}
