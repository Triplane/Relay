import SwiftUI
import AppKit

nonisolated enum CodeLanguage: Sendable, Hashable, CaseIterable {
    case json
    case xml
    case yaml
    case javascript
    case typescript
    case go
    case java
    case kotlin
    case scala
    case groovy
    case clojure
    case csharp
    case fsharp
    case swift
    case objectiveC
    case c
    case cpp
    case rust
    case dart
    case python
    case ruby
    case php
    case perl
    case lua
    case r
    case elixir
    case ocaml
    case crystal
    case shell
    case powerShell
    case batch
    case http
    case graphQL
    case plainText

    /// The highlight.js grammar for this language, or nil for no highlighting.
    var hljsName: String? {
        switch self {
        case .json: "json"
        case .xml: "xml"
        case .yaml: "yaml"
        case .javascript: "javascript"
        case .typescript: "typescript"
        case .go: "go"
        case .java: "java"
        case .kotlin: "kotlin"
        case .scala: "scala"
        case .groovy: "groovy"
        case .clojure: "clojure"
        case .csharp: "csharp"
        case .fsharp: "fsharp"
        case .swift: "swift"
        case .objectiveC: "objectivec"
        case .c: "c"
        case .cpp: "cpp"
        case .rust: "rust"
        case .dart: "dart"
        case .python: "python"
        case .ruby: "ruby"
        case .php: "php"
        case .perl: "perl"
        case .lua: "lua"
        case .r: "r"
        case .elixir: "elixir"
        case .ocaml: "ocaml"
        case .crystal: "crystal"
        // highlight.js's `shell` grammar expects prompt-prefixed sessions; generators emit bare commands.
        case .shell: "bash"
        case .powerShell: "powershell"
        case .batch: "dos"
        case .http: "http"
        case .graphQL: "graphql"
        case .plainText: nil
        }
    }

    /// Maps a code generator manifest's `language` onto a grammar: highlight.js's name, or a
    /// common alias or file extension.
    static func named(_ name: String) -> CodeLanguage {
        switch name.lowercased() {
        case "json": .json
        case "xml", "html": .xml
        case "yaml", "yml": .yaml
        case "javascript", "js": .javascript
        case "typescript", "ts": .typescript
        case "go": .go
        case "java": .java
        case "kotlin": .kotlin
        case "scala": .scala
        case "groovy": .groovy
        case "clojure", "clj": .clojure
        case "csharp", "c#": .csharp
        case "fsharp", "f#": .fsharp
        case "swift": .swift
        case "objectivec", "objective-c", "objc": .objectiveC
        case "c": .c
        case "cpp", "c++": .cpp
        case "rust", "rs": .rust
        case "dart": .dart
        case "python": .python
        case "ruby": .ruby
        case "php": .php
        case "perl": .perl
        case "lua": .lua
        case "r": .r
        case "elixir": .elixir
        case "ocaml": .ocaml
        case "crystal": .crystal
        case "shell", "bash", "sh": .shell
        case "powershell", "pwsh", "ps1": .powerShell
        case "batch", "bat", "cmd", "dos": .batch
        case "http": .http
        case "graphql": .graphQL
        default: .plainText
        }
    }
}

struct CodeEditorView: NSViewRepresentable {
    @Binding var text: String
    var language: CodeLanguage
    var isEditable: Bool
    /// Background painted by the text view and the line-number gutter, so an editor
    /// embedded in custom chrome can sit flush against it.
    var backgroundColor: NSColor = .textBackgroundColor
    /// Gives callers a handle on the text view, for inserting snippets or revealing a line.
    var controller: CodeEditorController?
    /// Suggests completions as the user types; nil for none.
    var completion: CodeCompletionProvider?
    /// Characters besides name characters whose typing asks for completions; the defaults suit
    /// JavaScript (a dot, and an opening quote for `require('`).
    var completionTriggerCharacters: String = ".'\""
    /// Finds problems to mark in the text, such as syntax errors; nil for none. Runs off the main
    /// thread once typing pauses.
    var diagnose: (@Sendable (String) -> [CodeDiagnostic])?
    @AppStorage(CodeTheme.storageKey) private var codeTheme: CodeTheme = .defaultTheme

    func makeNSView(context: Context) -> CodeEditorContainerView {
        let container = CodeEditorContainerView()
        let textView = container.textView
        let coordinator = context.coordinator
        controller?.attach(container)

        textView.isEditable = isEditable
        textView.allowsUndo = true
        textView.delegate = coordinator
        textView.typingAttributes = SyntaxHighlighter.plainAttributes
        container.backgroundColor = backgroundColor
        container.onEffectiveAppearanceChange = { [weak coordinator, weak textView] appearance in
            guard let coordinator, let textView else { return }
            let appearance = CodeAppearance(appearance, theme: coordinator.appearance.theme)
            guard appearance != coordinator.appearance else { return }
            coordinator.highlight(textView, language: coordinator.language, appearance: appearance)
        }

        textView.string = text
        coordinator.highlight(textView, language: language, appearance: CodeAppearance(context.environment.colorScheme, theme: codeTheme))
        // A broken script shows its error as soon as it's opened.
        coordinator.scheduleDiagnostics(of: textView, after: .zero)

        return container
    }

