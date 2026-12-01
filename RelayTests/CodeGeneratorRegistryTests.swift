import Foundation
import Testing
@testable import Relay

@MainActor
struct CodeGeneratorRegistryTests {
    private func registry(userSources: [CodeGeneratorRegistry.UserSource]) -> CodeGeneratorRegistry {
        CodeGeneratorRegistry(runtime: ScriptRuntime(), loadUserSources: { userSources })
    }

    private func script(id: String, name: String, group: String = "Custom") -> String {
        """
        var manifest = { id: '\(id)', name: '\(name)', group: '\(group)', fileExtension: 'txt', order: 500 };
        function generate(req) { return req.method; }
        """
    }

    @Test func loadsTheBundledGenerators() async {
        let registry = registry(userSources: [])
        await registry.load()

        #expect(registry["curl"] != nil)
        #expect(registry["raw"] != nil)
        #expect(registry["curl"]?.isBuiltIn == true)
        #expect(registry.loadIssues.isEmpty)
    }

    @Test func aUserGeneratorIsAddedAlongsideTheBuiltIns() async {
        let registry = registry(userSources: [
            (id: "mine", source: script(id: "mine", name: "Mine"), url: nil)
        ])
        await registry.load()

        #expect(registry["mine"]?.isBuiltIn == false)
        #expect(registry["curl"] != nil)
    }

    /// The mechanism behind "fork the built-in cURL generator": a user file claiming a built-in's
    /// id replaces it, without a separate override concept.
    @Test func aUserGeneratorShadowsTheBuiltInSharingItsId() async {
        let registry = registry(userSources: [
            (id: "curl", source: script(id: "curl", name: "My cURL", group: "Shell"), url: nil)
        ])
        await registry.load()

        let curl = registry["curl"]
        #expect(curl?.manifest.name == "My cURL")
        #expect(curl?.isBuiltIn == false)
        #expect(registry.generators.filter { $0.id == "curl" }.count == 1)
    }

    /// A half-written script on disk must not take the app's generator list down with it.
    @Test func aMalformedGeneratorIsSkippedWithADiagnostic() async {
        let registry = registry(userSources: [
            (id: "broken", source: "function generate( {", url: nil),
            (id: "fine", source: script(id: "fine", name: "Fine"), url: nil),
        ])
        await registry.load()

        #expect(registry["broken"] == nil)
        #expect(registry["fine"] != nil)
        #expect(registry["curl"] != nil)
        #expect(registry.loadIssues.map(\.fileName) == ["broken.js"])
        #expect(registry.loadIssues.first?.storageId == "broken")
        #expect(registry.loadIssues.first?.source == "function generate( {")
    }

    @Test func aGeneratorWithoutAManifestIsSkipped() async {
        let registry = registry(userSources: [
            (id: "nomanifest", source: "function generate() { return ''; }", url: nil)
        ])
        await registry.load()

        #expect(registry["nomanifest"] == nil)
        #expect(registry.loadIssues.map(\.fileName) == ["nomanifest.js"])
    }

    @Test func groupsAreOrderedByTheirLowestMemberAndUngroupedComesFirst() async {
        let registry = registry(userSources: [])
        await registry.load()

        let names = registry.groups(for: .http).map(\.name)
        #expect(names.first == "", "the ungrouped section holds Raw and should sort first")
        #expect(names.contains("Shell"))
        #expect(names.firstIndex(of: "Shell")! < names.firstIndex(of: "Python")!)
        #expect(registry.groups(for: .http).first?.generators.map(\.id) == ["raw"])
    }

    // MARK: - Kinds

    @Test func groupsHoldOnlyTheGeneratorsOfTheirKind() async {
        let registry = registry(userSources: [])
        await registry.load()

        let http = registry.groups(for: .http).flatMap(\.generators)
        let webSocket = registry.groups(for: .webSocket).flatMap(\.generators)
        #expect(http.contains { $0.id == "curl" })
        #expect(!http.contains { $0.id.hasPrefix("ws-") })
        #expect(webSocket.allSatisfy { $0.manifest.kind == .webSocket })
        #expect(registry.groups(for: .webSocket).first?.generators.map(\.id) == ["ws-raw"])
        #expect(http.count + webSocket.count == registry.generators.count)
    }

    @Test func aUserGeneratorDeclaresItsKind() async {
        let source = """
        var manifest = { id: 'mine-ws', name: 'Mine', group: 'Custom', kind: 'websocket' };
        function generate(req) { return req.url; }
        """
        let registry = registry(userSources: [(id: "mine-ws", source: source, url: nil)])
        await registry.load()

        #expect(registry["mine-ws"]?.manifest.kind == .webSocket)
        #expect(registry.generators(for: .webSocket).contains { $0.id == "mine-ws" })
        #expect(!registry.generators(for: .http).contains { $0.id == "mine-ws" })
    }

