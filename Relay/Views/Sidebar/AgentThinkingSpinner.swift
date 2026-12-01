import SwiftUI

/// How the spinner's 3×3 grid of cells animates: a comet lapping the grid's edge, around a center
/// cell that stays off. The cycle is shorter than a lap, so two fronts are in flight at once.
nonisolated enum AgentSpinnerPattern {
    static let dimOpacity = 0.15
    /// A cell that isn't part of the pattern.
    static let unusedOpacity = 0.07

    /// When each cell starts its cycle, row by row, or nil for a cell that isn't part of the pattern.
    static let delays: [TimeInterval?] = (0..<9).map { index in
        [0, 1, 2, 5, 8, 7, 6, 3].firstIndex(of: index).map { Double($0) * 0.11 }
    }

    static let cycle: TimeInterval = 0.95

    /// A cell's opacity `elapsed` seconds in: dim until its delay has passed, then up by 18% of the
    /// cycle, lit until 42%, and back down by 62%.
    static func opacity(elapsed: TimeInterval, delay: TimeInterval?, cycle: TimeInterval) -> Double {
        guard let delay else { return unusedOpacity }
        guard elapsed >= delay else { return dimOpacity }
        let phase = (elapsed - delay).truncatingRemainder(dividingBy: cycle) / cycle
        func eased(_ progress: Double) -> Double { UnitCurve.easeInOut.value(at: progress) }
        switch phase {
        case ..<0.18:
            return dimOpacity + (1 - dimOpacity) * eased(phase / 0.18)
        case ..<0.42:
            return 1
        case ..<0.62:
            return 1 - (1 - dimOpacity) * eased((phase - 0.42) / 0.2)
        default:
            return dimOpacity
        }
    }

    /// A cell's opacity when Reduce Motion freezes the grid.
    static func frozenOpacity(delay: TimeInterval?) -> Double {
        delay == nil ? unusedOpacity : dimOpacity
    }
}

/// The label's sheen and the timer's text, kept apart from the views so they can be tested.
nonisolated enum AgentSpinnerText {
    private static let shimmerCycle: TimeInterval = 1.4
    /// How far the sheen reaches either side of its center, as a fraction of the label's width.
    static let shimmerReach = 0.3

    /// Where the sheen's center is along the label, sweeping from half a width before it to half
    /// a width past it, so one pass has left before the next arrives.
    static func shimmerCenter(elapsed: TimeInterval) -> Double {
        let progress = max(elapsed, 0).truncatingRemainder(dividingBy: shimmerCycle) / shimmerCycle
        return -0.5 + 2 * progress
    }

    /// "4.2s", then "1m 3.4s". Whole tenths are counted first so rounding can't show "1m 60.0s".
    static func elapsed(_ seconds: TimeInterval) -> String {
        let tenths = Int(max(seconds, 0) * 10)
        let tenth = tenths % 10
        guard tenths >= 600 else { return "\(tenths / 10).\(tenth)s" }
        return "\(tenths / 600)m \((tenths % 600) / 10).\(tenth)s"
    }
}

/// Shows the agent is working: an animated grid, a shimmering label and the time so far. Reduce
/// Motion freezes the grid and the shimmer; the timer still ticks.
struct AgentThinkingSpinner: View {
    var label = "Thinking"
    /// When the work began, so the timer survives the view being rebuilt.
    let startedAt: Date

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            AgentSpinnerGrid(startedAt: startedAt, isFrozen: reduceMotion)
            shimmeringLabel
            TimelineView(.periodic(from: startedAt, by: 0.1)) { timeline in
                Text(verbatim: AgentSpinnerText.elapsed(timeline.date.timeIntervalSince(startedAt)))
                    .font(.system(size: 12, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(AgentChatStyle.mutedInk)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("sidebar.agent.thinking")
    }

    private var shimmeringLabel: some View {
        TimelineView(.animation(minimumInterval: AgentChatStyle.frameInterval, paused: reduceMotion)) { timeline in
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(labelStyle(at: timeline.date))
        }
    }

    private func labelStyle(at date: Date) -> AnyShapeStyle {
        if reduceMotion { return AnyShapeStyle(.secondary) }
        let center = AgentSpinnerText.shimmerCenter(elapsed: date.timeIntervalSince(startedAt))
        return AnyShapeStyle(LinearGradient(
            colors: [AgentChatStyle.mutedInk, .primary, AgentChatStyle.mutedInk],
            startPoint: UnitPoint(x: center - AgentSpinnerText.shimmerReach, y: 0.5),
            endPoint: UnitPoint(x: center + AgentSpinnerText.shimmerReach, y: 0.5)
        ))
    }
}

private struct AgentSpinnerGrid: View {
    let startedAt: Date
    let isFrozen: Bool

    private static let cellSize: CGFloat = 4
    private static let gap: CGFloat = 1.5
    private static let side = cellSize * 3 + gap * 2

    var body: some View {
        TimelineView(.animation(minimumInterval: AgentChatStyle.frameInterval, paused: isFrozen)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(startedAt)
            Canvas { context, _ in
                for (index, delay) in AgentSpinnerPattern.delays.enumerated() {
                    let rect = CGRect(
                        x: CGFloat(index % 3) * (Self.cellSize + Self.gap),
                        y: CGFloat(index / 3) * (Self.cellSize + Self.gap),
                        width: Self.cellSize,
                        height: Self.cellSize
                    )
                    var cell = context
                    cell.opacity = isFrozen
                        ? AgentSpinnerPattern.frozenOpacity(delay: delay)
                        : AgentSpinnerPattern.opacity(elapsed: elapsed, delay: delay, cycle: AgentSpinnerPattern.cycle)
                    cell.fill(Path(roundedRect: rect, cornerRadius: 1), with: .foreground)
                }
            }
        }
        .frame(width: Self.side, height: Self.side)
        .foregroundStyle(.primary)
        .accessibilityHidden(true)
    }
}