    func updateNSView(_ container: CodeEditorContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let textView = container.textView
        let appearance = CodeAppearance(context.environment.colorScheme, theme: codeTheme)

        let textChanged = textView.string != text
        if textChanged {
            let selectedRanges = textView.selectedRanges
            textView.string = text
            textView.selectedRanges = selectedRanges
            // Replaced from outside (undo through the app model, an MCP client): the old markers
            // may point anywhere, so check again straight away.
            container.diagnostics = []
            coordinator.scheduleDiagnostics(of: textView, after: .zero)
        }
        if textChanged || language != coordinator.language || appearance != coordinator.appearance {
            coordinator.highlight(textView, language: language, appearance: appearance)
        }

        textView.isEditable = isEditable
        container.backgroundColor = backgroundColor
        container.tooltipBackground = context.environment.theme.windowBackground
        container.gutterView.needsDisplay = true
        if let controller, controller.textView !== textView {
            controller.attach(container)
        }
    }

    static func dismantleNSView(_ container: CodeEditorContainerView, coordinator: Coordinator) {
        coordinator.completionSession?.dismiss()
        container.dismissDiagnosticTooltip()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditorView
        private(set) var language: CodeLanguage
        private(set) var appearance: CodeAppearance = .light
        /// Bumped by every highlight request, so a slower earlier result never lands over a later one.
        private var generation = 0
        private var pending: Task<Void, Never>?

        /// How long typing has to pause before the text is highlighted again.
        static let debounce: Duration = .milliseconds(120)
        /// How long typing has to pause before the text is checked for problems: longer than
        /// highlighting's, so a half-typed line isn't marked as an error.
        static let diagnosticsDebounce: Duration = .milliseconds(400)

        private var diagnosticsGeneration = 0
        private var pendingDiagnostics: Task<Void, Never>?
        /// The current markers moved past the edit being made, applied once it's in the text.
        private var adjustedDiagnostics: [CodeDiagnostic]?

        /// Created on first use, for editors with a completion provider.
        private(set) var completionSession: CodeCompletionSession?
        /// The text the last edit inserted, to decide whether it should open completions.
        private var lastInsertion: String?

        init(_ parent: CodeEditorView) {
            self.parent = parent
            self.language = parent.language
        }

        deinit {
            pending?.cancel()
            pendingDiagnostics?.cancel()
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            textView.typingAttributes = SyntaxHighlighter.plainAttributes
            scheduleHighlight(of: textView, after: Self.debounce)
            let container = Self.container(of: textView)
            container?.gutterView.needsDisplay = true
            if let container {
                container.dismissDiagnosticTooltip()
                if let adjustedDiagnostics {
                    container.diagnostics = adjustedDiagnostics
                }
            }
            adjustedDiagnostics = nil
            scheduleDiagnostics(of: textView, after: Self.diagnosticsDebounce)
            updateCompletions(after: lastInsertion, in: textView)
            lastInsertion = nil
        }

        // MARK: Completion

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            lastInsertion = replacementString
            // Until the next check, markers elsewhere follow the edit and ones it touches go,
            // rather than all of them flickering off while typing.
            if let current = adjustedDiagnostics ?? Self.container(of: textView)?.diagnostics, !current.isEmpty {
                let replacementLength = (replacementString as NSString?)?.length ?? 0
                adjustedDiagnostics = current.compactMap {
                    $0.adjusted(forEditIn: affectedCharRange, replacementLength: replacementLength)
                }
            }
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let provider = parent.completion else { return false }
            if commandSelector == #selector(NSResponder.complete(_:)) {
                session().update(in: textView, provider: provider, explicit: true)
                return true
            }
            return completionSession?.handle(commandSelector) ?? false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let session = completionSession, session.isVisible, !session.isAccepting,
                  let textView = notification.object as? NSTextView, let provider = parent.completion else { return }
            // Follow the caret while the panel is open; moving out of the word closes it.
            session.update(in: textView, provider: provider, explicit: false)
        }

        func textDidEndEditing(_ notification: Notification) {
            completionSession?.dismiss()
        }

        /// Typing a name character or one of the editor's trigger characters asks for completions;
        /// anything else closes them.
        private func updateCompletions(after insertion: String?, in textView: NSTextView) {
            guard let provider = parent.completion else { return }
            if completionSession?.isAccepting == true { return }
            guard let insertion, insertion.utf16.count == 1, let unit = insertion.utf16.first else {
                completionSession?.dismiss()
                return
            }
            if ScriptCompletionContext.isIdentifier(unit) || parent.completionTriggerCharacters.utf16.contains(unit) {
                session().update(in: textView, provider: provider, explicit: false)
            } else {
                completionSession?.dismiss()
            }
        }

        private func session() -> CodeCompletionSession {
            if let completionSession { return completionSession }
            let session = CodeCompletionSession()
            completionSession = session
            return session
        }

        // MARK: Diagnostics

        private static func container(of textView: NSTextView) -> CodeEditorContainerView? {
            textView.enclosingScrollView?.superview as? CodeEditorContainerView
        }

        /// Checks the text off the main thread after `delay`, replacing the markers unless the text
        /// has changed since.
        func scheduleDiagnostics(of textView: NSTextView, after delay: Duration) {
            pendingDiagnostics?.cancel()
            guard let diagnose = parent.diagnose else { return }
            diagnosticsGeneration += 1
            let generation = diagnosticsGeneration
            let text = textView.string

            pendingDiagnostics = Task { [weak self, weak textView] in
                if delay > .zero {
                    try? await Task.sleep(for: delay)
                }
                guard !Task.isCancelled else { return }
                let diagnostics = await Task.detached(priority: .utility) { diagnose(text) }.value
                guard let self, let textView, !Task.isCancelled,
                      self.diagnosticsGeneration == generation, textView.string == text else { return }
                Self.container(of: textView)?.diagnostics = diagnostics
            }
        }

        /// Highlights now when the engine is idle and the text is small, and otherwise off the main
        /// thread, so a large highlight never blocks the UI.
        func highlight(_ textView: NSTextView, language: CodeLanguage, appearance: CodeAppearance) {
            self.language = language
            self.appearance = appearance
            if let highlighted = SyntaxHighlighter.shared.highlight(
                textView.string, language: language, appearance: appearance, waiting: .onlyIfIdle
            ) {
                generation += 1
                pending?.cancel()
                Self.apply(highlighted, to: textView)
            } else {
                scheduleHighlight(of: textView, after: .zero)
            }
        }

        /// Highlights synchronously, waiting for the engine if it is busy.
        func applyHighlighting(to textView: NSTextView, language: CodeLanguage, appearance: CodeAppearance = .light) {
            guard let highlighted = SyntaxHighlighter.shared.highlight(
                textView.string, language: language, appearance: appearance
            ) else { return }
            Self.apply(highlighted, to: textView)
        }

        private func scheduleHighlight(of textView: NSTextView, after delay: Duration) {
            pending?.cancel()
            generation += 1
            let generation = generation
            let text = textView.string
            let language = language
            let appearance = appearance

            pending = Task { [weak self, weak textView] in
                if delay > .zero {
                    try? await Task.sleep(for: delay)
                }
                guard !Task.isCancelled else { return }
                let work = Task.detached(priority: .userInitiated) {
                    HighlightedCode.make(text, language: language, appearance: appearance)
                }
                let code = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard let self, let textView, let code, !Task.isCancelled,
                      self.generation == generation, textView.string == text else { return }
                Self.apply(code.attributedText, to: textView)
            }
        }

        /// Copies the highlighted runs onto the text view's storage without replacing its string,
        /// so the binding, selection, scroll position and undo stack are untouched. Runs that
        /// already match are skipped, so layout is only invalidated where colors changed.
        static func apply(_ highlighted: NSAttributedString, to textView: NSTextView) {
            guard let storage = textView.textStorage, storage.string == highlighted.string else { return }
            storage.beginEditing()
            highlighted.enumerateAttributes(in: NSRange(location: 0, length: highlighted.length)) { attributes, range, _ in
                var existingRange = NSRange()
                let existing = storage.attributes(at: range.location, longestEffectiveRange: &existingRange, in: range)
                if existingRange == range, (existing as NSDictionary).isEqual(to: attributes) {
                    return
                }
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
        }
    }
}

