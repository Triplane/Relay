import Foundation
import Testing
@testable import Relay

struct AuthConfigCodingTests {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    /// Auth of a type this build doesn't have, as a newer Relay might write it.
    private let futureJSON = #"{"kerberos":{"principal":"me@EXAMPLE.ORG","realm":{"kdc":["a","b"],"port":88}}}"#

    // MARK: Existing shapes

    @Test func encodesTheShapesSwiftSynthesized() throws {
        #expect(try json(AuthConfig.none) == #"{"none":{}}"#)
        #expect(try json(AuthConfig.bearer(token: "t")) == #"{"bearer":{"token":"t"}}"#)
        #expect(try json(AuthConfig.basic(username: "u", password: "p")) == #"{"basic":{"password":"p","username":"u"}}"#)
    }

    @Test func policiesKeepTheirShape() throws {
        #expect(try json(AuthPolicy.inherit) == #"{"mode":"Inherit"}"#)
        #expect(try json(AuthPolicy.none) == #"{"mode":"No Auth"}"#)
        #expect(try json(AuthPolicy.bearer(token: "t")) == #"{"auth":{"bearer":{"token":"t"}},"mode":"Custom"}"#)
    }

    @Test func roundTripsEveryKnownConfig() throws {
        for config in [AuthConfig.none, .bearer(token: "t"), .basic(username: "u", password: "p")] {
            #expect(try decode(AuthConfig.self, json(config)) == config)
            #expect(try decode(AuthPolicy.self, json(AuthPolicy.custom(config))) == .custom(config))
        }
    }

    @Test func rejectsAnObjectWithTwoTypes() {
        #expect(throws: DecodingError.self) {
            try decode(AuthConfig.self, #"{"bearer":{"token":"t"},"basic":{}}"#)
        }
    }

    // MARK: Unknown types

    @Test func anUnknownTypeRoundTripsUnchanged() throws {
        let config = try decode(AuthConfig.self, futureJSON)
        guard case .unsupported(let unsupported) = config else {
            Issue.record("Expected unsupported auth, got \(config)")
            return
        }
        #expect(unsupported.type == "kerberos")
        #expect(try decode(JSONValue.self, json(config)) == decode(JSONValue.self, futureJSON))
    }

    @Test func everyTypeIsWrittenAsCustomWithItsTypeKey() throws {
        let policy = AuthPolicy.custom(try decode(AuthConfig.self, futureJSON))
        let written = try json(policy)

        #expect(written.contains(#""mode":"Custom""#))
        #expect(written.contains(#""auth":{"kerberos""#))
        #expect(try decode(AuthPolicy.self, written) == policy)
    }

    @Test func anUnknownModeSendsNothing() throws {
        #expect(try decode(AuthPolicy.self, #"{"mode":"Delegated"}"#) == .none)
    }

    // MARK: Fields

    @Test func mapFieldsVisitsEveryFieldWithItsKind() {
        var visited: [AuthField: String] = [:]
        AuthConfig.basic(username: "u", password: "p").forEachField { visited[$0] = $1 }
        #expect(visited == [.text("username"): "u", .secret("password"): "p"])
    }

    @Test func mapSecretsLeavesTextFieldsAlone() {
        let mapped = AuthConfig.basic(username: "u", password: "p").mapSecrets { $0.uppercased() }
        #expect(mapped == .basic(username: "u", password: "P"))
    }

    @Test func unsupportedAuthHasNoFieldsAndIsNeverLocked() throws {
        let config = try decode(AuthConfig.self, futureJSON)
        var count = 0
        config.forEachField { _, _ in count += 1 }
        #expect(count == 0)
        #expect(!config.isLocked)
    }
}
