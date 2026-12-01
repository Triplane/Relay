import Foundation
import Testing
@testable import Relay

struct GraphQLVariablesCompletionTests {
    private static let schema = GraphQLFixtures.starWars
    private static let operation = GraphQLDocument.parse(
        "query Q($ep: Episode!, $review: ReviewInput!, $flag: Boolean, $ids: [ID!]) { hero { name } }"
    ).operations[0]

    private func result(_ textWithCaret: String, explicit: Bool = true, operation: GraphQLOperation? = Self.operation) -> GraphQLCompletionResult? {
        let caret = (textWithCaret as NSString).range(of: "|").location
        let text = textWithCaret.replacingOccurrences(of: "|", with: "")
        return GraphQLVariablesCompletion.complete(text, caret: caret, operation: operation, schema: Self.schema, explicit: explicit)
    }

    private func labels(_ textWithCaret: String, explicit: Bool = true) -> [String] {
        result(textWithCaret, explicit: explicit)?.items.map(\.label) ?? []
    }

    @Test func variableNamesAsKeys() throws {
        let quoted = try #require(result("{\n  \"|", explicit: false))
        #expect(quoted.items.map(\.label) == ["ep", "review", "flag", "ids"])
        #expect(quoted.items[0].insertText == "ep\": ")
        #expect(quoted.items[0].detail == "Episode!")
        #expect(quoted.replacementRange == NSRange(location: 5, length: 0))

        let bare = try #require(result("{ r|", explicit: false))
        #expect(bare.items.map(\.label) == ["review"])
        #expect(bare.items[0].insertText == "\"review\": ")
        #expect(bare.replacementRange == NSRange(location: 2, length: 1))

        // A closing quote that's already there isn't doubled.
        #expect(result("{ \"fl|\" }")?.items.first?.insertText == "flag")

        #expect(labels("{\n  \"ep\": \"EMPIRE\",\n  \"|") == ["review", "flag", "ids"])
        #expect(labels("{ ,, \"ep\" : \"EMPIRE\",, \"re|") == ["review"])
    }

    @Test func enumBooleanAndNullValues() throws {
        let quoted = try #require(result("{ \"ep\": \"|", explicit: false))
        #expect(quoted.items.map(\.label) == ["NEWHOPE", "EMPIRE", "JEDI"])
        #expect(quoted.items[0].insertText == "NEWHOPE\"")
        #expect(result("{ \"ep\": \"|\" }")?.items.first?.insertText == "NEWHOPE")

        let bare = try #require(result("{ \"ep\": E|"))
        #expect(bare.items.map(\.label) == ["EMPIRE", "NEWHOPE", "JEDI"])
        #expect(bare.items[0].insertText == "\"EMPIRE\"")

        #expect(labels("{ \"flag\": |") == ["true", "false", "null"])
        #expect(labels("{ \"ids\": [|") == [])
    }

    @Test func inputObjectFields() {
        #expect(labels("{ \"review\": { \"|") == ["stars", "commentary", "favoriteColor"])
        #expect(labels("{ \"review\": { \"stars\": 5, \"|") == ["commentary", "favoriteColor"])
        #expect(labels("{ \"review\": { \"favoriteColor\": { \"|") == ["red", "green", "blue"])
        #expect(labels("{ \"review\": { \"stars\": 5 }, \"|") == ["ep", "flag", "ids"])
    }

    @Test func toleratesTokensAndInvalidJSON() {
        #expect(labels("{ \"ep\": {{episode}}, \"|") == ["review", "flag", "ids"])
        #expect(labels("{ \"ep\": \"{{episode}}\", \"fl|") == ["flag"])
        #expect(result("{ \"ep\": {{epi|") == nil)
        #expect(result("{ \"ep\" \"|") == nil)
    }

    @Test func nothingWithoutAReason() {
        #expect(result("{ |", explicit: false) == nil)
        #expect(result("|") == nil)
        #expect(result("{ \"|", operation: nil) == nil)
        #expect(result("{ \"ep\": 1|") == nil)
        #expect(result("{ \"we ird|") == nil)
    }
}

struct GraphQLVariablesTemplateTests {
    private let schema = GraphQLFixtures.starWars

    private func operation(_ definitions: String) -> GraphQLOperation {
        GraphQLDocument.parse("query Q(\(definitions)) { hero { name } }").operations[0]
    }

    @Test func placeholdersByType() {
        let operation = operation(
            "$ep: Episode!, $review: ReviewInput!, $flag: Boolean, $ids: [ID!], $name: String = \"Luke\", $when: DateTime, $n: Int, $filter: ReviewFilter"
        )
        #expect(GraphQLVariablesTemplate.make(for: operation, schema: schema) == """
        {
          "ep": "NEWHOPE",
          "review": {
            "stars": 0
          },
          "flag": false,
          "ids": [],
          "name": "Luke",
          "when": null,
          "n": 0,
          "filter": {
            "minStars": 0,
            "episode": "NEWHOPE",
            "and": []
          }
        }
        """)
    }

    @Test func keepsExistingValues() {
        let operation = operation("$ep: Episode!, $review: ReviewInput!, $flag: Boolean")
        let existing = #"{"ep": "JEDI", "gone": 1, "review": {"stars": 5, "commentary": "Good"}}"#
        #expect(GraphQLVariablesTemplate.make(for: operation, schema: schema, existing: existing) == """
        {
          "ep": "JEDI",
          "review": {
            "commentary": "Good",
            "stars": 5
          },
          "flag": false
        }
        """)
        // Text that isn't a JSON object is replaced.
        #expect(GraphQLVariablesTemplate.make(for: operation, schema: schema, existing: "{{vars}}").contains("\"NEWHOPE\""))
    }

    @Test func defaultValuesBecomeJSON() {
        let operation = operation("$ep: Episode = EMPIRE, $f: ReviewFilter = {minStars: 3, and: [{episode: JEDI}]}, $x: Float = 1.5, $s: String = \"a\\\"b\"")
        #expect(GraphQLVariablesTemplate.make(for: operation, schema: schema) == """
        {
          "ep": "EMPIRE",
          "f": {
            "minStars": 3,
            "and": [
              {
                "episode": "JEDI"
              }
            ]
          },
          "x": 1.5,
          "s": "a\\"b"
        }
        """)
    }

    @Test func withoutASchemaOrVariables() {
        #expect(GraphQLVariablesTemplate.make(for: operation("$ep: Episode, $s: String, $b: Boolean!"), schema: nil) == """
        {
          "ep": null,
          "s": "",
          "b": false
        }
        """)
        let empty = GraphQLDocument.parse("{ hero { name } }").operations[0]
        #expect(GraphQLVariablesTemplate.make(for: empty, schema: schema) == "{}")
    }
}