// MARK: - Read-Only Code View

/// Text that has already been highlighted, typically off the main thread, ready to hand to a
/// `HighlightedCodeView`.
nonisolated struct HighlightedCode: @unchecked Sendable {
    /// Immutable, so it is safe to build on one thread and display on another.
    let attributedText: NSAttributedString

    /// Highlights `text`, returning nil if the current task is cancelled first.
    static func make(
        _ text: String,
        language: CodeLanguage,
        appearance: CodeAppearance,
        waiting: HighlightWaitPolicy = .wait
    ) -> HighlightedCode? {
        guard !Task.isCancelled,
              let highlighted = SyntaxHighlighter.shared.highlight(
                  text, language: language, appearance: appearance, waiting: waiting
              ) else { return nil }
        return HighlightedCode(attributedText: highlighted)
    }
}

/// A read-only code view that displays pre-highlighted text, so the expensive work of preparing a
/// large body never runs on the main thread.
struct HighlightedCodeView: NSViewRepresentable {
    let code: HighlightedCode
    /// Background painted by the text view and the line-number gutter; see `CodeEditorView`.
    var backgroundColor: NSColor = .textBackgroundColor
    /// Marks its matches in the text; nil for a view that can't be searched.
    var search: CodeSearch?

    func makeNSView(context: Context) -> CodeEditorContainerView {
        let container = CodeEditorContainerView()
        container.textView.isEditable = false
        container.backgroundColor = backgroundColor
        // Only lay out the text that is scrolled into view; a multi-megabyte body otherwise pays
        // for laying out every line before it can draw the first.
        container.textView.layoutManager?.allowsNonContiguousLayout = true
        return container
    }

