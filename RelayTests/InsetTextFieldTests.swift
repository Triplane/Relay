import AppKit
import Carbon.HIToolbox
import Testing
@testable import Relay

@MainActor
struct InsetTextFieldTests {
    private static let text = "ab {{token}} gy"
    private static let tokenRange = NSRange(location: 3, length: 9)

    /// An inset field in a window, `size` big and showing `text`.
    private func field(size: NSSize, secure: Bool = false) -> (NSTextField, NSWindow) {
        let textField: NSTextField = secure ? InsetNSSecureTextField() : InsetNSTextField()
        InsetTextFieldSupport.configure(textField)
        textField.stringValue = Self.text
        textField.frame = NSRect(origin: NSPoint(x: 20, y: 20), size: size)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(textField)
        return (textField, window)
    }

    /// Where the field editor lays out the token in a field this size, in the field's coordinates:
    /// where the text is while editing, and where the cell draws it otherwise.
    private func editorTokenRect(size: NSSize) throws -> NSRect {
        let (textField, window) = field(size: size)
        window.makeFirstResponder(textField)
        let editor = try #require(textField.currentEditor() as? NSTextView)
        let layoutManager = try #require(editor.layoutManager)
        let textContainer = try #require(editor.textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: Self.tokenRange, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        return textField.convert(rect, from: editor)
    }

    @Test(arguments: [(false, 36.0), (false, 24.0), (true, 36.0)] as [(Bool, CGFloat)])
    func drawingRectIsTheInsetTextRect(secure: Bool, height: CGFloat) throws {
        let (textField, _) = field(size: NSSize(width: 240, height: height), secure: secure)
        let cell = try #require(textField.cell)
        let expected = InsetTextFieldSupport.textRect(in: textField.bounds, controlView: textField)
        #expect(cell.drawingRect(forBounds: textField.bounds) == expected)
        #expect(expected.midY == textField.bounds.midY)
    }

    /// Resizing a field mid-edit has AppKit move the field editor, which once left the text
    /// pushed down by the editor's inset.
    @Test(arguments: [false, true])
    func resizingWhileEditingKeepsTheTextInTheTextRect(secure: Bool) throws {
        let (textField, window) = field(size: NSSize(width: 240, height: 36), secure: secure)
        window.makeFirstResponder(textField)
        let editor = try #require(textField.currentEditor() as? NSTextView)
        let layoutManager = try #require(editor.layoutManager)
        func lineOffset() -> CGFloat {
            let line = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
            let text = InsetTextFieldSupport.textRect(in: textField.bounds, controlView: textField)
            return textField.convert(line, from: editor).midY - text.midY
        }
        #expect(abs(lineOffset()) < 0.5)

        for size in [NSSize(width: 180, height: 36), NSSize(width: 320, height: 36), NSSize(width: 320, height: 24)] {
            textField.setFrameSize(size)
            window.displayIfNeeded()
            #expect(textField.currentEditor() === editor)
            #expect(abs(lineOffset()) < 0.5, "\(size)")
        }
    }

    /// Changing the placeholder or the value mid-edit has AppKit set the field editor up again,
    /// which once left the line (and an empty field's placeholder) at the top of the box, as when
    /// an import's preview named the workspace while its name field was focused.
    @Test(arguments: [false, true])
    func changingThePlaceholderOrValueWhileEditingKeepsTheLineCentred(changesValue: Bool) throws {
        let (textField, window) = field(size: NSSize(width: 240, height: 36))
        textField.stringValue = ""
        textField.placeholderString = "Imported API"
        window.makeFirstResponder(textField)
        let editor = try #require(textField.currentEditor() as? NSTextView)
        func lineOffset() -> CGFloat {
            let line = NSRect(x: 0, y: editor.textContainerOrigin.y, width: 10, height: InsetTextFieldSupport.textHeight)
            let text = InsetTextFieldSupport.textRect(in: textField.bounds, controlView: textField)
            return textField.convert(line, from: editor).midY - text.midY
        }
        #expect(abs(lineOffset()) < 0.5)

        InsetTextFieldSupport.update(textField, value: changesValue ? "Pets" : nil, placeholder: "Uplink Pets")
        window.displayIfNeeded()
        #expect(textField.placeholderString == "Uplink Pets")
        #expect(textField.currentEditor() === editor)
        #expect(abs(lineOffset()) < 0.5)
    }

