import Foundation
import Testing
@testable import Relay

/// The status badge's label for a send that got no response.
struct ResponseFailureTitleTests {
    @Test func aResponseThatArrivedHasNoFailureTitle() {
        #expect(HTTPResponseModel(statusCode: 404, statusText: "not found", requestId: UUID()).failureTitle == nil)
    }

    @Test func aFailureWithoutScriptsIsAConnectionFailure() {
        let response = HTTPResponseModel(statusCode: 0, statusText: "The request timed out.", requestId: UUID())
        #expect(response.failureTitle == "Connection Failure")
    }

    /// Read from what history already stores, so entries recorded before the title existed get it.
    @Test func aDecodedScriptFailureIsAScriptError() throws {
        let origin = ScriptOrigin(phase: .preRequest, owner: .request(UUID()), ownerName: "Get")
        var response = HTTPResponseModel(statusCode: 0, statusText: "Pre-request script failed: Error: bad", requestId: UUID())
        response.scriptReport = ScriptReport(errors: [ScriptErrorEntry(message: "bad", origin: origin)])
        let decoded = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONEncoder().encode(response))
        #expect(decoded.failureTitle == "Script Error")
    }
}