    func updateNSView(_ container: CodeEditorContainerView, context: Context) {
        container.backgroundColor = backgroundColor
        search?.attach(container)
        // The same instance is the common case on re-render and costs nothing to check. A distinct
        // but equal instance comes from preparing the same body again, where comparing is still
        // cheaper than replacing the text and losing the scroll position.
        if let displayed = context.coordinator.displayedText,
           displayed === code.attributedText || displayed.isEqual(to: code.attributedText) {
            return
        }
        let previous = context.coordinator.displayedText
        context.coordinator.displayedText = code.attributedText

        let textView = container.textView
        // Same text in new colors, after an appearance change: keep the reader's place.
        if let previous, previous.string == code.attributedText.string {
            CodeEditorView.Coordinator.apply(code.attributedText, to: textView)
            return
        }
        textView.textStorage?.setAttributedString(code.attributedText)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
        container.gutterView.needsDisplay = true
        search?.textDidChange()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var displayedText: NSAttributedString?
    }
}

// MARK: - Container

/// Hosts the text view's scroll view with a line-number gutter beside it.
///
/// The gutter is a plain sibling view rather than the scroll view's `NSRulerView`, whose
/// background AppKit paints with chrome that ignores the scroll view's background color.
/// A ruler is also unusable here for a second reason: drawing in one — its own background,
/// or a `draw(_:)` override that only calls `super` — leaves the document view's text
/// unrendered.
final class CodeEditorContainerView: NSView {
    let scrollView = NSScrollView()
    let textView: NSTextView
    let gutterView = LineNumberGutterView()
    /// Where the search matches are, along the scroller.
    let searchMarkerStrip = SearchMarkerStripView()
    /// Owns the text system: a text view built on a container it was given doesn't keep its
    /// storage alive.
    private let textStorage = NSTextStorage()

    /// Called when the view's effective appearance changes, so highlighting can switch theme.
    var onEffectiveAppearanceChange: ((NSAppearance) -> Void)?
    /// Lines to reveal once the editor is laid out (`CodeEditorController`).
    let pendingIntents = PendingIntents()

    var backgroundColor: NSColor = .textBackgroundColor {
        didSet {
            guard backgroundColor != oldValue else { return }
            applyBackgroundColor()
        }
    }

    /// Problems to mark: underlined in the text, badged in the gutter, and explained in a tooltip
    /// that shows as soon as the pointer is over either.
    var diagnostics: [CodeDiagnostic] = [] {
        didSet {
            guard diagnostics != oldValue else { return }
            applyDiagnostics()
        }
    }

    /// Fills the diagnostic tooltip in place of the tooltip material: the theme's window
    /// background, or nil for the material (the System themes, and sheets).
    var tooltipBackground: NSColor? {
        didSet {
            guard tooltipBackground != oldValue else { return }
            TooltipPresenter.shared.updateBackground(tooltipBackground, owner: tooltipOwner)
        }
    }

    /// Search matches marked in the text (`CodeSearch`), and which of them is current.
    private(set) var searchMatches: [NSRange] = []
    private(set) var currentSearchMatch: Int?

    private let tooltipOwner = UUID()
    private var hoveredDiagnostic: CodeDiagnostic?
    private var windowObservers: [NSObjectProtocol] = []