    @Test func anUnknownKindIsSkippedWithADiagnostic() async {
        let source = """
        var manifest = { id: 'mqtt', name: 'MQTT', kind: 'mqtt' };
        function generate(req) { return ''; }
        """
        let registry = registry(userSources: [(id: "mqtt", source: source, url: nil)])
        await registry.load()

        #expect(registry["mqtt"] == nil)
        #expect(registry.loadIssues.count == 1)
        #expect(registry.loadIssues.first?.message.contains("`kind` must be 'http' or 'websocket'") == true)
    }

    @Test func aGeneratorRefusesARequestOfTheOtherKind() async throws {
        let registry = registry(userSources: [])
        await registry.load()

        let webSocket = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.webSocketBearer)
        #expect(throws: CodeGeneratorError.kindMismatch(generator: "cURL", generatorKind: .http, requestKind: .webSocket)) {
            try registry.generate(id: "curl", request: webSocket)
        }
        let http = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        #expect(throws: CodeGeneratorError.kindMismatch(generator: "Raw", generatorKind: .webSocket, requestKind: .http)) {
            try registry.generate(id: "ws-raw", request: http)
        }
    }

    @Test func generatingThroughTheRegistryUsesTheSelectedGenerator() async throws {
        let registry = registry(userSources: [])
        await registry.load()

        let export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        let result = try registry.generate(id: "curl", request: export)

        #expect(result.code.hasPrefix("curl "))
    }

    @Test func generatingWithAnUnknownIdReportsIt() async throws {
        let registry = registry(userSources: [])
        await registry.load()

        let export = try CodeGenFixtures.exportRequest(for: CodeGenFixtures.getWithQuery)
        #expect(throws: CodeGeneratorError.self) {
            try registry.generate(id: "nope", request: export)
        }
    }
}

/// Saving, renaming, duplicating and deleting user generators, against an in-memory folder.
@MainActor
struct CodeGeneratorStorageTests {
    actor Folder {
        var files: [String: String?] = [:]

        init(_ files: [String: String?] = [:]) { self.files = files }

        func load() -> [CodeGeneratorRegistry.UserSource] {
            files.sorted { $0.key < $1.key }.map { (id: $0.key, source: $0.value, url: nil) }
        }

        func save(_ id: String, _ source: String) { files[id] = .some(source) }
        func remove(_ id: String) { files[id] = nil }
        var names: [String] { files.keys.sorted() }
    }

    private func registry(_ folder: Folder) async -> CodeGeneratorRegistry {
        let registry = CodeGeneratorRegistry(
            runtime: ScriptRuntime(),
            loadUserSources: { await folder.load() },
            persistUserSource: { id, source in await folder.save(id, source) },
            removeUserSource: { id in await folder.remove(id) }
        )
        await registry.load()
        return registry
    }

    private func script(id: String, name: String) -> String {
        "var manifest = { id: '\(id)', name: '\(name)' };\nfunction generate(req) { return req.method; }"
    }

    @Test func changingTheIdRenamesTheFileAndDeleteStillWorks() async throws {
        let folder = Folder(["mine": script(id: "mine", name: "Mine")])
        let registry = await registry(folder)

        let saved = try await registry.save(source: script(id: "renamed", name: "Mine"), fallbackId: "mine", replacing: "mine")

        #expect(saved == "renamed")
        #expect(await folder.names == ["renamed"])
        #expect(registry["mine"] == nil)
        #expect(registry["renamed"]?.storageId == "renamed")

        try await registry.delete(storageId: "renamed")
        #expect(await folder.names.isEmpty)
        #expect(registry["renamed"] == nil)
    }

