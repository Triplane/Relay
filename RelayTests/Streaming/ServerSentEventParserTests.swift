import Foundation
import Testing
@testable import Relay

/// What a message says, without its id and time, for comparing parses.
struct ParsedMessage: Hashable, CustomStringConvertible {
    var kind: TranscriptMessage.Kind
    var direction: TranscriptMessage.Direction
    var text: String?
    var attributes: [String: String]

    init(_ message: TranscriptMessage) {
        kind = message.kind
        direction = message.direction
        text = message.text
        attributes = Dictionary(message.attributes.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    static func event(_ data: String, name: String = "message", id: String? = nil, retry: String? = nil) -> ParsedMessage {
        var attributes = ["event": name]
        attributes["id"] = id
        attributes["retry"] = retry
        return ParsedMessage(kind: .event, direction: .received, text: data, attributes: attributes)
    }

    static func comment(_ text: String) -> ParsedMessage {
        ParsedMessage(kind: .comment, direction: .received, text: text, attributes: [:])
    }

    private init(kind: TranscriptMessage.Kind, direction: TranscriptMessage.Direction, text: String?, attributes: [String: String]) {
        self.kind = kind
        self.direction = direction
        self.text = text
        self.attributes = attributes
    }

    var description: String { "\(kind)(\(text ?? "nil"), \(attributes))" }
}

struct ServerSentEventParserTests {
    private func parse(_ chunks: [Data], maximumLineBytes: Int = ServerSentEventParser.defaultMaximumLineBytes) -> [ParsedMessage] {
        var parser = ServerSentEventParser(maximumLineBytes: maximumLineBytes)
        var messages: [TranscriptMessage] = []
        for chunk in chunks {
            messages += parser.consume(chunk, at: 0)
        }
        messages += parser.finish(at: 0)
        return messages.map(ParsedMessage.init)
    }

    private func parse(_ text: String) -> [ParsedMessage] {
        parse([Data(text.utf8)])
    }

    // MARK: WHATWG examples

    @Test func stockTickerExample() {
        let stream = "data: YHOO\ndata: +2\ndata: 10\n\n"
        #expect(parse(stream) == [.event("YHOO\n+2\n10")])
    }

    @Test func idsCarryOverAndCommentsAreKept() {
        let stream = """
        : test stream

        data: first event
        id: 1

        data:second event
        id

        data:  third event


        """
        #expect(parse(stream) == [
            .comment("test stream"),
            .event("first event", id: "1"),
            .event("second event"),
            .event(" third event"),
        ])
    }

    @Test func emptyDataLinesMakeEvents() {
        let stream = "data\n\ndata\ndata\n\ndata:"
        let messages = parse(stream)
        #expect(Array(messages.prefix(2)) == [.event(""), .event("\n")])
        #expect(messages.count == 3)
        #expect(messages.last?.kind == .notice)
    }

    @Test func spaceAfterTheColonIsOptional() {
        #expect(parse("data:test\n\ndata: test\n\n") == [.event("test"), .event("test")])
    }

    // MARK: Fields

    @Test func eventNamesDefaultToMessage() {
        #expect(parse("event: add\ndata: 1\n\ndata: 2\n\n") == [.event("1", name: "add"), .event("2")])
    }

    @Test func anIdContainingNULIsIgnored() {
        #expect(parse("id: 7\ndata: a\n\nid: 8\u{0}9\ndata: b\n\n") == [.event("a", id: "7"), .event("b", id: "7")])
    }

    @Test func anEmptyIdClearsTheLastOne() {
        #expect(parse("id: 7\ndata: a\n\nid\ndata: b\n\n") == [.event("a", id: "7"), .event("b")])
    }

