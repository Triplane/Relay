import Foundation

/// A JSON value in a `JSONDocument`, with the bytes it was written as, so a filter's results can be
/// shown exactly as the server wrote them: keys in its order, numbers and escapes untouched.
nonisolated struct JSONNode: Sendable {
    nonisolated enum Value: Sendable {
        case object([Member])
        case array([JSONNode])
        case string(String)
        case number(Double)
        case bool(Bool)
        case null
    }

    nonisolated struct Member: Sendable {
        let key: String
        let node: JSONNode
    }

    let value: Value
    /// Where the value is in the document's bytes; empty for a literal in a JSONPath expression.
    let range: Range<Int>

    init(_ value: Value, range: Range<Int> = 0..<0) {
        self.value = value
        self.range = range
    }

    /// The child values in document order: an object's member values or an array's elements.
    var children: [JSONNode] {
        switch value {
        case .object(let members): members.map(\.node)
        case .array(let elements): elements
        case .string, .number, .bool, .null: []
        }
    }
}

/// A JSON document parsed by a byte-level parser that keeps each value's place in the source.
/// Pure, linear, and safe off the main actor.
nonisolated struct JSONDocument: Sendable {
    nonisolated enum ParseError: Error, Equatable {
        case invalid
        case tooDeep
        case cancelled
    }

    /// Documents nested deeper than this aren't parsed, as `JSONFormatter` doesn't format them.
    static let maximumDepth = JSONFormatter.maximumDepth

    let bytes: [UInt8]
    let root: JSONNode

    init(data: Data) throws(ParseError) {
        var bytes = [UInt8](data)
        // A byte order mark isn't part of the JSON.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes.removeFirst(3)
        }
        var parser = Parser(bytes: bytes)
        parser.skipWhitespace()
        let root = try parser.parseValue()
        parser.skipWhitespace()
        guard parser.index == bytes.count else { throw .invalid }
        self.bytes = bytes
        self.root = root
    }

    /// The text `node` was written as.
    func text(of node: JSONNode) -> String {
        String(decoding: bytes[node.range], as: UTF8.self)
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        private var parsedValues = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func skipWhitespace() {
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09, 0x0A, 0x0D: index += 1
                default: return
                }
            }
        }

        /// A container still being read: an object waiting for the value of `key`, or an array.
        private enum OpenContainer {
            case object(start: Int, members: [JSONNode.Member], key: String)
            case array(start: Int, elements: [JSONNode])
        }

        /// The value starting here. Iterative, keeping open containers on a stack of its own, since
        /// a recursive parser overflows a background thread's stack on a deeply nested body.
        mutating func parseValue() throws(ParseError) -> JSONNode {
            var open: [OpenContainer] = []
            while true {
                parsedValues += 1
                if parsedValues & 0xFFF == 0, Task.isCancelled { throw .cancelled }
                skipWhitespace()
                guard index < bytes.count else { throw .invalid }
                let start = index
                var node: JSONNode
                switch bytes[index] {
                case UInt8(ascii: "{"):
                    index += 1
                    skipWhitespace()
                    if peek(UInt8(ascii: "}")) {
                        index += 1
                        node = JSONNode(.object([]), range: start..<index)
                    } else {
                        guard open.count < JSONDocument.maximumDepth else { throw .tooDeep }
                        open.append(.object(start: start, members: [], key: try parseKey()))
                        continue
                    }
                case UInt8(ascii: "["):
                    index += 1
                    skipWhitespace()
                    if peek(UInt8(ascii: "]")) {
                        index += 1
                        node = JSONNode(.array([]), range: start..<index)
                    } else {
                        guard open.count < JSONDocument.maximumDepth else { throw .tooDeep }
                        open.append(.array(start: start, elements: []))
                        continue
                    }
                case UInt8(ascii: "\""):
                    let string = try parseString()
                    node = JSONNode(.string(string), range: start..<index)
                case UInt8(ascii: "t"):
                    try expect("true")
                    node = JSONNode(.bool(true), range: start..<index)
                case UInt8(ascii: "f"):
                    try expect("false")
                    node = JSONNode(.bool(false), range: start..<index)
                case UInt8(ascii: "n"):
                    try expect("null")
                    node = JSONNode(.null, range: start..<index)
                default:
                    let number = try parseNumber()
                    node = JSONNode(.number(number), range: start..<index)
                }

                // Hand the value to its container, closing every container it completes, until
                // one wants another value or the root is done.
                attaching: while true {
                    guard let container = open.popLast() else { return node }
                    skipWhitespace()
                    switch container {
                    case .object(let containerStart, var members, let key):
                        members.append(JSONNode.Member(key: key, node: node))
                        if peek(UInt8(ascii: ",")) {
                            index += 1
                            open.append(.object(start: containerStart, members: members, key: try parseKey()))
                            break attaching
                        }
                        guard peek(UInt8(ascii: "}")) else { throw .invalid }
                        index += 1
                        node = JSONNode(.object(members), range: containerStart..<index)
                    case .array(let containerStart, var elements):
                        elements.append(node)
                        if peek(UInt8(ascii: ",")) {
                            index += 1
                            open.append(.array(start: containerStart, elements: elements))
                            break attaching
                        }
                        guard peek(UInt8(ascii: "]")) else { throw .invalid }
                        index += 1
                        node = JSONNode(.array(elements), range: containerStart..<index)
                    }
                }
            }
        }

        /// A member's key and the colon after it.
        private mutating func parseKey() throws(ParseError) -> String {
            skipWhitespace()
            guard peek(UInt8(ascii: "\"")) else { throw .invalid }
            let key = try parseString()
            skipWhitespace()
            guard peek(UInt8(ascii: ":")) else { throw .invalid }
            index += 1
            return key
        }

        private func peek(_ byte: UInt8) -> Bool {
            index < bytes.count && bytes[index] == byte
        }

        private mutating func expect(_ literal: StaticString) throws(ParseError) {
            let count = literal.utf8CodeUnitCount
            guard index + count <= bytes.count else { throw .invalid }
            let expected = UnsafeBufferPointer(start: literal.utf8Start, count: count)
            guard bytes[index..<index + count].elementsEqual(expected) else { throw .invalid }
            index += count
        }

        private mutating func parseNumber() throws(ParseError) -> Double {
            let start = index
            func digits() -> Int {
                let from = index
                while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
                return index - from
            }
            if peek(UInt8(ascii: "-")) { index += 1 }
            if peek(UInt8(ascii: "0")) {
                index += 1
            } else if digits() == 0 {
                throw .invalid
            }
            if peek(UInt8(ascii: ".")) {
                index += 1
                guard digits() > 0 else { throw .invalid }
            }
            if peek(UInt8(ascii: "e")) || peek(UInt8(ascii: "E")) {
                index += 1
                if peek(UInt8(ascii: "+")) || peek(UInt8(ascii: "-")) { index += 1 }
                guard digits() > 0 else { throw .invalid }
            }
            guard let number = Double(String(decoding: bytes[start..<index], as: UTF8.self)) else { throw .invalid }
            return number
        }

        /// A string starting at the opening quote, with its escapes decoded.
        private mutating func parseString() throws(ParseError) -> String {
            index += 1
            var decoded: [UInt8] = []
            var runStart = index
            while index < bytes.count {
                let byte = bytes[index]
                switch byte {
                case UInt8(ascii: "\""):
                    decoded.append(contentsOf: bytes[runStart..<index])
                    index += 1
                    return String(decoding: decoded, as: UTF8.self)
                case UInt8(ascii: "\\"):
                    decoded.append(contentsOf: bytes[runStart..<index])
                    index += 1
                    guard index < bytes.count else { throw .invalid }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "\""): decoded.append(UInt8(ascii: "\""))
                    case UInt8(ascii: "\\"): decoded.append(UInt8(ascii: "\\"))
                    case UInt8(ascii: "/"): decoded.append(UInt8(ascii: "/"))
                    case UInt8(ascii: "b"): decoded.append(0x08)
                    case UInt8(ascii: "f"): decoded.append(0x0C)
                    case UInt8(ascii: "n"): decoded.append(0x0A)
                    case UInt8(ascii: "r"): decoded.append(0x0D)
                    case UInt8(ascii: "t"): decoded.append(0x09)
                    case UInt8(ascii: "u"):
                        var scalar = try parseHexQuad()
                        // A high surrogate pairs with the low surrogate escaped after it.
                        if (0xD800...0xDBFF).contains(scalar),
                           index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                            let resume = index
                            index += 2
                            let low = try parseHexQuad()
                            if (0xDC00...0xDFFF).contains(low) {
                                scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                            } else {
                                index = resume
                            }
                        }
                        let character = Unicode.Scalar(scalar) ?? "\u{FFFD}"
                        decoded.append(contentsOf: String(Character(character)).utf8)
                    default:
                        throw .invalid
                    }
                    runStart = index
                case 0x00..<0x20:
                    throw .invalid
                default:
                    index += 1
                }
            }
            throw .invalid
        }

        private mutating func parseHexQuad() throws(ParseError) -> UInt32 {
            guard index + 4 <= bytes.count else { throw .invalid }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let byte = bytes[index]
                let digit: UInt8
                switch byte {
                case 0x30...0x39: digit = byte - 0x30
                case 0x41...0x46: digit = byte - 0x41 + 10
                case 0x61...0x66: digit = byte - 0x61 + 10
                default: throw .invalid
                }
                value = value << 4 | UInt32(digit)
                index += 1
            }
            return value
        }
    }
}
