import Foundation
import Testing
@testable import Relay

/// Quitting saves edits still inside the save debounce and waits for history writes.
@MainActor
@Suite(.serialized)
struct TerminationTests {
    @Test func anEditJustBeforeQuittingIsSaved() async throws {
        let fixture = await AppStateFolderFixture()
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        await fixture.appState.saveNow()

        var request = try #require(fixture.appState.requests[ids[0]])
        request.url = "https://example.com/edited"
        fixture.appState.updateRequest(request)
        // Straight away, well inside the 500 ms debounce.
        await fixture.appState.prepareForTermination()

        await fixture.relaunch()
        #expect(fixture.appState.requests[ids[0]]?.url == "https://example.com/edited")
    }

    @Test func aHistoryWriteInFlightIsWaitedFor() async throws {
        let fixture = await AppStateFolderFixture()
        let request = HTTPRequestModel(url: "https://example.com/sent", workspaceId: fixture.workspaceId)
        let response = HTTPResponseModel(statusCode: 200, requestId: request.id)
        fixture.appState.finishSend(request, response: response, trackedAs: request.id) { _, _ in }

        await fixture.appState.prepareForTermination()

        let onDisk = try await fixture.storage.loadHistory(limit: 10)
        #expect(onDisk.map(\.request.url) == ["https://example.com/sent"])
    }

    @Test func overlappingSavesBothFinish() async throws {
        let fixture = await AppStateFolderFixture()
        let (_, ids) = await fixture.addCollection("API", requests: ["One"])
        var request = try #require(fixture.appState.requests[ids[0]])

        request.url = "https://example.com/first"
        fixture.appState.updateRequest(request)
        async let first: Void = fixture.appState.saveNow()
        request.url = "https://example.com/second"
        fixture.appState.updateRequest(request)
        async let second: Void = fixture.appState.saveNow()
        _ = await (first, second)

        await fixture.relaunch()
        #expect(fixture.appState.requests[ids[0]]?.url == "https://example.com/second")
    }

    @Test func runWithinReturnsAtTheTimeout() async {
        let clock = ContinuousClock()
        let start = clock.now
        await RelayAppDelegate.run(within: .milliseconds(100)) {
            try? await Task.sleep(for: .seconds(30))
        }
        #expect(clock.now - start < .seconds(5))
    }
}
