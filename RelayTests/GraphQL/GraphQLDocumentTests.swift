import Foundation
import Testing
@testable import Relay

struct GraphQLLexerTests {
    private func kinds(_ text: String) -> [GraphQLToken.Kind] {
        GraphQLLexer.tokenize(text).map(\.kind)
    }

    private func texts(_ text: String) -> [String] {
        GraphQLLexer.tokenize(text).map(\.text)
    }

    @Test func tokenizesADocument() {
        let tokens = GraphQLLexer.tokenize(#"query Q($id: ID! = "x") { a(b: -1.5e3, c: 7, d: """x""") ...on T @d }"#)
        #expect(tokens.map(\.text) == [
            "query", "Q", "(", "$", "id", ":", "ID", "!", "=", "\"x\"", ")", "{",
            "a", "(", "b", ":", "-1.5e3", "c", ":", "7", "d", ":", "\"\"\"x\"\"\"", ")",
            "...", "on", "T", "@", "d", "}"
        ])
        #expect(tokens[16].kind == .float)
        #expect(tokens[19].kind == .int)
        #expect(tokens[22].kind == .blockString)
        #expect(tokens[9].kind == .string)
        #expect(tokens[0].range == NSRange(location: 0, length: 5))
    }

    @Test func unterminatedStrings() {
        let line = GraphQLLexer.tokenize("\"abc")
        #expect(line.count == 1)
        #expect(line[0].isTerminated == false)
        #expect(line[0].range == NSRange(location: 0, length: 4))

        // A plain string ends at its line, so the next line still lexes.
        #expect(texts("a(b: \"abc\n{ x }") == ["a", "(", "b", ":", "\"abc", "{", "x", "}"])

        let block = GraphQLLexer.tokenize("\"\"\"abc\n{ x }")
        #expect(block.count == 1)
        #expect(block[0].kind == .blockString)
        #expect(block[0].isTerminated == false)

        let escaped = GraphQLLexer.tokenize(#""a\"b" c"#)
        #expect(escaped.map(\.text) == [#""a\"b""#, "c"])
        #expect(GraphQLLexer.tokenize(#""""a \""" b""""#).count == 1)
    }

    @Test func commentsAndOddCharacters() {
        #expect(kinds("# hi\nfoo") == [.comment, .name])
        #expect(texts("..") == [".."])
        #expect(kinds("....") == [.punctuator, .unknown])
        let emoji = GraphQLLexer.tokenize("{ a: \"😀\" } 😀")
        #expect(emoji.last?.kind == .unknown)
        #expect(emoji.last?.text == "😀")
        #expect(emoji.last?.range.length == 2)
        #expect(texts("a,b,,c") == ["a", "b", "c"])
        #expect(kinds("-") == [.unknown])
        #expect(texts("1e") == ["1", "e"])
    }

    @Test func neverCrashesOnArbitraryInput() {
        let alphabet: [Character] = [
            "{", "}", "(", ")", "[", "]", ":", "$", "@", "!", "=", ".", "\"", "#",
            "a", "b", "c", "o", "n", "_", "\\", " ", "0", "1", "-", "\n", ",", "😀"
        ]
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for _ in 0..<300 {
            var text = ""
            for _ in 0..<40 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                text.append(alphabet[Int(seed >> 33) % alphabet.count])
            }
            _ = GraphQLLexer.tokenize(text)
            let document = GraphQLDocument.parse(text)
            for caret in stride(from: 0, through: text.utf16.count, by: 3) {
                _ = GraphQLCompletion.complete(text, caret: caret, schema: GraphQLFixtures.starWars, explicit: true)
                _ = document.operation(at: caret)
            }
            _ = GraphQLVariablesCompletion.complete(text, caret: text.utf16.count / 2, operation: document.operations.first, schema: GraphQLFixtures.starWars, explicit: true)
        }
    }
}

struct GraphQLDocumentParserTests {
    @Test func parsesOperationsAndFragments() throws {
        let text = """
        query Hero($episode: Episode = EMPIRE, $ids: [ID!]!, $filter: ReviewFilter = {minStars: 3}) @cached {
          hero(episode: $episode) { ...Names }
        }

        mutation AddReview($review: ReviewInput!) {
          createReview(review: $review) { stars }
        }

        fragment Names on Character { name }
        subscription { reviewAdded { stars } }
        """
        let document = GraphQLDocument.parse(text)
        #expect(document.namedOperations == ["Hero", "AddReview"])
        #expect(document.operations.map(\.type) == [.query, .mutation, .subscription])
        #expect(document.operations[2].name == nil)
        #expect(document.fragments == [GraphQLFragmentDefinition(
            name: "Names",
            typeCondition: "Character",
            range: (text as NSString).range(of: "fragment Names on Character { name }")
        )])

        let hero = try #require(document.operation(named: "Hero"))
        #expect(hero.variables.map(\.name) == ["episode", "ids", "filter"])
        #expect(hero.variables.map(\.typeText) == ["Episode", "[ID!]!", "ReviewFilter"])
        #expect(hero.variables[1].type == .nonNull(.list(.nonNull(.named("ID")))))
        #expect(hero.variables.map(\.defaultValue) == ["EMPIRE", nil, "{minStars: 3}"])

        let heroEnd = (text as NSString).range(of: "}\n\nmutation").location + 1
        #expect(hero.range == NSRange(location: 0, length: heroEnd))
        let mutationOffset = (text as NSString).range(of: "createReview").location
        #expect(document.operation(at: mutationOffset)?.name == "AddReview")
        #expect(document.operation(at: 5)?.name == "Hero")
        #expect(document.operation(at: heroEnd + 1) == nil)
    }

    @Test func shorthandIsAnAnonymousQuery() {
        let document = GraphQLDocument.parse("{ hero { name } }")
        #expect(document.operations.count == 1)
        #expect(document.operations[0].type == .query)
        #expect(document.operations[0].name == nil)
        #expect(document.operations[0].range == NSRange(location: 0, length: 17))
        #expect(document.namedOperations.isEmpty)
    }

    @Test func partialDocuments() {
        let unclosed = GraphQLDocument.parse("query A($id: ID!) { hero { name")
        #expect(unclosed.operations.count == 1)
        #expect(unclosed.operations[0].variables.map(\.name) == ["id"])
        #expect(unclosed.operations[0].range.length == 31)

        // A definition at the start of a line ends one still being typed.
        let interrupted = GraphQLDocument.parse("query A { hero {\nquery B { droid(id: 1) { name } }")
        #expect(interrupted.namedOperations == ["A", "B"])
        #expect(interrupted.operation(at: 12)?.name == "A")
        #expect(interrupted.operation(at: 25)?.name == "B")

        let missingType = GraphQLDocument.parse("mutation M($x: ")
        #expect(missingType.operations.first?.variables == [GraphQLVariableDefinition(name: "x", typeText: "", type: nil, defaultValue: nil)])

        #expect(GraphQLDocument.parse("query (").operations.first?.name == nil)
        #expect(GraphQLDocument.parse("fragment").fragments.isEmpty)
        #expect(GraphQLDocument.parse("fragment F on").fragments.first?.typeCondition == nil)
        #expect(GraphQLDocument.parse("").operations.isEmpty)
        #expect(GraphQLDocument.parse("}}} ) query").operations.count == 1)
    }

    @Test func fieldsNamedLikeKeywordsDontSplitOperations() {
        let document = GraphQLDocument.parse("{\n  query { id }\n  fragment\n}")
        #expect(document.operations.count == 1)
        #expect(document.fragments.isEmpty)
    }
}
