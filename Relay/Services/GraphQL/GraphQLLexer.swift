import Foundation

/// One token of a GraphQL document, located by UTF-16 offsets so it lines up with `NSTextView`.
nonisolated struct GraphQLToken: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case name
        /// `! $ & ( ) ... : = @ [ ] { | }`.
        case punctuator
        case int
        case float
        case string
        case blockString
        case comment
        /// A character GraphQL doesn't allow, kept so offsets stay meaningful.
        case unknown
    }

    var kind: Kind
    var range: NSRange
    var text: String
    /// False for a string or block string that runs off the end of its line or the input.
    var isTerminated = true

    var end: Int { range.location + range.length }

    func isPunctuator(_ value: String) -> Bool {
        kind == .punctuator && text == value
    }

    func isName(_ value: String) -> Bool {
        kind == .name && text == value
    }
}

/// A fault-tolerant GraphQL lexer: it runs while the user is typing, so it never fails, and an
/// unterminated string runs to the end of its line (a block string to the end of the input).
/// Commas and whitespace are skipped; comments are kept as tokens so callers can tell when the
/// caret is inside one.
nonisolated enum GraphQLLexer {
    static func tokenize(_ text: String) -> [GraphQLToken] {
        tokenize(Array(text.utf16))
    }

    static func tokenize(_ units: [UInt16]) -> [GraphQLToken] {
        var tokens: [GraphQLToken] = []
        var index = 0
        let count = units.count

        func token(_ kind: GraphQLToken.Kind, _ start: Int, _ end: Int, terminated: Bool = true) -> GraphQLToken {
            GraphQLToken(
                kind: kind,
                range: NSRange(location: start, length: end - start),
                text: String(utf16CodeUnits: Array(units[start..<end]), count: end - start),
                isTerminated: terminated
            )
        }

        while index < count {
            let unit = units[index]
            switch unit {
            case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0xFEFF:
                index += 1
            case 0x23: // #
                let start = index
                while index < count, units[index] != 0x0A, units[index] != 0x0D { index += 1 }
                tokens.append(token(.comment, start, index))
            case 0x22: // "
                let start = index
                if index + 2 < count, units[index + 1] == 0x22, units[index + 2] == 0x22 {
                    index += 3
                    var terminated = false
                    while index < count {
                        if units[index] == 0x5C, index + 3 < count, units[index + 1] == 0x22, units[index + 2] == 0x22, units[index + 3] == 0x22 {
                            index += 4
                        } else if units[index] == 0x22, index + 2 < count, units[index + 1] == 0x22, units[index + 2] == 0x22 {
                            index += 3
                            terminated = true
                            break
                        } else {
                            index += 1
                        }
                    }
                    tokens.append(token(.blockString, start, index, terminated: terminated))
                } else {
                    index += 1
                    var terminated = false
                    while index < count {
                        let current = units[index]
                        if current == 0x5C {
                            index = min(count, index + 2)
                        } else if current == 0x22 {
                            index += 1
                            terminated = true
                            break
                        } else if current == 0x0A || current == 0x0D {
                            break
                        } else {
                            index += 1
                        }
                    }
                    tokens.append(token(.string, start, index, terminated: terminated))
                }
            case 0x2E: // .
                let start = index
                if index + 2 < count, units[index + 1] == 0x2E, units[index + 2] == 0x2E {
                    index += 3
                    tokens.append(token(.punctuator, start, index))
                } else {
                    // A partly typed spread (`.` or `..`) is kept as one unknown token.
                    while index < count, units[index] == 0x2E, index - start < 2 { index += 1 }
                    tokens.append(token(.unknown, start, index))
                }
            case 0x21, 0x24, 0x26, 0x28, 0x29, 0x3A, 0x3D, 0x40, 0x5B, 0x5D, 0x7B, 0x7C, 0x7D:
                tokens.append(token(.punctuator, index, index + 1))
                index += 1
            default:
                if isNameStart(unit) {
                    let start = index
                    while index < count, isNameContinue(units[index]) { index += 1 }
                    tokens.append(token(.name, start, index))
                } else if isDigit(unit) || (unit == 0x2D && index + 1 < count && isDigit(units[index + 1])) {
                    let start = index
                    var isFloat = false
                    index += 1
                    while index < count, isDigit(units[index]) { index += 1 }
                    if index + 1 < count, units[index] == 0x2E, isDigit(units[index + 1]) {
                        isFloat = true
                        index += 1
                        while index < count, isDigit(units[index]) { index += 1 }
                    }
                    if index < count, units[index] == 0x65 || units[index] == 0x45 {
                        var lookahead = index + 1
                        if lookahead < count, units[lookahead] == 0x2B || units[lookahead] == 0x2D { lookahead += 1 }
                        if lookahead < count, isDigit(units[lookahead]) {
                            isFloat = true
                            index = lookahead
                            while index < count, isDigit(units[index]) { index += 1 }
                        }
                    }
                    tokens.append(token(isFloat ? .float : .int, start, index))
                } else {
                    // Keeps a surrogate pair together, so the token's text stays valid.
                    let length = UTF16.isLeadSurrogate(unit) && index + 1 < count ? 2 : 1
                    tokens.append(token(.unknown, index, index + length))
                    index += length
                }
            }
        }
        return tokens
    }

    static func isNameStart(_ unit: UInt16) -> Bool {
        (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F
    }

    static func isNameContinue(_ unit: UInt16) -> Bool {
        isNameStart(unit) || isDigit(unit)
    }

    static func isDigit(_ unit: UInt16) -> Bool {
        unit >= 0x30 && unit <= 0x39
    }
}
