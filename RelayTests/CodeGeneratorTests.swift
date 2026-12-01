import Foundation
import Testing
@testable import Relay

/// Tests for the generators Relay ships. These run the real bundled scripts through the real
/// runtime, so they cover the scripting API as much as the generators themselves.
@MainActor
struct CodeGeneratorTests {
    private let runtime = ScriptRuntime()

    private func bundled(_ id: String) throws -> CodeGenerator {
        let sources = CodeGeneratorRegistry.bundledSources()
        let entry = try #require(
            sources.first { $0.id == id },
            "no bundled generator named \(id)"
        )
        let manifest = try runtime.manifest(for: entry.source, id: entry.id)
        return CodeGenerator(manifest: manifest, source: entry.source, isBuiltIn: true, fileURL: nil)
    }

    private func generate(
        _ id: String,
        _ request: HTTPRequestModel,
        cookies: [StoredCookie] = []
    ) throws -> String {
        try runtime.generate(
            bundled(id),
            request: try CodeGenFixtures.exportRequest(for: request, cookies: cookies)
        ).code
    }

    // MARK: - Request settings

    @Test func curlFollowsRedirectsAndSkipsVerificationAsTheRequestDoes() throws {
        let request = HTTPRequestModel(url: "https://example.com", workspaceId: UUID())
        func curl(_ settings: ResolvedRequestSettings?) throws -> String {
            var export = try CodeGenFixtures.exportRequest(for: request)
            export.settings = settings.map(ExportRequest.Settings.init)
            return try runtime.generate(bundled("curl"), request: export).code
        }
        var settings = ResolvedRequestSettings.defaults(in: UserDefaults(suiteName: UUID().uuidString)!)

        #expect(try curl(nil).hasPrefix("curl 'https://example.com'"))
        #expect(try curl(settings).hasPrefix("curl -L 'https://example.com'"))
        settings.followsRedirects = false
        settings.verifiesCertificates = false
        let insecure = try curl(settings)
        #expect(insecure.hasPrefix("curl --insecure 'https://example.com'"))

        // And it reads back the same way.
        let imported = try CurlCommandParser.parse(insecure, workspaceId: UUID())
        #expect(imported.request.settings.verifiesCertificates == false)
    }

    // MARK: - Bundle wiring

    @Test func everyBundledGeneratorDeclaresAUsableManifest() throws {
        let sources = CodeGeneratorRegistry.bundledSources()
        #expect(!sources.isEmpty, "no bundled generators found — check the resource name prefix")

        for entry in sources {
            let manifest = try runtime.manifest(for: entry.source, id: entry.id)
            #expect(manifest.id == entry.id, "manifest id should match the file name for \(entry.id)")
            #expect(!manifest.name.isEmpty)
            #expect(!manifest.fileExtension.isEmpty)
        }
    }

    /// Two generators sharing an id would silently shadow one another in the registry.
    @Test func bundledGeneratorIdsAreUnique() throws {
        let ids = CodeGeneratorRegistry.bundledSources().map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    /// Every generator must survive every body and auth shape without throwing. This is the cheap
    /// net that catches a generator that only ever considered a JSON body.
    @Test func everyBundledGeneratorHandlesEveryFixture() throws {
        for entry in CodeGeneratorRegistry.bundledSources() {
            let generator = try bundled(entry.id)
            let fixtures = generator.manifest.kind == .http ? CodeGenFixtures.all : CodeGenFixtures.webSocketAll
            for fixture in fixtures {
                let request = try CodeGenFixtures.exportRequest(
                    for: fixture.request,
                    cookies: fixture.cookies
                )
                let result = try runtime.generate(generator, request: request)
                #expect(!result.code.isEmpty, "\(entry.id) produced nothing for \(fixture.name)")
            }
        }
    }

    // MARK: - Raw

    @Test func rawRendersTheRequestLineHeadersAndBody() throws {
        let code = try generate("raw", CodeGenFixtures.postJSONBearer)

        #expect(code == """
        POST /v1/issues HTTP/1.1
        Accept: application/json
        Authorization: Bearer sk-test-123
        Content-Length: 25
        Content-Type: application/json
        Host: api.example.com
        User-Agent: Relay

        {"title":"Bug","count":3}
        """)
    }

    @Test func rawCountsContentLengthInUTF8Bytes() throws {
        var request = CodeGenFixtures.postJSONBearer
        request.body = .json("{\"emoji\":\"🎉\"}")

        let code = try generate("raw", request)

        // 12 ASCII characters plus a 4-byte emoji.
        #expect(code.contains("Content-Length: 16"))
    }

    // MARK: - cURL

    @Test func curlUsesFlagsForAuthRatherThanAHandBuiltHeader() throws {
        let code = try generate("curl", CodeGenFixtures.postFormBasic)

        #expect(code == """
        curl -X POST 'https://api.example.com/oauth/token' \\
          -H 'User-Agent: Relay' \\
          -H 'Content-Type: application/x-www-form-urlencoded' \\
          -u 'client:s3cr3t' \\
          --data-raw 'grant_type=password&note=it%27s+a+test+%26+more'
        """)
        #expect(!code.contains("Authorization"))
    }

    @Test func curlOmitsTheRedundantMethodFlagForGET() throws {
        let code = try generate("curl", CodeGenFixtures.getWithQuery)

        #expect(code.hasPrefix("curl 'https://api.example.com/v1/issues?state=open&q=needs%20review'"))
        #expect(!code.contains("-X GET"))
    }

    @Test func curlDoesNotBufferEventStreams() throws {
        let stream = HTTPRequestModel(
            method: .post,
            url: "https://api.example.com/v1/chat",
            headers: [KeyValuePair(key: "accept", value: "Text/Event-Stream")],
            body: .json("{}"),
            workspaceId: UUID()
        )
        #expect(try generate("curl", stream).hasPrefix("curl -N -X POST 'https://api.example.com/v1/chat'"))
        #expect(!(try generate("curl", CodeGenFixtures.getWithQuery)).contains(" -N"))
    }

    @Test func curlSendsFilePartsByReferenceAndNeverReadsThem() throws {
        let code = try generate("curl", CodeGenFixtures.postMultipart, cookies: CodeGenFixtures.cookies)

        #expect(code.contains("-F 'caption=Hello'"))
        #expect(code.contains("-F 'file=@/tmp/avatar.png'"))
        #expect(code.contains("-b 'session=abc123; theme=dark'"))
        // curl picks its own multipart boundary, so Relay's Content-Type must not be forced on it.
        #expect(!code.contains("Content-Type: multipart/form-data"))
    }

    @Test func multipartNamesAreEscapedInGeneratedCode() throws {
        var request = CodeGenFixtures.postMultipart
        request.body = .multipartFormData([
            MultipartPart(name: "a\"b\r\nX-Injected: 1", value: "Hello"),
            MultipartPart(name: "file", value: "/tmp/avatar.png", isFile: true, fileName: #"my "file".png"#, contentType: "image/png"),
        ])
        for id in ["raw", "java-httpclient", "python-httpclient", "go-nethttp", "wget", "swift-urlsession"] {
            let code = try generate(id, request)
            #expect(code.contains("a%22b%0D%0AX-Injected: 1"), "\(id)")
            #expect(code.contains("my %22file%22.png"), "\(id)")
        }
    }

    @Test func exportLeavesOutDisabledMultipartParts() throws {
        var request = CodeGenFixtures.postMultipart
        request.body = .multipartFormData([
            MultipartPart(name: "caption", value: "Hello"),
            MultipartPart(name: "draft", value: "1", enabled: false),
        ])
        let export = try CodeGenFixtures.exportRequest(for: request)

        #expect(export.body.parts?.map(\.name) == ["caption"])
    }

    // MARK: - Variable tokens

    @Test func urlThatStartsWithATokenExportsAsWritten() throws {
        let request = HTTPRequestModel(method: .post, url: "{{baseUrl}}/graphql", workspaceId: UUID())
        let export = try CodeGenFixtures.exportRequest(for: request)

        #expect(export.url == "{{baseUrl}}/graphql")
        #expect(export.urlWithoutQuery == "{{baseUrl}}/graphql")
        #expect(export.urlParts.host == "{{baseUrl}}")
        #expect(export.urlParts.path == "/graphql")
        #expect(try generate("curl", request).contains("'{{baseUrl}}/graphql'"))
    }

    @Test func tokensInThePathAndQueryAreNotPercentEncoded() throws {
        var request = HTTPRequestModel(url: "https://{{tenant}}.example.com/users/{{ id }}?q={{term}}", workspaceId: UUID())
        request.queryParams = [KeyValuePair(key: "page", value: "{{page}}")]
        let export = try CodeGenFixtures.exportRequest(for: request)

        #expect(export.url == "https://{{tenant}}.example.com/users/{{ id }}?q={{term}}&page={{page}}")
        #expect(export.urlParts.host == "{{tenant}}.example.com")
        #expect(export.urlParts.path == "/users/{{ id }}")
        #expect(export.urlParts.query == "q={{term}}&page={{page}}")
        #expect(export.queryParams == [ExportRequest.Header(name: "page", value: "{{page}}")])
    }

    @Test func portTokenStaysOnTheHost() throws {
        let request = HTTPRequestModel(url: "http://user@localhost:{{port}}/health", workspaceId: UUID())
        let export = try CodeGenFixtures.exportRequest(for: request)

        #expect(export.url == "http://user@localhost:{{port}}/health")
        #expect(export.urlParts.host == "localhost:{{port}}")
        #expect(export.urlParts.port == nil)
        #expect(try generate("raw", request).contains("Host: localhost:{{port}}\n"))
    }

    // MARK: - Rust reqwest

    @Test func reqwestUsesBuilderMethodsForAuthAndARawStringForTheBody() throws {
        let code = try generate("rust-reqwest", CodeGenFixtures.postJSONBearer)

        #expect(code.hasPrefix("// Cargo.toml: reqwest = \"0.12\", tokio = { version = \"1\", features = [\"full\"] }\n"))
        #expect(code.contains("let client = reqwest::Client::new();"))
        #expect(code.contains("        .post(\"https://api.example.com/v1/issues\")\n"))
        #expect(code.contains("        .bearer_auth(\"sk-test-123\")\n"))
        #expect(code.contains(##"        .body(r#"{"title":"Bug","count":3}"#)"##))
        #expect(code.contains("println!(\"{}\", response.text().await?);"))
        #expect(!code.contains("Authorization"))
    }

    @Test func reqwestBuildsFormsAndMultipartWithItsOwnHelpers() throws {
        let form = try generate("rust-reqwest", CodeGenFixtures.postFormBasic)
        #expect(form.contains("        .basic_auth(\"client\", Some(\"s3cr3t\"))\n"))
        #expect(form.contains("        (\"note\", \"it's a test & more\"),\n"))

        let multipart = try generate("rust-reqwest", CodeGenFixtures.postMultipart, cookies: CodeGenFixtures.cookies)
        #expect(multipart.hasPrefix("// Cargo.toml: reqwest = { version = \"0.12\", features = [\"multipart\"] }"))
        #expect(multipart.contains(".text(\"caption\", \"Hello\")"))
        #expect(multipart.contains("reqwest::multipart::Part::bytes(std::fs::read(\"/tmp/avatar.png\")?)"))
        #expect(multipart.contains(".mime_str(\"image/png\")?,"))
        #expect(multipart.contains(".multipart(form)"))
        #expect(multipart.contains(".header(\"Cookie\", \"session=abc123; theme=dark\")"))
        // reqwest picks its own boundary, so Relay's Content-Type must not be forced on it.
        #expect(!multipart.contains("multipart/form-data"))
    }

    @Test func reqwestSendsCustomMethodsThroughRequest() throws {
        let code = try generate("rust-reqwest", CodeGenFixtures.propfindRaw)

        #expect(code.contains(#".request(reqwest::Method::from_bytes(b"PROPFIND")?, "https://dav.example.com/files/")"#))
        #expect(code.contains(##".body(r#"<propfind xmlns="DAV:"><allprop/></propfind>"#)"##))
    }

    @Test func reqwestKeepsAMultilineBodyByteForByte() throws {
        var request = CodeGenFixtures.postJSONBearer
        request.body = .json("{\n  \"quote\": \"\"#\",\n  \"path\": \"C:\\\\temp\"\n}")

        let code = try generate("rust-reqwest", request)

        // The body holds `"#`, so the raw string needs two hashes, and its lines aren't indented.
        #expect(code.contains("        .body(r##\"{\n  \"quote\": \"\"#\",\n  \"path\": \"C:\\\\temp\"\n}\"##)\n"))
    }

    @Test func reqwestEscapesControlCharactersAsRustDoes() throws {
        var request = CodeGenFixtures.postJSONBearer
        request.headers = [KeyValuePair(key: "X-Note", value: "tab\there \"quoted\" \\ bell\u{7}")]
        request.body = .raw("line\r\nnext", contentType: "text/plain")

        let code = try generate("rust-reqwest", request)

        #expect(code.contains(#".header("X-Note", "tab\there \"quoted\" \\ bell\u{7}")"#))
        #expect(code.contains(#".body("line\r\nnext")"#))
    }

    @Test func reqwestAppliesRedirectAndCertificateSettings() throws {
        var export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        var settings = ResolvedRequestSettings.defaults(in: UserDefaults(suiteName: UUID().uuidString)!)
        settings.maximumRedirects = 10
        export.settings = ExportRequest.Settings(settings)
        let defaults = try runtime.generate(bundled("rust-reqwest"), request: export).code
        #expect(defaults.contains("let client = reqwest::Client::new();"))

        settings.followsRedirects = false
        settings.verifiesCertificates = false
        export.settings = ExportRequest.Settings(settings)
        let code = try runtime.generate(bundled("rust-reqwest"), request: export).code
        #expect(code.contains("""
            let client = reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .danger_accept_invalid_certs(true)
                .build()?;
        """))
    }

    @Test func reqwestStreamsEventStreams() throws {
        var request = CodeGenFixtures.getWithQuery
        request.headers = [KeyValuePair(key: "Accept", value: "text/event-stream")]

        let code = try generate("rust-reqwest", request)

        #expect(code.contains("let mut response = client"))
        #expect(code.contains("while let Some(chunk) = response.chunk().await? {"))
    }

    // MARK: - PowerShell

    @Test func powerShellSplatsParametersAndKeepsContentTypeOutOfTheHeaders() throws {
        let code = try generate("powershell-restmethod", CodeGenFixtures.postJSONBearer)

        #expect(!code.contains("#Requires"))
        #expect(code.contains("    'Authorization' = 'Bearer sk-test-123'\n"))
        #expect(code.contains("$body = '{\"title\":\"Bug\",\"count\":3}'\n"))
        #expect(code.contains("    Method      = 'Post'\n"))
        #expect(code.contains("    ContentType = 'application/json'\n"))
        #expect(code.contains("    UserAgent   = 'Relay'\n"))
        #expect(!code.contains("'Content-Type' ="))
        #expect(!code.contains("'User-Agent' ="))
        #expect(code.hasSuffix("$response = Invoke-RestMethod @params\n$response"))
    }

    @Test func powerShellSendsFormsAsADictionaryAndMultipartWithForm() throws {
        let form = try generate("powershell-restmethod", CodeGenFixtures.postFormBasic)
        #expect(form.contains("    'note' = 'it''s a test & more'\n"))
        #expect(form.contains("Body        = $body"))

        var repeated = CodeGenFixtures.postFormBasic
        repeated.body = .formURLEncoded([KeyValuePair(key: "a", value: "1"), KeyValuePair(key: "A", value: "2")])
        // A hashtable can't hold a name twice, so that body goes as the encoded text.
        #expect(try generate("powershell-restmethod", repeated).contains("$body = 'a=1&A=2'\n"))

        let multipart = try generate("powershell-restmethod", CodeGenFixtures.postMultipart, cookies: CodeGenFixtures.cookies)
        #expect(multipart.hasPrefix("#Requires -Version 7.0\n"))
        #expect(multipart.contains("    'file' = (Get-Item -LiteralPath '/tmp/avatar.png')\n"))
        #expect(multipart.contains("    'Cookie' = 'session=abc123; theme=dark'\n"))
        #expect(!multipart.contains("ContentType"))
    }

    @Test func powerShellUsesCustomMethodAndCredentialsWhereItMust() throws {
        let propfind = try generate("powershell-restmethod", CodeGenFixtures.propfindRaw)
        #expect(propfind.hasPrefix("#Requires -Version 7.0\n"))
        #expect(propfind.contains("CustomMethod = 'PROPFIND'"))

        var digest = CodeGenFixtures.getWithQuery
        digest.auth = .custom(.digest(DigestAuth(username: "me", password: "it’s")))
        let code = try generate("powershell-restmethod", digest)
        #expect(code.contains("PSCredential('me', (ConvertTo-SecureString 'it’’s' -AsPlainText -Force))"))
        #expect(code.contains("Credential = $credential"))
    }

    @Test func powerShellJoinsHeadersThatDifferOnlyInCase() throws {
        var request = CodeGenFixtures.getWithQuery
        request.headers = [KeyValuePair(key: "X-Tag", value: "one"), KeyValuePair(key: "x-tag", value: "two")]

        #expect(try generate("powershell-restmethod", request).contains("    'X-Tag' = 'one, two'\n"))
    }

    // MARK: - libcurl

    @Test func libcurlUsesItsOwnAuthOptionsAndPostsTheBody() throws {
        let code = try generate("c-libcurl", CodeGenFixtures.postJSONBearer)

        #expect(code.contains("curl_easy_setopt(curl, CURLOPT_HTTPAUTH, CURLAUTH_BEARER);"))
        #expect(code.contains(#"curl_easy_setopt(curl, CURLOPT_XOAUTH2_BEARER, "sk-test-123");"#))
        #expect(code.contains(#"const char *body = "{\"title\":\"Bug\",\"count\":3}";"#))
        // POSTFIELDS already makes it a POST.
        #expect(!code.contains("CURLOPT_CUSTOMREQUEST"))
        #expect(!code.contains("Authorization"))

        let form = try generate("c-libcurl", CodeGenFixtures.postFormBasic)
        #expect(form.contains("CURLOPT_HTTPAUTH, CURLAUTH_BASIC"))
        #expect(form.contains(#"curl_easy_setopt(curl, CURLOPT_PASSWORD, "s3cr3t");"#))
    }

    @Test func libcurlBuildsMultipartWithTheMimeAPI() throws {
        let code = try generate("c-libcurl", CodeGenFixtures.postMultipart, cookies: CodeGenFixtures.cookies)

        #expect(code.contains(#"curl_mime_data(part, "Hello", CURL_ZERO_TERMINATED);"#))
        #expect(code.contains(#"curl_mime_filedata(part, "/tmp/avatar.png");"#))
        #expect(code.contains(#"curl_mime_type(part, "image/png");"#))
        #expect(code.contains(#"curl_easy_setopt(curl, CURLOPT_COOKIE, "session=abc123; theme=dark");"#))
        #expect(code.contains("curl_mime_free(mime);"))
        #expect(!code.contains("multipart/form-data"))
    }

    @Test func libcurlNamesOtherMethodsAndAppliesSettings() throws {
        let propfind = try generate("c-libcurl", CodeGenFixtures.propfindRaw)
        #expect(propfind.contains(#"curl_easy_setopt(curl, CURLOPT_CUSTOMREQUEST, "PROPFIND");"#))
        #expect(propfind.contains(#"headers = curl_slist_append(headers, "Depth: 1");"#))

        var export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        var settings = ResolvedRequestSettings.defaults(in: UserDefaults(suiteName: UUID().uuidString)!)
        settings.maximumRedirects = 3
        settings.verifiesCertificates = false
        export.settings = ExportRequest.Settings(settings)
        let code = try runtime.generate(bundled("c-libcurl"), request: export).code
        #expect(!code.contains("CURLOPT_CUSTOMREQUEST"))
        #expect(code.contains("curl_easy_setopt(curl, CURLOPT_MAXREDIRS, 3L);"))
        #expect(code.contains("curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 0L);"))
    }

    @Test func libcurlEscapesBodiesAsCDoes() throws {
        var request = CodeGenFixtures.propfindRaw
        request.body = .raw("??= \u{7}8\n{\n}", contentType: "text/plain")

        let code = try generate("c-libcurl", request)

        // Octal so the 8 isn't read into the escape, no two `?` side by side, and a literal per line.
        #expect(code.contains("    const char *body = \"?\\?= \\0078\\n\"\n        \"{\\n\"\n        \"}\";\n"))
    }

    // MARK: - Custom methods

    @Test func pythonRequestsUsesTheGenericCallForCustomMethods() throws {
        let code = try generate("python-requests", CodeGenFixtures.propfindRaw)

        #expect(code.contains(#"response = requests.request("PROPFIND", "#))
        #expect(!code.contains("requests.propfind"))
    }

    @Test func rubyNetHTTPUsesTheVerbClassOnlyWhenOneExists() throws {
        let propfind = try generate("ruby-nethttp", CodeGenFixtures.propfindRaw)
        #expect(propfind.contains("request = Net::HTTP::Propfind.new(url)"))

        var purge = CodeGenFixtures.getWithQuery
        purge.method = try #require(HTTPMethod(rawValue: "PURGE"))
        let code = try generate("ruby-nethttp", purge)
        #expect(code.contains("request = Net::HTTPGenericRequest.new('PURGE', false, true, url)"))
    }

    @Test func restSharpFlagsMethodsItCannotRepresent() throws {
        let code = try generate("restsharp", CodeGenFixtures.propfindRaw)

        #expect(code.hasPrefix("// RestSharp has no PROPFIND method"))
    }

    // MARK: - Round trip

    /// cURL is the one target Relay can also read, so a generated command can be pushed back
    /// through `CurlCommandParser` and compared against the request it came from. That validates
    /// the quoting and escaping rules far more thoroughly than a golden string does.
    @Test(arguments: ["getWithQuery", "postJSONBearer", "postFormBasic", "propfindRaw"])
    func curlOutputParsesBackIntoTheSameRequest(fixtureName: String) throws {
        let fixture = try #require(CodeGenFixtures.all.first { $0.name == fixtureName })
        let command = try generate("curl", fixture.request)

        let reparsed = try CurlCommandParser.parse(command, workspaceId: CodeGenFixtures.workspaceId).request

        #expect(reparsed.method == fixture.request.method)
        #expect(
            reparsed.queryParams.map { [$0.key, $0.value] }
                == RequestEncoding.enabledPairs(fixture.request.queryParams).map { [$0.key, $0.value] }
        )

        // Compared through the export model rather than against the raw request: a generator only
        // ever sees flattened auth and an already-serialized body, so that is the contract to hold
        // to, and it sidesteps how the importer chooses to classify a body it reads back.
        let original = try CodeGenFixtures.exportRequest(for: fixture.request)
        let roundTripped = try CodeGenFixtures.exportRequest(for: reparsed)
        #expect(roundTripped.auth == original.auth)
        #expect(roundTripped.body.text == original.body.text)
        #expect(roundTripped.urlWithoutQuery == original.urlWithoutQuery)
    }
}

/// The raw generator and `NetworkService.rawRequestPreview` describe the same bytes by two
/// different routes. Pinning them together is the standing guarantee that `ExportRequest` still
/// carries everything the send path knows — if a header or encoding rule is ever added to one side
/// only, this fails.
@MainActor
struct RawGeneratorParityTests {
    private let runtime = ScriptRuntime()

    /// Multipart is excluded deliberately: the send path reads file parts off disk to measure them,
    /// and code generation refuses to touch the filesystem, so the two cannot agree by design.
    @Test(arguments: ["getWithQuery", "postJSONBearer", "postFormBasic", "propfindRaw"])
    func rawGeneratorMatchesTheWirePreview(fixtureName: String) throws {
        let fixture = try #require(CodeGenFixtures.all.first { $0.name == fixtureName })

        let expected = NetworkService.shared.rawRequestPreview(
            for: fixture.request,
            cookies: fixture.cookies,
            defaultUserAgent: CodeGenFixtures.userAgent
        )

        let sources = CodeGeneratorRegistry.bundledSources()
        let entry = try #require(sources.first { $0.id == "raw" })
        let generator = CodeGenerator(
            manifest: try runtime.manifest(for: entry.source, id: entry.id),
            source: entry.source,
            isBuiltIn: true,
            fileURL: nil
        )

        let actual = try runtime.generate(
            generator,
            request: try CodeGenFixtures.exportRequest(for: fixture.request, cookies: fixture.cookies)
        ).code

        #expect(actual == expected)
    }
}
