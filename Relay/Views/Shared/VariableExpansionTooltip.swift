import AppKit
import SwiftUI

struct VariableTooltipContext {
    let resolver: VariableResolver
    let presenter: VariableTooltipPresenter
}

private struct VariableTooltipContextKey: EnvironmentKey {
    static let defaultValue: VariableTooltipContext? = nil
}

extension EnvironmentValues {
    var variableTooltipContext: VariableTooltipContext? {
        get { self[VariableTooltipContextKey.self] }
        set { self[VariableTooltipContextKey.self] = newValue }
    }
}

extension View {
    func variableExpansionTooltip(for text: String) -> some View {
        modifier(VariableExpansionTooltipModifier(text: text))
    }
}

private struct VariableExpansionTooltipModifier: ViewModifier {
    let text: String
    @Environment(\.variableTooltipContext) private var context

    func body(content: Content) -> some View {
        content.overlay {
            if let context {
                VariableHoverTrackingView(text: text, context: context)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct VariableHoverTrackingView: NSViewRepresentable {
    let text: String
    let context: VariableTooltipContext

    func makeNSView(context: Context) -> VariableHoverTrackingNSView {
        VariableHoverTrackingNSView(
            text: text,
            resolver: self.context.resolver,
            presenter: self.context.presenter
        )
    }

    func updateNSView(_ nsView: VariableHoverTrackingNSView, context: Context) {
        nsView.update(text: text, resolver: self.context.resolver, presenter: self.context.presenter)
        nsView.tooltipBackground = context.environment.theme.windowBackground
    }

    static func dismantleNSView(_ nsView: VariableHoverTrackingNSView, coordinator: ()) {
        nsView.dismissTooltip()
    }
}

@MainActor
final class VariableTooltipPresenter {
    // Matches `TooltipPresenter`, so variable previews look like Relay's other tooltips.
    private static let cornerRadius: CGFloat = 12
    private static let horizontalPadding: CGFloat = 12
    private static let iconWidth: CGFloat = 16
    private static let spacing: CGFloat = 6
    private static let maximumWidth: CGFloat = 420

    private let panel = FloatingPanel(material: .toolTip, cornerRadius: VariableTooltipPresenter.cornerRadius)
    private var activeOwner: UUID?
    private(set) var isVisible = false
    /// What's showing, so a secret can be shown again revealed or masked as Option changes.
    private var shown: (
        match: VariableResolver.Match,
        anchorScreenRect: CGRect,
        appearance: NSAppearance,
        background: NSColor?,
        revealsSecrets: Bool
    )?
    private var modifierMonitor: Any?

    /// A secret's value is masked unless Option is held down.
    private static var optionIsDown: Bool {
        NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.option)
    }

    func show(
        match: VariableResolver.Match,
        anchorScreenRect: CGRect,
        in window: NSWindow,
        appearance: NSAppearance,
        background: NSColor? = nil,
        owner: UUID
    ) {
        let revealsSecrets = Self.optionIsDown
        let availableWidth = max(1, window.frame.width - TooltipPlacement.margin * 2)
        let width = min(
            Self.maximumWidth,
            availableWidth,
            Self.contentWidth(for: match, revealingSecrets: revealsSecrets) + Self.horizontalPadding * 2
        )

        let hostingView = NSHostingView(rootView: VariableTooltipContent(
            match: match,
            revealsSecrets: revealsSecrets,
            cornerRadius: Self.cornerRadius
        )
        .frame(width: width))
        let size = CGSize(width: width, height: ceil(hostingView.fittingSize.height))
        let origin = TooltipPlacement.origin(
            anchor: anchorScreenRect,
            tooltipSize: size,
            within: window.frame
        )
        activeOwner = owner
        isVisible = true
        shown = (match, anchorScreenRect, appearance, background, revealsSecrets)
        startWatchingModifiers()
        panel.show(
            frame: CGRect(origin: origin, size: size),
            over: window,
            appearance: appearance,
            background: background,
            content: hostingView
        )
    }

    isolated deinit {
        stopWatchingModifiers()
    }

    private func startWatchingModifiers() {
        guard modifierMonitor == nil else { return }
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.modifiersDidChange()
            return event
        }
    }

    private func stopWatchingModifiers() {
        if let modifierMonitor {
            NSEvent.removeMonitor(modifierMonitor)
            self.modifierMonitor = nil
        }
    }

    private func modifiersDidChange() {
        guard isVisible,
              let shown, shown.match.isSecret, shown.revealsSecrets != Self.optionIsDown,
              let activeOwner, let parentWindow = panel.parent
        else { return }
        show(
            match: shown.match,
            anchorScreenRect: shown.anchorScreenRect,
            in: parentWindow,
            appearance: shown.appearance,
            background: shown.background,
            owner: activeOwner
        )
    }

    /// The widest line, unwrapped: the icon and source, then `name: value`, then for a dynamic
    /// variable its description (which wraps at the maximum width).
    private static func contentWidth(for match: VariableResolver.Match, revealingSecrets: Bool) -> CGFloat {
        let sourceWidth = iconWidth + spacing + textWidth(match.scope.title, font: .systemFont(ofSize: 12))
        let displayedValueWidth = if match.isSecret, !revealingSecrets {
            ceil(NSAttributedString(
                string: VariableTooltipContent.mask(for: match.value),
                attributes: VariableTooltipContent.maskAttributes
            ).size().width) + 1
        } else {
            textWidth(VariableTooltipContent.displayedValue(for: match), font: .systemFont(ofSize: 13))
        }
        let valueWidth = textWidth("\(match.name): ", font: .systemFont(ofSize: 13, weight: .semibold))
            + displayedValueWidth
        let noteWidth = VariableTooltipContent.dynamicNote(for: match).map { textWidth($0, font: .systemFont(ofSize: 11)) } ?? 0
        return max(sourceWidth, valueWidth, noteWidth)
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    func dismiss(owner: UUID) {
        guard activeOwner == owner else { return }
        dismiss()
    }

    func updateAppearance(_ appearance: NSAppearance, owner: UUID) {
        guard activeOwner == owner else { return }
        panel.follow(appearance)
    }

    /// Changes the fill of the showing tooltip, as the theme of the view it belongs to changes.
    func updateBackground(_ background: NSColor?, owner: UUID) {
        guard activeOwner == owner else { return }
        shown?.background = background
        panel.fill(with: background)
    }

    func dismiss() {
        activeOwner = nil
        isVisible = false
        shown = nil
        stopWatchingModifiers()
        panel.hide()
    }
}

private struct VariableTooltipContent: View {
    let match: VariableResolver.Match
    let revealsSecrets: Bool
    let cornerRadius: CGFloat

    /// A masked secret's dots, one per character, sized and spaced like a secure field's beside
    /// 13pt text: 6pt across, 8pt apart, centred on the lowercase letters.
    static let maskFontSize: CGFloat = 7
    static let maskKerning: CGFloat = 1
    static let maskBaselineOffset: CGFloat = 2

    static func mask(for value: String) -> String {
        String(repeating: "\u{25CF}", count: value.count)
    }

    static var maskAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: maskFontSize), .kern: maskKerning, .baselineOffset: maskBaselineOffset]
    }