    @Test func aHandNamedFileIsDeletedByItsName() async throws {
        let folder = Folder(["Hand Named": script(id: "mine", name: "Mine")])
        let registry = await registry(folder)
        let generator = try #require(registry["mine"])

        try await registry.delete(storageId: try #require(generator.storageId))
        #expect(await folder.names.isEmpty)
    }

    @Test func anIdAnotherFileHasIsRefused() async throws {
        let folder = Folder(["a": script(id: "a", name: "A"), "b": script(id: "b", name: "B")])
        let registry = await registry(folder)

        await #expect(throws: CodeGeneratorRegistry.SaveError.idInUse("b")) {
            try await registry.save(source: script(id: "b", name: "A"), fallbackId: "a", replacing: "a")
        }
        await #expect(throws: CodeGeneratorRegistry.SaveError.invalidId("no spaces")) {
            try await registry.save(source: script(id: "no spaces", name: "A"), fallbackId: "a", replacing: "a")
        }
        #expect(await folder.names == ["a", "b"])
    }

    @Test func aSourceThatDoesntLoadIsSavedInPlaceAndListed() async throws {
        let folder = Folder(["mine": script(id: "mine", name: "Mine")])
        let registry = await registry(folder)

        let saved = try await registry.save(source: "var manifest = {", fallbackId: "mine", replacing: "mine")

        #expect(saved == "mine")
        #expect(registry["mine"] == nil)
        #expect(registry.loadIssues.map(\.storageId) == ["mine"])

        try await registry.delete(storageId: "mine")
        #expect(registry.loadIssues.isEmpty)
        #expect(await folder.names.isEmpty)
    }

    @Test(arguments: [
        #"var manifest = { "id": "mine", "name": "Mine" };"#,
        #"var manifest = { id: "mine", name: "Mine" };"#,
        "var manifest = {\n  'id' :\n 'mine',\n  name:`Mine`\n};",
        #"const manifest = { id: "mine", name: "Mine" };"#,
        #"let manifest = { id: "mine", name: "Mine" };"#,
        // Values the old literal rewrite couldn't follow.
        "var id = 'mine';\nvar manifest = { id: id, name: 'Mi' + 'ne' };",
        // No id: the file's name stands in for one, and the copy gets its own file.
        #"var manifest = { name: "Mine" };"#,
    ])
    func duplicatingGivesTheCopyItsOwnId(manifest: String) async throws {
        let folder = Folder(["mine": manifest + "\nfunction generate(req) { return 'mine'; }"])
        let registry = await registry(folder)
        let original = try #require(registry["mine"])

        let copyId = try await registry.duplicate(original)

        #expect(copyId == "mine-copy")
        #expect(await folder.names == ["mine", "mine-copy"])
        #expect(registry["mine"]?.manifest.name == "Mine")
        #expect(registry["mine-copy"]?.manifest.name == "Mine Copy")
    }

    @Test func duplicateSourceAppendsOneOverride() {
        let source = """
        var manifest = { name: "It's", "id": 'curl' };
        function generate(req) { return ''; }

        """
        let copy = CodeGeneratorRegistry.duplicateSource(source, newId: "curl-copy", newName: #"It's "Copy" \ /"#)
        #expect(copy == """
        var manifest = { name: "It's", "id": 'curl' };
        function generate(req) { return ''; }

        // The copy's own id and name.
        Object.assign(manifest, { id: "curl-copy", name: "It's \\"Copy\\" \\\\ /" });

        """)

        // A copy of the copy replaces the override instead of stacking another.
        let second = CodeGeneratorRegistry.duplicateSource(copy, newId: "curl-copy-copy", newName: "It's Copy Copy")
        #expect(second == """
        var manifest = { name: "It's", "id": 'curl' };
        function generate(req) { return ''; }

        // The copy's own id and name.
        Object.assign(manifest, { id: "curl-copy-copy", name: "It's Copy Copy" });

        """)
    }

    @Test func aCopyOfACopyKeepsOneOverride() async throws {
        let folder = Folder(["mine": script(id: "mine", name: "Mine")])
        let registry = await registry(folder)

        let copyId = try await registry.duplicate(try #require(registry["mine"]))
        let secondId = try await registry.duplicate(try #require(registry[copyId]))

        #expect(secondId == "mine-copy-copy")
        #expect(registry[secondId]?.manifest.name == "Mine Copy Copy")
        let source = try #require(registry[secondId]?.source)
        #expect(source.components(separatedBy: CodeGeneratorRegistry.copyOverrideComment).count == 2)
    }

    @Test func aCopyWhoseIdCantBeChangedIsRefused() async throws {
        let folder = Folder(["mine": "var manifest = Object.freeze({ id: 'mine', name: 'Mine' });\nfunction generate() { return ''; }"])
        let registry = await registry(folder)

        await #expect(throws: CodeGeneratorRegistry.SaveError.copyKeepsId("Mine")) {
            try await registry.duplicate(try #require(registry["mine"]))
        }
        #expect(await folder.names == ["mine"])
    }

    @Test func twoFilesClaimingOneIdKeepTheOneNamedAfterIt() async {
        let folder = Folder([
            "a-copy": script(id: "a", name: "Stray"),
            "a": script(id: "a", name: "Real"),
        ])
        let registry = await registry(folder)

        #expect(registry["a"]?.manifest.name == "Real")
        #expect(registry.loadIssues.map(\.fileName) == ["a-copy.js"])
        #expect(registry.loadIssues.first?.message.contains("“a.js”") == true)
    }

    @Test func aManifestWithoutANameSaysSo() async {
        let folder = Folder(["anon": "var manifest = { id: 'anon' };"])
        let registry = await registry(folder)

        #expect(registry.loadIssues.first?.message == "Invalid manifest: `manifest` has no `name`")
    }

    @Test func anUnreadableFileIsListed() async {
        let folder = Folder(["binary": String?.none])
        let registry = await registry(folder)

        #expect(registry.loadIssues.map(\.fileName) == ["binary.js"])
        #expect(registry.loadIssues.first?.source == nil)
    }
}
