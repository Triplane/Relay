import Foundation
import Testing
@testable import Relay

@MainActor
struct GeneratorOutputCheckTests {
    private func export(_ request: HTTPRequestModel = CodeGenFixtures.postJSONBearer) throws -> ExportRequest {
        try CodeGenFixtures.exportRequest(for: request)
    }

    /// Every check has to stay quiet for Relay's own generators, or it would teach an agent to
    /// ignore warnings.
    @Test func builtInsRaiseNoWarnings() throws {
        let runtime = ScriptRuntime()
        for (id, source) in CodeGeneratorRegistry.bundledSources() {
            let manifest = try runtime.manifest(for: source, id: id)
            let generator = CodeGenerator(manifest: manifest, source: source, isBuiltIn: true, fileURL: nil)
            let fixtures = manifest.kind == .webSocket ? CodeGenFixtures.webSocketAll : CodeGenFixtures.all
            for fixture in fixtures {
                let request = try CodeGenFixtures.exportRequest(for: fixture.request, cookies: fixture.cookies)
                let code = try runtime.generate(generator, request: request).code
                let warnings = GeneratorOutputCheck.warnings(code: code, request: request, language: manifest.language)
                #expect(warnings.isEmpty, "\(id) on \(fixture.name): \(warnings)")
            }
        }
    }

    /// The samples an unsaved generator is tested against have to be ones the built-ins pass too.
    @Test func builtInsRaiseNoWarningsOnTheSamples() throws {
        let runtime = ScriptRuntime()
        for (id, source) in CodeGeneratorRegistry.bundledSources() {
            let manifest = try runtime.manifest(for: source, id: id)
            let generator = CodeGenerator(manifest: manifest, source: source, isBuiltIn: true, fileURL: nil)
            for sample in GeneratorSamples.samples(for: manifest.kind) {
                let request = try #require(sample.export, "\(sample.name)")
                let code = try runtime.generate(generator, request: request).code
                let warnings = GeneratorOutputCheck.warnings(code: code, request: request, language: manifest.language)
                #expect(warnings.isEmpty, "\(id) on \(sample.name): \(warnings)")
            }
        }
    }

    @Test func theSamplesCoverEveryBodyAndAuthShape() throws {
        let exports = try GeneratorSamples.samples(for: .http).map { try #require($0.export) }
        #expect(Set(exports.map(\.body.type.rawValue)) == ["json", "none", "form", "multipart", "raw"])
        #expect(Set(exports.map(\.auth.type.rawValue)) == ["none", "bearer", "basic"])
        #expect(exports.contains { !$0.cookies.isEmpty })
        #expect(exports.contains { $0.settings?.verifiesCertificates == false })
        #expect(GeneratorSamples.samples(for: .webSocket).allSatisfy { $0.export?.kind == .webSocket })
    }

    @Test func flagsUndefinedInQuotes() throws {
        let code = "POST https://api.example.com/v1/issues\nlet body = Bytes::from(\"undefined\");"
        let warnings = GeneratorOutputCheck.warnings(code: code, request: try export(), language: "rust")
        #expect(warnings.contains { $0.contains("“undefined”") })
    }

    @Test func leavesABareUndefinedInJavaScriptAlone() throws {
        let code = "fetch('https://api.example.com/v1/issues', { method: 'POST', body: JSON.stringify({ title: 'Bug', count: 3 }) });\nif (x === undefined) {}"
        #expect(GeneratorOutputCheck.warnings(code: code, request: try export(), language: "javascript").isEmpty)
    }

    @Test func flagsAnObjectTurnedIntoAString() throws {
        let code = "POST https://api.example.com/v1/issues\n[object Object]"
        let warnings = GeneratorOutputCheck.warnings(code: code, request: try export(), language: "http")
        #expect(warnings.contains { $0.contains("[object Object]") })
    }

    @Test func flagsLinesJoinedWithAnEscapedNewline() throws {
        let code = #"use hyper;\nfn main() {\n    let uri = "https://api.example.com/v1/issues"; // POST Bug count\n}"#
        let warnings = GeneratorOutputCheck.warnings(code: code, request: try export(), language: "rust")
        #expect(warnings.contains { $0.contains("one line") })
    }

    @Test func flagsAMissingBodyHostAndMethod() throws {
        let warnings = GeneratorOutputCheck.warnings(code: "print('hello')\nprint('world')", request: try export(), language: "python")
        #expect(warnings.contains { $0.contains("json body") })
        #expect(warnings.contains { $0.contains("api.example.com") })
        #expect(warnings.contains { $0.contains("POST") })
    }

    @Test func flagsEmptyOutput() throws {
        #expect(GeneratorOutputCheck.warnings(code: " \n", request: try export(), language: "rust") == ["The output is empty."])
    }

    @Test func flagsPlaceholdersInTheSource() {
        #expect(GeneratorOutputCheck.sourceWarnings("if (h.value === '[redacted]') {}").count == 1)
        #expect(GeneratorOutputCheck.sourceWarnings("if (auth.redacted) {}").isEmpty)
    }
}
