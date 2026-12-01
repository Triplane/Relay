import AppKit
import SwiftUI

/// The text of a tooltip: a title, with an optional badge right after it, a shortcut beside it
/// and a description below.
struct Tooltip: Equatable {
    var title: String
    var description: String?
    var shortcutAside: String?
    /// Shown in place of the title when set: a path of labelled icons, separated by "›".
    var segments: [Segment] = []
    /// Draws the title in the semibold title weight; off for plain, label-like tooltips.
    var isTitleBold: Bool = true
    /// Shown right after the title, like the badge on the tab or control the tooltip belongs to.
    /// Ignored when `segments` are set.
    var badge: Badge? = nil
    /// Shown in place of everything else: a file's changes, previewed from its chip in the Agent
    /// sidebar. The title and description still reach VoiceOver.
    var diff: AgentToolDiff? = nil

    enum Badge: Equatable {
        /// A number in a capsule.
        case count(Int)
        /// Short text in a capsule, such as a duration.
        case text(String)
        /// A dot, for something that is set.
        case dot

        /// The capsule's text; nil for a dot.
        var capsuleText: String? {
            switch self {
            case .count(let count): String(count)
            case .text(let text): text
            case .dot: nil
            }
        }
    }

    /// One step of a path tooltip, such as a workspace or folder.
    struct Segment: Equatable {
        var title: String
        var systemImage: String? = nil
        var iconColor: Color? = nil
    }
}

extension View {
    /// Shows a tooltip on the tooltip material after the pointer rests on this view, in place
    /// of `.help(_:)`. Meant for buttons; clicks pass straight through to the view.
    /// `showsImmediately` skips the resting delay, for small labels where waiting would feel slow.
    /// `isEnabled` false hides the tooltip, e.g. while the button's own popover is open.
    func tooltip(
        _ title: String,
        description: String? = nil,
        shortcutAside: String? = nil,
        showsImmediately: Bool = false,
        isEnabled: Bool = true
    ) -> some View {
        tooltip(
            Tooltip(title: title, description: description, shortcutAside: shortcutAside),
            showsImmediately: showsImmediately,
            isEnabled: isEnabled
        )
    }

    func tooltip(_ tooltip: Tooltip, showsImmediately: Bool = false, isEnabled: Bool = true) -> some View {
        modifier(TooltipModifier(tooltip: tooltip, showsImmediately: showsImmediately, isEnabled: isEnabled))
    }
}

private struct TooltipModifier: ViewModifier {
    let tooltip: Tooltip
    let showsImmediately: Bool
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content
            // Behind the content so SwiftUI hover and clicks still reach it; the tracking
            // area fires by geometry regardless.
            .background {
                TooltipHoverView(tooltip: tooltip, showsImmediately: showsImmediately, isEnabled: isEnabled)
            }
            .accessibilityHint(tooltip.description ?? "")
    }
}

private struct TooltipHoverView: NSViewRepresentable {
    let tooltip: Tooltip
    let showsImmediately: Bool
    let isEnabled: Bool

    func makeNSView(context: Context) -> TooltipTrackingNSView {
        let view = TooltipTrackingNSView(tooltip: tooltip, showsImmediately: showsImmediately)
        view.isTooltipEnabled = isEnabled
        return view
    }

    func updateNSView(_ nsView: TooltipTrackingNSView, context: Context) {
        nsView.tooltip = tooltip
        nsView.showsImmediately = showsImmediately
        nsView.isTooltipEnabled = isEnabled
        nsView.tooltipBackground = context.environment.theme.windowBackground
    }

    static func dismantleNSView(_ nsView: TooltipTrackingNSView, coordinator: ()) {
        nsView.dismissTooltip()
    }
}

// MARK: - Placement and Timing

enum TooltipPlacement {
    static let margin: CGFloat = 8
    static let gap: CGFloat = 6

