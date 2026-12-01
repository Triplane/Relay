import Foundation
import Testing
@testable import Relay

/// `AppState.set(_:at:to:)` for every per-level setting at every level that has it.
@MainActor
struct LevelPropertyTests {
    private func levels(_ fixture: CollectionFixture) -> [Level] {
        [.request(fixture.topLevelId), .folder(fixture.innerFolderId), .collection(fixture.collectionId), .workspace(fixture.workspaceId), .globals]
    }

    /// Sets `property` to `value` at each level that has it and cycles undo and redo.
    private func cycleEveryLevel<Value>(
        _ property: LevelProperty<Value>,
        to value: Value,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        // A fresh fixture per level, since each one's ids are new.
        for index in 0..<5 {
            let fixture = CollectionFixture()
            let level = levels(fixture)[index]
            guard let original = fixture.appState.value(property, at: level) else { continue }
            fixture.perform { fixture.appState.set(property, at: level, to: value, undoWith: fixture.registrar) }
            assertUndoRedoCycles(registrar: fixture.registrar, undoManager: fixture.undoManager, sourceLocation: sourceLocation) { applied in
                #expect(fixture.appState.value(property, at: level) == (applied ? value : original), "\(level)", sourceLocation: sourceLocation)
            }
        }
    }

    @Test func authCycles() {
        cycleEveryLevel(.auth, to: .bearer(token: "t"))
    }

    @Test func requestSettingsCycle() {
        var settings = RequestSettings()
        settings.timeout = 12
        cycleEveryLevel(.requestSettings, to: settings)
    }

    @Test func scriptsCycle() {
        cycleEveryLevel(.scripts, to: ScriptSet(preRequest: "console.log(1)"))
    }

    @Test func variablesCycle() {
        cycleEveryLevel(.variables, to: [KeyValuePair(key: "host", value: "example.com")])
    }

    @Test func certificatesCycle() {
        let trusted = TrustedCertificate(name: "CA", der: Data([1, 2, 3]))
        cycleEveryLevel(.certificates, to: CertificateSettings(trustedCertificates: [trusted]))
    }

    @Test func levelsWithoutTheSettingAreLeftAlone() {
        let fixture = CollectionFixture()
        #expect(fixture.appState.value(.variables, at: .request(fixture.topLevelId)) == nil)
        #expect(fixture.appState.value(.requestSettings, at: .globals) == nil)
        fixture.appState.set(.variables, at: .request(fixture.topLevelId), to: [KeyValuePair(key: "a", value: "b")], undoWith: fixture.registrar)
        #expect(fixture.registrar.pendingStepCount == 0)
    }

    @Test func readOnlyWorkspacesRefuseEveryLevel() {
        let fixture = CollectionFixture()
        fixture.appState.workspaceFileIssues[fixture.workspaceId] = [WorkspaceFileIssue(path: "x.json", message: "Broken")]
        for level in levels(fixture) where level != .globals {
            let before = fixture.appState.value(.auth, at: level)
            fixture.appState.set(.auth, at: level, to: .bearer(token: "t"), undoWith: fixture.registrar)
            #expect(fixture.appState.value(.auth, at: level) == before, "\(level)")
        }
        #expect(fixture.registrar.pendingStepCount == 0)
    }
}
