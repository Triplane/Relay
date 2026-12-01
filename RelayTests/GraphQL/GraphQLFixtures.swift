import Foundation
@testable import Relay

/// A Star Wars schema as an introspection result, covering objects, an interface, a union, enums,
/// input objects, lists and non-null types, deprecation and directives. Float is left out on
/// purpose: built-in scalars must resolve without it.
enum GraphQLFixtures {
    static let starWarsIntrospection = #"""
    {
      "data": {
        "__schema": {
          "queryType": { "name": "Query" },
          "mutationType": { "name": "Mutation" },
          "subscriptionType": { "name": "Subscription" },
          "types": [
            { "kind": "OBJECT", "name": "Query", "description": "The root query.", "fields": [
                { "name": "hero", "description": "The hero of an episode, or of the saga.", "args": [
                    { "name": "episode", "description": "The episode.", "type": { "kind": "ENUM", "name": "Episode" }, "defaultValue": null }
                  ], "type": { "kind": "INTERFACE", "name": "Character" }, "isDeprecated": false, "deprecationReason": null },
                { "name": "human", "description": null, "args": [
                    { "name": "id", "description": "The human's id.", "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "ID" } }, "defaultValue": null }
                  ], "type": { "kind": "OBJECT", "name": "Human" }, "isDeprecated": false, "deprecationReason": null },
                { "name": "droid", "args": [
                    { "name": "id", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } } }
                  ], "type": { "kind": "OBJECT", "name": "Droid" } },
                { "name": "search", "args": [
                    { "name": "text", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "String" } } }
                  ], "type": { "kind": "NON_NULL", "ofType": { "kind": "LIST", "ofType": { "kind": "NON_NULL", "ofType": { "kind": "UNION", "name": "SearchResult" } } } } },
                { "name": "reviews", "args": [
                    { "name": "episode", "type": { "kind": "NON_NULL", "ofType": { "kind": "ENUM", "name": "Episode" } } },
                    { "name": "filter", "type": { "kind": "INPUT_OBJECT", "name": "ReviewFilter" } }
                  ], "type": { "kind": "LIST", "ofType": { "kind": "OBJECT", "name": "Review" } } }
              ], "inputFields": null, "interfaces": [], "enumValues": null, "possibleTypes": null },
            { "kind": "OBJECT", "name": "Mutation", "fields": [
                { "name": "createReview", "description": "Adds a review.", "args": [
                    { "name": "episode", "type": { "kind": "ENUM", "name": "Episode" } },
                    { "name": "review", "type": { "kind": "NON_NULL", "ofType": { "kind": "INPUT_OBJECT", "name": "ReviewInput" } } }
                  ], "type": { "kind": "OBJECT", "name": "Review" } }
              ], "interfaces": [] },
            { "kind": "OBJECT", "name": "Subscription", "fields": [
                { "name": "reviewAdded", "args": [
                    { "name": "episode", "type": { "kind": "ENUM", "name": "Episode" } }
                  ], "type": { "kind": "OBJECT", "name": "Review" } }
              ], "interfaces": [] },
            { "kind": "ENUM", "name": "Episode", "description": "A film in the original trilogy.", "enumValues": [
                { "name": "NEWHOPE", "description": "Episode IV.", "isDeprecated": false },
                { "name": "EMPIRE", "description": "Episode V.", "isDeprecated": false },
                { "name": "JEDI", "description": "Episode VI.", "isDeprecated": false }
              ] },
            { "kind": "ENUM", "name": "LengthUnit", "enumValues": [
                { "name": "METER", "isDeprecated": false },
                { "name": "FOOT", "isDeprecated": false },
                { "name": "CUBIT", "isDeprecated": true, "deprecationReason": "Nobody uses cubits." }
              ] },
            { "kind": "INTERFACE", "name": "Character", "description": "A character in the films.", "fields": [
                { "name": "id", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } } },
                { "name": "name", "description": "The character's name.", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "String" } } },
                { "name": "friends", "args": [], "type": { "kind": "LIST", "ofType": { "kind": "INTERFACE", "name": "Character" } } },
                { "name": "appearsIn", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "LIST", "ofType": { "kind": "ENUM", "name": "Episode" } } } },
                { "name": "friendsConnection", "args": [
                    { "name": "first", "type": { "kind": "SCALAR", "name": "Int" } },
                    { "name": "after", "type": { "kind": "SCALAR", "name": "ID" } }
                  ], "type": { "kind": "NON_NULL", "ofType": { "kind": "OBJECT", "name": "FriendsConnection" } } }
              ], "interfaces": [], "possibleTypes": [ { "kind": "OBJECT", "name": "Human" }, { "kind": "OBJECT", "name": "Droid" } ] },
            { "kind": "OBJECT", "name": "Human", "fields": [
                { "name": "id", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } } },
                { "name": "name", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "String" } } },
                { "name": "friends", "args": [], "type": { "kind": "LIST", "ofType": { "kind": "INTERFACE", "name": "Character" } } },
                { "name": "appearsIn", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "LIST", "ofType": { "kind": "ENUM", "name": "Episode" } } } },
                { "name": "homePlanet", "args": [], "type": { "kind": "SCALAR", "name": "String" } },
                { "name": "height", "args": [
                    { "name": "unit", "type": { "kind": "ENUM", "name": "LengthUnit" }, "defaultValue": "METER" }
                  ], "type": { "kind": "SCALAR", "name": "Float" } },
                { "name": "starships", "args": [], "type": { "kind": "LIST", "ofType": { "kind": "OBJECT", "name": "Starship" } } },
                { "name": "legacyId", "args": [], "type": { "kind": "SCALAR", "name": "ID" }, "isDeprecated": true, "deprecationReason": "Use id." }
              ], "interfaces": [ { "kind": "INTERFACE", "name": "Character" } ] },
            { "kind": "OBJECT", "name": "Droid", "fields": [
                { "name": "id", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } } },
                { "name": "name", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "String" } } },
                { "name": "friends", "args": [], "type": { "kind": "LIST", "ofType": { "kind": "INTERFACE", "name": "Character" } } },
                { "name": "appearsIn", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "LIST", "ofType": { "kind": "ENUM", "name": "Episode" } } } },
                { "name": "primaryFunction", "args": [], "type": { "kind": "SCALAR", "name": "String" } }
              ], "interfaces": [ { "kind": "INTERFACE", "name": "Character" } ] },
            { "kind": "OBJECT", "name": "Starship", "fields": [
                { "name": "id", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } } },
                { "name": "name", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "String" } } },
                { "name": "length", "args": [
                    { "name": "unit", "type": { "kind": "ENUM", "name": "LengthUnit" } }
                  ], "type": { "kind": "SCALAR", "name": "Float" } }
              ], "interfaces": [] },
            { "kind": "OBJECT", "name": "FriendsConnection", "fields": [
                { "name": "totalCount", "args": [], "type": { "kind": "SCALAR", "name": "Int" } },
                { "name": "friends", "args": [], "type": { "kind": "LIST", "ofType": { "kind": "INTERFACE", "name": "Character" } } }
              ], "interfaces": [] },
            { "kind": "OBJECT", "name": "Review", "fields": [
                { "name": "episode", "args": [], "type": { "kind": "ENUM", "name": "Episode" } },
                { "name": "stars", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Int" } } },
                { "name": "commentary", "args": [], "type": { "kind": "SCALAR", "name": "String" } }
              ], "interfaces": [] },
            { "kind": "UNION", "name": "SearchResult", "possibleTypes": [
                { "kind": "OBJECT", "name": "Human" }, { "kind": "OBJECT", "name": "Droid" }, { "kind": "OBJECT", "name": "Starship" }
              ] },
            { "kind": "INPUT_OBJECT", "name": "ReviewInput", "description": "A review to add.", "inputFields": [
                { "name": "stars", "description": "From 0 to 5.", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Int" } } },
                { "name": "commentary", "type": { "kind": "SCALAR", "name": "String" } },
                { "name": "favoriteColor", "type": { "kind": "INPUT_OBJECT", "name": "ColorInput" } }
              ] },
            { "kind": "INPUT_OBJECT", "name": "ColorInput", "inputFields": [
                { "name": "red", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Int" } } },
                { "name": "green", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Int" } } },
                { "name": "blue", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Int" } } }
              ] },
            { "kind": "INPUT_OBJECT", "name": "ReviewFilter", "inputFields": [
                { "name": "minStars", "type": { "kind": "SCALAR", "name": "Int" }, "defaultValue": "0" },
                { "name": "episode", "type": { "kind": "ENUM", "name": "Episode" } },
                { "name": "and", "type": { "kind": "LIST", "ofType": { "kind": "NON_NULL", "ofType": { "kind": "INPUT_OBJECT", "name": "ReviewFilter" } } } }
              ] },
            { "kind": "SCALAR", "name": "ID" },
            { "kind": "SCALAR", "name": "String" },
            { "kind": "SCALAR", "name": "Int" },
            { "kind": "SCALAR", "name": "Boolean" },
            { "kind": "SCALAR", "name": "DateTime", "description": "An ISO 8601 date and time." },
            { "kind": "OBJECT", "name": "__Type", "fields": [
                { "name": "name", "args": [], "type": { "kind": "SCALAR", "name": "String" } }
              ], "interfaces": [] }
          ],
          "directives": [
            { "name": "include", "description": "Included when true.", "locations": ["FIELD", "FRAGMENT_SPREAD", "INLINE_FRAGMENT"], "args": [
                { "name": "if", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Boolean" } } }
              ] },
            { "name": "cached", "description": "Caches the result.", "locations": ["QUERY", "FIELD"], "args": [
                { "name": "ttl", "type": { "kind": "SCALAR", "name": "Int" }, "defaultValue": "60" }
              ] }
          ]
        }
      }
    }
    """#

    static let starWars: GraphQLSchema = {
        // swiftlint:disable:next force_try
        try! GraphQLSchema.decode(from: Data(starWarsIntrospection.utf8))
    }()

    /// A generated introspection result with `typeCount` object types of `fieldCount` fields each.
    static func largeIntrospection(typeCount: Int, fieldCount: Int) -> Data {
        var types: [String] = []
        types.reserveCapacity(typeCount + 1)
        let rootFields = (0..<typeCount).map { index in
            #"{"name":"type\#(index)","description":"Type \#(index).","args":[{"name":"id","description":null,"type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"SCALAR","name":"ID","ofType":null}},"defaultValue":null}],"type":{"kind":"OBJECT","name":"Type\#(index)","ofType":null},"isDeprecated":false,"deprecationReason":null}"#
        }
        types.append(#"{"kind":"OBJECT","name":"Query","description":null,"fields":[\#(rootFields.joined(separator: ","))],"inputFields":null,"interfaces":[],"enumValues":null,"possibleTypes":null}"#)
        for index in 0..<typeCount {
            let fields = (0..<fieldCount).map { field in
                #"{"name":"field\#(field)","description":"Field \#(field) of type \#(index), with a longer description to make the payload realistic.","args":[],"type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"LIST","name":null,"ofType":{"kind":"NON_NULL","name":null,"ofType":{"kind":"OBJECT","name":"Type\#((index + field) % typeCount)","ofType":null}}}},"isDeprecated":false,"deprecationReason":null}"#
            }
            types.append(#"{"kind":"OBJECT","name":"Type\#(index)","description":"Generated type \#(index).","fields":[\#(fields.joined(separator: ","))],"inputFields":null,"interfaces":[],"enumValues":null,"possibleTypes":null}"#)
        }
        let json = #"{"data":{"__schema":{"queryType":{"name":"Query"},"mutationType":null,"subscriptionType":null,"types":[\#(types.joined(separator: ","))],"directives":[]}}}"#
        return Data(json.utf8)
    }
}
