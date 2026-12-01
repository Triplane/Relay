import Foundation

/// A GraphQL schema, decoded from an introspection result. It holds what autocomplete and the
/// variables template need: types with their fields, arguments, input fields and enum values,
/// interfaces and possible types, directives, descriptions and deprecation. Pure, so it's
/// unit-tested; decode it off the main actor, since introspection results can be several MB.
nonisolated struct GraphQLSchema: Equatable, Sendable {
    var queryType: String?
    var mutationType: String?
    var subscriptionType: String?
    var types: [String: GraphQLNamedType]
    var directives: [GraphQLDirective]

    init(
        queryType: String? = nil,
        mutationType: String? = nil,
        subscriptionType: String? = nil,
        types: [String: GraphQLNamedType] = [:],
        directives: [GraphQLDirective] = []
    ) {
        self.queryType = queryType
        self.mutationType = mutationType
        self.subscriptionType = subscriptionType
        self.types = types
        self.directives = directives
    }

    /// The type called `name`. The built-in scalars resolve even when the schema leaves them out.
    func type(named name: String) -> GraphQLNamedType? {
        types[name] ?? Self.builtInScalars[name]
    }

    /// The root type operations of `operationType` select from.
    func rootType(for operationType: GraphQLOperationType) -> GraphQLNamedType? {
        let name: String? = switch operationType {
        case .query: queryType
        case .mutation: mutationType
        case .subscription: subscriptionType
        }
        return name.flatMap(type(named:))
    }

    /// The schema's directives plus any of `@include`, `@skip` and `@deprecated` it leaves out.
    var allDirectives: [GraphQLDirective] {
        let names = Set(directives.map(\.name))
        return directives + Self.builtInDirectives.filter { !names.contains($0.name) }
    }

    /// Every type, built-in scalars included, sorted by name, without introspection types.
    var namedTypes: [GraphQLNamedType] {
        var all = types
        for (name, scalar) in Self.builtInScalars where all[name] == nil {
            all[name] = scalar
        }
        return all.values
            .filter { !$0.name.hasPrefix("__") }
            .sorted { $0.name < $1.name }
    }

    /// Whether a fragment on `condition` can apply to a value of `typeName`: they're the same
    /// type, or one is an interface or union the other belongs to.
    func fragment(on condition: String, appliesTo typeName: String) -> Bool {
        if condition == typeName { return true }
        let possible = possibleTypes(of: typeName)
        let conditionPossible = possibleTypes(of: condition)
        return !possible.isDisjoint(with: conditionPossible)
    }

    /// The object types a value of `typeName` can be: itself for an object, its possible types for
    /// an interface or union.
    func possibleTypes(of typeName: String) -> Set<String> {
        guard let type = type(named: typeName) else { return [typeName] }
        switch type.kind {
        case .interface, .union: return Set(type.possibleTypes)
        default: return [typeName]
        }
    }

    static let builtInScalarNames = ["String", "Int", "Float", "Boolean", "ID"]

    static let builtInScalars: [String: GraphQLNamedType] = {
        let descriptions = [
            "String": "UTF-8 text.",
            "Int": "A signed 32-bit integer.",
            "Float": "A signed double-precision floating-point number.",
            "Boolean": "true or false.",
            "ID": "A unique identifier, serialized as a string."
        ]
        return Dictionary(uniqueKeysWithValues: builtInScalarNames.map { name in
            (name, GraphQLNamedType(name: name, kind: .scalar, description: descriptions[name]))
        })
    }()

    static let builtInDirectives: [GraphQLDirective] = [
        GraphQLDirective(
            name: "include",
            description: "Includes this field or fragment only when the argument is true.",
            locations: ["FIELD", "FRAGMENT_SPREAD", "INLINE_FRAGMENT"],
            args: [GraphQLInputValue(name: "if", description: "Included when true.", type: .nonNull(.named("Boolean")))]
        ),
        GraphQLDirective(
            name: "skip",
            description: "Skips this field or fragment when the argument is true.",
            locations: ["FIELD", "FRAGMENT_SPREAD", "INLINE_FRAGMENT"],
            args: [GraphQLInputValue(name: "if", description: "Skipped when true.", type: .nonNull(.named("Boolean")))]
        ),
        GraphQLDirective(
            name: "deprecated",
            description: "Marks an element of a GraphQL schema as no longer supported.",
            locations: ["FIELD_DEFINITION", "ARGUMENT_DEFINITION", "INPUT_FIELD_DEFINITION", "ENUM_VALUE"],
            args: [GraphQLInputValue(name: "reason", description: "Why it was deprecated, and what to use instead.", type: .named("String"), defaultValue: "\"No longer supported\"")]
        )
    ]
}

