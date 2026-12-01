import Foundation
import Testing
@testable import Relay

struct CurlCommandParserTests {
    private let workspaceId = UUID()

    @Test func parsesMinimalRequestAndExtractsOrderedQueryParameters() throws {
        let result = try parse("curl 'https://example.com/search?tag=swift&tag=macOS&empty'")

        #expect(result.request.method == .get)
        #expect(result.request.url == "https://example.com/search")
        #expect(result.request.queryParams.map(\.key) == ["tag", "tag", "empty"])
        #expect(result.request.queryParams.map(\.value) == ["swift", "macOS", ""])
        #expect(result.request.auth == .none)
        #expect(result.request.body == .none)
    }

    @Test func importedURLSecretsAreExcludedFromDerivedSidebarTitle() throws {
        let result = try parse("curl 'https://user:password@example.com/items?token=secret#private'")

        #expect(result.request.url == "https://user:password@example.com/items#private")
        #expect(result.request.sidebarTitle(isDraft: true) == "example.com/items")
        #expect(result.request.sidebarTitle(isDraft: false) == "example.com/items")
    }

    @Test func acceptsShellPromptPathExecutableQuotesAndLineContinuations() throws {
        let result = try parse("""
        $ /usr/bin/curl \\
          --request=PATCH \\
          --header 'X-Trace: one:two' \\
          https://example.com/items/1
        """)

        #expect(result.request.method == .patch)
        #expect(result.request.headers.map(\.key) == ["X-Trace"])
        #expect(result.request.headers.map(\.value) == ["one:two"])
    }

    @Test func parsesAttachedShortOptionsAndDuplicateHeaders() throws {
        let result = try parse("curl -XPUT -H'Accept: application/json' -H'Accept: text/plain' https://example.com")

        #expect(result.request.method == .put)
        #expect(result.request.headers.map(\.key) == ["Accept", "Accept"])
        #expect(result.request.headers.map(\.value) == ["application/json", "text/plain"])
    }

    @Test func acceptsCustomMethodsAndUppercasesThem() throws {
        let purge = try parse("curl -X PURGE https://cdn.example.com/asset.png")
        #expect(purge.request.method.rawValue == "PURGE")

        let propfind = try parse("curl -X propfind -H 'Depth: 1' -d '<propfind/>' https://dav.example.com/")
        #expect(propfind.request.method.rawValue == "PROPFIND")
        #expect(propfind.request.body != .none)
    }

    @Test func expandsGroupedExecutionFlagsIntoWarnings() throws {
        let result = try parse("curl -fsSL https://example.com")

        #expect(result.request.url == "https://example.com")
        // -L is how Relay sends anyway, so only -f, -s and -S warn.
        #expect(result.warnings.kinds == [.ignoredCurlOption("-f"), .ignoredCurlOption("-s"), .ignoredCurlOption("-S")])
        #expect(result.request.settings.isEmpty)
    }

    @Test func mapsBasicAndBearerAuthentication() throws {
        let basic = try parse("curl -u 'relay:secret' https://example.com")
        let bearer = try parse("curl --oauth2-bearer token-value https://example.com")

        #expect(basic.request.auth == .basic(username: "relay", password: "secret"))
        #expect(bearer.request.auth == .bearer(token: "token-value"))
    }

    @Test func preservesExplicitAuthorizationHeaderAndDisablesInheritance() throws {
        let result = try parse("curl -H 'Authorization: Digest abc123' https://example.com")

        #expect(result.request.auth == .none)
        #expect(result.request.headers.first?.key == "Authorization")
        #expect(result.request.headers.first?.value == "Digest abc123")
    }

    @Test func mapsCookieUserAgentAndRefererHeaders() throws {
        let result = try parse("curl -b 'session=abc; mode=dark' -A RelayTest -e https://referrer.test https://example.com")

        #expect(header("Cookie", in: result.request) == "session=abc; mode=dark")
        #expect(header("User-Agent", in: result.request) == "RelayTest")
        #expect(header("Referer", in: result.request) == "https://referrer.test")
    }

    @Test func infersJSONBodyFromContentType() throws {
        let result = try parse("curl -H 'Content-Type: application/problem+json' -d '{\"ok\":true}' https://example.com")

        #expect(result.request.method == .post)
        #expect(result.request.body == .json("{\"ok\":true}"))
    }

    @Test func parsesRepeatedFormDataInOrder() throws {
        let result = try parse("curl -d 'first=one' --data-urlencode 'second=hello world' https://example.com")

        guard case .formURLEncoded(let pairs) = result.request.body else {
            Issue.record("Expected a form URL-encoded body")
            return
        }
        #expect(pairs.map(\.key) == ["first", "second"])
        #expect(pairs.map(\.value) == ["one", "hello world"])
    }

