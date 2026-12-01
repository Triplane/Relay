import Foundation
import Testing
@testable import Relay

struct RequestDocumentationTests {
    private static let documented = RequestDocumentation(
        summary: "List pets",
        description: "Returns **all** pets.",
        operationId: "listPets",
        tags: ["pet"],
        isDeprecated: true,
        externalDocs: ExternalDocumentation(url: "https://docs.example.com", description: "Guide")
    )

    private func jsonObject(_ request: HTTPRequestModel) throws -> [String: Any] {
        let data = try JSONEncoder().encode(request)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Coding

    @Test func roundTripsThroughJSON() throws {
        let request = HTTPRequestModel(name: "Pets", documentation: Self.documented, workspaceId: UUID())
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(request))

        #expect(decoded == request)
        #expect(decoded.documentation == Self.documented)
    }

    @Test func emptyDocumentationIsLeftOutOfTheJSON() throws {
        let object = try jsonObject(HTTPRequestModel(name: "Plain", workspaceId: UUID()))

        #expect(object["documentation"] == nil)
        #expect(Set(object.keys) == ["id", "name", "method", "url", "headers", "queryParams", "body", "workspaceId", "createdAt", "updatedAt"])
    }

    @Test func aRequestWithoutAuthInheritsAndInheritingIsLeftOut() throws {
        var object = try jsonObject(HTTPRequestModel(name: "Hand-written", auth: .none, workspaceId: UUID()))
        object["auth"] = nil
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.auth == .inherit)

        var none = decoded
        none.auth = .none
        #expect(try jsonObject(none)["auth"] != nil)
    }

    @Test func emptyFieldsAreLeftOutOfTheDocumentation() throws {
        let request = HTTPRequestModel(documentation: RequestDocumentation(description: "Only this."), workspaceId: UUID())
        let documentation = try #require(try jsonObject(request)["documentation"] as? [String: Any])

        #expect(documentation.count == 1)
        #expect(documentation["description"] as? String == "Only this.")
    }

    @Test func documentationUsesOpenAPIFieldNames() throws {
        let request = HTTPRequestModel(documentation: Self.documented, workspaceId: UUID())
        let documentation = try #require(try jsonObject(request)["documentation"] as? [String: Any])

        #expect(Set(documentation.keys) == ["summary", "description", "operationId", "tags", "deprecated", "externalDocs"])
        #expect(documentation["deprecated"] as? Bool == true)
        #expect((documentation["externalDocs"] as? [String: String]) == ["url": "https://docs.example.com", "description": "Guide"])
    }

    @Test func requestsSavedWithoutDocumentationStillDecode() throws {
        let json = """
        {
          "id": "\(UUID().uuidString)", "name": "Old", "method": "GET", "url": "https://example.com",
          "headers": [], "queryParams": [], "body": {"none": {}}, "workspaceId": "\(UUID().uuidString)",
          "createdAt": 0, "updatedAt": 0
        }
        """
        let request = try JSONDecoder().decode(HTTPRequestModel.self, from: Data(json.utf8))

        #expect(request.documentation.isEmpty)
    }

    @Test func partialDocumentationDecodes() throws {
        let json = #"{"description":"Hi","externalDocs":{"url":"https://x.example"}}"#
        let documentation = try JSONDecoder().decode(RequestDocumentation.self, from: Data(json.utf8))

        #expect(documentation == RequestDocumentation(description: "Hi", externalDocs: ExternalDocumentation(url: "https://x.example")))
    }

    // MARK: Variables

    @Test func previewResolvesVariablesInEveryField() {
        let resolver = VariableResolver(layers: [
            VariableResolver.Layer(scope: .global, variables: [
                KeyValuePair(key: "name", value: "Pets"),
                KeyValuePair(key: "docs", value: "https://docs.example.com"),
                KeyValuePair(key: "blank", value: "")
            ])
        ])
        let documentation = RequestDocumentation(
            summary: "List {{name}}",
            description: "Returns **{{name}}** and {{missing}}.",
            operationId: "list{{name}}",
            tags: ["{{name}}", "{{blank}}", "store"],
            isDeprecated: true,
            externalDocs: ExternalDocumentation(url: "{{docs}}/pets", description: "{{name}} guide")
        )

        #expect(resolver.resolveDocumentation(documentation) == RequestDocumentation(
            summary: "List Pets",
            description: "Returns **Pets** and {{missing}}.",
            operationId: "listPets",
            tags: ["Pets", "store"],
            isDeprecated: true,
            externalDocs: ExternalDocumentation(url: "https://docs.example.com/pets", description: "Pets guide")
        ))
    }

    // MARK: Markdown

    @Test func parsesHeadingsParagraphsAndRules() {
        let blocks = MarkdownBlock.parse("""
        # Title #

        First line
        continues here.\\
        After a hard break.

        Setext
        ------

        ***
        """)

        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("First line continues here.\nAfter a hard break."),
            .heading(level: 2, text: "Setext"),
            .rule,
        ])
    }

    @Test func parsesListsWithNestingContinuationAndTasks() {
        let blocks = MarkdownBlock.parse("""
        - one
          still one
          - nested

        - [x] done
        1. first
        2) second
        Paragraph after.
        """)

        #expect(blocks == [
            .list([
                MarkdownListItem(marker: "•", level: 0, text: "one still one"),
                MarkdownListItem(marker: "•", level: 1, text: "nested"),
                MarkdownListItem(marker: "☑", level: 0, text: "done"),
                MarkdownListItem(marker: "1.", level: 0, text: "first"),
                MarkdownListItem(marker: "2)", level: 0, text: "second Paragraph after."),
            ]),
        ])
    }

    @Test func parsesCodeQuotesAndTables() {
        let blocks = MarkdownBlock.parse("""
        ```json
        { "a": 1 }

        # not a heading
        ```
        > Quoted
        > text

        | Code | Meaning |
        |:-----|--------:|
        | 200  | OK \\| fine |
        | 404  |

            indented code
        """)

        #expect(blocks == [
            .code(language: "json", text: "{ \"a\": 1 }\n\n# not a heading"),
            .quote("Quoted text"),
            .table(header: ["Code", "Meaning"], rows: [["200", "OK | fine"], ["404", ""]]),
            .code(language: "", text: "indented code"),
        ])
    }

    @Test func textWithPipesButNoDelimiterRowIsAParagraph() {
        #expect(MarkdownBlock.parse("a | b\nc") == [.paragraph("a | b c")])
    }

    @Test func unclosedFenceRunsToTheEnd() {
        #expect(MarkdownBlock.parse("```\ncode") == [.code(language: "", text: "code")])
    }
}
