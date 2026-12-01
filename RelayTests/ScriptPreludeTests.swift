import Foundation
import Testing
@testable import Relay

/// The prelude's quoting and encoding helpers are shared by every generator, so a mistake here is a
/// mistake in nineteen places at once — and quoting bugs are exactly the ones that turn a generated
/// snippet into a broken or unsafe command.
struct ScriptPreludeTests {
    private let runtime = ScriptRuntime()

    /// Evaluates a JavaScript expression against the prelude and returns its string value.
    private func evaluate(_ expression: String) throws -> String {
        let generator = CodeGenerator(
            manifest: CodeGenerator.Manifest(id: "prelude-probe", name: "Probe"),
            source: "function generate(req, r) { return String(\(expression)); }",
            isBuiltIn: false,
            fileURL: nil
        )
        return try runtime.generate(
            generator,
            request: try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        ).code
    }

    // MARK: - Quoting

    @Test func shellQuotingSplicesEmbeddedSingleQuotes() throws {
        #expect(try evaluate(#"r.q.shell("it's")"#) == #"'it'\''s'"#)
        #expect(try evaluate(#"r.q.shell("plain")"#) == "'plain'")
        // Nothing else is special inside single quotes, so it must pass through untouched.
        #expect(try evaluate(##"r.q.shell("$(rm -rf /) `whoami` \\ \"x\"")"##) == ##"'$(rm -rf /) `whoami` \ "x"'"##)
    }

    @Test func doubleQuotedShellEscapesTheCharactersTheShellExpands() throws {
        #expect(try evaluate(##"r.q.shellDouble("a$b`c\"d\\e")"##) == ##""a\$b\`c\"d\\e""##)
    }

    @Test func cStyleQuotingEscapesQuotesBackslashesAndNewlines() throws {
        // The script sees a real newline; the emitted literal must carry an escaped one.
        #expect(try evaluate(#"r.q.js("line1\nline2")"#) == #""line1\nline2""#)
        #expect(try evaluate(#"r.q.js("say \"hi\"")"#) == #""say \"hi\"""#)
    }

    /// Swift interpolates on `\(`, so a backslash in the source must not be able to open one.
    @Test func swiftQuotingNeutralizesStringInterpolation() throws {
        #expect(try evaluate(##"r.q.swift("total: \\(secret)")"##) == ##""total: \\(secret)""##)
    }

    /// Kotlin templates on `$`, which a plain C-style escape leaves alone.
    @Test func kotlinQuotingEscapesTemplateExpressions() throws {
        #expect(try evaluate(#"r.q.kotlin("cost $price")"#) == #""cost \$price""#)
    }

    /// PHP and Ruby double quotes interpolate, so these use single quotes instead.
    @Test func singleQuotedLanguagesEscapeBackslashesAndQuotes() throws {
        #expect(try evaluate(#"r.q.php("it's $var")"#) == #"'it\'s $var'"#)
        #expect(try evaluate(##"r.q.ruby("back\\slash")"##) == ##"'back\\slash'"##)
    }

    // MARK: - Encoding

    /// Must match `RequestEncoding.urlEncodedComponent`, whose unreserved set is narrower than
    /// `encodeURIComponent`'s.
    @Test func percentEncodingMatchesRelaysOwnUnreservedSet() throws {
        #expect(try evaluate(#"r.percentEncode("a b&c=d")"#) == "a%20b%26c%3Dd")
        #expect(try evaluate(#"r.percentEncode("!'()*")"#) == "%21%27%28%29%2A")
        #expect(try evaluate(#"r.percentEncode("-._~")"#) == "-._~")
    }

    @Test func percentEncodingAgreesWithTheSwiftEncoder() throws {
        for sample in ["a b&c=d", "!'()*", "-._~", "café", "🎉", "a/b?c#d"] {
            let fromScript = try evaluate("r.percentEncode(\(jsString(sample)))")
            #expect(fromScript == RequestEncoding.urlEncodedComponent(sample), "mismatch for \(sample)")
        }
    }

