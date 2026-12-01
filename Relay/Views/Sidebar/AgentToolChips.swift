import AppKit
import SwiftUI

// MARK: - Shared Style

/// Colors and motion shared by the Agent sidebar's components, all drawn from the theme and the
/// label color so they follow Settings → General.
enum AgentChatStyle {
    static let chipRadius: CGFloat = 6
    static let controlRadius: CGFloat = 8
    /// Between the secondary and tertiary label colors: dim, but still readable on any theme.
    static let mutedInk = Color.primary.opacity(0.4)
    /// Continuous animations run at 30 fps, like onboarding's.
    static let frameInterval: TimeInterval = 1.0 / 30

    static let added = Color(nsColor: NSColor.systemGreen.badgeForeground)
    static let removed = Color(nsColor: NSColor.systemRed.badgeForeground)
    static let addedTint = Color(nsColor: .systemGreen).opacity(0.14)
    static let removedTint = Color(nsColor: .systemRed).opacity(0.14)

    /// A strong ease-out; the built-in curves are too weak for such short movements.
    static func easeOut(_ duration: TimeInterval) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }
}

private struct AgentEntrance: ViewModifier {
    var offsetY: CGFloat = 0
    var scale: CGFloat = 1
    var delay: TimeInterval = 0
    var duration: TimeInterval = 0.3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasEntered = false

    func body(content: Content) -> some View {
        let isShown = hasEntered || reduceMotion
        content
            .opacity(isShown ? 1 : 0)
            .scaleEffect(isShown ? 1 : scale)
            .offset(y: isShown ? 0 : offsetY)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(AgentChatStyle.easeOut(duration).delay(delay)) { hasEntered = true }
            }
    }
}

// MARK: - Tool Chips

/// An agent run as compact rows that each expand to show what the tool did, then chips for the
/// files it changed, whose diffs show on hover.
struct AgentToolChips: View {
    let run: AgentToolRun

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var isOpen: Bool
    @State private var expandedSteps: Set<AgentToolStep.ID>
    @State private var showsAllDiffs = false
    @State private var showsAllSteps = false
    @State private var isHeaderHovered = false

    private static let maximumWidth: CGFloat = 320

    init(
        run: AgentToolRun,
        isOpen: Bool = true,
        expandedSteps: Set<AgentToolStep.ID> = []
    ) {
        self.run = run
        _isOpen = State(initialValue: isOpen)
        _expandedSteps = State(initialValue: expandedSteps)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isOpen {
                content
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
        .accessibilityIdentifier("sidebar.agent.tools")
    }

    private var header: some View {
        Button {
            withAnimation(reduceMotion ? nil : AgentChatStyle.easeOut(0.3)) { isOpen.toggle() }
        } label: {
            HStack(spacing: 6) {
                AgentDisclosureChevron(isOpen: isOpen)
                Text(run.summary)
                    .font(.system(size: 12.5))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background {
                if isHeaderHovered {
                    RoundedRectangle(cornerRadius: AgentChatStyle.controlRadius)
                        .fill(theme.tertiaryBackground)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHeaderHovered = $0 }
        .padding(.horizontal, -6)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("sidebar.agent.tools.header")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                let foldedCount = run.foldedStepCount
                // Above the steps it folds, so it stays under the pointer as they open below it.
                if foldedCount > 0 {
                    AgentShowMoreStepsRow(count: foldedCount, isExpanded: showsAllSteps) {
                        withAnimation(reduceMotion ? nil : AgentChatStyle.easeOut(0.3)) {
                            showsAllSteps.toggle()
                        }
                    }
                }
                ForEach(run.steps.dropFirst(showsAllSteps ? 0 : foldedCount)) { step in
                    AgentToolStepRow(step: step, isExpanded: expandedBinding(for: step))
                        .modifier(AgentEntrance(offsetY: 8))
                }
            }
            .padding(.top, 6)

            if !run.diffs.isEmpty {
                AgentToolDiffChips(diffs: run.diffs, showsAll: $showsAllDiffs)
                    // Full width, for the divider above: the chips alone only span what they need.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                    .overlay(alignment: .top) {
                        Rectangle().fill(theme.cardBorder).frame(height: 1)
                    }
                    .padding(.top, 10)
            }
        }
    }

    private func expandedBinding(for step: AgentToolStep) -> Binding<Bool> {
        Binding {
            expandedSteps.contains(step.id)
        } set: { isExpanded in
            withAnimation(reduceMotion ? nil : AgentChatStyle.easeOut(0.3)) {
                if isExpanded {
                    expandedSteps.insert(step.id)
                } else {
                    expandedSteps.remove(step.id)
                }
            }
        }
    }
}

private struct AgentDisclosureChevron: View {
    let isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .frame(width: 12, height: 12)
            .rotationEffect(.degrees(isOpen ? 0 : -90))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isOpen)
            .accessibilityHidden(true)
    }
}