    static func origin(
        anchor: CGRect,
        tooltipSize: CGSize,
        within windowFrame: CGRect
    ) -> CGPoint {
        let safeFrame = windowFrame.insetBy(dx: margin, dy: margin)
        let maximumX = max(safeFrame.minX, safeFrame.maxX - tooltipSize.width)
        let centeredX = anchor.midX - tooltipSize.width / 2
        let x = min(max(centeredX, safeFrame.minX), maximumX)

        let preferredY = anchor.maxY + gap
        let y: CGFloat
        if preferredY + tooltipSize.height <= safeFrame.maxY {
            y = preferredY
        } else {
            let belowY = anchor.minY - gap - tooltipSize.height
            y = max(safeFrame.minY, min(belowY, safeFrame.maxY - tooltipSize.height))
        }

        return CGPoint(x: x, y: y)
    }
}

enum TooltipTiming {
    /// How long the pointer has to rest on a view before its tooltip appears.
    static let showDelay: TimeInterval = 1.0
    /// Like native tooltips, moving onto another view shortly after one hid shows its
    /// tooltip straight away.
    static let warmInterval: TimeInterval = 0.5

    static func delay(sinceLastHide: TimeInterval?) -> TimeInterval {
        guard let sinceLastHide, sinceLastHide < warmInterval else { return showDelay }
        return 0
    }
}

// MARK: - Presenter

@MainActor
final class TooltipPresenter {
    static let shared = TooltipPresenter()

    private static let cornerRadius: CGFloat = 12
    private static let horizontalPadding: CGFloat = 12
    private static let shortcutSpacing: CGFloat = 24
    static let iconWidth: CGFloat = 16
    static let iconSpacing: CGFloat = 6
    static let badgeSpacing: CGFloat = 6
    static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    static let badgeHorizontalPadding: CGFloat = 4.5
    static let dotDiameter: CGFloat = 7
    static let segmentSeparator = "›"
    private static let maximumDescriptionWidth: CGFloat = 200
    private static let maximumTextWidth: CGFloat = 320
    private static let maximumPathWidth: CGFloat = 560
    private static let maximumDiagnosticWidth: CGFloat = 420

    private let panel = FloatingPanel(material: .toolTip, cornerRadius: TooltipPresenter.cornerRadius)
    private var activeOwner: UUID?
    private var lastHide: Date?
    private(set) var isVisible = false

    /// How long a view that the pointer just entered should wait before showing its tooltip.
    var showDelay: TimeInterval {
        if isVisible { return 0 }
        return TooltipTiming.delay(sinceLastHide: lastHide.map { Date().timeIntervalSince($0) })
    }

    func show(
        _ tooltip: Tooltip,
        anchorScreenRect: CGRect,
        in window: NSWindow,
        appearance: NSAppearance,
        background: NSColor? = nil,
        owner: UUID
    ) {
        if let diff = tooltip.diff {
            show(
                AgentDiffPreview(diff: diff, cornerRadius: Self.cornerRadius),
                width: min(AgentDiffPreview.width, window.frame.width - TooltipPlacement.margin * 2),
                anchorScreenRect: anchorScreenRect,
                in: window,
                appearance: appearance,
                background: background,
                owner: owner
            )
            return
        }
        let width = Self.panelWidth(for: tooltip, within: window.frame.width - TooltipPlacement.margin * 2)
        show(
            TooltipContent(tooltip: tooltip, cornerRadius: Self.cornerRadius),
            width: width,
            anchorScreenRect: anchorScreenRect,
            in: window,
            appearance: appearance,
            background: background,
            owner: owner
        )
    }

    /// Shows a code editor diagnostic's message, wrapped to at most `maximumDiagnosticWidth`.
    func show(
        diagnostic message: String,
        anchorScreenRect: CGRect,
        in window: NSWindow,
        appearance: NSAppearance,
        background: NSColor? = nil,
        owner: UUID
    ) {
        let contentWidth = DiagnosticTooltipContent.iconSize + Self.iconSpacing
            + Self.textWidth(message, font: DiagnosticTooltipContent.font)
        let width = max(1, min(
            min(contentWidth, Self.maximumDiagnosticWidth) + Self.horizontalPadding * 2,
            window.frame.width - TooltipPlacement.margin * 2
        ))
        show(
            DiagnosticTooltipContent(message: message, cornerRadius: Self.cornerRadius),
            width: width,
            anchorScreenRect: anchorScreenRect,
            in: window,
            appearance: appearance,
            background: background,
            owner: owner
        )
    }

