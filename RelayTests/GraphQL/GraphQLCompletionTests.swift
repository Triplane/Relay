import Foundation
import Testing
@testable import Relay

/// Partial documents with a caret marker, `|`, completed against the Star Wars fixture.
struct GraphQLCompletionTests {
    private static let schema = GraphQLFixtures.starWars

    private func split(_ textWithCaret: String) -> (text: String, caret: Int) {
        let caret = (textWithCaret as NSString).range(of: "|").location
        return (textWithCaret.replacingOccurrences(of: "|", with: ""), caret)
    }

    private func result(_ textWithCaret: String, explicit: Bool = true, schema: GraphQLSchema? = Self.schema) -> GraphQLCompletionResult? {
        let (text, caret) = split(textWithCaret)
        return GraphQLCompletion.complete(text, caret: caret, schema: schema, explicit: explicit)
    }

    private func labels(_ textWithCaret: String, explicit: Bool = true, schema: GraphQLSchema? = Self.schema) -> [String] {
        result(textWithCaret, explicit: explicit, schema: schema)?.items.map(\.label) ?? []
    }

    private func context(_ textWithCaret: String) -> GraphQLCompletionContext? {
        let (text, caret) = split(textWithCaret)
        return GraphQLCompletionContext.parse(text, caret: caret, schema: Self.schema)
    }

    // MARK: Context

    @Test func contextKinds() {
        let field = context("{ hero { na| } }")
        #expect(field?.kind == .field(parentType: "Character"))
        #expect(field?.partial == "na")
        #expect(field?.replacementRange == NSRange(location: 9, length: 2))

        let variable = context("query Q($e: Episode) { hero(episode: $e|")
        #expect(variable?.kind == .variable(expected: .named("Episode")))
        #expect(variable?.replacementRange == NSRange(location: 37, length: 2))

        #expect(context("{ reviews(episode: JEDI, |")?.kind == .argument(.field(parentType: "Query", name: "reviews"), given: ["episode"]))
        #expect(context("mutation { createReview(review: { stars: 1, |")?.kind == .inputField(type: "ReviewInput", given: ["stars"]))
        #expect(context("{ hero @include(if: |")?.kind == .value(expected: .nonNull(.named("Boolean"))))
        #expect(context("{ hero { ...|")?.kind == .fragmentSpread(parentType: "Character"))
        #expect(context("{ hero { ... on |")?.kind == .typeCondition(parentType: "Character"))
        #expect(context("fragment F on |")?.kind == .typeCondition(parentType: nil))
        #expect(context("query Q($id: |")?.kind == .variableType)
        #expect(context("query Q($id: ID = |")?.kind == .value(expected: .named("ID")))
        #expect(context("{ hero @|")?.kind == .directive(location: "FIELD"))
        #expect(context("|")?.kind == .definitionKeyword)
    }

    // MARK: Fields

    @Test func fieldsOfTheParentType() {
        #expect(labels("{ hero { na| } }") == ["name", "__typename"])
        #expect(labels("{ | }") == ["hero", "human", "droid", "search", "reviews", "__typename"])
        #expect(labels("query { hero { friends { friendsConnection { tot| } } } }") == ["totalCount"])
        #expect(labels("{ hero(episode: JEDI) { fr| } }") == ["friends", "friendsConnection"])
        #expect(labels("{ hero @include(if: true) { na| } }").first == "name")
        #expect(labels("{ luke: human(id: 1) { home| } }") == ["homePlanet"])
        #expect(labels("{ hero { name } dr| }") == ["droid"])
        #expect(labels("query A { hero { name } }\nmutation B { create| }") == ["createReview"])
        #expect(labels("subscription { rev| }") == ["reviewAdded"])
    }