// MARK: - Step Row

private struct AgentToolStepRow: View {
    let step: AgentToolStep
    @Binding var isExpanded: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isExpanded.toggle() } label: { row }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .padding(.horizontal, -3)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("sidebar.agent.tools.step")

            if isExpanded {
                detail
                    .transition(.opacity)
            }
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            icon
            Text(step.label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
            AgentToolStepChip(text: step.chip, isMonospaced: AgentToolPresentation.isChipMonospaced(step))
        }
        .frame(height: 28)
        .padding(.horizontal, 3)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: AgentChatStyle.controlRadius)
                    .fill(theme.tertiaryBackground)
            }
        }
        .contentShape(Rectangle())
    }

    /// The tool's icon, or how it ended if that wasn't well, which gives way to a chevron on hover
    /// and while expanded. A running step shows a spinner until then.
    private var icon: some View {
        let showsChevron = isHovered || isExpanded
        return ZStack {
            statusIcon
                .opacity(showsChevron ? 0 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: showsChevron)
            AgentDisclosureChevron(isOpen: isExpanded)
                .opacity(showsChevron ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsChevron)
        }
        .foregroundStyle(AgentChatStyle.mutedInk)
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var statusIcon: some View {
        switch step.status {
        case .running:
            ProgressView().controlSize(.mini)
        case .succeeded:
            Image(systemName: step.icon.systemImage)
                .font(.system(size: 12))
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(AgentChatStyle.removed)
        case .denied, .cancelled, .interrupted:
            Image(systemName: "minus.circle")
                .font(.system(size: 12))
        }
    }

    private func detailStyle(_ tone: AgentToolDetailLine.Tone) -> AnyShapeStyle {
        switch tone {
        case .plain: AnyShapeStyle(.secondary)
        case .added: AnyShapeStyle(AgentChatStyle.added)
        case .removed: AnyShapeStyle(AgentChatStyle.removed)
        }
    }

    private var detail: some View {
        let isMonospaced = AgentToolPresentation.isDetailMonospaced(step)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(step.detail.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line.text)
                    .font(.system(size: 11.5, design: isMonospaced ? .monospaced : .default))
                    .foregroundStyle(detailStyle(line.tone))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minHeight: 18)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            Rectangle().fill(theme.cardBorder).frame(width: 1)
        }
        .padding(.leading, 8)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }
}

/// Folds a long run's earlier steps, laid out like a step row: an icon column, then the label.
private struct AgentShowMoreStepsRow: View {
    let count: Int
    let isExpanded: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isExpanded ? "chevron.up" : "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AgentChatStyle.mutedInk)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text(isExpanded ? "Show Less" : "Show \(count) More")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .padding(.horizontal, 3)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: AgentChatStyle.controlRadius)
                        .fill(theme.tertiaryBackground)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .padding(.horizontal, -3)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("sidebar.agent.tools.moreSteps")
    }
}

private struct AgentToolStepChip: View {
    let text: String
    let isMonospaced: Bool

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11.5, design: isMonospaced ? .monospaced : .default))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
            .background(
                isHovered ? theme.tertiaryBackground : theme.cardStripe,
                in: RoundedRectangle(cornerRadius: AgentChatStyle.chipRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AgentChatStyle.chipRadius)
                    .strokeBorder(theme.cardBorder, lineWidth: 1)
            }
            .onHover { isHovered = $0 }
    }
}