    private var valueText: Text {
        guard match.isSecret, !revealsSecrets else { return Text(Self.displayedValue(for: match)) }
        return Text(Self.mask(for: match.value))
            .font(.system(size: Self.maskFontSize))
            .kerning(Self.maskKerning)
            .baselineOffset(Self.maskBaselineOffset)
    }

    /// A dynamic variable has no value until it's sent, so it shows an example.
    static func displayedValue(for match: VariableResolver.Match) -> String {
        match.scope == .dynamic ? "e.g. \(match.value)" : match.value
    }

    /// What a dynamic variable generates, below its example.
    static func dynamicNote(for match: VariableResolver.Match) -> String? {
        guard match.scope == .dynamic, let entry = DynamicVariableCatalog.entry(named: match.name) else { return nil }
        return "\(entry.summary) A new value is generated each time the request is sent."
    }

    var body: some View {
        // Two sections split by a full-width hairline, like Xcode's completion popover: the source
        // above, and the variable and its value below on a faintly tinted background. The tint is
        // the primary colour at low opacity, so it lifts the material in dark mode and shades it in
        // light mode, as Xcode's documentation section does.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: match.scope.systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(match.scope.iconColor)
                    .frame(width: 16)
                    .accessibilityHidden(true)

                Text(match.scope.title)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(match.scope.accessibilityDescription)

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("\(Text("\(match.name):").fontWeight(.semibold)) \(valueText)")
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let note = Self.dynamicNote(for: match) {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 9)
            .background(Color.primary.opacity(0.05))
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("variableExpansionTooltip")
    }
}

/// Shows the tooltip for the `{{variable}}` under the pointer in the text input it overlays.
///
/// It works from its tracking area's own moves, plus drags while hovering (a drag goes to the view
/// the mouse went down in, not to a tracking area), and finds the input by geometry alone rather
/// than hit-testing the window, which runs SwiftUI's hit-testing for every move.
@MainActor
final class VariableHoverTrackingNSView: HoverTracker {
    private let owner = UUID()
    private var trackedText: String
    private var resolver: VariableResolver
    private var presenter: VariableTooltipPresenter
    private var hoveredMatch: VariableResolver.Match?
    /// Fills the tooltip in place of the tooltip material: the theme's window background, or nil
    /// for the material (the System themes, and sheets).
    var tooltipBackground: NSColor? {
        didSet {
            guard tooltipBackground != oldValue else { return }
            presenter.updateBackground(tooltipBackground, owner: owner)
        }
    }

