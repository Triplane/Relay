import Foundation

/// What the text before the caret asks to complete: a member after `a.b(…).`, a global, or a module
/// name inside `require('…')`. Pure, so it's unit-tested.
nonisolated struct ScriptCompletionContext: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        var name: String
        /// Whether the segment was called, as in `expect(x)`.
        var isCall: Bool
    }

    enum Kind: Equatable, Sendable {
        /// After a dot: the receiver's chain, outermost first.
        case member([Segment])
        case global
        case module
    }

    var kind: Kind
    /// What's been typed of the name being completed.
    var partial: String
    /// The UTF-16 range the completion replaces.
    var replacementRange: NSRange

    private static let quote: UInt16 = 0x27, doubleQuote: UInt16 = 0x22, backtick: UInt16 = 0x60
    private static let backslash: UInt16 = 0x5C, slash: UInt16 = 0x2F, star: UInt16 = 0x2A
    private static let dot: UInt16 = 0x2E, newline: UInt16 = 0x0A
    private static let openParen: UInt16 = 0x28, closeParen: UInt16 = 0x29
    private static let openBracket: UInt16 = 0x5B, closeBracket: UInt16 = 0x5D

    static func isIdentifier(_ unit: UInt16) -> Bool {
        (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F || unit == 0x24
    }

    /// The context at a UTF-16 caret offset, or nil where nothing should be completed (inside a
    /// comment or an ordinary string, or naming a new variable).
    static func parse(_ text: String, caret: Int) -> ScriptCompletionContext? {
        let units = Array(text.utf16.prefix(max(0, caret)))
        let caret = units.count

        switch lexicalState(of: units) {
        case .comment:
            return nil
        case .string(let start):
            return moduleContext(units, stringStart: start, caret: caret)
        case .code:
            break
        }

        var start = caret
        while start > 0, isIdentifier(units[start - 1]) { start -= 1 }
        let partial = String(utf16CodeUnits: Array(units[start..<caret]), count: caret - start)
        // A name can't start with a digit, so `1.5` isn't a member access.
        if let first = partial.utf16.first, first >= 0x30, first <= 0x39 { return nil }
        let range = NSRange(location: start, length: caret - start)

        if start > 0, units[start - 1] == dot {
            guard let chain = chain(before: start - 1, in: units) else { return nil }
            return ScriptCompletionContext(kind: .member(chain), partial: partial, replacementRange: range)
        }

        // Don't suggest while naming something new.
        let previousWord = word(before: start, in: units)
        if ["const", "let", "var", "function", "class", "catch"].contains(previousWord) { return nil }
        return ScriptCompletionContext(kind: .global, partial: partial, replacementRange: range)
    }

    // MARK: - Lexing

    private enum LexicalState {
        case code
        case comment
        /// Inside a string that opened at this offset.
        case string(Int)
    }

    /// Whether the end of `units` is inside a comment or a string, scanning from the start.
    private static func lexicalState(of units: [UInt16]) -> LexicalState {
        var index = 0
        var state = LexicalState.code
        var stringQuote: UInt16 = 0
        var inBlockComment = false
        var inLineComment = false
        while index < units.count {
            let unit = units[index]
            if inLineComment {
                if unit == newline { inLineComment = false }
            } else if inBlockComment {
                if unit == star, index + 1 < units.count, units[index + 1] == slash {
                    inBlockComment = false
                    index += 1
                }
            } else if case .string = state {
                if unit == backslash {
                    index += 1
                } else if unit == stringQuote || (unit == newline && stringQuote != backtick) {
                    state = .code
                }
            } else if unit == slash, index + 1 < units.count, units[index + 1] == slash {
                inLineComment = true
                index += 1
            } else if unit == slash, index + 1 < units.count, units[index + 1] == star {
                inBlockComment = true
                index += 1
            } else if unit == quote || unit == doubleQuote || unit == backtick {
                state = .string(index)
                stringQuote = unit
            }
            index += 1
        }
        if inLineComment || inBlockComment { return .comment }
        return state
    }

    /// `require('lo|` completes module names.
    private static func moduleContext(_ units: [UInt16], stringStart: Int, caret: Int) -> ScriptCompletionContext? {
        let before = String(utf16CodeUnits: Array(units[..<stringStart]), count: stringStart)
        guard before.range(of: #"require\(\s*$"#, options: .regularExpression) != nil else { return nil }
        let start = stringStart + 1
        let partial = String(utf16CodeUnits: Array(units[start..<caret]), count: caret - start)
        guard partial.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return ScriptCompletionContext(kind: .module, partial: partial, replacementRange: NSRange(location: start, length: caret - start))
    }

    /// The receiver chain ending just before the dot at `dotIndex`: `pm.response.headers` gives
    /// [pm, response, headers]; calls such as `expect(a.b)` are skipped over and marked.
    private static func chain(before dotIndex: Int, in units: [UInt16]) -> [Segment]? {
        var segments: [Segment] = []
        var index = dotIndex
        while true {
            var end = index
            var isCall = false
            if end > 0, units[end - 1] == closeParen {
                guard let open = matchingOpen(before: end - 1, in: units, open: openParen, close: closeParen) else { return nil }
                end = open
                isCall = true
            } else if end > 0, units[end - 1] == closeBracket {
                // Indexing (`items[0].`) has no static type to complete.
                return nil
            }
            var start = end
            while start > 0, isIdentifier(units[start - 1]) { start -= 1 }
            // A name can't start with a digit (`1.` is a number).
            guard start < end, !(units[start] >= 0x30 && units[start] <= 0x39) else { return nil }
            let name = String(utf16CodeUnits: Array(units[start..<end]), count: end - start)
            segments.insert(Segment(name: name, isCall: isCall), at: 0)
            if start > 0, units[start - 1] == dot {
                index = start - 1
            } else {
                return segments
            }
        }
    }

    private static func matchingOpen(before closeIndex: Int, in units: [UInt16], open: UInt16, close: UInt16) -> Int? {
        var depth = 0
        var index = closeIndex
        while index >= 0 {
            if units[index] == close { depth += 1 }
            if units[index] == open {
                depth -= 1
                if depth == 0 { return index }
            }
            index -= 1
        }
        return nil
    }

    private static func word(before index: Int, in units: [UInt16]) -> String {
        var end = index
        while end > 0, units[end - 1] == 0x20 || units[end - 1] == 0x09 { end -= 1 }
        guard end < index else { return "" }
        var start = end
        while start > 0, isIdentifier(units[start - 1]) { start -= 1 }
        return String(utf16CodeUnits: Array(units[start..<end]), count: end - start)
    }
}