    private func show(
        _ content: some View,
        width: CGFloat,
        anchorScreenRect: CGRect,
        in window: NSWindow,
        appearance: NSAppearance,
        background: NSColor?,
        owner: UUID
    ) {
        let hostingView = NSHostingView(rootView: content.frame(width: width))
        let size = CGSize(width: width, height: ceil(hostingView.fittingSize.height))
        let origin = TooltipPlacement.origin(
            anchor: anchorScreenRect,
            tooltipSize: size,
            within: window.frame
        )
        activeOwner = owner
        isVisible = true
        panel.show(
            frame: CGRect(origin: origin, size: size),
            over: window,
            appearance: appearance,
            background: background,
            content: hostingView
        )
    }

    func isShowing(owner: UUID) -> Bool {
        isVisible && activeOwner == owner
    }

    func dismiss(owner: UUID) {
        guard activeOwner == owner else { return }
        activeOwner = nil
        if isVisible {
            lastHide = Date()
        }
        isVisible = false
        panel.hide()
    }

    func updateAppearance(_ appearance: NSAppearance, owner: UUID) {
        guard activeOwner == owner else { return }
        panel.follow(appearance)
    }

    /// Changes the fill of the showing tooltip, as the theme of the view it belongs to changes.
    func updateBackground(_ background: NSColor?, owner: UUID) {
        guard activeOwner == owner else { return }
        panel.fill(with: background)
    }

    private static func panelWidth(for tooltip: Tooltip, within availableWidth: CGFloat) -> CGFloat {
        let titleFont = NSFont.systemFont(ofSize: 13, weight: tooltip.isTitleBold ? .semibold : .regular)
        var titleRowWidth: CGFloat
        if tooltip.segments.isEmpty {
            titleRowWidth = textWidth(tooltip.title, font: titleFont)
            if let badge = tooltip.badge {
                titleRowWidth += badgeSpacing + (badge.capsuleText.map {
                    textWidth($0, font: badgeFont) + badgeHorizontalPadding * 2
                } ?? dotDiameter)
            }
        } else {
            // Every icon, label and separator, with the row's spacing between each.
            var pieces: [CGFloat] = []
            for (index, segment) in tooltip.segments.enumerated() {
                if index > 0 { pieces.append(textWidth(segmentSeparator, font: titleFont)) }
                if segment.systemImage != nil { pieces.append(iconWidth) }
                pieces.append(textWidth(segment.title, font: titleFont))
            }
            titleRowWidth = pieces.reduce(0, +) + iconSpacing * CGFloat(pieces.count - 1)
        }
        if let shortcut = tooltip.shortcutAside {
            titleRowWidth += shortcutSpacing + textWidth(shortcut, font: .systemFont(ofSize: 13, weight: .medium))
        }
        var contentWidth = titleRowWidth
        if let description = tooltip.description {
            let descriptionWidth = textWidth(description, font: .systemFont(ofSize: 12))
            contentWidth = max(contentWidth, min(descriptionWidth, maximumDescriptionWidth))
        }
        // A path stays on one line, so it may run wider than wrapped text.
        let maximumWidth = tooltip.segments.isEmpty ? maximumTextWidth : maximumPathWidth
        let width = min(contentWidth, maximumWidth) + horizontalPadding * 2
        return max(1, min(width, availableWidth))
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }
}

private struct TooltipContent: View {
    let tooltip: Tooltip
    let cornerRadius: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: TooltipPresenter.iconSpacing) {
                    if tooltip.segments.isEmpty {
                        HStack(spacing: TooltipPresenter.badgeSpacing) {
                            Text(tooltip.title)
                            if let badge = tooltip.badge {
                                TooltipBadge(badge: badge)
                            }
                        }
                    } else {
                        ForEach(Array(tooltip.segments.enumerated()), id: \.offset) { index, segment in
                            if index > 0 {
                                Text(TooltipPresenter.segmentSeparator)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            if let systemImage = segment.systemImage {
                                Image(systemName: systemImage)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(segment.iconColor ?? .secondary)
                                    .frame(width: TooltipPresenter.iconWidth)
                                    .accessibilityHidden(true)
                            }
                            Text(segment.title)
                        }
                    }
                }
                .font(.system(size: 13, weight: tooltip.isTitleBold ? .semibold : .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

                if let shortcut = tooltip.shortcutAside {
                    Text(shortcut)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.8))
                }
            }

            if let description = tooltip.description {
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tooltip")
    }
}

