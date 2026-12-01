import Foundation

/// Re-indents JSON for the response inspector's Pretty mode, the Messages detail and the editors'
/// Beautify JSON, two spaces a level with `"key": value` and empty containers kept as `{}` / `[]`.
///
/// It only changes whitespace outside strings: every string, number and literal is kept exactly as
/// written, so keys stay in the server's order, `1.4` doesn't become `1.3999999999999999`, and
/// escapes such as `\/` and `é` are left alone. (Round-tripping through `JSONSerialization`
/// changes all three.) The text is checked with `JSONSerialization` first, so anything that isn't
/// one JSON object or array gives nil.
///
/// It runs in time linear in the input, checks for cancellation as it goes and is safe off the main
/// actor.
nonisolated enum JSONFormatter {
    /// Larger documents are left as they are.
    static let maximumInputBytes = 8 * 1024 * 1024
    /// Documents nested deeper than this are left as they are.
    static let maximumDepth = 256

    /// `text` re-indented, or nil when it isn't a JSON object or array, is too large or too deeply
    /// nested, or the current task is cancelled first.
    static func format(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        guard bytes.count <= maximumInputBytes,
              let first = bytes.first(where: { !isWhitespace($0) }), first == openBrace || first == openBracket,
              (try? JSONSerialization.jsonObject(with: Data(bytes))) != nil,
              let output = reindent(bytes)
        else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    /// Valid JSON's bytes with the whitespace between tokens replaced.
    private static func reindent(_ bytes: [UInt8]) -> [UInt8]? {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + bytes.count / 2)
        var depth = 0
        var index = 0

        func newline() {
            output.append(newlineByte)
            for _ in 0..<depth { output.append(space); output.append(space) }
        }

        while index < bytes.count {
            if index & 0xFFFF == 0, Task.isCancelled { return nil }
            let byte = bytes[index]
            switch byte {
            case quote:
                // A string, copied whole: a backslash always escapes the byte after it.
                output.append(byte)
                index += 1
                while index < bytes.count {
                    let character = bytes[index]
                    output.append(character)
                    if character == backslash, index + 1 < bytes.count {
                        output.append(bytes[index + 1])
                        index += 2
                        continue
                    }
                    index += 1
                    if character == quote { break }
                }
                continue
            case openBrace, openBracket:
                output.append(byte)
                var next = index + 1
                while next < bytes.count, isWhitespace(bytes[next]) { next += 1 }
                if next < bytes.count, bytes[next] == (byte == openBrace ? closeBrace : closeBracket) {
                    output.append(bytes[next])
                    index = next + 1
                    continue
                }
                depth += 1
                guard depth <= maximumDepth else { return nil }
                newline()
            case closeBrace, closeBracket:
                depth -= 1
                newline()
                output.append(byte)
            case comma:
                output.append(byte)
                newline()
            case colon:
                output.append(byte)
                output.append(space)
            case _ where isWhitespace(byte):
                break
            default:
                output.append(byte)
            }
            index += 1
        }
        return output
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == space || byte == newlineByte || byte == 0x09 || byte == 0x0D
    }

    private static let quote = UInt8(ascii: "\"")
    private static let backslash = UInt8(ascii: "\\")
    private static let openBrace = UInt8(ascii: "{")
    private static let closeBrace = UInt8(ascii: "}")
    private static let openBracket = UInt8(ascii: "[")
    private static let closeBracket = UInt8(ascii: "]")
    private static let comma = UInt8(ascii: ",")
    private static let colon = UInt8(ascii: ":")
    private static let space = UInt8(ascii: " ")
    private static let newlineByte = UInt8(ascii: "\n")
}