// MARK: - Diff Chips

private struct AgentToolDiffChips: View {
    let diffs: [AgentToolDiff]
    @Binding var showsAll: Bool

    var body: some View {
        let hiddenCount = showsAll ? 0 : max(diffs.count - AgentToolDiff.visibleLimit, 0)
        let visible = diffs.dropLast(hiddenCount)
        FlowRow(spacing: 6) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, diff in
                AgentToolDiffChip(diff: diff)
                    .modifier(AgentEntrance(scale: 0.95, delay: Double(index) * 0.08, duration: 0.25))
            }
            if hiddenCount > 0 {
                AgentShowMoreButton(count: hiddenCount) { showsAll = true }
                    .modifier(AgentEntrance(delay: Double(visible.count) * 0.08))
            }
        }
    }
}

/// A changed file: its name and line counts. Hovering previews the diff; clicking opens it in the
/// diff window. Also shown on an approval card for the change it asks about.
struct AgentToolDiffChip: View {
    let diff: AgentToolDiff

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button {
            AgentDiffPanelPresenter.shared.show(diff)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: diff.file)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                AgentDiffCounts(added: diff.added, removed: diff.removed, spacing: 8)
            }
            .font(.system(size: 11.5, design: .monospaced))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                isHovered ? theme.tertiaryBackground : theme.cardStripe,
                in: RoundedRectangle(cornerRadius: AgentChatStyle.chipRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AgentChatStyle.chipRadius)
                    .strokeBorder(theme.cardBorder, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .tooltip(
            Tooltip(title: diff.file, description: diff.accessibilityDescription, diff: diff),
            showsImmediately: true
        )
        .accessibilityIdentifier("sidebar.agent.tools.diff")
    }
}

/// A diff's "+N −N", in green and red, leaving out the removals when there are none.
struct AgentDiffCounts: View {
    let added: Int
    let removed: Int
    let spacing: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            Text(verbatim: "+\(added)")
                .foregroundStyle(AgentChatStyle.added)
                .accessibilityLabel("\(added) added")
            if removed > 0 {
                Text(verbatim: "−\(removed)")
                    .foregroundStyle(AgentChatStyle.removed)
                    .accessibilityLabel("\(removed) removed")
            }
        }
        .monospacedDigit()
        .fixedSize()
    }
}

private struct AgentShowMoreButton: View {
    let count: Int
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: "+\(count) more")
                .font(.system(size: 11.5, design: .monospaced))
                .underline(isHovered)
                .foregroundStyle(isHovered ? AnyShapeStyle(.secondary) : AnyShapeStyle(AgentChatStyle.mutedInk))
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("sidebar.agent.tools.more")
    }
}

/// The diff shown while the pointer is on a file's chip, in the tooltip panel
/// (`TooltipPresenter.show(_:)`).
struct AgentDiffPreview: View {
    static let width: CGFloat = 288

    let diff: AgentToolDiff
    let cornerRadius: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: diff.file)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                AgentDiffCounts(added: diff.added, removed: diff.removed, spacing: 6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(diff.lines.enumerated()), id: \.offset) { _, line in
                    row(line)
                }
            }
            .padding(.vertical, 4)
        }
        .font(.system(size: 11, design: .monospaced))
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .accessibilityIdentifier("sidebar.agent.tools.diffPreview")
    }

    private func row(_ line: AgentToolDiff.Line) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: line.tone.marker)
                .frame(width: 12, alignment: .leading)
            Text(verbatim: line.text)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(foreground(line.tone))
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .padding(.horizontal, 10)
        .background(background(line.tone))
    }

    private func foreground(_ tone: AgentToolDiff.Tone) -> AnyShapeStyle {
        switch tone {
        case .added: AnyShapeStyle(AgentChatStyle.added)
        case .removed: AnyShapeStyle(AgentChatStyle.removed)
        case .context: AnyShapeStyle(.secondary)
        }
    }

    private func background(_ tone: AgentToolDiff.Tone) -> Color {
        switch tone {
        case .added: AgentChatStyle.addedTint
        case .removed: AgentChatStyle.removedTint
        case .context: .clear
        }
    }
}