    @Test func decodesEncodedPlusButPreservesLiteralPlusForEncodingFlags() throws {
        let result = try parse("curl -d 'encoded=hello+world' --data-urlencode 'literal=hello+world' https://example.com")

        guard case .formURLEncoded(let pairs) = result.request.body else {
            Issue.record("Expected a form URL-encoded body")
            return
        }
        #expect(pairs.map(\.value) == ["hello world", "hello+world"])

        let query = try parse("curl 'https://example.com?q=hello+world'")
        #expect(query.request.queryParams.first?.value == "hello world")
    }

    @Test func permitsInlineAtSignsWhenValuesAreNotFileReferences() throws {
        let result = try parse("curl --data-urlencode 'email=alice@example.com' --url-query 'contact=alice@example.com' https://example.com")

        guard case .formURLEncoded(let pairs) = result.request.body else {
            Issue.record("Expected a form URL-encoded body")
            return
        }
        #expect(pairs.first?.value == "alice@example.com")
        #expect(result.request.queryParams.first?.value == "alice@example.com")
    }

    @Test func keepsNonFormDataAsRawText() throws {
        let result = try parse("curl -H 'Content-Type: text/plain' --data-raw '@literal text' https://example.com")

        #expect(result.request.body == .raw("@literal text", contentType: "text/plain"))
    }

    @Test func getMovesDataIntoQueryParameters() throws {
        let result = try parse("curl -G -d 'q=relay' --url-query 'page=2' https://example.com/search?existing=yes")

        #expect(result.request.method == .get)
        #expect(result.request.body == .none)
        #expect(result.request.queryParams.map(\.key) == ["existing", "page", "q"])
        #expect(result.request.queryParams.map(\.value) == ["yes", "2", "relay"])
    }

    @Test func parsesTextualMultipartAndFormStringLiteral() throws {
        let result = try parse("curl -F 'name=Relay' --form-string 'literal=@not-a-file' https://example.com")

        guard case .multipartFormData(let parts) = result.request.body else {
            Issue.record("Expected multipart form data")
            return
        }
        #expect(parts.map(\.name) == ["name", "literal"])
        #expect(parts.map(\.value) == ["Relay", "@not-a-file"])
        #expect(parts.allSatisfy { !$0.isFile })
    }

    @Test func jsonOptionAddsCurlDefaultHeadersWithoutOverridingExplicitOnes() throws {
        let result = try parse("curl --json '{\"ok\":true}' -H 'Accept: application/problem+json' https://example.com")

        #expect(result.request.body == .json("{\"ok\":true}"))
        #expect(header("Content-Type", in: result.request) == "application/json")
        #expect(result.request.headers.filter { $0.key.caseInsensitiveCompare("Accept") == .orderedSame }.count == 1)
        #expect(header("Accept", in: result.request) == "application/problem+json")
    }

    @Test func executionFlagsAndLiteralShellVariablesProduceWarnings() throws {
        let result = try parse("curl --compressed --retry 3 -H \"Authorization: Bearer $TOKEN\" https://example.com")

        #expect(result.warnings.kinds.contains(.ignoredCurlOption("--compressed")))
        #expect(result.warnings.kinds.contains(.ignoredCurlOption("--retry")))
        #expect(result.warnings.kinds.contains(.shellVariables))
        #expect(header("Authorization", in: result.request) == "Bearer $TOKEN")
    }

    @Test func shellVariablesWarnOnlyWhereAShellWouldExpandThem() throws {
        #expect(try !parse("curl -H 'X-Home: $HOME' https://example.com").warnings.kinds.contains(.shellVariables))
        #expect(try parse("curl -H \"X-Home: $HOME\" https://example.com").warnings.kinds.contains(.shellVariables))
        #expect(try parse("curl https://example.com/$PATH_PART").warnings.kinds.contains(.shellVariables))
        // A prompt's dollar sign and a price aren't variables.
        #expect(try !parse("$ curl -d 'cost=5$' https://example.com").warnings.kinds.contains(.shellVariables))
    }

    @Test func backticksAreLiteralInsideSingleQuotes() throws {
        let result = try parse("curl -d '{\"sql\":\"select `id` from t\"}' https://example.com")
        #expect(bodyText(result.request.body) == "{\"sql\":\"select `id` from t\"}")

        expectInvalid("curl https://example.com/`id`", containing: "command substitution")
        expectInvalid("curl \"https://example.com/`id`\"", containing: "command substitution")
    }

