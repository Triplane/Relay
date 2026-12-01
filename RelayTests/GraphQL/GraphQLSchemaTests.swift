import Foundation
import Testing
@testable import Relay

struct GraphQLSchemaTests {
    private let schema = GraphQLFixtures.starWars

    @Test func decodesAResponseWrappedSchema() throws {
        #expect(schema.queryType == "Query")
        #expect(schema.rootType(for: .mutation)?.name == "Mutation")
        #expect(schema.rootType(for: .subscription)?.name == "Subscription")

        let character = try #require(schema.type(named: "Character"))
        #expect(character.kind == .interface)
        #expect(character.possibleTypes == ["Human", "Droid"])
        #expect(schema.type(named: "Human")?.interfaces == ["Character"])
        #expect(schema.type(named: "SearchResult")?.kind == .union)
        #expect(schema.type(named: "ReviewInput")?.inputFields.map(\.name) == ["stars", "commentary", "favoriteColor"])
        #expect(schema.type(named: "Episode")?.enumValues.map(\.name) == ["NEWHOPE", "EMPIRE", "JEDI"])

        let legacy = try #require(schema.type(named: "Human")?.field(named: "legacyId"))
        #expect(legacy.isDeprecated)
        #expect(legacy.deprecationReason == "Use id.")

        let search = try #require(schema.type(named: "Query")?.field(named: "search"))
        #expect(search.type.description == "[SearchResult!]!")
        #expect(search.args.first?.type == .nonNull(.named("String")))
        #expect(schema.type(named: "Human")?.field(named: "height")?.args.first?.defaultValue == "METER")
    }

    @Test func decodesABareSchema() throws {
        let object = try JSONSerialization.jsonObject(with: Data(GraphQLFixtures.starWarsIntrospection.utf8)) as? [String: Any]
        let inner = try #require((object?["data"] as? [String: Any])?["__schema"])
        let data = try JSONSerialization.data(withJSONObject: ["__schema": inner])
        #expect(try GraphQLSchema.decode(from: data) == schema)
    }

    @Test func builtInScalarsAndDirectivesAlwaysResolve() {
        #expect(schema.types["Float"] == nil)
        #expect(schema.type(named: "Float")?.kind == .scalar)
        #expect(schema.namedTypes.contains { $0.name == "Float" })
        #expect(!schema.namedTypes.contains { $0.name.hasPrefix("__") })
        #expect(schema.allDirectives.map(\.name) == ["include", "cached", "skip", "deprecated"])
        #expect(GraphQLSchema().type(named: "Boolean") != nil)
    }

    @Test func errorsInsteadOfASchema() {
        let disabled = Data(#"{"errors":[{"message":"Introspection is disabled"}],"data":null}"#.utf8)
        #expect(throws: GraphQLSchemaError.server("Introspection is disabled")) {
            try GraphQLSchema.decode(from: disabled)
        }
        let broken = Data(#"{"data":{"__schema":{"types":"nope"}},"errors":[{"message":"Partial failure"}]}"#.utf8)
        #expect(throws: GraphQLSchemaError.server("Partial failure")) {
            try GraphQLSchema.decode(from: broken)
        }
    }

    @Test func garbageIsRejectedClearly() {
        #expect(throws: GraphQLSchemaError.invalidJSON) {
            try GraphQLSchema.decode(from: Data("not json".utf8))
        }
        #expect(throws: GraphQLSchemaError.notIntrospection) {
            try GraphQLSchema.decode(from: Data(#"{"data":{"user":{"id":1}}}"#.utf8))
        }
        #expect(throws: GraphQLSchemaError.notIntrospection) {
            try GraphQLSchema.decode(from: Data("[1, 2]".utf8))
        }
        #expect(throws: GraphQLSchemaError.notIntrospection) {
            try GraphQLSchema.decode(from: Data(#"{"__schema":{"types":[{"name":"MissingKind"}]}}"#.utf8))
        }
        #expect(GraphQLSchemaError.notIntrospection.localizedDescription == "This isn't a GraphQL introspection result.")
    }

    @Test func typeReferencesParseAndPrint() {
        #expect(GraphQLTypeRef.parse("[ID!]!") == .nonNull(.list(.nonNull(.named("ID")))))
        #expect(GraphQLTypeRef.parse(" [ Int ] ") == .list(.named("Int")))
        #expect(GraphQLTypeRef.parse("Episode") == .named("Episode"))
        for invalid in ["", "[Int", "Int!!", "1Int", "[]", "Int]", "!"] {
            #expect(GraphQLTypeRef.parse(invalid) == nil, "\(invalid)")
        }
        let type = GraphQLTypeRef.nonNull(.list(.nonNull(.named("Character"))))
        #expect(type.description == "[Character!]!")
        #expect(type.namedType == "Character")
        #expect(type.isNonNull)
        #expect(type.listItem == .nonNull(.named("Character")))
        #expect(GraphQLTypeRef.named("Int").listItem == nil)
    }

    @Test func fragmentApplicability() {
        #expect(schema.fragment(on: "Human", appliesTo: "Character"))
        #expect(schema.fragment(on: "Character", appliesTo: "Human"))
        #expect(schema.fragment(on: "Character", appliesTo: "SearchResult"))
        #expect(schema.fragment(on: "Starship", appliesTo: "SearchResult"))
        #expect(!schema.fragment(on: "Starship", appliesTo: "Character"))
        #expect(!schema.fragment(on: "Review", appliesTo: "Human"))
    }

    @Test func introspectionQueryIsAWellFormedDocument() {
        let document = GraphQLDocument.parse(GraphQLSchema.introspectionQuery)
        #expect(document.namedOperations == ["IntrospectionQuery"])
        #expect(document.fragments.map(\.name) == ["FullType", "InputValue", "TypeRef"])
        #expect(GraphQLSchema.introspectionQuery.contains("includeDeprecated: true"))
    }

    @Test func largeSchemaDecodesOffTheMainActor() async throws {
        let data = GraphQLFixtures.largeIntrospection(typeCount: 2000, fieldCount: 10)
        #expect(data.count > 4_000_000)
        let clock = ContinuousClock()
        let start = clock.now
        let schema = try await Task.detached(priority: .userInitiated) {
            try GraphQLSchema.decode(from: data)
        }.value
        let elapsed = clock.now - start
        #expect(schema.types.count == 2001)
        #expect(schema.type(named: "Type1999")?.fields.count == 10)
        #expect(schema.type(named: "Query")?.field(named: "type5")?.type == .named("Type5"))
        #expect(elapsed < .seconds(20), "Decoding took \(elapsed)")
    }
}