    init() {
        // TextKit 1, built by hand so the layout manager can draw diagnostics' underlines.
        let layoutManager = CodeLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(textContainer)
        textView = NSTextView(frame: .zero, textContainer: textContainer)

        super.init(frame: .zero)
        wantsLayer = true

        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindPanel = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        // A text view built on a frame of its own starts with a maximum size of that frame, and
        // grows to fit its text no further than the largest frame it has since been given, which
        // left the end of long text out of reach.
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.masksToBounds = true

        gutterView.textView = textView

        addSubview(scrollView)
        addSubview(gutterView)
        addSubview(searchMarkerStrip)
        applyBackgroundColor()

        // Redraw the line numbers as the text scrolls past them.
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(contentDidScroll),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        // Over the gutter and the text alike, for diagnostics' tooltips. Mouse-moved events go to
        // the area's owner directly, wherever the pointer is in the container.
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        ))
    }

    isolated deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()

        let gutterWidth = gutterView.thickness
        gutterView.frame = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        scrollView.frame = NSRect(
            x: gutterWidth,
            y: 0,
            width: max(0, bounds.width - gutterWidth),
            height: bounds.height
        )
        let markerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollView.scrollerStyle)
        searchMarkerStrip.frame = NSRect(
            x: scrollView.frame.maxX - markerWidth,
            y: 0,
            width: markerWidth,
            height: bounds.height
        )
        // A new width rewraps the text under the line numbers, and moves the search markers of
        // text placed by its layout.
        gutterView.needsDisplay = true
        if !searchMatches.isEmpty, searchMarkersFollowLayout, textView.bounds.width != searchMarkerTextWidth {
            updateSearchMarkers()
        }
        pendingIntents.fulfill(in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?(effectiveAppearance)
        TooltipPresenter.shared.updateAppearance(effectiveAppearance, owner: tooltipOwner)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingIntents.viewDidMoveToWindow(self)
        dismissDiagnosticTooltip()
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers = []
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        windowObservers = [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissDiagnosticTooltip() }
            }
        }
    }

    @objc private func contentDidScroll() {
        gutterView.needsDisplay = true
        dismissDiagnosticTooltip()
    }

    // MARK: Diagnostics

    private func applyDiagnostics() {
        if let layoutManager = textView.layoutManager {
            let length = (textView.string as NSString).length
            let everything = NSRange(location: 0, length: length)
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: everything)
            layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: everything)
            // Temporary attributes draw over the highlighting without touching the text storage,
            // so neither the binding nor undo sees them.
            for diagnostic in diagnostics where NSMaxRange(diagnostic.range) <= length {
                layoutManager.addTemporaryAttributes([
                    .underlineStyle: NSUnderlineStyle.thick.rawValue,
                    .underlineColor: NSColor.systemRed,
                ], forCharacterRange: diagnostic.range)
            }
        }
        gutterView.diagnostics = diagnostics
        if let hoveredDiagnostic, !diagnostics.contains(hoveredDiagnostic) {
            dismissDiagnosticTooltip()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateDiagnosticTooltip(at: event.locationInWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        updateDiagnosticTooltip(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        dismissDiagnosticTooltip()
    }

    func dismissDiagnosticTooltip() {
        hoveredDiagnostic = nil
        TooltipPresenter.shared.dismiss(owner: tooltipOwner)
    }

    /// Shows the tooltip for the diagnostic under the pointer straight away, or hides it when
    /// there's none.
    private func updateDiagnosticTooltip(at windowPoint: NSPoint) {
        guard !diagnostics.isEmpty, let window, let (diagnostic, anchor) = diagnosticHit(at: windowPoint) else {
            dismissDiagnosticTooltip()
            return
        }
        let presenter = TooltipPresenter.shared
        guard diagnostic != hoveredDiagnostic || !presenter.isShowing(owner: tooltipOwner) else { return }
        hoveredDiagnostic = diagnostic
        presenter.show(
            diagnostic: diagnostic.message,
            anchorScreenRect: window.convertToScreen(anchor),
            in: window,
            appearance: effectiveAppearance,
            background: tooltipBackground,
            owner: tooltipOwner
        )
    }

    /// The diagnostic whose gutter badge or underlined text is under the point, and the rect in
    /// window coordinates to show its tooltip by.
    private func diagnosticHit(at windowPoint: NSPoint) -> (CodeDiagnostic, CGRect)? {
        let gutterPoint = gutterView.convert(windowPoint, from: nil)
        if gutterView.bounds.contains(gutterPoint) {
            guard let (diagnostic, badgeRect) = gutterView.diagnostic(at: gutterPoint) else { return nil }
            return (diagnostic, gutterView.convert(badgeRect, to: nil))
        }

        let clipView = scrollView.contentView
        guard clipView.bounds.contains(clipView.convert(windowPoint, from: nil)),
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              layoutManager.numberOfGlyphs > 0 else { return nil }

        let origin = textView.textContainerOrigin
        let localPoint = textView.convert(windowPoint, from: nil)
        let containerPoint = NSPoint(x: localPoint.x - origin.x, y: localPoint.y - origin.y)
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
        // Taller than the glyph, to take in the underline below it.
        guard glyphRect.insetBy(dx: -1, dy: -2).contains(containerPoint) else { return nil }

        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard let diagnostic = diagnostics.first(where: { NSLocationInRange(characterIndex, $0.range) }) else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: diagnostic.range, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            .offsetBy(dx: origin.x, dy: origin.y)
        return (diagnostic, textView.convert(rect, to: nil))
    }

    // MARK: Search

    static let searchMatchColor = NSColor.findHighlightColor.withAlphaComponent(0.35)
    static let currentSearchMatchColor = NSColor.findHighlightColor
    /// On the find highlight's yellow, in either appearance.
    static let currentSearchMatchTextColor = NSColor.black

    /// Marks `matches` in the text, `current` most strongly. Like diagnostics, the marks are
    /// temporary attributes, so the highlighted text storage is untouched.
    func showSearchMatches(_ matches: [NSRange], current: Int?) {
        guard let layoutManager = textView.layoutManager else { return }
        let length = (textView.string as NSString).length
        let everything = NSRange(location: 0, length: length)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: everything)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: everything)
        searchMatches = matches.filter { NSMaxRange($0) <= length }
        currentSearchMatch = nil
        for match in searchMatches {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: Self.searchMatchColor, forCharacterRange: match)
        }
        setCurrentSearchMatch(current)
        updateSearchMarkers()
    }

    /// Text up to this long has its search markers placed where its layout puts each match;
    /// longer text is placed by character offset, which needs no layout.
    static let exactSearchMarkerLength = 100_000
    /// The text width the markers were last placed for from the layout.
    private var searchMarkerTextWidth: CGFloat = -1

    private var searchMarkersFollowLayout: Bool {
        textStorage.length <= Self.exactSearchMarkerLength
    }

    private func updateSearchMarkers() {
        let length = textStorage.length
        guard !searchMatches.isEmpty, length > 0 else {
            searchMarkerStrip.positions = []
            return
        }
        guard searchMarkersFollowLayout,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            searchMarkerStrip.positions = searchMatches.map { CGFloat($0.location) / CGFloat(length) }
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        let top = textView.textContainerOrigin.y
        let height = layoutManager.usedRect(for: textContainer).height + 2 * top
        guard height > 0 else { return }
        searchMarkerTextWidth = textView.bounds.width
        searchMarkerStrip.positions = searchMatches.map { match in
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: match.location)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            return (line.midY + top) / height
        }
    }

    /// Moves the strongest mark to another of the matches, restyling only the two that change.
    func setCurrentSearchMatch(_ index: Int?) {
        guard let layoutManager = textView.layoutManager else { return }
        if let previous = currentSearchMatch, previous < searchMatches.count {
            let range = searchMatches[previous]
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            layoutManager.addTemporaryAttribute(.backgroundColor, value: Self.searchMatchColor, forCharacterRange: range)
        }
        currentSearchMatch = index.flatMap { $0 < searchMatches.count ? $0 : nil }
        if let current = currentSearchMatch {
            layoutManager.addTemporaryAttributes([
                .backgroundColor: Self.currentSearchMatchColor,
                .foregroundColor: Self.currentSearchMatchTextColor,
            ], forCharacterRange: searchMatches[current])
        }
    }

    /// Scrolls the current match to the middle of the view unless it's already in view, once the
    /// view is laid out. `indicating` also bounces it, as stepping through matches does.
    func revealCurrentSearchMatch(indicating: Bool) {
        pendingIntents.request(.revealSearchMatch, of: self) { [weak self] in
            guard let self, let current = currentSearchMatch, current < searchMatches.count,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return }
            let range = searchMatches[current]
            guard NSMaxRange(range) <= (textView.string as NSString).length else { return }

            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            // Non-contiguous layout may not have reached the match yet.
            layoutManager.ensureLayout(forGlyphRange: glyphRange)
            let origin = textView.textContainerOrigin
            let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                .offsetBy(dx: origin.x, dy: origin.y)
            let visible = textView.visibleRect
            if !visible.contains(rect) {
                let margin = max(0, (visible.height - rect.height) / 2)
                textView.scrollToVisible(rect.insetBy(dx: 0, dy: -margin))
            }
            if indicating {
                textView.showFindIndicator(for: range)
            }
        }
    }

    /// The first character at the top of the visible text, where a new search starts looking.
    var firstVisibleCharacterIndex: Int {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              (textView.string as NSString).length > 0 else { return 0 }
        let origin = textView.textContainerOrigin
        let top = NSPoint(x: 0, y: max(0, textView.visibleRect.minY - origin.y))
        let glyphIndex = layoutManager.glyphIndex(for: top, in: textContainer)
        return layoutManager.characterIndexForGlyph(at: glyphIndex)
    }

    private func applyBackgroundColor() {
        // A clear background draws nothing, so whatever is behind the editor shows through.
        let drawsBackground = backgroundColor != .clear
        textView.drawsBackground = drawsBackground
        textView.backgroundColor = backgroundColor
        scrollView.drawsBackground = drawsBackground
        scrollView.backgroundColor = backgroundColor
        scrollView.contentView.drawsBackground = drawsBackground
        scrollView.contentView.backgroundColor = backgroundColor
        gutterView.backgroundColor = backgroundColor
    }
}