/// The kind of operation a document defines.
nonisolated enum GraphQLOperationType: String, CaseIterable, Sendable {
    case query
    case mutation
    case subscription
}

nonisolated struct GraphQLNamedType: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case scalar
        case object
        case interface
        case union
        case enumeration
        case inputObject
    }

    var name: String
    var kind: Kind
    var description: String?
    var fields: [GraphQLField] = []
    var inputFields: [GraphQLInputValue] = []
    var enumValues: [GraphQLEnumValue] = []
    var interfaces: [String] = []
    var possibleTypes: [String] = []

    /// Objects, interfaces and unions, which take a selection set.
    var isComposite: Bool {
        kind == .object || kind == .interface || kind == .union
    }

    /// Scalars, enums and input objects, which variables and arguments can have.
    var isInput: Bool {
        kind == .scalar || kind == .enumeration || kind == .inputObject
    }

    func field(named name: String) -> GraphQLField? {
        fields.first { $0.name == name }
    }
}

/// A type as written on a field, argument or variable: a name wrapped in lists and non-null markers.
nonisolated indirect enum GraphQLTypeRef: Equatable, Sendable, CustomStringConvertible {
    case named(String)
    case list(GraphQLTypeRef)
    case nonNull(GraphQLTypeRef)

    /// The innermost type name, such as "Character" for `[Character!]!`.
    var namedType: String {
        switch self {
        case .named(let name): name
        case .list(let inner), .nonNull(let inner): inner.namedType
        }
    }

    /// The type in GraphQL's notation, such as `[String!]!`.
    var description: String {
        switch self {
        case .named(let name): name
        case .list(let inner): "[\(inner.description)]"
        case .nonNull(let inner): "\(inner.description)!"
        }
    }

    var isNonNull: Bool {
        if case .nonNull = self { return true }
        return false
    }

    /// The type without its outer non-null marker.
    var nullable: GraphQLTypeRef {
        if case .nonNull(let inner) = self { return inner }
        return self
    }

    /// The item type of a list type (non-null or not), or nil for anything else.
    var listItem: GraphQLTypeRef? {
        if case .list(let inner) = nullable { return inner }
        return nil
    }

    /// Parses type text such as `[ID!]!` from a variable definition, or nil if it isn't one.
    static func parse(_ text: String) -> GraphQLTypeRef? {
        let characters = Array(text.filter { !$0.isWhitespace && $0 != "," })
        var index = 0
        guard let type = parseType(characters, &index), index == characters.count else { return nil }
        return type
    }

    private static func parseType(_ characters: [Character], _ index: inout Int) -> GraphQLTypeRef? {
        guard index < characters.count else { return nil }
        var type: GraphQLTypeRef
        if characters[index] == "[" {
            index += 1
            guard let inner = parseType(characters, &index), index < characters.count, characters[index] == "]" else { return nil }
            index += 1
            type = .list(inner)
        } else {
            let start = index
            while index < characters.count, characters[index].isGraphQLNameCharacter {
                index += 1
            }
            guard index > start, !characters[start].isNumber else { return nil }
            type = .named(String(characters[start..<index]))
        }
        if index < characters.count, characters[index] == "!" {
            index += 1
            type = .nonNull(type)
        }
        return type
    }
}

nonisolated struct GraphQLField: Equatable, Sendable {
    var name: String
    var description: String?
    var args: [GraphQLInputValue] = []
    var type: GraphQLTypeRef
    var isDeprecated = false
    var deprecationReason: String?
}