    @Test func formEncodingAgreesWithTheSwiftEncoder() throws {
        #expect(try evaluate(#"r.formEncode([{ name: "a b", value: "c&d e" }])"#) == "a+b=c%26d+e")
        let pairs = [KeyValuePair(key: "q", value: "café au lait"), KeyValuePair(key: "x", value: "1+1=2")]
        let fromScript = try evaluate(#"r.formEncode([{ name: "q", value: "café au lait" }, { name: "x", value: "1+1=2" }])"#)
        #expect(fromScript == RequestEncoding.formURLEncodedBody(pairs))
    }

    @Test func base64EncodesUTF8NotUTF16() throws {
        #expect(try evaluate(#"r.base64("client:s3cr3t")"#) == "Y2xpZW50OnMzY3IzdA==")
        #expect(try evaluate(#"r.base64("")"#) == "")
        #expect(try evaluate(#"r.base64("a")"#) == "YQ==")
        #expect(try evaluate(#"r.base64("ab")"#) == "YWI=")
        #expect(try evaluate(#"r.base64("é")"#) == Data("é".utf8).base64EncodedString())
        #expect(try evaluate(#"r.base64("🎉")"#) == Data("🎉".utf8).base64EncodedString())
    }

    /// `Content-Length` counts bytes; JavaScript's `.length` counts UTF-16 units.
    @Test func byteLengthCountsUTF8Bytes() throws {
        #expect(try evaluate(#"r.byteLength("abc")"#) == "3")
        #expect(try evaluate(#"r.byteLength("é")"#) == "2")
        #expect(try evaluate(#"r.byteLength("€")"#) == "3")
        #expect(try evaluate(#"r.byteLength("🎉")"#) == "4")
    }

    @Test func parseJSONPreservesKeyOrderAndFailsSoftly() throws {
        #expect(try evaluate(#"Object.keys(r.parseJSON('{"b":1,"a":2}')).join(",")"#) == "b,a")
        #expect(try evaluate(#"r.parseJSON("not json")"#) == "null")
    }

    // MARK: - Request helpers

    @Test func authHeaderBuildsTheSchemeSpecificValue() throws {
        #expect(try evaluate(#"r.authHeader({ type: "bearer", token: "abc" }).value"#) == "Bearer abc")
        #expect(try evaluate(#"r.authHeader({ type: "basic", username: "u", password: "p" }).value"#)
                == "Basic " + Data("u:p".utf8).base64EncodedString())
        #expect(try evaluate(#"String(r.authHeader({ type: "none" }))"#) == "null")
    }

    @Test func authHeaderDoesNotEncodeRedactedBasicCredentials() throws {
        #expect(try evaluate(#"r.authHeader({ type: "basic", username: "u", password: "p", redacted: true }).value"#)
                == "Basic u:p")
    }

    @Test func headersWithoutIsCaseInsensitive() throws {
        #expect(try evaluate(
            #"r.headersWithout([{name:"Content-Type",value:"x"},{name:"Accept",value:"y"}], ["content-type"]).length"#
        ) == "1")
    }

    @Test func subprotocolsAreOneHeaderThatAllHeadersIncludes() throws {
        let request = #"{kind:"websocket",headers:[{name:"X-A",value:"1"}],auth:{type:"none"},cookies:[{name:"s",value:"c"}],webSocket:{subprotocols:["chat","json"]}}"#
        #expect(try evaluate("r.subprotocolHeader(\(request)).value") == "chat, json")
        #expect(try evaluate("r.allHeaders(\(request)).map(function (h) { return h.name + '=' + h.value; }).join('|')")
            == "X-A=1|Sec-WebSocket-Protocol=chat, json|Cookie=s=c")
        // An HTTP request, or a WebSocket without subprotocols, has none.
        #expect(try evaluate("r.subprotocolHeader(req)") == "null")
        #expect(try evaluate(#"r.subprotocolHeader({webSocket:{subprotocols:[]}})"#) == "null")
    }

    @Test func authNoteSaysRelayCantConnectAWebSocketWithDigest() throws {
        #expect(try evaluate(#"r.authNote({type:"digest"}, {kind:"websocket"})"#).contains("Relay can't connect a WebSocket"))
        #expect(try !evaluate(#"r.authNote({type:"digest"})"#).contains("WebSocket"))
    }

    @Test func builderJoinsOnlyTheFragmentsItWasGiven() throws {
        #expect(try evaluate(#"r.builder("-").add("a").addIf(false, "b").add("c").join()"#) == "a-c")
        #expect(try evaluate(#"r.builder("-").isEmpty()"#) == "true")
    }

    private func jsString(_ value: String) -> String {
        let data = try! JSONEncoder().encode(value)
        return String(decoding: data, as: UTF8.self)
    }
}
