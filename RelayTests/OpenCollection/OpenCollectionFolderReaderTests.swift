import Foundation
import Testing
@testable import Relay

struct OpenCollectionFolderReaderTests {
    /// A temporary directory removed when the test ends.
    private final class TemporaryFolder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "OpenCollectionFolderReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: url)
        }

        func write(_ path: String, _ text: String) throws {
            let file = url.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        func makeDirectory(_ path: String) throws {
            try FileManager.default.createDirectory(at: url.appending(path: path, directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
    }

    /// A Bruno collection folder, as Bruno 3 saves one.
    private func brunoCollection() throws -> TemporaryFolder {
        let folder = try TemporaryFolder()
        try folder.write("opencollection.yml", """
        opencollection: 1.0.0
        info:
          name: Shop
        request:
          auth:
            type: bearer
            token: "{{token}}"
        extensions:
          bruno:
            ignore:
              - drafts
        """)
        try folder.write("environments/local.yml", """
        name: Local
        variables:
          - name: baseUrl
            value: http://localhost
        """)
        try folder.write("environments/staging.yml", """
        variables:
          - name: baseUrl
            value: https://staging
        """)
        try folder.write("users/folder.yml", """
        info:
          name: Users
          type: folder
          seq: 2
        request:
          auth: inherit
        """)
        try folder.write("users/get-user.yml", """
        info:
          name: Get User
          type: http
          seq: 1

        http:
          method: GET
          url: "{{baseUrl}}/users/1"
          auth: inherit
        """)
        try folder.write("users/admin/list-admins.yml", """
        info:
          type: http
        http:
          method: GET
          url: "{{baseUrl}}/admins"
          auth: inherit
        """)
        try folder.write("health.yml", """
        info:
          name: Health
          type: http
          seq: 1
        http:
          method: GET
          url: "{{baseUrl}}/health"
          auth: inherit
        """)
        try folder.write("drafts/scratch.yml", "info: { name: Scratch, type: http }\nhttp: { method: GET, url: https://x }")
        try folder.write("node_modules/pkg/index.yml", "info: { name: Dependency, type: http }\nhttp: { method: GET, url: https://x }")
        try folder.write(".hidden/secret.yml", "info: { name: Hidden, type: http }\nhttp: { method: GET, url: https://x }")
        try folder.write("README.md", "# Shop")
        return folder
    }

    @Test func readsBrunosLayoutIntoOneTree() throws {
        let folder = try brunoCollection()
        #expect(OpenCollectionFolderReader.isCollectionFolder(folder.url))

        let (root, warnings) = try OpenCollectionFolderReader.read(folder.url)
        #expect(warnings.isEmpty)
        let result = try OpenCollectionImporter.importCollection(root: root)

        #expect(result.title == "Shop")
        #expect(Set(result.requests.map(\.name)) == ["Health", "Get User", "list-admins"])
        #expect(result.environments.map(\.name).sorted() == ["Local", "staging"])

        // Health (seq 1) comes before the Users folder (seq 2).
        let top = result.collection.items
        #expect(top.count == 2)
        guard case .request = top[0], case .folder(let users) = top[1] else {
            Issue.record("Unexpected tree \(top)")
            return
        }
        #expect(users.name == "Users")
        #expect(users.auth == .inherit)
        let admin = try #require(users.children.compactMap(\.folder).first)
        #expect(admin.name == "admin")
        // A directory without folder.yml passes the collection's auth through.
        #expect(admin.auth == .inherit)
    }

    @Test func skipsIgnoredHiddenAndDependencyFolders() throws {
        let folder = try brunoCollection()
        let result = try OpenCollectionImporter.importCollection(root: try OpenCollectionFolderReader.read(folder.url).root)
        let names = result.requests.map(\.name)
        #expect(!names.contains("Scratch"))
        #expect(!names.contains("Dependency"))
        #expect(!names.contains("Hidden"))
    }

    @Test func unreadableFilesAreSkippedWithOneWarning() throws {
        let folder = try brunoCollection()
        try folder.write("broken.yml", "info: [unclosed")
        try folder.write("users/also-broken.yml", "- just\n- a list")

        let (root, warnings) = try OpenCollectionFolderReader.read(folder.url)

        guard case .unreadableFiles(let paths) = warnings.first, warnings.count == 1 else {
            Issue.record("Expected one unreadable-files warning, got \(warnings)")
            return
        }
        #expect(Set(paths) == ["broken.yml", "users/also-broken.yml"])
        #expect(try OpenCollectionImporter.importCollection(root: root).requests.count == 3)
    }

    @Test func refusesBruFormatAndOtherFolders() throws {
        let bru = try TemporaryFolder()
        try bru.write("bruno.json", #"{"version": "1", "name": "Old", "type": "collection"}"#)
        try bru.write("get-user.bru", "meta { name: Get User }")
        #expect(throws: ImportError.invalid(OpenCollectionFolderReader.bruFormatMessage)) {
            try OpenCollectionFolderReader.read(bru.url)
        }
        #expect(!OpenCollectionFolderReader.isCollectionFolder(bru.url))

        let empty = try TemporaryFolder()
        #expect(throws: ImportError.invalid(OpenCollectionFolderReader.notACollectionMessage)) {
            try OpenCollectionFolderReader.read(empty.url)
        }
    }

    @Test func emptyDirectoriesBecomeEmptyFolders() throws {
        let folder = try TemporaryFolder()
        try folder.write("opencollection.yml", "opencollection: 1.0.0\ninfo: { name: C }")
        try folder.write("a.yml", "info: { name: A, type: http }\nhttp: { method: GET, url: https://a }")
        try folder.makeDirectory("later")

        let result = try OpenCollectionImporter.importCollection(root: try OpenCollectionFolderReader.read(folder.url).root)

        #expect(result.collection.items.compactMap(\.folder).map(\.name) == ["later"])
    }

    @Test func assembleIsPureAndNamesUnnamedItemsAfterTheirFile() throws {
        let (root, warnings) = try OpenCollectionFolderReader.assemble(files: [
            .init(path: "opencollection.yml", text: "opencollection: 1.0.0\ninfo: { name: C }"),
            .init(path: "a/b/deep.yml", text: "info: { type: http }\nhttp: { method: GET, url: https://x }"),
            .init(path: "a/folder.yml", text: "info: { name: Renamed A }"),
        ])
        #expect(warnings.isEmpty)
        let a = try #require(root["items"]?.arrayValue?.first)
        #expect(a["info"]?["name"]?.stringValue == "Renamed A")
        // A folder.yml without auth: Bruno turns auth off there.
        #expect(a["request"]?["auth"] == nil)
        let b = try #require(a["items"]?.arrayValue?.first)
        #expect(b["info"]?["name"]?.stringValue == "b")
        #expect(b["request"]?["auth"]?.stringValue == "inherit")
        #expect(b["items"]?.arrayValue?.first?["info"]?["name"]?.stringValue == "deep")
        #expect(root["bundled"] == nil)
    }

    @Test func loaderImportsAFolderAndChecksTheExpectedFormat() async throws {
        let folder = try brunoCollection()

        let document = try await ImportLoader.importDocument(.local(folder.url))
        #expect(document.format == .openCollection)

        await #expect(throws: ImportError.formatMismatch(found: .openCollection, expected: .postman)) {
            try await ImportLoader.importDocument(.directory(folder.url), expecting: .postman)
        }
    }

    @Test func foldersAreOnlySupportedAsOpenCollections() throws {
        let folder = try brunoCollection()
        let other = try TemporaryFolder()

        #expect(ImportLoader.isSupportedFile(folder.url))
        #expect(ImportLoader.isSupportedFile(folder.url, for: .openCollection))
        #expect(!ImportLoader.isSupportedFile(folder.url, for: .postman))
        #expect(!ImportLoader.isSupportedFile(other.url))
        // While an OpenCollection is expected, any folder is offered, and the reader explains.
        #expect(ImportLoader.isSupportedFile(other.url, for: .openCollection))
    }
}