    @Test func retryIsDigitsOnly() {
        #expect(parse("retry: 3000\ndata: a\n\nretry: 3s\ndata: b\n\nretry: -1\ndata: c\n\n") == [
            .event("a", retry: "3000"),
            .event("b"),
            .event("c"),
        ])
    }

    @Test func aRetryWithoutDataIsANotice() {
        let messages = parse("retry: 1000\n\n")
        #expect(messages.count == 1)
        #expect(messages.first?.kind == .notice)
        #expect(messages.first?.attributes["retry"] == "1000")
    }

    @Test func unknownFieldsAreIgnored() {
        #expect(parse("foo: bar\ndata: a\n\n") == [.event("a")])
    }

    @Test func aBlankLineWithoutDataDispatchesNothing() {
        #expect(parse("event: ping\n\ndata: a\n\n") == [.event("a")])
    }

    // MARK: Line endings, BOM and end of stream

    @Test func everyLineEndingStyleParsesTheSame() {
        let expected: [ParsedMessage] = [.event("a\nb", name: "x"), .event("c")]
        for ending in ["\n", "\r", "\r\n"] {
            let stream = ["event: x", "data: a", "data: b", "", "data: c", "", ""].joined(separator: ending)
            #expect(parse(stream) == expected, "line ending \(ending.debugDescription)")
        }
    }

    @Test func aLeadingBOMIsStripped() {
        #expect(parse("\u{FEFF}data: a\n\n") == [.event("a")])
        // Only the first one.
        #expect(parse("\u{FEFF}\u{FEFF}data: a\n\n") == [])
    }

    @Test func anIncompleteFinalEventIsReported() {
        let messages = parse("data: a\n\ndata: b\n")
        #expect(messages.first == .event("a"))
        #expect(messages.count == 2)
        #expect(messages.last?.kind == .notice)
        #expect(messages.last?.direction == .system)
    }

    @Test func aPartialLineAtTheEndIsReported() {
        #expect(parse("data: a\n\ndata: b").last?.kind == .notice)
        // A cut-off comment isn't an event.
        #expect(parse("data: a\n\n: keep-al") == [.event("a")])
    }

    @Test func aLongLineStopsParsing() {
        let messages = parse([Data("data: ok\n\n".utf8), Data(("data: " + String(repeating: "x", count: 100) + "\n\n").utf8), Data("data: later\n\n".utf8)], maximumLineBytes: 64)
        #expect(messages.count == 2)
        #expect(messages[0] == .event("ok"))
        #expect(messages[1].kind == .error)
    }

    // MARK: Chunking

    static let fixtures: [String] = [
        "data: YHOO\ndata: +2\ndata: 10\n\n",
        "\u{FEFF}: hi\r\nevent: add\r\nid: 1\r\ndata: {\"a\": 1}\r\n\r\ndata: é 🚀 ü\r\rretry: 10\n\n",
        "id: 9\rdata: x\r\rdata: y\r\n\r\n: ping\n\ndata: z",
        "data: 日本語のテキスト\n\nevent: 🎉\ndata: \u{0}\n\n",
    ]

    @Test(arguments: fixtures)
    func everySplitPointGivesTheSameEvents(_ fixture: String) {
        let bytes = Data(fixture.utf8)
        let whole = parse([bytes])
        #expect(!whole.isEmpty)
        for split in 0...bytes.count {
            let chunks = [bytes.prefix(split), bytes.dropFirst(split)].map { Data($0) }
            #expect(parse(chunks) == whole, "split at \(split)")
        }
    }

    @Test(arguments: fixtures)
    func byteAtATimeGivesTheSameEvents(_ fixture: String) {
        let bytes = Data(fixture.utf8)
        #expect(parse(bytes.map { Data([$0]) }) == parse([bytes]))
    }

    @Test func multibyteCharactersSplitAcrossChunksSurvive() {
        let bytes = Array("data: é🚀\n\n".utf8)
        // Split inside the rocket's four bytes.
        let chunks = [Data(bytes[0..<9]), Data(bytes[9...])]
        #expect(parse(chunks) == [.event("é🚀")])
    }

    @Test func messagesAreStampedWithTheChunkOffset() {
        var parser = ServerSentEventParser()
        #expect(parser.consume(Data("data: a\n".utf8), at: 1).isEmpty)
        let messages = parser.consume(Data("\n".utf8), at: 2.5)
        #expect(messages.map(\.offset) == [2.5])
    }

    @Test func anEventsDataIsCappedAndMarkedTruncated() {
        var parser = ServerSentEventParser(maximumEventBytes: 10)
        let messages = parser.consume(Data("data: 123456\ndata: 7890ab\ndata: more\n\ndata: next\n\n".utf8), at: 0)
        #expect(messages.map(\.text) == ["123456\n789", "next"])
        #expect(messages.first?.attribute(ServerSentEventParser.Field.truncated) == "true")
        #expect(messages.last?.attribute(ServerSentEventParser.Field.truncated) == nil)
    }
}