    @Test func fieldDetailsAndDeprecation() throws {
        let items = try #require(result("{ human(id: 1) { | } }")?.items)
        #expect(items.last?.label == "legacyId")
        #expect(items.last?.detail == "ID (deprecated)")
        #expect(items.last?.summary == "Use id." || items.last?.summary?.contains("Use id.") == true)
        let height = try #require(items.first { $0.label == "height" })
        #expect(height.parameters == "(unit: LengthUnit): Float")
        #expect(height.insertText == "height")

        let hero = try #require(result("{ he| }")?.items.first)
        #expect(hero.detail == "Character")
        #expect(hero.summary == "The hero of an episode, or of the saga.")
    }

    @Test func inlineFragmentsAndUnions() {
        #expect(labels("{ hero { ... on Human { home| } } }") == ["homePlanet"])
        #expect(labels("{ search(text: \"r2\") { ... on Starship { len| } } }") == ["length"])
        #expect(labels("{ search(text: \"r2\") { | } }") == ["__typename"])
        #expect(labels("{ hero { ... { na| } } }") == ["name", "__typename"])
        #expect(labels("fragment F on Droid { prim| }") == ["primaryFunction"])
    }

    // MARK: Arguments and values

    @Test func arguments() throws {
        let opened = try #require(result("{ hero(|) }", explicit: false))
        #expect(opened.items.map(\.label) == ["episode"])
        #expect(opened.items.first?.insertText == "episode: ")
        #expect(opened.items.first?.detail == "Episode")
        #expect(labels("{ reviews(episode: JEDI, |) }") == ["filter"])
        #expect(labels("{ hero { friendsConnection(first: 10 |) } }") == ["after"])
        #expect(labels("{ hero @include(|) }") == ["if"])
    }

    @Test func enumBooleanAndNullValues() {
        #expect(labels("{ hero(episode: |) }") == ["NEWHOPE", "EMPIRE", "JEDI", "null"])
        #expect(labels("{ hero(episode: EM|) }") == ["EMPIRE"])
        #expect(labels("{ human(id: 1) { height(unit: |) } }") == ["METER", "FOOT", "null", "CUBIT"])
        #expect(labels("{ hero @include(if: |) }") == ["true", "false"])
        #expect(labels("{ hero(episode: JEDI) { name } reviews(episode: |) }") == ["NEWHOPE", "EMPIRE", "JEDI"])
    }

    @Test func nestedInputObjects() {
        #expect(labels("mutation { createReview(review: { stars: 5, | }) { stars } }") == ["commentary", "favoriteColor"])
        #expect(labels("mutation { createReview(review: { favoriteColor: { r| } }) }") == ["red", "green"])
        #expect(labels("{ reviews(episode: JEDI, filter: { and: [{ min| }] }) }") == ["minStars"])
        #expect(labels("{ reviews(episode: JEDI, filter: { and: [{ episode: J| }] }) }") == ["JEDI"])
        #expect(labels("{ reviews(episode: JEDI, filter: { episode: EMPIRE, | }) }") == ["minStars", "and"])
        #expect(labels("mutation { createReview(review: { stars: 5 }, |) }") == ["episode"])
    }

    // MARK: Variables

    @Test func declaredVariables() throws {
        let typed = try #require(result("query Q($id: ID!, $ep: Episode) { hero(episode: $|) }", explicit: false))
        #expect(typed.items.map(\.label) == ["$ep", "$id"])
        #expect(typed.items.first?.insertText == "$ep")
        #expect(typed.items.first?.detail == "Episode")
        #expect(typed.replacementRange.length == 1)

        #expect(labels("query Q($ep: Episode) { hero(episode: |) }") == ["NEWHOPE", "EMPIRE", "JEDI", "null", "$ep"])
        #expect(labels("query Q($ep: Episode) { hero(episode: $|) }", schema: nil) == ["$ep"])
        #expect(labels("query A($a: Int) { hero }\nquery B($b: Int) { hero { friendsConnection(first: $|) } }") == ["$b"])
        #expect(result("query Q($|") == nil)
        #expect(result("query Q($id: ID, $|") == nil)
    }