    /// An unfocused field's tooltip hit-tests a layout of its own, which has to land where the
    /// cell draws the text rather than at the top of the box.
    @Test(arguments: [36.0, 24.0] as [CGFloat])
    func variableTooltipHitsTheDrawnToken(height: CGFloat) throws {
        let size = NSSize(width: 240, height: height)
        let token = try editorTokenRect(size: size)
        // A separate field that can't take focus: the test window focuses it once a tooltip has been
        // shown, and the tooltip then measures the field editor instead of the cell.
        let (textField, window) = field(size: size)
        textField.refusesFirstResponder = true

        let presenter = VariableTooltipPresenter()
        defer { presenter.dismiss() }
        let resolver = VariableResolver(workspaceVariables: [KeyValuePair(key: "token", value: "secret")], globalVariables: [])
        let tracker = VariableHoverTrackingNSView(text: Self.text, resolver: resolver, presenter: presenter)
        tracker.frame = textField.frame
        window.contentView?.addSubview(tracker)

        func showsTooltip(atFieldPoint point: NSPoint) -> Bool {
            tracker.dismissTooltip()
            tracker.processMouseMovement(at: textField.convert(point, to: nil), in: window)
            #expect(textField.currentEditor() == nil)
            return presenter.isVisible
        }

        // Across the token's height, including its lower half, which used to miss.
        for y in [token.minY + 1, token.midY, token.maxY - 1] {
            #expect(showsTooltip(atFieldPoint: NSPoint(x: token.minX + 1, y: y)), "left edge, y \(y)")
            #expect(showsTooltip(atFieldPoint: NSPoint(x: token.midX, y: y)), "middle, y \(y)")
            #expect(showsTooltip(atFieldPoint: NSPoint(x: token.maxX - 1, y: y)), "right edge, y \(y)")
        }
        // Not in the margin above the text, which used to hit, nor on the spaces either side.
        if token.minY > 4 {
            #expect(!showsTooltip(atFieldPoint: NSPoint(x: token.midX, y: 1)))
        }
        #expect(!showsTooltip(atFieldPoint: NSPoint(x: token.minX - 2, y: token.midY)))
        #expect(!showsTooltip(atFieldPoint: NSPoint(x: token.maxX + 2, y: token.midY)))
    }

    /// The field's pixels as drawn outside the window, so focus and key status don't change them.
    private func rendering(of textField: NSTextField) throws -> Data {
        let bitmap = try #require(textField.bitmapImageRepForCachingDisplay(in: textField.bounds))
        textField.cacheDisplay(in: textField.bounds, to: bitmap)
        return try #require(bitmap.tiffRepresentation)
    }

