import AppKit
import SwiftUI

/// A line in a script to show, such as the one a Console entry points at.
struct ScriptRevealTarget: Equatable {
    var owner: ScriptOwner
    var phase: ScriptPhase
    var line: Int?
}

/// The Scripts tab, for a request in the request editor and for a collection or folder in
/// Collection Settings: a JavaScript editor for the script that runs before the request is sent and
/// the one that runs after its response.
struct ScriptsEditorView: View {
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @Binding var scripts: ScriptSet
    let owner: ScriptOwner
    var isEditable = true
    /// Whether a script that isn't approved shows the banner with Allow. Off for history, where
    /// nothing runs. Allowing is local to this Mac, so it's offered even when editing isn't.
    var offersApproval = true
    /// Levels above this one whose scripts also run, outermost first.
    var inherited: [ScriptLevelSummary] = []
    /// Turns a level's scripts on or off: this one's from the Enabled switch, or any level's from
    /// the inherited scripts popover. Separate from `scripts` so it can be its own undo step.
    var onSetEnabled: (ScriptOwner, Bool) -> Void = { _, _ in }
    var onEditLevel: (ScriptOwner) -> Void = { _ in }
    /// A line to show, consumed once shown.
    @Binding var reveal: ScriptRevealTarget?
    /// For a connection, which runs only the script before it connects.
    var connectionPhaseOnly = false

    @State private var phase: ScriptPhase
    @State private var controller = CodeEditorController()
    @State private var isShowingInherited = false

    init(
        scripts: Binding<ScriptSet>,
        owner: ScriptOwner,
        isEditable: Bool = true,
        offersApproval: Bool = true,
        inherited: [ScriptLevelSummary] = [],
        reveal: Binding<ScriptRevealTarget?> = .constant(nil),
        onSetEnabled: @escaping (ScriptOwner, Bool) -> Void = { _, _ in },
        onEditLevel: @escaping (ScriptOwner) -> Void = { _ in },
        connectionPhaseOnly: Bool = false
    ) {
        _scripts = scripts
        self.owner = owner
        self.isEditable = isEditable
        self.offersApproval = offersApproval
        self.inherited = inherited
        _reveal = reveal
        self.onSetEnabled = onSetEnabled
        self.onEditLevel = onEditLevel
        self.connectionPhaseOnly = connectionPhaseOnly
        let value = scripts.wrappedValue
        let initialPhase: ScriptPhase = if connectionPhaseOnly {
            .preRequest
        } else if let target = reveal.wrappedValue, target.owner == owner {
            target.phase
        } else if value.preRequest.isEmpty && !value.postResponse.isEmpty {
            .postResponse
        } else {
            .preRequest
        }
        _phase = State(initialValue: initialPhase)
    }

    private var source: Binding<String> {
        Binding(
            get: { scripts.source(for: phase) },
            set: { newValue in
                var updated = scripts
                updated.setSource(newValue, for: phase)
                // What's typed here is the user's own, so it may run.
                appState.approveEditedScripts(updated, of: owner)
                scripts = updated
            }
        )
    }

    /// Inherited levels with a script in the current phase, whether or not it's switched off.
    private var inheritedForPhase: [ScriptLevelSummary] {
        inherited.filter { $0.scripts.hasRunnableScript(phase) }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if offersApproval, !appState.isScriptApproved(scripts, owner: owner, phase: phase) {
                UnapprovedScriptBanner {
                    appState.approveScripts(of: owner, phase: phase)
                }
                .padding([.horizontal, .top], 8)
            }

            CodeEditorView(
                text: source,
                language: .javascript,
                isEditable: isEditable,
                backgroundColor: theme.cardContentBackground,
                controller: controller,
                completion: scriptCompletionProvider(for: phase),
                diagnose: ScriptSyntaxDiagnostics.diagnose
            )
            // A fresh editor per script, so undo doesn't reach across them.
            .id(phase)
            .overlay(alignment: .topLeading) {
                if source.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, LineNumberGutterView.textLeadingOffset)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .codePanelChrome()
            .padding(8)
            .accessibilityIdentifier("request-scripts-editor")
        }
        .onAppear(perform: consumeReveal)
        .onChange(of: reveal) { _, _ in consumeReveal() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if connectionPhaseOnly {
                // A connection runs no script after it; the one before it connects is all there is.
                Text("Before Connecting")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 32)
                    .help("Runs before the WebSocket connects, and can set variables and headers for the handshake.")
                    .accessibilityIdentifier("request-scripts-connection-phase")
            } else {
                BorderlessSelect(
                    selection: $phase,
                    options: ScriptPhase.allCases,
                    accessibilityLabel: "Script",
                    showsDot: { scripts.hasRunnableScript($0) },
                    sizesToWidestOption: true,
                    title: \.title
                )
                .accessibilityIdentifier("request-scripts-phase-picker")
            }