/// A code editor diagnostic: the gutter's error badge beside the message, which wraps.
private struct DiagnosticTooltipContent: View {
    static let font = NSFont.systemFont(ofSize: 13)
    static let iconSize: CGFloat = 16

    let message: String
    let cornerRadius: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: TooltipPresenter.iconSpacing) {
            Image(systemName: CodeDiagnosticBadge.symbolName)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color(nsColor: CodeDiagnosticBadge.color))
                .font(.system(size: 13, weight: .bold))
                .frame(width: Self.iconSize)
                .accessibilityHidden(true)

            Text(message)
                .font(Font(Self.font))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(message)")
        .accessibilityIdentifier("code-editor-diagnostic-tooltip")
    }
}

/// A tooltip's badge, drawn like the tabs' count, duration and dot badges.
private struct TooltipBadge: View {
    let badge: Tooltip.Badge

    var body: some View {
        if let text = badge.capsuleText {
            Text(text)
                .font(Font(TooltipPresenter.badgeFont))
                .padding(.horizontal, TooltipPresenter.badgeHorizontalPadding)
                .padding(.vertical, 1)
                .background(Capsule().fill(.primary.opacity(0.15)))
        } else {
            Circle()
                .fill(.primary.opacity(0.6))
                .frame(width: TooltipPresenter.dotDiameter, height: TooltipPresenter.dotDiameter)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Hover Tracking

@MainActor
final class TooltipTrackingNSView: HoverTracker {
    var tooltip: Tooltip {
        didSet {
            guard tooltip != oldValue, presenter.isShowing(owner: owner) else { return }
            showTooltip()
        }
    }

    var showsImmediately: Bool
    /// Fills the tooltip in place of the tooltip material: the theme's window background, or nil
    /// for the material (the System themes, and sheets).
    var tooltipBackground: NSColor? {
        didSet {
            guard tooltipBackground != oldValue else { return }
            presenter.updateBackground(tooltipBackground, owner: owner)
        }
    }

    /// While false the tooltip never shows, and one already showing is hidden.
    var isTooltipEnabled = true {
        didSet {
            if !isTooltipEnabled { dismissTooltip() }
        }
    }

    private let owner = UUID()
    private let presenter: TooltipPresenter
    /// Set by a click, key press or scroll; the tooltip stays away until the pointer leaves.
    private var isSuppressed = false
    private var pendingShow: Task<Void, Never>?

    init(tooltip: Tooltip, showsImmediately: Bool = false) {
        self.tooltip = tooltip
        self.showsImmediately = showsImmediately
        self.presenter = .shared
        // Popovers aren't always key, so immediate tooltips (used in them) track in any window
        // of the active app.
        super.init(
            activation: showsImmediately ? .activeInActiveApp : .activeInKeyWindow,
            monitoredEvents: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        pendingShow?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        presenter.updateAppearance(effectiveAppearance, owner: owner)
    }

    override func hoverBegan(at windowPoint: NSPoint) {
        isSuppressed = false
        scheduleShow()
    }

    override func hoverEnded() {
        isSuppressed = false
        dismissTooltip()
    }

    /// A click, key press or scroll hides the tooltip until the pointer leaves.
    override func hoverObserved(_ event: NSEvent) {
        isSuppressed = true
        dismissTooltip()
    }

    func dismissTooltip() {
        pendingShow?.cancel()
        pendingShow = nil
        presenter.dismiss(owner: owner)
    }

    private func scheduleShow() {
        pendingShow?.cancel()
        let delay = showsImmediately ? 0 : presenter.showDelay
        guard delay > 0 else {
            showTooltip()
            return
        }
        pendingShow = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.showTooltip()
        }
    }

    private func showTooltip() {
        pendingShow = nil
        guard isHovering, !isSuppressed, isTooltipEnabled, let window, window.isVisible else { return }
        presenter.show(
            tooltip,
            anchorScreenRect: window.convertToScreen(convert(bounds, to: nil)),
            in: window,
            appearance: effectiveAppearance,
            background: tooltipBackground,
            owner: owner
        )
    }
}