// MARK: - Layout Manager

/// Draws underlines as solid bars below the line, the way Xcode marks errors. AppKit's own
/// underlines break around descenders, which leaves an underlined `;` as a dot.
nonisolated final class CodeLayoutManager: NSLayoutManager {
    override func drawUnderline(
        forGlyphRange glyphRange: NSRange,
        underlineType: NSUnderlineStyle,
        baselineOffset: CGFloat,
        lineFragmentRect: NSRect,
        lineFragmentGlyphRange: NSRange,
        containerOrigin: NSPoint
    ) {
        guard let textContainer = textContainer(forGlyphAt: glyphRange.location, effectiveRange: nil) else { return }
        let characterIndex = characterIndexForGlyph(at: glyphRange.location)
        let color = temporaryAttribute(.underlineColor, atCharacterIndex: characterIndex, effectiveRange: nil) as? NSColor
            ?? textStorage?.attribute(.underlineColor, at: characterIndex, effectiveRange: nil) as? NSColor
            ?? textStorage?.attribute(.foregroundColor, at: characterIndex, effectiveRange: nil) as? NSColor
            ?? .textColor
        let thickness: CGFloat = underlineType.contains(.thick) ? 2 : 1
        let glyphs = boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let line = lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        color.setFill()
        NSRect(
            x: glyphs.minX + containerOrigin.x,
            y: line.maxY - thickness + containerOrigin.y,
            width: glyphs.width,
            height: thickness
        ).fill()
    }
}