            if !inheritedForPhase.isEmpty {
                Button {
                    isShowingInherited.toggle()
                } label: {
                    // Laid out like a subtle `BorderlessSelect`, so it sits evenly beside the picker.
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 11, weight: .medium))
                        Text(inheritedLabel)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleIconButtonStyle(isActive: isShowingInherited))
                .help("Scripts from the collection and folders above also run, before this one.")
                .popover(isPresented: $isShowingInherited, arrowEdge: .bottom) {
                    InheritedScriptsPopover(
                        levels: inherited,
                        phase: phase,
                        owner: owner,
                        isEditable: isEditable,
                        onSetEnabled: onSetEnabled
                    ) { level in
                        isShowingInherited = false
                        onEditLevel(level)
                    }
                }
                .accessibilityIdentifier("request-scripts-inherited-button")
            }

            Spacer(minLength: 0)

            Toggle("Enabled", isOn: Binding(get: { scripts.isEnabled }, set: { onSetEnabled(owner, $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!isEditable)
                .help("Run these scripts.")
                .accessibilityIdentifier("request-scripts-enabled-toggle")

            CodePanelSeparator()

            NSMenuButton(items: snippetItems, help: "Snippets") {
                // Laid out like a subtle `BorderlessSelect`.
                HStack(spacing: 6) {
                    Text("Snippets")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 6)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .disabled(!isEditable)
            .accessibilityIdentifier("request-scripts-snippets-menu")
        }
        // Inset like the editor below, so the buttons' edges line up with its panel.
        .padding(.horizontal, 8)
        .frame(height: 40)
    }

    private var snippetItems: [OverflowMenuItem] {
        ScriptSnippet.catalog(for: phase).map { snippet in
            OverflowMenuItem(title: snippet.title) { controller.insert(snippet.code) }
        }
    }

    private var inheritedLabel: String {
        // Switched-off scripts keep the button, so they can be turned back on from its popover.
        let count = inheritedForPhase.filter { $0.scripts.isEnabled }.count
        return switch count {
        case 0: "Inherited scripts off"
        case 1: "Also runs 1 script"
        default: "Also runs \(count) scripts"
        }
    }

    private var placeholder: String {
        switch phase {
        case .preRequest:
            """
            // Runs before the request is sent.
            """
        case .postResponse:
            """
            // Runs after the response arrives.
            """
        }
    }

    private func consumeReveal() {
        guard let target = reveal, target.owner == owner else { return }
        reveal = nil
        if phase != target.phase {
            // Each phase gets an editor of its own, so the line belongs in the one coming.
            controller.detach()
            phase = target.phase
        }
        if let line = target.line {
            // The editor for the phase may only now be appearing; the controller reveals the line in
            // whichever editor is attached once it's laid out.
            controller.reveal(line: line)
        }
    }
}

/// The scripts for this phase, in the order they run, under the levels they come from: a numbered,
/// striped list (switched-off scripts dimmed and unnumbered) with a menu per script, and the path from the collection down to this item, each
/// step opening that level's scripts.
private struct InheritedScriptsPopover: View {
    /// Every level above this one, outermost first, whether or not it has a script.
    let levels: [ScriptLevelSummary]
    let phase: ScriptPhase
    let owner: ScriptOwner
    let isEditable: Bool
    let onSetEnabled: (ScriptOwner, Bool) -> Void
    let onEdit: (ScriptOwner) -> Void

    @Environment(AppState.self) private var appState

    private static let numberWidth: CGFloat = 16
    private static let iconWidth: CGFloat = 18

    /// This item's own level, falling back to a bare one if it can't be found.
    private var ownLevel: ScriptLevelSummary {
        appState.scriptLevel(for: owner) ?? ScriptLevelSummary(owner: owner, name: "", scripts: ScriptSet())
    }

    /// The levels with a script in this phase, in the order they run, including switched-off ones.
    private var scripted: [ScriptLevelSummary] {
        (levels + [ownLevel]).filter { $0.scripts.hasRunnableScript(phase) }
    }

    /// Each running script's place in the run order. Switched-off scripts aren't numbered or counted.
    private func runOrder(of levels: [ScriptLevelSummary]) -> [ScriptOwner: Int] {
        var numbers: [ScriptOwner: Int] = [:]
        for level in levels where level.scripts.isEnabled {
            numbers[level.owner] = numbers.count + 1
        }
        return numbers
    }

    var body: some View {
        let scripted = scripted
        let numbers = runOrder(of: scripted)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Scripts")
                    .font(.headline)
                countBadge(numbers.count)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(scripted.enumerated()), id: \.element.id) { index, level in
                    row(number: numbers[level.owner], level: level)
                        // Zebra stripes, full width under the row's padding.
                        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 10)

            breadcrumbBar
        }
        .frame(width: 380, alignment: .top)
        .accessibilityIdentifier("request-scripts-inherited-popover")
    }

    // MARK: - Rows

    /// A row for a level's script; `number` is its place in the run order, nil while it's off.
    private func row(number: Int?, level: ScriptLevelSummary) -> some View {
        let isOwn = level.owner == owner
        var details = [lineCount(of: level)]
        if isOwn { details.append("This \(owner.kindLabel.lowercased())") }
        if number == nil { details.append("Off") }

        return HStack(spacing: 8) {
            Group {
                if let number {
                    Text("\(number)")
                        .accessibilityLabel("Runs \(ordinal(number))")
                } else {
                    Text("–")
                        .accessibilityLabel("Doesn't run")
                }
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: Self.numberWidth, alignment: .trailing)

            Group {
                Image(systemName: icon(for: level))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(iconColor(for: level) ?? .secondary)
                    .frame(width: Self.iconWidth, height: 18)

                Text(title(for: level))
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)

                Text(details.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(number == nil ? 0.5 : 1)

            OverflowMenuButton(items: menuItems(for: level, isOwn: isOwn), help: "Actions for \(title(for: level))")
                .accessibilityIdentifier("request-scripts-inherited-row-menu")
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
    }

    private func menuItems(for level: ScriptLevelSummary, isOwn: Bool) -> [OverflowMenuItem] {
        var items = [
            OverflowMenuItem(title: "Copy Script", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(level.scripts.source(for: phase), forType: .string)
            },
        ]
        items.append(.separator)
        // The switch covers both phases of the level, so the item says "Scripts".
        let isEnabled = level.scripts.isEnabled
        items.append(OverflowMenuItem(
            title: isEnabled ? "Disable Scripts" : "Enable Scripts",
            systemImage: isEnabled ? "pause.circle" : "play.circle",
            isEnabled: isEditable
        ) {
            onSetEnabled(level.owner, !isEnabled)
        })
        if !isOwn {
            items.append(OverflowMenuItem(title: "Edit Script…", systemImage: "pencil") { onEdit(level.owner) })
        }
        return items
    }

    // MARK: - Breadcrumbs

    /// The collection, its folders and this item: where scripts for this item can be written.
    private var breadcrumbBar: some View {
        let path = levels + [ownLevel]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(path) { level in
                    if level.id != path.first?.id {
                        Text("›")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    if level.owner == owner {
                        // The scripts already open, so there's nowhere to go.
                        crumbLabel(level, isCurrent: true)
                    } else {
                        Button {
                            onEdit(level.owner)
                        } label: {
                            crumbLabel(level, isCurrent: false)
                        }
                        .buttonStyle(SubtleIconButtonStyle())
                        .help("Edit \(title(for: level))'s scripts")
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: BottomBarMetrics.height)
        // The same wash as the variables popover's breadcrumb bar.
        .background(Color.primary.opacity(0.05))
        .overlay(alignment: .top) {
            Divider()
        }
        .accessibilityIdentifier("request-scripts-inherited-breadcrumbs")
    }

    private func crumbLabel(_ level: ScriptLevelSummary, isCurrent: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon(for: level))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(iconColor(for: level) ?? .secondary)
            Text(title(for: level))
                .font(.system(size: 12))
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .contentShape(Rectangle())
    }

    // MARK: - Helpers

    /// A count in a capsule, like the variables popover's.
    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.primary.opacity(0.15)))
            .accessibilityLabel("\(count) \(count == 1 ? "script" : "scripts")")
    }

    private func title(for level: ScriptLevelSummary) -> String {
        level.name.isEmpty ? level.owner.kindLabel : level.name
    }

    private func lineCount(of level: ScriptLevelSummary) -> String {
        let lines = level.scripts.source(for: phase).split(separator: "\n", omittingEmptySubsequences: false).count
        return lines == 1 ? "1 line" : "\(lines) lines"
    }

    private func ordinal(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter.string(from: number as NSNumber) ?? "\(number)"
    }

    private func icon(for level: ScriptLevelSummary) -> String {
        switch level.owner {
        case .collection: collectionIconSystemName(for: level.iconName)
        case .folder: "folder"
        case .request: "curlybraces"
        }
    }

    private func iconColor(for level: ScriptLevelSummary) -> Color? {
        collectionIconColor(for: level.colorName)
    }
}

/// Above a script that arrived from outside Relay (a change on disk, an import, an MCP client) and
/// so won't run until it's allowed on this Mac.
private struct UnapprovedScriptBanner: View {
    let allow: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("This script changed outside Relay")
                    .font(.system(size: 12, weight: .semibold))
                // Not `fixedSize(vertical:)`: that makes its minimum height the text wrapped at
                // zero width (about 800pt), which the Collection Settings window's split view
                // enforces, pushing the whole window's content up past the toolbar. It still
                // wraps, since the editor below takes only the height left over.
                Text("Review it before it runs. Sends will skip it until allowed.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Allow", action: allow)
                .controlSize(.small)
                .accessibilityIdentifier("request-scripts-approve-button")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("request-scripts-unapproved-banner")
    }
}