/// An argument or an input object's field.
nonisolated struct GraphQLInputValue: Equatable, Sendable {
    var name: String
    var description: String?
    var type: GraphQLTypeRef
    /// The default as GraphQL value text, such as `"METER"` or `10`.
    var defaultValue: String?

    /// Whether a value has to be given: non-null with no default.
    var isRequired: Bool {
        type.isNonNull && defaultValue == nil
    }
}

nonisolated struct GraphQLEnumValue: Equatable, Sendable {
    var name: String
    var description: String?
    var isDeprecated = false
    var deprecationReason: String?
}

nonisolated struct GraphQLDirective: Equatable, Sendable {
    var name: String
    var description: String?
    /// Where the directive may appear, such as "FIELD" or "QUERY".
    var locations: [String]
    var args: [GraphQLInputValue]
}

/// Why a document couldn't be read as a schema.
nonisolated enum GraphQLSchemaError: Error, Equatable, LocalizedError {
    case invalidJSON
    case notIntrospection
    /// The server answered with errors instead of a schema, such as when introspection is disabled.
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            "The schema isn't valid JSON."
        case .notIntrospection:
            "This isn't a GraphQL introspection result."
        case .server(let message):
            "The server returned an error: \(message)"
        }
    }
}

nonisolated extension Character {
    var isGraphQLNameCharacter: Bool {
        isASCII && (isLetter || isNumber || self == "_")
    }
}

// MARK: - Decoding