    /// Which of the field's pixels have any ink. A secure field's dots come out darker, as if
    /// drawn twice over, so compare where they are rather than how dark.
    private func inkedPixels(of textField: NSTextField) throws -> [Bool] {
        let bitmap = try #require(textField.bitmapImageRepForCachingDisplay(in: textField.bounds))
        textField.cacheDisplay(in: textField.bounds, to: bitmap)
        return (0..<bitmap.pixelsHigh).flatMap { y in
            (0..<bitmap.pixelsWide).map { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
        }
    }

    /// A masked field draws dots the size and spacing of a secure field's where the text would be,
    /// and leaves its value alone.
    @Test(arguments: [36.0, 24.0] as [CGFloat])
    func revealOnHoverDrawsDotsInPlaceOfTheText(height: CGFloat) throws {
        let size = NSSize(width: 240, height: height)
        let (masked, _) = field(size: size)
        let field = try #require(masked as? InsetNSTextField)
        field.revealsOnHover = true
        #expect(field.isMaskingText)

        let (dots, _) = self.field(size: size, secure: true)
        let (plain, _) = self.field(size: size)

        #expect(try inkedPixels(of: masked) == (try inkedPixels(of: dots)))
        #expect(try rendering(of: masked) != (try rendering(of: plain)))
        #expect(masked.stringValue == Self.text)

        field.revealsOnHover = false
        #expect(try rendering(of: masked) == (try rendering(of: plain)))
    }

    /// An empty masked field shows its placeholder as written.
    @Test func revealOnHoverDrawsThePlaceholder() throws {
        let size = NSSize(width: 240, height: 24)
        let (masked, _) = field(size: size)
        let (plain, _) = field(size: size)
        for textField in [masked, plain] {
            textField.stringValue = ""
            textField.placeholderString = "No value on this Mac"
        }
        (masked as? InsetNSTextField)?.revealsOnHover = true
        #expect(try rendering(of: masked) == (try rendering(of: plain)))
    }

    /// Editing shows the text as typed, in the same field, so focus stays put.
    @Test func revealOnHoverRevealsWhileEditing() throws {
        let (textField, window) = field(size: NSSize(width: 240, height: 24))
        let field = try #require(textField as? InsetNSTextField)
        field.revealsOnHover = true
        window.makeFirstResponder(field)
        #expect(field.currentEditor() != nil)
        #expect(!field.isMaskingText)

        window.makeFirstResponder(nil)
        #expect(field.isMaskingText)
    }

    /// Focus selects all the text, so a click that focuses the field has to put the caret where it
    /// landed before the field reports focus, which redraws it. Otherwise the whole value flashes
    /// selected.
    @Test(arguments: [false, true])
    func clickPlacesTheCaretBeforeReportingFocus(secure: Bool) throws {
        let (textField, window) = field(size: NSSize(width: 240, height: 24), secure: secure)
        let control = try #require(textField as? NSTextField & InsetTextFieldControl)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        window.makeFirstResponder(nil)

        var selectionWhenFocused: NSRange?
        control.onBecomeFirstResponder = { [unowned textField] in
            selectionWhenFocused = (textField.currentEditor() as? NSTextView)?.selectedRange()
        }

        // Queued and dequeued, as a real click is, so it's `NSApp.currentEvent` while it's handled.
        let location = textField.convert(NSPoint(x: 60, y: 12), to: nil)
        for (type, number) in [(NSEvent.EventType.leftMouseUp, 2), (.leftMouseDown, 1)] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1, pressure: 1
            ))
            NSApp.postEvent(event, atStart: true)
        }
        let click = try #require(NSApp.nextEvent(matching: .leftMouseDown, until: .now + 1, inMode: .default, dequeue: true))
        NSApp.sendEvent(click)

        let editor = try #require(textField.currentEditor() as? NSTextView)
        let caret = editor.selectedRange()
        #expect(caret.length == 0)
        #expect(caret.location > 0 && caret.location < Self.text.count)
        #expect(selectionWhenFocused == caret)
    }

    // MARK: - Masked fields

    /// A masked field in a window, with its value set.
    private func maskedField() throws -> (InsetNSTextField, NSWindow) {
        let (textField, window) = field(size: NSSize(width: 240, height: 24))
        let field = try #require(textField as? InsetNSTextField)
        field.revealsOnHover = true
        return (field, window)
    }

    /// A masked field edits with its own field editor; other fields share the window's.
    @Test func maskedFieldEditsWithItsOwnFieldEditor() throws {
        let (field, window) = try maskedField()
        window.makeFirstResponder(field)
        #expect(field.currentEditor() === field.maskedFieldEditor)

        let (plain, plainWindow) = self.field(size: NSSize(width: 240, height: 24))
        plainWindow.makeFirstResponder(plain)
        #expect(plain.currentEditor() != nil)
        #expect(!(plain.currentEditor() is MaskedFieldEditor))
    }

    /// Accessibility gets a secure text field with no value, before and while editing, as from
    /// `NSSecureTextField`, though the field shows its text while edited.
    @Test func maskedFieldWithholdsItsValueFromAccessibility() throws {
        let (field, window) = try maskedField()
        let cell = try #require(field.cell)
        let range = NSRange(location: 0, length: 3)
        #expect(cell.accessibilitySubrole() == .secureTextField)
        #expect(cell.accessibilityValue() as? String == "")
        #expect(cell.accessibilityNumberOfCharacters() == 0)
        #expect(cell.accessibilityString(for: range) == "")

        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        #expect(editor.accessibilitySubrole() == .secureTextField)
        #expect(editor.accessibilityValue() == "")
        #expect(editor.accessibilityNumberOfCharacters() == 0)
        #expect(editor.accessibilitySelectedText() == "")
        #expect(editor.accessibilityString(for: range) == "")
        #expect(editor.accessibilityAttributedString(for: range)?.length == 0)
        #expect(editor.string == Self.text)
        window.makeFirstResponder(nil)

        field.revealsOnHover = false
        #expect(cell.accessibilitySubrole() != .secureTextField)
        #expect(cell.accessibilityValue() as? String == Self.text)
    }

    /// Copying works, and marks the pasteboard item concealed so clipboard managers skip it.
    @Test func copyingFromAMaskedFieldMarksItConcealed() throws {
        let (field, window) = try maskedField()
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("relay-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        #expect(editor.writeSelection(to: pasteboard, types: editor.writablePasteboardTypes))
        #expect(pasteboard.string(forType: .string) == Self.text)
        #expect(pasteboard.types?.contains(MaskedFieldEditor.concealedType) == true)
    }

    /// Secure event input is on while the field is edited in the active app, and every enable is
    /// undone: when the app deactivates, when editing ends and when the window closes mid-edit.
    @Test func secureEventInputIsOnWhileEditingInTheActiveApp() throws {
        let (field, window) = try maskedField()
        let editor = field.maskedFieldEditor
        var isActive = true
        editor.isApplicationActive = { isActive }

        window.makeFirstResponder(field)
        #expect(editor.holdsSecureEventInput)
        #expect(IsSecureEventInputEnabled())

        isActive = false
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(!editor.holdsSecureEventInput)
        isActive = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(editor.holdsSecureEventInput)

        window.makeFirstResponder(nil)
        #expect(!editor.holdsSecureEventInput)

        window.makeFirstResponder(field)
        #expect(editor.holdsSecureEventInput)
        window.close()
        #expect(!editor.holdsSecureEventInput)
    }

    /// No text service sees or changes what's typed, and none can be turned back on.
    @Test func maskedFieldTurnsOffTextServices() throws {
        let (field, window) = try maskedField()
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? MaskedFieldEditor)

        editor.isContinuousSpellCheckingEnabled = true
        editor.isGrammarCheckingEnabled = true
        editor.isAutomaticSpellingCorrectionEnabled = true
        editor.isAutomaticTextReplacementEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = true
        editor.isAutomaticDashSubstitutionEnabled = true
        editor.isAutomaticLinkDetectionEnabled = true
        editor.isAutomaticDataDetectionEnabled = true
        editor.isAutomaticTextCompletionEnabled = true
        editor.inlinePredictionType = .yes
        editor.writingToolsBehavior = .complete
        #expect(!editor.isContinuousSpellCheckingEnabled)
        #expect(!editor.isGrammarCheckingEnabled)
        #expect(!editor.isAutomaticSpellingCorrectionEnabled)
        #expect(!editor.isAutomaticTextReplacementEnabled)
        #expect(!editor.isAutomaticQuoteSubstitutionEnabled)
        #expect(!editor.isAutomaticDashSubstitutionEnabled)
        #expect(!editor.isAutomaticLinkDetectionEnabled)
        #expect(!editor.isAutomaticDataDetectionEnabled)
        #expect(!editor.isAutomaticTextCompletionEnabled)
        #expect(editor.inlinePredictionType == .no)
        #expect(editor.writingToolsBehavior == .none)

        for action in [
            #selector(NSTextView.toggleContinuousSpellChecking(_:)),
            #selector(NSTextView.toggleGrammarChecking(_:)),
            #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)),
            #selector(NSTextView.toggleAutomaticTextReplacement(_:)),
            #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:)),
            #selector(NSTextView.toggleAutomaticDashSubstitution(_:)),
            #selector(NSTextView.toggleAutomaticLinkDetection(_:)),
            #selector(NSTextView.toggleAutomaticDataDetection(_:)),
            #selector(NSTextView.toggleAutomaticTextCompletion(_:)),
            #selector(NSTextView.orderFrontSubstitutionsPanel(_:)),
            #selector(NSTextView.checkTextInDocument(_:)),
            #selector(NSTextView.checkTextInSelection(_:)),
            #selector(NSText.checkSpelling(_:)),
            #selector(NSText.showGuessPanel(_:)),
            #selector(NSTextView.complete(_:)),
            #selector(NSResponder.showWritingTools(_:)),
            #selector(NSTextView.startSpeaking(_:)),
            #selector(NSTextView.performFindPanelAction(_:)),
        ] {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            #expect(!editor.validateUserInterfaceItem(item), "\(action)")
        }
        #expect(editor.validateUserInterfaceItem(NSMenuItem(title: "", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")))

        #expect(editor.validRequestor(forSendType: .string, returnType: nil) == nil)
        #expect(editor.inputContext?.allowedInputSourceLocales == [NSAllRomanInputSourcesLocaleIdentifier])
    }

    /// Every action a masked field's editor takes is on its allowlist: those in its own context
    /// menu, a text view's standard context menu with its submenus, the app's menus, and every
    /// one-argument method a text view has. One a later macOS adds is refused until it's listed.
    @Test func maskedFieldTakesOnlyAllowlistedActions() throws {
        let (field, window) = try maskedField()
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? MaskedFieldEditor)
        editor.selectAll(nil)

        var actions: [Selector] = []
        func collect(_ menu: NSMenu?) {
            for item in menu?.items ?? [] {
                if let action = item.action { actions.append(action) }
                collect(item.submenu)
            }
        }
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        collect(editor.menu(for: event))
        collect(NSTextView.defaultMenu)
        collect(NSApp.mainMenu)
        let menuActionCount = actions.count
        #expect(menuActionCount > 20)
        for cls: AnyClass in [NSTextView.self, NSText.self, NSView.self, NSResponder.self] {
            var count: UInt32 = 0
            guard let methods = class_copyMethodList(cls, &count) else { continue }
            defer { free(methods) }
            for index in 0..<Int(count) {
                let selector = method_getName(methods[index])
                let name = NSStringFromSelector(selector)
                if name.hasSuffix(":"), name.filter({ $0 == ":" }).count == 1 {
                    actions.append(selector)
                }
            }
        }

        for action in Set(actions) {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            if editor.validateUserInterfaceItem(item) {
                #expect(MaskedFieldEditor.allowedActions.contains(action), "\(action) isn't on the allowlist")
            }
        }

        // From key bindings, a command off the allowlist does nothing.
        for action in Set(actions.prefix(menuActionCount)) where !MaskedFieldEditor.allowedActions.contains(action) {
            editor.doCommand(by: action)
            #expect(editor.string == Self.text, "\(action)")
            #expect(window.firstResponder === editor, "\(action)")
        }
        editor.doCommand(by: NSSelectorFromString("complete:"))
        #expect(editor.string == Self.text)

        // One on it does what it says.
        editor.setSelectedRange(NSRange(location: (Self.text as NSString).length, length: 0))
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(editor.string == String(Self.text.dropLast()))

        // No service is offered the value, whatever type it asks for.
        for type in editor.writablePasteboardTypes + [.string, .rtf, .html, .URL] {
            #expect(editor.validRequestor(forSendType: type, returnType: nil) == nil, "\(type.rawValue)")
            #expect(editor.validRequestor(forSendType: type, returnType: .string) == nil, "\(type.rawValue)")
        }
    }

    /// The context menu is a secure field's, with nothing that looks up, translates, shares or
    /// speaks the selection, and selected text can't be dragged out.
    @Test func maskedFieldOffersOnlyEditingInItsContextMenuAndNoDrag() throws {
        let (field, window) = try maskedField()
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)

        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(editor.menu(for: event))
        #expect(menu.items.map(\.action) == [
            #selector(NSText.cut(_:)),
            #selector(NSText.copy(_:)),
            #selector(NSText.paste(_:)),
            #selector(NSText.delete(_:)),
            #selector(NSText.selectAll(_:))
        ])
        #expect(!menu.items.contains { $0.title.contains(Self.text) || $0.hasSubmenu })
        #expect(!menu.automaticallyInsertsWritingToolsItems)

        let drag = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        #expect(!editor.dragSelection(with: drag, offset: .zero, slideBack: true))
    }
}
