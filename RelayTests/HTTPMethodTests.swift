import Foundation
import Testing
@testable import Relay

@MainActor
struct HTTPMethodTests {
    @Test func methodsAreUppercasedAndStandardOnesMatchTheirConstants() throws {
        #expect(HTTPMethod(rawValue: "get") == .get)
        #expect(HTTPMethod(rawValue: "Options") == .options)

        let propfind = try #require(HTTPMethod(rawValue: "propfind"))
        #expect(propfind.rawValue == "PROPFIND")
        #expect(!propfind.isStandard)
        #expect(HTTPMethod.standard.allSatisfy { $0.isStandard })
    }

    @Test(arguments: ["", "BAD METHOD", "GET(", "PRÜFEN", String(repeating: "A", count: HTTPMethod.maximumLength + 1), "connect"])
    func invalidMethodsAreRejected(input: String) {
        #expect(HTTPMethod(rawValue: input) == nil)
        #expect(HTTPMethod.validationMessage(for: input) != nil)
    }

    @Test func tokenPunctuationIsAllowed() {
        #expect(HTTPMethod(rawValue: "X-PURGE_V2.1!") != nil)
        #expect(HTTPMethod(rawValue: String(repeating: "A", count: HTTPMethod.maximumLength)) != nil)
    }

    @Test func onlyGetHeadAndTraceRefuseABody() throws {
        #expect(!HTTPMethod.get.allowsRequestBody)
        #expect(!HTTPMethod.head.allowsRequestBody)
        #expect(try #require(HTTPMethod(rawValue: "TRACE")).allowsRequestBody == false)
        #expect(try #require(HTTPMethod(rawValue: "QUERY")).allowsRequestBody)
        #expect(HTTPMethod.post.allowsRequestBody)
    }

    @Test func customMethodsHaveAShortLabelThatFitsCompactBadges() throws {
        #expect(HTTPMethod.delete.shortLabel == "DEL")
        #expect(try #require(HTTPMethod(rawValue: "PROPFIND")).shortLabel == "PROP")
        #expect(try #require(HTTPMethod(rawValue: "LOCK")).shortLabel == "LOCK")
    }

    @Test func encodesAsABareStringAndRoundTrips() throws {
        let methods: [HTTPMethod] = [.get, try #require(HTTPMethod(rawValue: "PURGE"))]
        let data = try JSONEncoder().encode(methods)
        #expect(String(decoding: data, as: UTF8.self) == #"["GET","PURGE"]"#)
        #expect(try JSONDecoder().decode([HTTPMethod].self, from: data) == methods)
    }

    @Test func savedRequestsWithCustomMethodsSurviveAReload() throws {
        let request = HTTPRequestModel(
            method: try #require(HTTPMethod(rawValue: "MKCOL")),
            url: "https://dav.example.com/new/",
            workspaceId: UUID()
        )
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(request))
        #expect(decoded.method.rawValue == "MKCOL")
    }

    @Test func invalidStoredMethodsFailToDecode() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(HTTPMethod.self, from: Data(#""BAD METHOD""#.utf8))
        }
    }

    @Test func draftsAndTheCurrentWorkspaceShareCustomMethods() throws {
        let appState = AppState(persistsChanges: false)
        let current = Workspace(name: "Current")
        let other = Workspace(name: "Other")
        appState.workspaces = [current, other]

        let purge = try #require(HTTPMethod(rawValue: "PURGE"))
        let propfind = try #require(HTTPMethod(rawValue: "PROPFIND"))
        let lock = try #require(HTTPMethod(rawValue: "LOCK"))
        let workspaceRequest = HTTPRequestModel(method: purge, workspaceId: current.id)
        let otherRequest = HTTPRequestModel(method: lock, workspaceId: other.id)
        // Created while the other workspace was current, but drafts are shown everywhere.
        let draft = HTTPRequestModel(method: propfind, workspaceId: other.id)
        appState.requests = [workspaceRequest.id: workspaceRequest, otherRequest.id: otherRequest, draft.id: draft]
        appState.draftIds = [draft.id]

        #expect(appState.customMethodsInUse(workspaceId: current.id) == [propfind, purge])
        #expect(appState.customMethodsInUse(workspaceId: other.id) == [lock, propfind])
    }
}
