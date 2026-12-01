import AppKit
import SwiftUI

/// The request editor's Variables button, in its bottom bar: a popover listing every variable the
/// request can use, with its value and where it comes from.
struct RequestVariablesButton: View {
    let request: HTTPRequestModel

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            // As tall as the request summary beside it.
            Image(systemName: "xmark.triangle.circle.square")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isPresented))
        .tooltip(
            "Variables",
            description: "See the variables this request can use and where each one comes from.",
            isEnabled: !isPresented
        )
        .accessibilityLabel("Variables")
        .accessibilityIdentifier("request-variables-button")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            RequestVariablesPopover(request: request) {
                isPresented = false
            }
        }
    }
}

/// One row per variable: its source's icon (hover for the full location), name, value and an edit
/// button that opens wherever it's defined.
private struct RequestVariablesPopover: View {
    let request: HTTPRequestModel
    let dismiss: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(WorkspaceManagerNavigation.self) private var workspaceManagerNavigation
    @Environment(CollectionSettingsNavigation.self) private var itemVariablesNavigation
    @Environment(\.openWindow) private var openWindow

    /// The variable whose key was just copied, shown as "Copied" for a moment.
    @State private var copiedName: String?

    private static let nameWidth: CGFloat = 130
    private static let nameHighlightInset = CGSize(width: 5, height: 2)
    private static let iconWidth: CGFloat = 18

    var body: some View {
        let variables = appState.variableResolver(for: request).variables()

        VStack(alignment: .leading, spacing: 0) {
            ListPopoverHeader(title: "Variables", count: variables.count, itemName: "variable")

            if variables.isEmpty {
                ListPopoverEmptyState(systemImage: "xmark.triangle.circle.square", text: "No variables available")
            } else {
                columnTitles
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(variables.enumerated()), id: \.element.id) { index, variable in
                            row(variable)
                                .listPopoverRow(index: index)
                        }
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxHeight: .infinity)
            }

