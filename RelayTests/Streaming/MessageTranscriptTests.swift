import Foundation
import Testing
@testable import Relay

struct MessageTranscriptTests {
    private func event(_ text: String, at offset: TimeInterval = 0) -> TranscriptMessage {
        TranscriptMessage(offset: offset, kind: .event, text: text, attributes: [TranscriptAttribute(name: "event", value: "message")])
    }

    @Test func appendingPastTheMessageCapDropsTheOldest() {
        var transcript = MessageTranscript()
        let limits = TranscriptLimits(maximumMessages: 3, maximumBytes: .max)
        transcript.append(contentsOf: (1...5).map { event("\($0)") }, limits: limits)
        #expect(transcript.messages.map(\.text) == ["3", "4", "5"])
        #expect(transcript.droppedCount == 2)
        transcript.append(event("6"), limits: limits)
        #expect(transcript.messages.map(\.text) == ["4", "5", "6"])
        #expect(transcript.droppedCount == 3)
    }

    @Test func appendingPastTheByteCapDropsTheOldest() {
        var transcript = MessageTranscript()
        let message = event("0123456789")
        let limits = TranscriptLimits(maximumMessages: .max, maximumBytes: message.storageBytes * 2)
        transcript.append(contentsOf: (0..<4).map { _ in event("0123456789") }, limits: limits)
        #expect(transcript.messages.count == 2)
        #expect(transcript.droppedCount == 2)
        #expect(transcript.storageBytes == message.storageBytes * 2)
    }

    @Test func theNewestMessageIsKeptEvenWhenItIsTooLarge() {
        var transcript = MessageTranscript()
        transcript.append(contentsOf: [event("a"), event(String(repeating: "x", count: 100))], limits: TranscriptLimits(maximumMessages: 10, maximumBytes: 10))
        #expect(transcript.messages.count == 1)
        #expect(transcript.droppedCount == 1)
    }

    @Test func trimmingKeepsTheNewestAndAddsToTheDroppedCount() {
        var transcript = MessageTranscript(droppedCount: 4)
        transcript.append(contentsOf: (1...10).map { event("\($0)") }, limits: .live)
        transcript.endReason = .stoppedByUser
        let trimmed = transcript.trimmed(to: TranscriptLimits(maximumMessages: 4, maximumBytes: .max))
        #expect(trimmed.messages.map(\.text) == ["7", "8", "9", "10"])
        #expect(trimmed.droppedCount == 10)
        #expect(trimmed.endReason == .stoppedByUser)
        #expect(transcript.messages.count == 10)
    }

    @Test func mapTextsTransformsTextsAndAttributeValues() {
        var transcript = MessageTranscript(messages: [
            TranscriptMessage(offset: 1, kind: .event, text: "secret", attributes: [TranscriptAttribute(name: "id", value: "42")]),
            TranscriptMessage(offset: 2, kind: .comment, text: nil),
        ])
        transcript.endReason = .error("boom")
        let mapped = transcript.mapTexts { "<\($0)>" }
        #expect(mapped.messages[0].text == "<secret>")
        #expect(mapped.messages[0].attributes == [TranscriptAttribute(name: "id", value: "<42>")])
        #expect(mapped.messages[1].text == nil)
        #expect(mapped.endReason == .error("<boom>"))
        #expect(mapped.storageBytes == mapped.messages.reduce(0) { $0 + $1.storageBytes })
    }

    @Test(arguments: [
        MessageTranscript.EndReason.serverClosed, .stoppedByUser, .idleTimeout, .capReached, .error("Lost connection"),
    ])
    func roundTripsThroughJSON(_ reason: MessageTranscript.EndReason) throws {
        var transcript = MessageTranscript(messages: [
            event("hello", at: 0.25),
            TranscriptMessage(offset: 0.5, direction: .sent, kind: .binary, data: Data([0, 1, 2])),
            TranscriptMessage(offset: 0.75, direction: .system, kind: .notice, text: "note"),
        ], droppedCount: 3)
        transcript.endReason = reason
        let data = try JSONEncoder().encode(transcript)
        #expect(try JSONDecoder().decode(MessageTranscript.self, from: data) == transcript)
    }

    @Test func unknownValuesDecodeLeniently() throws {
        let json = """
        {"messages":[
            {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","offset":1,"direction":"sideways","kind":"hologram","text":"x"},
            {"offset":"bad","kind":"event"}
        ],"endReason":"meteor"}
        """
        let transcript = try JSONDecoder().decode(MessageTranscript.self, from: Data(json.utf8))
        #expect(transcript.messages.count == 2)
        #expect(transcript.messages[0].kind == .notice)
        #expect(transcript.messages[0].direction == .system)
        #expect(transcript.messages[1].kind == .event)
        #expect(transcript.messages[1].offset == 0)
        #expect(transcript.endReason == nil)
    }

    @Test func aResponseWithATranscriptRoundTrips() throws {
        var transcript = MessageTranscript(messages: [event("a")])
        transcript.endReason = .serverClosed
        let response = HTTPResponseModel(statusCode: 200, bodyData: Data("data: a\n\n".utf8), mimeType: "text/event-stream", requestId: UUID(), transcript: transcript)
        let decoded = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONEncoder().encode(response))
        #expect(decoded.transcript == transcript)
    }

    @Test func aResponseWithoutATranscriptLeavesTheKeyOutAndOldJSONDecodes() throws {
        let response = HTTPResponseModel(statusCode: 200, requestId: UUID())
        let data = try JSONEncoder().encode(response)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["transcript"] == nil)
        #expect(try JSONDecoder().decode(HTTPResponseModel.self, from: data).transcript == nil)
    }
}