nonisolated extension GraphQLSchema {
    /// Decodes an introspection result: `{"__schema": …}` or a response, `{"data": {"__schema": …}}`.
    static func decode(from data: Data) throws -> GraphQLSchema {
        let decoder = JSONDecoder()
        do {
            let envelope = try decoder.decode(Envelope.self, from: data)
            if let schema = envelope.__schema ?? envelope.data?.__schema {
                return schema.model
            }
            if let message = envelope.errors?.compactMap(\.message).first {
                throw GraphQLSchemaError.server(message)
            }
            throw GraphQLSchemaError.notIntrospection
        } catch let error as GraphQLSchemaError {
            throw error
        } catch {
            guard (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
                throw GraphQLSchemaError.invalidJSON
            }
            // A schema that doesn't decode may still sit beside the server's explanation.
            if let message = (try? decoder.decode(ErrorsProbe.self, from: data))?.errors?.compactMap(\.message).first {
                throw GraphQLSchemaError.server(message)
            }
            throw GraphQLSchemaError.notIntrospection
        }
    }

    private struct Envelope: Decodable {
        var __schema: IntrospectionSchema?
        var data: DataWrapper?
        var errors: [ErrorShape]?
    }

    private struct DataWrapper: Decodable {
        var __schema: IntrospectionSchema?
    }

    private struct ErrorsProbe: Decodable {
        var errors: [ErrorShape]?
    }

    private struct ErrorShape: Decodable {
        var message: String?
    }

    private struct NameShape: Decodable {
        var name: String?
    }

    private struct IntrospectionSchema: Decodable {
        var queryType: NameShape?
        var mutationType: NameShape?
        var subscriptionType: NameShape?
        var types: [FullType]
        var directives: [DirectiveShape]?

        var model: GraphQLSchema {
            var types: [String: GraphQLNamedType] = [:]
            for shape in self.types {
                guard let type = shape.model else { continue }
                types[type.name] = type
            }
            return GraphQLSchema(
                queryType: queryType?.name,
                mutationType: mutationType?.name,
                subscriptionType: subscriptionType?.name,
                types: types,
                directives: (directives ?? []).map(\.model)
            )
        }
    }

    private struct FullType: Decodable {
        var kind: String
        var name: String?
        var description: String?
        var fields: [FieldShape]?
        var inputFields: [InputValueShape]?
        var interfaces: [TypeRefShape]?
        var enumValues: [EnumValueShape]?
        var possibleTypes: [TypeRefShape]?

        var model: GraphQLNamedType? {
            guard let name, !name.isEmpty else { return nil }
            let modelKind: GraphQLNamedType.Kind
            switch kind {
            case "SCALAR": modelKind = .scalar
            case "OBJECT": modelKind = .object
            case "INTERFACE": modelKind = .interface
            case "UNION": modelKind = .union
            case "ENUM": modelKind = .enumeration
            case "INPUT_OBJECT": modelKind = .inputObject
            default: return nil
            }
            return GraphQLNamedType(
                name: name,
                kind: modelKind,
                description: description,
                fields: (fields ?? []).map(\.model),
                inputFields: (inputFields ?? []).map(\.model),
                enumValues: (enumValues ?? []).map(\.model),
                interfaces: (interfaces ?? []).compactMap(\.name),
                possibleTypes: (possibleTypes ?? []).compactMap(\.name)
            )
        }
    }

    private struct FieldShape: Decodable {
        var name: String
        var description: String?
        var args: [InputValueShape]?
        var type: TypeRefShape
        var isDeprecated: Bool?
        var deprecationReason: String?

        var model: GraphQLField {
            GraphQLField(
                name: name,
                description: description,
                args: (args ?? []).map(\.model),
                type: type.model,
                isDeprecated: isDeprecated ?? false,
                deprecationReason: deprecationReason
            )
        }
    }

    private struct InputValueShape: Decodable {
        var name: String
        var description: String?
        var type: TypeRefShape
        var defaultValue: String?

        var model: GraphQLInputValue {
            GraphQLInputValue(name: name, description: description, type: type.model, defaultValue: defaultValue)
        }
    }

    private struct EnumValueShape: Decodable {
        var name: String
        var description: String?
        var isDeprecated: Bool?
        var deprecationReason: String?

        var model: GraphQLEnumValue {
            GraphQLEnumValue(name: name, description: description, isDeprecated: isDeprecated ?? false, deprecationReason: deprecationReason)
        }
    }

    private struct DirectiveShape: Decodable {
        var name: String
        var description: String?
        var locations: [String]?
        var args: [InputValueShape]?

        var model: GraphQLDirective {
            GraphQLDirective(name: name, description: description, locations: locations ?? [], args: (args ?? []).map(\.model))
        }
    }

    private final class TypeRefShape: Decodable {
        let kind: String?
        let name: String?
        let ofType: TypeRefShape?

        var model: GraphQLTypeRef {
            switch kind {
            case "NON_NULL": .nonNull(ofType?.model ?? .named(name ?? ""))
            case "LIST": .list(ofType?.model ?? .named(name ?? ""))
            default: .named(name ?? "")
            }
        }
    }
}

// MARK: - Introspection Query

nonisolated extension GraphQLSchema {
    /// The standard introspection query, with descriptions, deprecated fields and enum values,
    /// and directives.
    static let introspectionQuery = """
    query IntrospectionQuery {
      __schema {
        queryType { name }
        mutationType { name }
        subscriptionType { name }
        types {
          ...FullType
        }
        directives {
          name
          description
          locations
          args {
            ...InputValue
          }
        }
      }
    }

    fragment FullType on __Type {
      kind
      name
      description
      fields(includeDeprecated: true) {
        name
        description
        args {
          ...InputValue
        }
        type {
          ...TypeRef
        }
        isDeprecated
        deprecationReason
      }
      inputFields {
        ...InputValue
      }
      interfaces {
        ...TypeRef
      }
      enumValues(includeDeprecated: true) {
        name
        description
        isDeprecated
        deprecationReason
      }
      possibleTypes {
        ...TypeRef
      }
    }

    fragment InputValue on __InputValue {
      name
      description
      type {
        ...TypeRef
      }
      defaultValue
    }

    fragment TypeRef on __Type {
      kind
      name
      ofType {
        kind
        name
        ofType {
          kind
          name
          ofType {
            kind
            name
            ofType {
              kind
              name
              ofType {
                kind
                name
                ofType {
                  kind
                  name
                  ofType {
                    kind
                    name
                  }
                }
              }
            }
          }
        }
      }
    }
    """
}
