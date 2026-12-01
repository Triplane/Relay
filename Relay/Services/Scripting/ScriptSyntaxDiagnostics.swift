import Foundation
import JavaScriptCore

/// A script's syntax error as the editor shows it: the message JavaScriptCore would fail the send
/// with, and the text to underline.
///
/// JavaScriptCore reports a syntax error's line but not its column, so the column is found by
/// checking prefixes of the error's line: the shortest prefix that still fails with the same
/// message on the same line ends just after the offending token. That's a handful of syntax
/// checks, cheap enough to run on every pause in typing (off the main thread).
nonisolated enum ScriptSyntaxDiagnostics {
    /// The script's first syntax error, as JavaScriptCore reports only one; empty when it's valid.
    static func diagnose(_ source: String) -> [CodeDiagnostic] {
        guard source.contains(where: { !$0.isWhitespace }),
              let context = JSCore.makeContext() else { return [] }
        func check(_ text: String) -> ScriptErrorInfo? {
            JSCore.syntaxError(in: ScriptSession.wrap(text), context: context)
        }
        guard let error = check(source) else { return [] }

        let units = Array(source.utf16)
        let lines = lineRanges(in: units)
        var message = error.name == "SyntaxError" || error.name.isEmpty ? error.message : "\(error.name): \(error.message)"

        // Past the last line is the wrapper's closing `})`: the script ended too soon.
        guard let line = error.line, line >= 1, line <= lines.count else {
            if error.message == "Unexpected token '}'" {
                message = "Unexpected end of script"
            }
            return [CodeDiagnostic(range: lastToken(before: units.count, in: units), message: message)]
        }

        let lineRange = lines[line - 1]
        func failsTheSameWay(_ length: Int) -> Bool {
            let prefix = String(utf16CodeUnits: Array(units[0..<length]), count: length)
            guard let prefixError = check(prefix) else { return false }
            return prefixError.message == error.message && prefixError.line == line
        }

        var range: NSRange?
        if lineRange.length > 0, failsTheSameWay(NSMaxRange(lineRange)) {
            var low = lineRange.location + 1, high = NSMaxRange(lineRange)
            while low < high {
                let middle = (low + high) / 2
                if failsTheSameWay(middle) { high = middle } else { low = middle + 1 }
            }
            range = tokenRange(endingAt: low, quoted: quotedToken(in: error.message), lineStart: lineRange.location, units: units)
        }
        return [CodeDiagnostic(
            range: range ?? trimmed(lineRange, in: units) ?? lastToken(before: lineRange.location, in: units),
            message: message
        )]
    }

    // MARK: - Locating the Error

    /// Each line's content, without its terminator. JavaScript ends lines at `\n`, `\r`, `\r\n`,
    /// U+2028 and U+2029, so these match JavaScriptCore's line numbers.
    static func lineRanges(in units: [UInt16]) -> [NSRange] {
        var lines: [NSRange] = []
        var start = 0
        var index = 0
        while index < units.count {
            switch units[index] {
            case 0x0A, 0x2028, 0x2029:
                lines.append(NSRange(location: start, length: index - start))
                start = index + 1
            case 0x0D:
                lines.append(NSRange(location: start, length: index - start))
                if index + 1 < units.count, units[index + 1] == 0x0A { index += 1 }
                start = index + 1
            default:
                break
            }
            index += 1
        }
        lines.append(NSRange(location: start, length: units.count - start))
        return lines
    }

    /// The first `'…'` in a message, such as `;` in "Unexpected token ';'".
    private static func quotedToken(in message: String) -> [UInt16]? {
        let parts = message.split(separator: "'", omittingEmptySubsequences: false)
        guard parts.count >= 3, !parts[1].isEmpty else { return nil }
        return Array(parts[1].utf16)
    }

    /// The token that ends at `end`: the message's quoted token if it's there, otherwise the name
    /// or single character before `end`.
    private static func tokenRange(endingAt end: Int, quoted: [UInt16]?, lineStart: Int, units: [UInt16]) -> NSRange? {
        if let quoted, quoted.count <= end - lineStart {
            var start = end - quoted.count
            while start >= lineStart {
                if Array(units[start..<(start + quoted.count)]) == quoted {
                    return NSRange(location: start, length: quoted.count)
                }
                start -= 1
            }
        }
        guard end > lineStart, !isWhitespace(units[end - 1]) else { return nil }
        return token(endingAt: end, lowerBound: lineStart, in: units)
    }

    /// The name, or else the single character, ending at `end`.
    private static func token(endingAt end: Int, lowerBound: Int, in units: [UInt16]) -> NSRange {
        var start = end - 1
        if ScriptCompletionContext.isIdentifier(units[start]) {
            while start > lowerBound, ScriptCompletionContext.isIdentifier(units[start - 1]) { start -= 1 }
        } else if start > lowerBound, UTF16.isTrailSurrogate(units[start]), UTF16.isLeadSurrogate(units[start - 1]) {
            start -= 1
        }
        return NSRange(location: start, length: end - start)
    }

    /// The line's content without leading and trailing whitespace; nil when that's nothing.
    private static func trimmed(_ line: NSRange, in units: [UInt16]) -> NSRange? {
        var start = line.location, end = NSMaxRange(line)
        while start < end, isWhitespace(units[start]) { start += 1 }
        while end > start, isWhitespace(units[end - 1]) { end -= 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// The last token before `limit`, for an error at the end of the script or on a blank line.
    private static func lastToken(before limit: Int, in units: [UInt16]) -> NSRange {
        var end = min(limit, units.count)
        while end > 0, isWhitespace(units[end - 1]) { end -= 1 }
        guard end > 0 else {
            // Only whitespace before it: mark the first character there is.
            return NSRange(location: 0, length: min(1, units.count))
        }
        return token(endingAt: end, lowerBound: 0, in: units)
    }

    private static func isWhitespace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0xFEFF, 0x2028, 0x2029: true
        default: false
        }
    }
}