// MARK: - Line Number Gutter

/// A diagnostic's error badge, drawn alike in the gutter and in its tooltip.
enum CodeDiagnosticBadge {
    static let symbolName = "x.circle.fill"
    static let pointSize: CGFloat = 11
    /// Bold in both: `NSFont.Weight.bold` here, `Font.Weight.bold` in the tooltip.
    static let color = NSColor.systemRed

    static let image: NSImage? = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, color]))
        )
}

final class LineNumberGutterView: NSView {
    weak var textView: NSTextView? {
        didSet {
            guard textView !== oldValue else { return }
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
            if let textStorage = textView?.textStorage {
                center.addObserver(
                    self,
                    selector: #selector(storageDidProcessEditing),
                    name: NSTextStorage.didProcessEditingNotification,
                    object: textStorage
                )
            }
            cachedLineStarts = nil
            needsDisplay = true
        }
    }

    /// Wide enough for a three-digit line number beside a diagnostic's badge.
    static let thickness: CGFloat = 48
    /// Where text starts, from the editor's leading edge: the gutter, the text view's inset and
    /// the text container's line padding. For placeholders laid over an empty editor.
    static let textLeadingOffset: CGFloat = thickness + 8 + 5
    var thickness: CGFloat { Self.thickness }

    private static let numberFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)

    var backgroundColor: NSColor = .textBackgroundColor {
        didSet {
            guard backgroundColor != oldValue else { return }
            applyColors()
        }
    }

    /// Badged on their lines; set by the container.
    var diagnostics: [CodeDiagnostic] = [] {
        didSet {
            guard diagnostics != oldValue else { return }
            updateAccessibility()
            needsDisplay = true
        }
    }

    /// Where the last draw put each badge, and the row it marks, for hover.
    private var badges: [(row: CGRect, badge: CGRect, diagnostic: CodeDiagnostic)] = []

    /// Where each line of the text starts, rebuilt on the next draw after the characters change,
    /// so scrolling never counts lines from the top of the text again.
    private var cachedLineStarts: [Int]?

    /// Background and separator are painted by layers rather than in `draw(_:)`: filling a
    /// rect here blanks the text rendered beside the gutter, the same way drawing in an
    /// `NSRulerView` does.
    private let separatorLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        // Views no longer clip their drawing by default, which let the numbers of rows scrolled
        // partly out of view spill over the bars above and below the editor.
        clipsToBounds = true
        layer?.addSublayer(separatorLayer)
        applyColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    convenience init() {
        self.init(frame: .zero)
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        separatorLayer.frame = CGRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = backgroundColor.cgColor
            separatorLayer.backgroundColor = NSColor.separatorColor.cgColor
        }
        needsDisplay = true
    }

    /// Covers edits and wholesale replacements alike; highlighting only changes attributes, which
    /// leave the lines where they are.
    @objc private func storageDidProcessEditing(_ notification: Notification) {
        guard let textStorage = notification.object as? NSTextStorage,
              textStorage.editedMask.contains(.editedCharacters) else { return }
        cachedLineStarts = nil
        needsDisplay = true
    }

    // MARK: Lines

    /// The UTF-16 offset at which each line starts, the first always 0. Text ending in a line
    /// break has a last, empty line starting at its end, as the caret can sit there.
    nonisolated static func lineStarts(in text: NSString) -> [Int] {
        var starts = [0]
        let length = text.length
        var index = 0
        while index < length {
            var end = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: index, length: 0))
            if end == length, contentsEnd == end { break }
            starts.append(end)
            index = end
        }
        return starts
    }

    /// The zero-based line holding `characterIndex`, by binary search over `lineStarts`.
    nonisolated static func line(containing characterIndex: Int, lineStarts: [Int]) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lineStarts[middle] <= characterIndex {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    private var lineStarts: [Int] {
        if let cachedLineStarts { return cachedLineStarts }
        let starts = Self.lineStarts(in: (textView?.string ?? "") as NSString)
        cachedLineStarts = starts
        return starts
    }

    /// A numbered row: a line's first line fragment, which is the only one a wrapped line numbers.
    struct Row: Equatable {
        /// Zero-based.
        var line: Int
        /// The line fragment, in the gutter's coordinates.
        var rect: CGRect
        /// The text's baseline, in the gutter's coordinates.
        var baseline: CGFloat
    }

    /// The rows scrolled into view, top to bottom.
    func visibleRows() -> [Row] {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return [] }

        let lineStarts = lineStarts
        let origin = textView.textContainerOrigin
        let visibleRect = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        var rows: [Row] = []

        let typingFont = textView.typingAttributes[.font] as? NSFont ?? textView.font ?? SyntaxHighlighter.codeFont

        // The baseline comes from the line's font rather than its first glyph's location, which an
        // empty line's line break reports at the bottom of the fragment instead.
        func addRow(line: Int, fragment: CGRect, font: NSFont) {
            let rect = convert(fragment.offsetBy(dx: origin.x, dy: origin.y), from: textView)
            let baselineOffset = layoutManager.defaultBaselineOffset(for: font)
            rows.append(Row(line: line, rect: rect, baseline: rect.minY + baselineOffset))
        }

        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { fragment, _, _, fragmentGlyphRange, _ in
            let characterIndex = layoutManager.characterIndexForGlyph(at: fragmentGlyphRange.location)
            let line = Self.line(containing: characterIndex, lineStarts: lineStarts)
            // A wrapped line's later fragments go unnumbered.
            guard lineStarts[line] == characterIndex else { return }
            let font = textView.textStorage?.attribute(.font, at: characterIndex, effectiveRange: nil) as? NSFont
            addRow(line: line, fragment: fragment, font: font ?? typingFont)
        }

        // The empty last line after a final line break, or of empty text, has no glyphs.
        let extraFragment = layoutManager.extraLineFragmentRect
        if extraFragment.height > 0, extraFragment.intersects(visibleRect),
           lineStarts.last == textView.textStorage?.length {
            addRow(line: lineStarts.count - 1, fragment: extraFragment, font: typingFont)
        }
        return rows
    }

    /// The first diagnostic on each line, keyed by zero-based line.
    private func diagnosticsByLine() -> [Int: CodeDiagnostic] {
        var byLine: [Int: CodeDiagnostic] = [:]
        let lineStarts = lineStarts
        for diagnostic in diagnostics {
            let line = Self.line(containing: diagnostic.range.location, lineStarts: lineStarts)
            if byLine[line] == nil {
                byLine[line] = diagnostic
            }
        }
        return byLine
    }

    /// The diagnostic whose row is under `point`, with its badge's rect.
    func diagnostic(at point: NSPoint) -> (CodeDiagnostic, CGRect)? {
        badges.first { $0.row.contains(point) }.map { ($0.diagnostic, $0.badge) }
    }

    /// The gutter speaks for the markers, since they're drawn rather than views.
    private func updateAccessibility() {
        guard let first = diagnostics.first, textView != nil else {
            setAccessibilityElement(false)
            return
        }
        let line = Self.line(containing: first.range.location, lineStarts: lineStarts) + 1
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Error on line \(line): \(first.message)")
        setAccessibilityIdentifier("code-editor-diagnostic")
    }

    override func draw(_ dirtyRect: NSRect) {
        badges = []
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.numberFont,
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let diagnosticsByLine = diagnostics.isEmpty ? [:] : diagnosticsByLine()

        for row in visibleRows() {
            let number = "\(row.line + 1)" as NSString
            let size = number.size(withAttributes: attributes)
            // On the text's baseline, so it lines up with the first row of a wrapped line.
            let drawPoint = NSPoint(
                x: thickness - size.width - 8,
                y: row.baseline - Self.numberFont.ascender
            )
            number.draw(at: drawPoint, withAttributes: attributes)

            if let diagnostic = diagnosticsByLine[row.line], let image = CodeDiagnosticBadge.image {
                let badgeRect = CGRect(
                    // Centred between the gutter's edge and the line number.
                    x: ((drawPoint.x - image.size.width) / 2).rounded(),
                    y: (row.rect.minY + (row.rect.height - image.size.height) / 2).rounded(),
                    width: image.size.width,
                    height: image.size.height
                )
                image.draw(in: badgeRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let hitRow = CGRect(x: 0, y: row.rect.minY, width: thickness, height: row.rect.height)
                badges.append((row: hitRow, badge: badgeRect, diagnostic: diagnostic))
            }
        }
    }
}