    init(text: String, resolver: VariableResolver, presenter: VariableTooltipPresenter) {
        self.trackedText = text
        self.resolver = resolver
        self.presenter = presenter
        super.init(tracksMovement: true, monitoredEvents: .leftMouseDragged)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        presenter.updateAppearance(effectiveAppearance, owner: owner)
    }

    func update(text: String, resolver: VariableResolver, presenter: VariableTooltipPresenter) {
        if trackedText != text || !self.resolver.resolvesLike(resolver) || self.presenter !== presenter {
            dismissTooltip()
        }
        trackedText = text
        self.resolver = resolver
        self.presenter = presenter
    }

    override func hoverBegan(at windowPoint: NSPoint) {
        hoverMoved(to: windowPoint)
    }

    override func hoverMoved(to windowPoint: NSPoint) {
        guard let window else { return }
        processMouseMovement(at: windowPoint, in: window)
    }

    override func hoverObserved(_ event: NSEvent) {
        hoverMoved(to: event.locationInWindow)
    }

    override func hoverEnded() {
        dismissTooltip()
    }

    func processMouseMovement(at windowPoint: NSPoint, in window: NSWindow) {
        guard self.window === window else { return }
        let localPoint = convert(windowPoint, from: nil)
        guard visibleRect.contains(localPoint) else {
            dismissTooltip()
            return
        }

        guard let input = textInput(at: windowPoint),
              let result = hoverResult(for: input, at: windowPoint) else {
            dismissTooltip()
            return
        }

        guard hoveredMatch != result.match else { return }
        hoveredMatch = result.match
        presenter.show(
            match: result.match,
            anchorScreenRect: window.convertToScreen(result.anchorWindowRect),
            in: window,
            appearance: effectiveAppearance,
            background: tooltipBackground,
            owner: owner
        )
    }

    func dismissTooltip() {
        hoveredMatch = nil
        presenter.dismiss(owner: owner)
    }

    /// The text input under the pointer showing `trackedText`. The search starts at the window's
    /// frame view rather than its content view, because toolbar items (such as the URL bar) live in
    /// the titlebar, which isn't under the content view.
    private func textInput(at windowPoint: NSPoint) -> NSView? {
        guard let window, let root = AppKitIntrospection.frameView(of: window) ?? window.contentView else { return nil }
        return matchingTextInput(in: root, at: windowPoint)
    }

    private func matchingTextInput(in view: NSView, at windowPoint: NSPoint) -> NSView? {
        guard !view.isHidden, view.alphaValue > 0 else { return nil }
        let localPoint = view.convert(windowPoint, from: nil)
        guard view.bounds.contains(localPoint) else { return nil }

        for subview in view.subviews.reversed() {
            if let match = matchingTextInput(in: subview, at: windowPoint) {
                return match
            }
        }

        if let textView = view as? NSTextView, textView.string == trackedText {
            return textView
        }
        if let textField = view as? NSTextField, textField.stringValue == trackedText {
            return textField
        }
        return nil
    }

    private func hoverResult(for input: NSView, at windowPoint: NSPoint) -> HoverResult? {
        if let textView = input as? NSTextView {
            return hoverResult(in: textView, at: windowPoint)
        }
        if let textField = input as? NSTextField {
            if let editor = textField.currentEditor() as? NSTextView {
                return hoverResult(in: editor, at: windowPoint)
            }
            return hoverResult(in: textField, at: windowPoint)
        }
        return nil
    }

    private func hoverResult(in textView: NSTextView, at windowPoint: NSPoint) -> HoverResult? {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              layoutManager.numberOfGlyphs > 0 else { return nil }

        let localPoint = textView.convert(windowPoint, from: nil)
        let containerOrigin = textView.textContainerOrigin
        let containerPoint = NSPoint(
            x: localPoint.x - containerOrigin.x,
            y: localPoint.y - containerOrigin.y
        )
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }

        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard glyphRect.insetBy(dx: -1, dy: -1).contains(containerPoint) else { return nil }

        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard let match = resolver.match(atUTF16Offset: characterIndex, in: textView.string) else {
            return nil
        }

