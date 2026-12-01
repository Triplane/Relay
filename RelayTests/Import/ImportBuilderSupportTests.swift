import Foundation
import Testing
@testable import Relay

struct ImportBuilderSupportTests {
    private func support(parseWarnings: [ConversionWarning] = []) -> ImportBuilderSupport {
        ImportBuilderSupport(workspaceId: UUID(), parseWarnings: parseWarnings)
    }

    private func request(_ url: String = "https://e.com", auth: AuthPolicy = .inherit) -> HTTPRequestModel {
        HTTPRequestModel(name: "R", url: url, auth: auth, workspaceId: UUID())
    }

    // MARK: Media Types

    @Test(arguments: [
        ("application/json", true),
        ("Application/JSON; charset=utf-8", true),
        ("application/problem+json", true),
        ("text/json", true),
        ("application/x-ndjson", false),
        ("application/json-seq", false),
        ("application/jsonl", false),
        ("text/plain", false),
        ("", false),
    ])
    func jsonMediaTypes(mediaType: String, isJSON: Bool) {
        #expect(ImportBuilderSupport.isJSONMediaType(mediaType) == isJSON)
    }

    // MARK: Variables

    @Test func variablesAreRenamedAndOnlyTheFirstOfANameKept() {
        var support = support()
        let rows = [
            KeyValuePair(key: "my host", value: "a"),
            KeyValuePair(key: "my_host", value: "b"),
            KeyValuePair(key: "token", value: "c"),
            KeyValuePair(key: "token", value: "d"),
        ]
        let (variables, renames) = support.variables(rows)

        #expect(variables.map(\.key) == ["my_host", "token"])
        #expect(variables.map(\.value) == ["a", "c"])
        #expect(renames == [ImportPlan.VariableRename(from: "my host", to: "my_host")])
        #expect(support.tally.summaryWarnings() == [
            .renamedVariables([ImportPlan.VariableRename(from: "my host", to: "my_host")]),
            .duplicateVariables(["my_host", "token"]),
        ])
    }

    @Test func renamesReachRequestsRootAuthAndNestedFolders() {
        var support = support()
        support.requests = [request("https://{{my host}}/x")]
        var variables = [KeyValuePair(key: "my_host", value: "{{my host}}")]
        var rootAuth = AuthPolicy.custom(.bearer(token: "{{my host}}"))
        var items: [CollectionItem] = [
            .folder(name: "Outer", children: [
                .folder(name: "Inner", variables: [KeyValuePair(key: "v", value: "{{my host}}")], auth: .custom(.bearer(token: "{{my host}}"))),
            ]),
        ]
        support.applyRenames([ImportPlan.VariableRename(from: "my host", to: "my_host")], variables: &variables, rootAuth: &rootAuth, items: &items)

        #expect(support.requests[0].url == "https://{{my_host}}/x")
        #expect(variables[0].value == "{{my_host}}")
        #expect(rootAuth == .custom(.bearer(token: "{{my_host}}")))
        guard case .folder(let outer) = items[0], case .folder(let inner) = outer.children[0] else {
            Issue.record("Expected nested folders")
            return
        }
        #expect(inner.variables[0].value == "{{my_host}}")
        #expect(inner.auth == .custom(.bearer(token: "{{my_host}}")))
    }

    // MARK: Auth

    @Test func noAuthAtTheRootInheritsTheWorkspaces() {
        var support = support()
        #expect(support.rootAuth(.none) == (.inherit, .inherit))
        #expect(support.rootAuth(.inherit) == (.inherit, .inherit))
        #expect(support.rootAuth(.config(.bearer(token: "t"))) == (.custom(.bearer(token: "t")), .inherit))
    }

    @Test func unsupportedAuthTurnsAuthOffAndCountsTheRequestsBelow() {
        var support = support()
        let (rootAuth, inherited) = support.rootAuth(.unsupported("ASAP"))
        #expect(rootAuth == .none)
        #expect(inherited == .unsupported("ASAP"))

        // A folder that inherits passes it on; one with its own auth stops it.
        #expect(support.folderAuth(.inherit, inheriting: inherited) == (.inherit, .unsupported("ASAP")))
        #expect(support.folderAuth(.none, inheriting: inherited) == (.none, .inherit))

        #expect(support.requestAuth(.inherit, inheriting: inherited) == .none)
        #expect(support.requestAuth(.inherit, inheriting: inherited) == .none)
        #expect(support.requestAuth(.config(.bearer(token: "t")), inheriting: inherited) == .custom(.bearer(token: "t")))
        #expect(support.requestAuth(.inherit, inheriting: .inherit) == .inherit)
        #expect(support.tally.summaryWarnings() == [.unsupportedAuth(name: "ASAP", count: 2)])
    }

    @Test func anAPIKeyWithoutANameTurnsAuthOffAtEveryLevel() {
        var support = support()
        #expect(support.rootAuth(.incompleteAPIKey) == (.none, .inherit))
        #expect(support.folderAuth(.incompleteAPIKey, inheriting: .unsupported("ASAP")) == (.none, .inherit))
        #expect(support.requestAuth(.incompleteAPIKey, inheriting: .inherit) == .none)
        #expect(support.tally[.apiKeyWithoutName] == 3)
    }

    @Test func decodersReportWhatTheyDropThroughTheTally() {
        var support = support()
        let postman = DocumentValue.fields([
            ("type", .string("oauth2")),
            ("oauth2", .fields([("accessToken", .string("abc")), ("grant_type", .string("client_credentials"))])),
        ])
        guard case .config(.oauth2) = support.auth(PostmanAuth.decode(postman)) else {
            Issue.record("Expected OAuth 2")
            return
        }
        let bruno = DocumentValue.fields([("type", .string("awsv4")), ("profileName", .string("dev"))])
        guard case .config(.awsSigV4) = support.auth(OpenCollectionAuth.decode(bruno)) else {
            Issue.record("Expected AWS")
            return
        }
        #expect(support.tally.summaryWarnings() == [.droppedOAuth2Tokens, .droppedAWSProfiles])
    }

    // MARK: Requests

    @Test func methodsRelayCantSendAreSkippedAndNamed() {
        var support = support()
        #expect(support.method("") == .get)
        #expect(support.method("", fallback: .post) == .post)
        #expect(support.method(" patch\n") == .patch)
        #expect(support.method("connect") == nil)
        #expect(support.tally.skippedRequestCount == 1)
        #expect(support.tally.summaryWarnings() == [.skippedMethods(["CONNECT"])])
    }

    @Test func bodiesOfGETAreDroppedAndCounted() {
        var support = support()
        #expect(support.body(.json("{}"), sentWith: .get) == .none)
        #expect(support.body(.json("{}"), sentWith: .post) == .json("{}"))
        #expect(support.body(.none, sentWith: .head) == .none)
        #expect(support.tally[.droppedBodies] == 1)
    }

    @Test func noRequestsIsAnErrorThatSaysWhy() {
        var support = support()
        #expect(throws: ImportError.invalid("The collection has no requests to import.")) { try support.requireRequests() }
        _ = support.method("CONNECT")
        #expect(throws: ImportError.invalid("The collection has no requests Relay can import.")) { try support.requireRequests() }
        support.requests = [request()]
        #expect(throws: Never.self) { try support.requireRequests() }
    }

    // MARK: Text

    @Test func presenceIgnoresNullAndEmptyContainers() {
        #expect(!ImportBuilderSupport.isPresent(nil))
        #expect(!ImportBuilderSupport.isPresent(.null))
        #expect(!ImportBuilderSupport.isPresent(.array([])))
        #expect(!ImportBuilderSupport.isPresent(.fields([])))
        #expect(ImportBuilderSupport.isPresent(.array([.string("a")])))
        #expect(ImportBuilderSupport.isPresent(.string("")))
    }

    @Test func descriptionsAreAStringOrContent() {
        #expect(ImportBuilderSupport.descriptionText(.string("Hi")) == "Hi")
        #expect(ImportBuilderSupport.descriptionText(.fields([("content", .string("Hi")), ("type", .string("text/markdown"))])) == "Hi")
        #expect(!ImportBuilderSupport.hasText(.string("  \n")))
        #expect(ImportBuilderSupport.displayPath("https://e.com") == "/")
        #expect(ImportBuilderSupport.displayPath("https://e.com/a/b?c") == "/a/b?c")
        #expect(ImportBuilderSupport.displayPath("{{base}}/a") == "{{base}}/a")
    }

    // MARK: Result

    @Test func resultWarningsAreParsingTheTallyThenUndefinedVariables() {
        var support = support(parseWarnings: [.unorderedJSONKeys, .unreadableFiles(["a.yml"])])
        support.requests = [request("https://{{host}}/{{process.env.KEY}}")]
        support.tally.count(.droppedExamples)
        let result = support.result(
            format: .postman,
            formatVersion: "2.1",
            title: "T",
            apiVersion: nil,
            collection: Collection(name: "T", items: support.requests.map { .request(id: $0.id) }),
            variables: [],
            rootAuth: .inherit,
            undefinedVariables: .postmanCollection
        )

        #expect(result.warnings.kinds == [
            .unreadableFiles(["a.yml"]),
            .droppedExamples(count: 1),
            .processEnvironmentVariables(["process.env.KEY"]),
            .undefinedVariables(["host"], context: .postmanCollection),
        ])
    }

    // MARK: Encoding

    @Test func encodersReturnWhatTheFormatCantHold() {
        let jwt = AuthPolicy.custom(.jwt(JWTAuth()))
        let (bruno, brunoLosses) = OpenCollectionAuth.encode(jwt)
        #expect(bruno == nil)
        #expect(brunoLosses == [.droppedAuth(name: "JWT Bearer", itemCount: 1)])

        var aws = AWSSigV4Auth()
        aws.placement = .query
        #expect(OpenCollectionAuth.encode(.custom(.awsSigV4(aws))).1 == [.droppedSettings(["AWS Signature query placement"], .bruno)])
        #expect(OpenCollectionAuth.encode(.inherit) == (.string("inherit"), []))

        var claims = JWTAuth()
        claims.addsIssuedAt = true
        let (postman, postmanLosses) = PostmanAuth.encode(.custom(.jwt(claims)))
        #expect(postman?["type"]?.stringValue == "jwt")
        #expect(postmanLosses == [.droppedJWTTimeClaims])
        #expect(PostmanAuth.encode(.inherit).0 == nil)
    }
}