    // MARK: Fragments, types and directives

    @Test func fragmentSpreads() {
        let document = """
        query { hero { ...| } }
        fragment HumanFields on Human { homePlanet }
        fragment DroidFields on Droid { primaryFunction }
        fragment ReviewFields on Review { stars }
        """
        #expect(labels(document, explicit: false) == ["HumanFields", "DroidFields", "on"])
        #expect(labels(document.replacingOccurrences(of: "...|", with: "...Dr|")) == ["DroidFields"])
        #expect(labels(document, schema: nil) == ["HumanFields", "DroidFields", "ReviewFields", "on"])
    }

    @Test func typeConditions() {
        #expect(labels("{ hero { ... on | } }", explicit: false) == ["Character", "Droid", "Human"])
        #expect(labels("{ search(text: \"\") { ... on | } }") == ["Droid", "Human", "Starship"])
        #expect(labels("{ human(id: 1) { ... on | } }") == ["Human", "Character", "SearchResult"])
        let all = labels("fragment F on |", explicit: false)
        #expect(all.contains("SearchResult"))
        #expect(all.contains("Character"))
        #expect(!all.contains("Episode"))
        #expect(!all.contains("__Type"))
        #expect(labels("fragment F on Hu|") == ["Human"])
        #expect(labels("fragment F |") == ["on"])
    }

    @Test func directives() throws {
        let field = try #require(result("{ hero @| }", explicit: false))
        #expect(field.items.map(\.label) == ["@include", "@cached", "@skip"])
        #expect(field.items[0].insertText == "@include(if: )")
        #expect(field.items[0].caretOffset == 1)
        #expect(field.items[1].insertText == "@cached")
        #expect(field.replacementRange == NSRange(location: 7, length: 1))
        #expect(labels("query Q @| { hero }") == ["@cached"])
        #expect(labels("{ hero { ...F @| } }") == ["@include", "@skip"])
        #expect(labels("{ hero { ... on Human @sk| } }") == ["@skip"])
        #expect(labels("{ hero @| }", schema: nil) == ["@include", "@skip"])
        #expect(result("{ @| }") == nil)
    }

    @Test func variableTypes() {
        #expect(labels("query Q($id: |") == [
            "Boolean", "ColorInput", "DateTime", "Episode", "Float", "ID", "Int", "LengthUnit", "ReviewFilter", "ReviewInput", "String"
        ])
        #expect(labels("query Q($id: [Ep|") == ["Episode"])
        #expect(labels("query Q($id: |", schema: nil) == ["String", "Int", "Float", "Boolean", "ID"])
        #expect(result("query Q($id: ID |") == nil)
    }

    // MARK: Keywords and triggers

    @Test func keywords() {
        #expect(labels("|") == ["query", "mutation", "subscription", "fragment"])
        #expect(labels("que|", explicit: false) == ["query"])
        #expect(labels("query A { hero }\nmu|") == ["mutation"])
        #expect(result("que|")?.items.first?.insertText == "query ")
        #expect(labels("sub|", schema: GraphQLSchema(queryType: "Query")) == [])
        #expect(labels("qu|", schema: nil) == ["query"])
    }

    @Test func nothingWhereCompletionDoesntBelong() {
        #expect(result("{ hero(episode: \"EM|\") }") == nil)
        #expect(result("# he|") == nil)
        #expect(result("{ hero # na|") == nil)
        #expect(result("{ human(id: 12|) }") == nil)
        #expect(result("query Que|") == nil)
        #expect(result("{ hero(text: \"\"\"block |") == nil)
        #expect(result("fragment Fr|") == nil)
        #expect(result("{ hero { | } }", explicit: false) == nil)
        #expect(result("{ hero }\n|", explicit: false) == nil)
        #expect(result("{ |", schema: nil) == nil)
        #expect(result("{ hero { ..|") == nil)
    }
}