        let tokenGlyphRange = layoutManager.glyphRange(
            forCharacterRange: match.range,
            actualCharacterRange: nil
        )
        var tokenRect = layoutManager.boundingRect(forGlyphRange: tokenGlyphRange, in: textContainer)
        tokenRect.origin.x += containerOrigin.x
        tokenRect.origin.y += containerOrigin.y
        return HoverResult(match: match, anchorWindowRect: textView.convert(tokenRect, to: nil))
    }

    private func hoverResult(in textField: NSTextField, at windowPoint: NSPoint) -> HoverResult? {
        guard !textField.stringValue.isEmpty else { return nil }
        let drawingRect = textField.cell?.drawingRect(forBounds: textField.bounds) ?? textField.bounds
        guard drawingRect.width > 0, drawingRect.height > 0 else { return nil }

        let attributedText = NSMutableAttributedString(attributedString: textField.attributedStringValue)
        let fullRange = NSRange(location: 0, length: attributedText.length)
        if attributedText.length > 0 {
            attributedText.addAttribute(
                .font,
                value: textField.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                range: fullRange
            )
        }

        let storage = NSTextStorage(attributedString: attributedText)
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: drawingRect.size)
        // A cell draws its text with the field editor's line fragment padding, so it doesn't move
        // when editing starts.
        textContainer.lineFragmentPadding = 2
        textContainer.maximumNumberOfLines = 1
        textContainer.lineBreakMode = textField.cell?.lineBreakMode ?? .byClipping
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(textContainer)
        layoutManager.ensureLayout(for: textContainer)
        guard layoutManager.numberOfGlyphs > 0 else { return nil }

        let localPoint = textField.convert(windowPoint, from: nil)
        let containerPoint = NSPoint(
            x: localPoint.x - drawingRect.minX,
            y: textField.isFlipped
                ? localPoint.y - drawingRect.minY
                : drawingRect.maxY - localPoint.y
        )
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }

        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard glyphRect.insetBy(dx: -1, dy: -1).contains(containerPoint) else { return nil }

        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard let match = resolver.match(atUTF16Offset: characterIndex, in: textField.stringValue) else {
            return nil
        }

        let tokenGlyphRange = layoutManager.glyphRange(
            forCharacterRange: match.range,
            actualCharacterRange: nil
        )
        let glyphTokenRect = layoutManager.boundingRect(forGlyphRange: tokenGlyphRange, in: textContainer)
        let tokenRect: CGRect
        if textField.isFlipped {
            tokenRect = glyphTokenRect.offsetBy(dx: drawingRect.minX, dy: drawingRect.minY)
        } else {
            tokenRect = CGRect(
                x: drawingRect.minX + glyphTokenRect.minX,
                y: drawingRect.maxY - glyphTokenRect.maxY,
                width: glyphTokenRect.width,
                height: glyphTokenRect.height
            )
        }
        return HoverResult(match: match, anchorWindowRect: textField.convert(tokenRect, to: nil))
    }

    private struct HoverResult {
        let match: VariableResolver.Match
        let anchorWindowRect: CGRect
    }
}

extension VariableResolver.Scope {
    /// The tooltip's heading: the folder's, collection's or workspace's name (with the environment
    /// in brackets), or "Global".
    var title: String {
        switch self {
        case .folder(let name, _), .collection(let name, _, _): name
        case .environment(let name, let workspaceName): "\(Self.workspaceTitle(workspaceName)) (\(name))"
        case .workspace(let workspaceName): Self.workspaceTitle(workspaceName)
        case .global: "Global"
        case .scriptLocal: "Script"
        case .dynamic: "Dynamic Variable"
        }
    }

    private static func workspaceTitle(_ name: String) -> String {
        name.isEmpty ? "Workspace" : name
    }

    /// Folders and collections use the icon the main sidebar shows for them.
    var systemImage: String {
        switch self {
        case .folder: "folder"
        case .collection(_, let iconName, _): collectionIconSystemName(for: iconName)
        case .environment, .workspace: "cube.fill"
        case .global: "globe"
        case .scriptLocal: "curlybraces"
        case .dynamic: "dice"
        }
    }

    /// Folders and collections take their collection's colour, as in the main sidebar.
    var iconColor: Color {
        switch self {
        case .folder(_, let colorName), .collection(_, _, let colorName):
            collectionIconColor(for: colorName) ?? .primary
        case .environment, .workspace, .global, .scriptLocal, .dynamic:
            .secondary
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .folder(let name, _): "Variable from folder \(name)"
        case .environment(let name, _): "Variable from environment \(name)"
        case .collection(let name, _, _): "Variable from collection \(name)"
        case .workspace: "Workspace variable"
        case .global: "Global variable"
        case .scriptLocal: "Variable set by a script"
        case .dynamic: "Dynamic variable, generated when the request is sent"
        }
    }
}