            breadcrumbBar
        }
        // A fixed size keeps the breadcrumb bar at the bottom and gives the empty state room to
        // centre itself; the list scrolls.
        .frame(width: 436, height: 440, alignment: .top)
        .accessibilityIdentifier("request-variables-popover")
    }

    // MARK: - Breadcrumbs

    /// One place whose variables can reach this request.
    private struct Breadcrumb: Identifiable {
        let id: Int
        let title: String
        let systemImage: String
        let iconColor: Color?
        let location: VariableResolver.Location
    }

    /// The workspace, its active environment, then the request's collection and folders: every
    /// place a variable for this request can be set. This reads as a path, so the environment
    /// comes right after its workspace even though it outranks the collection.
    private var breadcrumbs: [Breadcrumb] {
        func rank(_ scope: VariableResolver.Scope) -> Int {
            switch scope {
            case .global: 0
            case .workspace: 1
            case .environment: 2
            case .collection: 3
            case .folder: 4
            case .scriptLocal: 5
            case .dynamic: 6
            }
        }
        // Layers run innermost folder first; reversing puts the folders outermost first, and the
        // stable sort keeps them that way.
        let layers = Array(appState.variableLayers(for: request).reversed())
            .enumerated()
            .sorted { (rank($0.element.scope), $0.offset) < (rank($1.element.scope), $1.offset) }
            .map(\.element)
        return layers.enumerated().compactMap { index, layer in
            guard let location = layer.location else { return nil }
            let title: String, systemImage: String, iconColor: Color?
            switch layer.scope {
            case .workspace(let name):
                (title, systemImage, iconColor) = (name.isEmpty ? "Workspace" : name, "cube.fill", nil)
            case .environment(let name, _):
                (title, systemImage, iconColor) = (name, "square.3.layers.3d", nil)
            case .collection(let name, let iconName, let colorName):
                (title, systemImage, iconColor) = (name, collectionIconSystemName(for: iconName), collectionIconColor(for: colorName))
            case .folder(let name, let colorName):
                (title, systemImage, iconColor) = (name, "folder", collectionIconColor(for: colorName))
            case .global, .scriptLocal, .dynamic:
                return nil
            }
            return Breadcrumb(id: index, title: title, systemImage: systemImage, iconColor: iconColor, location: location)
        }
    }

    private var breadcrumbBar: some View {
        // The crumbs scroll edge to edge, so the footer leaves its ends to them.
        ListPopoverFooter(horizontalPadding: 0) {
            breadcrumbList
        }
        .accessibilityIdentifier("request-variables-breadcrumbs")
    }

    private var breadcrumbList: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(breadcrumbs) { crumb in
                    if crumb.id != breadcrumbs.first?.id {
                        Text("›")
                            .font(.system(size: Metrics.FontSize.secondary))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Button {
                        open(crumb.location)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: crumb.systemImage)
                                .font(.system(size: Metrics.FontSize.smallIcon, weight: .medium))
                                .foregroundStyle(crumb.iconColor ?? .secondary)
                            Text(crumb.title)
                                .font(.system(size: Metrics.FontSize.secondary))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SubtleIconButtonStyle())
                    .help("Edit \(crumb.title)'s variables")
                }
            }
            .padding(.horizontal, 10)
        }
    }

    /// Lined up with the rows: past the source icon, then the name and value columns.
    private var columnTitles: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: Self.iconWidth, height: 1)
            Text("Name")
                .frame(width: Self.nameWidth, alignment: .leading)
            Text("Value")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    private func row(_ variable: VariableResolver.Variable) -> some View {
        HStack(spacing: 8) {
            Image(systemName: variable.scope.systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(variable.scope.iconColor)
                .frame(width: Self.iconWidth, height: 18)
                .contentShape(Rectangle())
                .tooltip(
                    Tooltip(
                        title: locationSegments(of: variable).map(\.title).joined(separator: " › "),
                        segments: locationSegments(of: variable),
                        isTitleBold: false
                    ),
                    showsImmediately: true
                )
                .accessibilityLabel(variable.scope.accessibilityDescription)

            Button {
                copyKey(variable)
            } label: {
                HStack(spacing: 4) {
                    if copiedName == variable.name {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.green)
                        Text("Copied")
                    } else {
                        Text(variable.name)
                            .truncationMode(.middle)
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: Self.nameWidth, alignment: .leading)
                // Room for the highlight around the text, taken back outside the button so the
                // name and the row keep their size and position.
                .padding(.horizontal, Self.nameHighlightInset.width)
                .padding(.vertical, Self.nameHighlightInset.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleIconButtonStyle())
            .padding(.horizontal, -Self.nameHighlightInset.width)
            .padding(.vertical, -Self.nameHighlightInset.height)
            .frame(width: Self.nameWidth, alignment: .leading)
            .help("Copy {{\(variable.name)}}")
            .accessibilityLabel("Copy \(variable.name)")

            value(for: variable)
                .frame(maxWidth: .infinity, alignment: .leading)

            OverflowMenuButton(items: menuItems(for: variable), help: "Actions for \(variable.name)")
                .accessibilityIdentifier("request-variables-row-menu")
        }
    }

    @ViewBuilder
    private func value(for variable: VariableResolver.Variable) -> some View {
        if variable.isLocked {
            Label("No value on this Mac", systemImage: "lock")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else if let value = variable.value {
            Text(value.isEmpty ? "Empty" : value)
                .font(.system(size: 13))
                .foregroundStyle(value.isEmpty ? .tertiary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(value)
        } else {
            // A value that refers back to itself, or nests too deeply, is shown as written.
            Text(variable.rawValue ?? "")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("This value refers back to itself or nests too deeply, so it's sent as written.")
        }
    }

    // MARK: - Actions

    private func menuItems(for variable: VariableResolver.Variable) -> [OverflowMenuItem] {
        // The resolved value when there is one, otherwise the value as written.
        let value = variable.value ?? variable.rawValue
        return [
            OverflowMenuItem(title: "Copy Key", systemImage: "curlybraces") {
                copyKey(variable)
            },
            OverflowMenuItem(title: "Copy Value", systemImage: "doc.on.doc", isEnabled: value != nil) {
                if let value { copy(value) }
            },
            .separator,
            OverflowMenuItem(title: "Edit Variable…", systemImage: "pencil", isEnabled: variable.location != nil) {
                edit(variable)
            },
        ]
    }

    /// Copies `{{name}}`, ready to paste into a field, and briefly says so in place of the name.
    private func copyKey(_ variable: VariableResolver.Variable) {
        copy("{{\(variable.name)}}")
        copiedName = variable.name
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if copiedName == variable.name { copiedName = nil }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Location

    /// Where the variable is defined, from the workspace down, each step with the icon the app
    /// uses for it, e.g. Main › API › Users.
    private func locationSegments(of variable: VariableResolver.Variable) -> [Tooltip.Segment] {
        func workspaceSegment(_ workspace: Workspace?) -> Tooltip.Segment? {
            workspace.map { Tooltip.Segment(title: $0.name, systemImage: "cube.fill") }
        }
        func collectionSegment(_ collection: Collection) -> Tooltip.Segment {
            Tooltip.Segment(
                title: collection.name,
                systemImage: collectionIconSystemName(for: collection.iconName),
                iconColor: collectionIconColor(for: collection.colorName)
            )
        }
        let fallback = [Tooltip.Segment(title: variable.scope.title, systemImage: variable.scope.systemImage, iconColor: variable.scope.iconColor)]

        switch variable.location {
        case .folder(let folderId):
            guard let location = appState.locateItem(folderId),
                  let collection = appState.collection(withId: location.collectionId),
                  let folder = appState.collectionItem(withId: folderId)?.folder else { return fallback }
            let folderColor = collectionIconColor(for: collection.colorName)
            let folders = (collection.items.folderPath(to: folderId) ?? []) + [folder]
            return [workspaceSegment(appState.workspaces.first { $0.id == location.workspaceId })].compactMap { $0 }
                + [collectionSegment(collection)]
                + folders.map { Tooltip.Segment(title: $0.name, systemImage: "folder", iconColor: folderColor) }
        case .collection(let collectionId):
            guard let collection = appState.collection(withId: collectionId) else { return fallback }
            let workspace = appState.workspaces.first { $0.collections.contains { $0.id == collectionId } }
            return [workspaceSegment(workspace)].compactMap { $0 } + [collectionSegment(collection)]
        case .environment(let workspaceId, let environmentId):
            guard let environment = appState.environment(environmentId, in: workspaceId) else { return fallback }
            return [workspaceSegment(appState.workspaces.first { $0.id == workspaceId })].compactMap { $0 }
                + [Tooltip.Segment(title: environment.name, systemImage: "square.3.layers.3d")]
        case .workspace(let workspaceId):
            return [workspaceSegment(appState.workspaces.first { $0.id == workspaceId })].compactMap { $0 }.nonEmpty ?? fallback
        case .global:
            return [Tooltip.Segment(title: "Global", systemImage: "globe")]
        case nil:
            return fallback
        }
    }

    /// Opens the editor that holds the variable: the Variables window for collections and folders,
    /// the Workspace Manager for everything else.
    private func edit(_ variable: VariableResolver.Variable) {
        guard let location = variable.location else { return }
        open(location)
    }

    private func open(_ location: VariableResolver.Location) {
        dismiss()
        switch location {
        case .folder(let id):
            itemVariablesNavigation.show(.folder(id))
            openWindow(id: "item-variables")
        case .collection(let id):
            itemVariablesNavigation.show(.collection(id))
            openWindow(id: "item-variables")
        case .environment(let workspaceId, let environmentId):
            workspaceManagerNavigation.show(.environments(workspaceId, environmentId: environmentId))
            openWindow(id: "workspace-manager")
        case .workspace(let workspaceId):
            workspaceManagerNavigation.show(.workspaceVariables(workspaceId))
            openWindow(id: "workspace-manager")
        case .global:
            workspaceManagerNavigation.show(.globalVariables)
            openWindow(id: "workspace-manager")
        }
    }
}

private extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
}
