import Foundation
import Testing
@testable import Relay

/// The collections in `Fixtures/Collections/` (and `Samples/`, where the checkout has it) are written
/// exactly as Relay writes them today, so importing one and saving it changes nothing, and a format
/// change can't leave them behind. Run with `TEST_RUNNER_RELAY_REWRITE_SAMPLES=1` to rewrite them in
/// the current format instead.
struct SampleCollectionsTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let fixtures = repository.appendingPathComponent("Fixtures/Collections", isDirectory: true)
    private static let samples = repository.appendingPathComponent("Samples", isDirectory: true)
    static let hasSamples = FileManager.default.fileExists(atPath: samples.path)

    private static let rewrites = ProcessInfo.processInfo.environment["RELAY_REWRITE_SAMPLES"] == "1"

    /// Each sample's `.json` files, by path inside its directory.
    private static func files(in directory: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "json" else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(directory.standardizedFileURL.path.count + 1))
            result[path] = try Data(contentsOf: url)
        }
        return result
    }

    @Test(arguments: ["Fixture API"])
    func fixtureIsInTheCurrentFormat(_ name: String) throws {
        try Self.checkFormat(of: Self.fixtures.appendingPathComponent(name, isDirectory: true))
    }

    @Test(.enabled(if: hasSamples, "Samples/ isn't in this checkout"), arguments: ["Waypoint API", "Open-Meteo"])
    func sampleIsInTheCurrentFormat(_ name: String) throws {
        try Self.checkFormat(of: Self.samples.appendingPathComponent(name, isDirectory: true))
    }

    private static func checkFormat(of directory: URL) throws {
        let name = directory.lastPathComponent
        let sample = try files(in: directory)
        #expect(!sample.isEmpty)

        // Read it as one collection of a workspace, which keeps every file's name, then write it
        // back the way a save would.
        let prefix = "collections/\(name)/"
        var files = Dictionary(uniqueKeysWithValues: sample.map { (prefix + $0.key, $0.value) })
        files[WorkspaceFileLayout.workspaceFile] = Data(#"{"formatVersion":\#(WorkspaceDocuments.formatVersion),"id":"\#(UUID().uuidString)","name":"Samples"}"#.utf8)
        guard case .workspace(let assembled) = WorkspaceDocuments.assemble(files: files) else {
            Issue.record("\(name) isn't readable as a collection")
            return
        }
        #expect(assembled.issues.isEmpty, "\(assembled.issues)")
        let requests = Dictionary(uniqueKeysWithValues: assembled.requests.map { ($0.id, $0) })
        let projection = try WorkspaceDocuments.project(workspace: assembled.workspace, requests: requests, previous: assembled.records)
        let written = Dictionary(uniqueKeysWithValues: projection.files.compactMap { path, data in
            path.hasPrefix(prefix) ? (String(path.dropFirst(prefix.count)), data) : nil
        })

        if rewrites {
            for (path, data) in written where sample[path] != data {
                try data.write(to: directory.appendingPathComponent(path), options: .atomic)
            }
            return
        }
        #expect(Set(written.keys) == Set(sample.keys))
        for (path, data) in written {
            #expect(sample[path] == data, "\(name)/\(path) isn't in the current format; run with TEST_RUNNER_RELAY_REWRITE_SAMPLES=1")
        }
    }
}
