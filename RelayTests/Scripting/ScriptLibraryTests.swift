import CryptoKit
import Foundation
import Testing
@testable import Relay

/// The bundled libraries load through `require` and their globals, lazily.
struct ScriptLibraryTests {
    @Test func librariesWorkThroughRequireAndGlobals() async {
        let outcome = await ScriptTestSupport.runPost("""
        const lodash = require('lodash');
        console.log(lodash.get({a: [{b: 2}]}, 'a[0].b'), _.chunk([1, 2, 3], 2).length);
        console.log(CryptoJS.HmacSHA256('msg', 'key').toString());
        console.log(require('crypto-js').enc.Base64.stringify(CryptoJS.enc.Utf8.parse('hi')));
        console.log(moment('2020-01-02').format('YYYY'));
        console.log(/^[0-9a-f-]{36}$/.test(require('uuid').v4()));
        const Ajv = require('ajv');
        console.log(new Ajv().validate({ type: 'object', required: ['a'] }, { a: 1 }));
        console.log(JSON.stringify(xml2Json('<a><b>1</b></a>')));
        console.log(cheerio.load('<p class="x">hi</p>')('.x').text());
        console.log(typeof chai.expect, btoa('hi'), atob('aGk='));
        console.log(crypto.randomUUID().length, CryptoJS.lib.WordArray.random(8).sigBytes);
        """)

        #expect(outcome.failure == nil)
        #expect(outcome.report.errors.isEmpty, "\(outcome.errorMessages)")
        #expect(outcome.logMessages == [
            "2 2",
            "2d93cbc1be167bcb1637a4a23cbff01a7878f0c50ee833954ea5221bb1b8c628",
            "aGk=",
            "2020",
            "true",
            "true",
            #"{"a":{"b":"1"}}"#,
            "hi",
            "function aGk= hi",
            "36 8"
        ])
    }

    @Test func librariesLoadOnlyWhenUsed() async {
        let loader = ScriptLibraryLoader(bundle: .main)
        let runner = RequestScriptRunner(libraries: loader)
        let request = ScriptTestSupport.request()
        let session = runner.makeSession(ScriptSession.Configuration(
            request: request,
            info: ScriptInfo(requestName: request.name, requestId: request.id.uuidString),
            variables: ScriptVariableState(layers: ScriptTestSupport.layers()),
            transport: nil,
            timeout: 5
        ))
        defer { session.close() }

        _ = await session.run(.preRequest, levels: [ScriptTestSupport.level("pm.variables.set('a', 1); test('x', () => {});", phase: .preRequest)])
        #expect(ScriptLibraryLoader.moduleNames.allSatisfy { loader.loadCount(forModule: $0) == 0 })

        _ = await session.run(.postResponse, levels: [ScriptTestSupport.level("expect(1).to.equal(1); _.noop();", phase: .postResponse)], response: ScriptTestSupport.response())
        #expect(loader.loadCount(forModule: "chai") == 1)
        #expect(loader.loadCount(forModule: "lodash") == 1)
        #expect(loader.loadCount(forModule: "cheerio") == 0)
    }

    @Test func bundledScriptResourcesAreUniqueAndNotGenerators() throws {
        let urls = Bundle.main.urls(forResourcesWithExtension: "js", subdirectory: nil) ?? []
        let names = urls.map(\.lastPathComponent)
        for resource in Array(ScriptLibraryLoader.modules.values) + ScriptLibraryLoader.preludeResources {
            #expect(names.contains("\(resource).js"), "\(resource).js is missing from the bundle")
            #expect(!resource.hasPrefix("relaygen-"))
        }
        #expect(Set(names).count == names.count)
    }

    /// The vendored files must match the hashes recorded when they were built.
    @Test func vendoredFilesMatchVendorManifest() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try String(contentsOf: repository.appendingPathComponent("ThirdParty/ScriptLibraries/VENDOR.md"), encoding: .utf8)
        for resource in ScriptLibraryLoader.modules.values {
            let url = try #require(Bundle.main.url(forResource: resource, withExtension: "js"))
            let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            #expect(manifest.contains(digest), "\(resource).js doesn't match VENDOR.md; rebuild with ThirdParty/ScriptLibraries/build.sh")
        }
    }
}