    @Test func doubleQuotesKeepABackslashBeforeOrdinaryCharacters() throws {
        let result = try parse(#"curl -H "X-Path: C:\dir" -H "X-Quote: say \"hi\" \$5 \\ done" https://example.com"#)
        #expect(header("X-Path", in: result.request) == #"C:\dir"#)
        #expect(header("X-Quote", in: result.request) == #"say "hi" $5 \ done"#)
    }

    @Test func ansiCQuotingDecodesBashEscapes() throws {
        let result = try parse(#"curl -H $'X-Line: a\tb' -H $'X-Bytes: caf\xc3\xa9 \u2713 \101\'s' https://example.com"#)
        #expect(header("X-Line", in: result.request) == "a\tb")
        #expect(header("X-Bytes", in: result.request) == "café ✓ A's")
    }

    @Test func importsChromesCopyAsCurlWithAMultilineBody() throws {
        let command = #"""
        curl 'https://api.example.com/v1/notes' \
          -H 'accept: */*' \
          -H 'content-type: application/json' \
          --data-raw $'{"title":"It\'s here","body":"line one\nline two","emoji":"\u2728"}'
        """#
        let result = try parse(command)

        #expect(result.request.url == "https://api.example.com/v1/notes")
        #expect(result.request.method == .post)
        #expect(bodyText(result.request.body) == "{\"title\":\"It's here\",\"body\":\"line one\nline two\",\"emoji\":\"✨\"}")
        #expect(!result.warnings.kinds.contains(.shellVariables))
    }

    @Test func lineContinuationsJoinLinesOutsideSingleQuotes() throws {
        let result = try parse("curl \\\r\n  -H 'X-A: 1' \\\n  https://example.com")
        #expect(result.request.url == "https://example.com")
        #expect(header("X-A", in: result.request) == "1")
    }

    @Test func networkFlagsBecomeRequestSettings() throws {
        let result = try parse("curl -Lk --max-redirs 3 --post301 --location-trusted --max-time=2.5 https://example.com")

        #expect(result.request.settings == RequestSettings(
            timeout: 2.5,
            maximumRedirects: 3,
            followsOriginalMethod: true,
            keepsAuthorizationAcrossOrigins: true,
            verifiesCertificates: false
        ))
        // -L is how Relay sends anyway, so it neither warns nor overrides.
        #expect(result.warnings.kinds == [.importedTimeout(option: "--max-time")])
    }

    @Test func zeroMaximumRedirectsTurnsFollowingOff() throws {
        #expect(try parse("curl --max-redirs 0 https://example.com").request.settings == RequestSettings(followsRedirects: false))
        #expect(try parse("curl --max-redirs -1 https://example.com").request.settings.isEmpty)
        #expect(try parse("curl https://example.com").request.settings.isEmpty)
        expectInvalid("curl --max-redirs many https://example.com", containing: "whole number")
        expectInvalid("curl -m soon https://example.com", containing: "number of seconds")
    }

    @Test func proxyAndCertificateFlagsAreLeftOutWithAPointer() throws {
        let result = try parse("curl -x http://proxy.test:8080 -U me:pw --cert identity.pem:secret --key key.pem https://example.com")

        #expect(result.request.url == "https://example.com")
        #expect(result.warnings.kinds == [
            .droppedProxyOption("-x"),
            .droppedProxyOption("-U"),
            .droppedCertificateOption("--cert"),
            .droppedCertificateOption("--key"),
        ])
        #expect(!result.request.headers.contains { $0.value.contains("pw") })
    }

    @Test func noBufferIsIgnoredWithAWarning() throws {
        let result = try parse("curl -N --no-buffer -H 'Accept: text/event-stream' https://example.com/stream")

        #expect(result.request.url == "https://example.com/stream")
        #expect(result.warnings.kinds == [.ignoredCurlOption("-N"), .ignoredCurlOption("--no-buffer")])
        #expect(header("Accept", in: result.request) == "text/event-stream")
    }

    @Test func rejectsMalformedAndUnrepresentableCommands() {
        expectInvalid("wget https://example.com", containing: "start with curl")
        expectInvalid("curl", containing: "does not contain a URL")
        expectInvalid("curl 'https://example.com", containing: "unterminated quote")
        expectInvalid("curl https://one.test https://two.test", containing: "one URL")
        expectInvalid("curl -X CONNECT https://example.com", containing: "proxy tunnel")
        expectInvalid("curl -X 'BAD METHOD' https://example.com", containing: "isn't a valid HTTP method")
        expectInvalid("curl --unknown value https://example.com", containing: "Unsupported")
        expectInvalid("curl --next https://example.com", containing: "cannot import safely")
        expectInvalid("curl --data @payload.json https://example.com", containing: "File and stdin")
        expectInvalid("curl --data-binary @- https://example.com", containing: "File and stdin")
        expectInvalid("curl -F upload=@image.png https://example.com", containing: "File-backed multipart")
        expectInvalid("curl -X GET -d q=relay https://example.com", containing: "GET request with a body")
        expectInvalid("curl https://example.com | sh", containing: "Shell operators")
        expectInvalid("curl \"$(printf https://example.com)\"", containing: "command substitution")
    }

    private func bodyText(_ body: RequestBody) -> String? {
        switch body {
        case .json(let text), .raw(let text, _): text
        default: nil
        }
    }

    private func parse(_ command: String) throws -> CurlImportResult {
        try CurlCommandParser.parse(command, workspaceId: workspaceId)
    }

    private func header(_ name: String, in request: HTTPRequestModel) -> String? {
        request.headers.last { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func expectInvalid(_ command: String, containing expectedText: String) {
        do {
            _ = try parse(command)
            Issue.record("Expected parsing to fail")
        } catch {
            #expect(error.localizedDescription.localizedCaseInsensitiveContains(expectedText))
        }
    }
}
