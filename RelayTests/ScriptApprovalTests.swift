import Foundation
import Testing
@testable import Relay

/// Which scripts may run on this Mac (`ScriptApprovals`, `AppState+ScriptApproval`).
@MainActor
struct ScriptApprovalTests {
    // MARK: Keys

    @Test func digestsAreStableSHA256() {
        // SHA-256 of "abc", which `hashValue` (randomised per process) could never be.
        #expect(ScriptApprovals.digest("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(ScriptApprovals.digest("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let id = UUID()
        #expect(ScriptApprovals.key(owner: .folder(id), phase: .postResponse) == "folder/\(id.uuidString)/postResponse")
    }

    @Test func approvalIsPerOwnerPhaseAndSource() {
        let approvals = ScriptApprovals()
        let owner = ScriptOwner.request(UUID())
        approvals.approve("a()", owner: owner, phase: .preRequest)

        #expect(approvals.isApproved("a()", owner: owner, phase: .preRequest))
        #expect(!approvals.isApproved("a()", owner: owner, phase: .postResponse))
        #expect(!approvals.isApproved("a()", owner: .request(UUID()), phase: .preRequest))
        #expect(!approvals.isApproved("b()", owner: owner, phase: .preRequest))
    }

    @Test func resettingForgetsEveryApproval() {
        let fixture = CollectionFixture()
        let owner = ScriptOwner.request(fixture.topLevelId)
        fixture.appState.setScripts(of: owner, to: ScriptSet(preRequest: "a()"))
        fixture.appState.approveScripts(of: owner)
        #expect(fixture.appState.unapprovedPhases(of: owner).isEmpty)

        fixture.appState.resetScriptApprovals()
        #expect(fixture.appState.unapprovedPhases(of: owner) == [.preRequest])
        #expect(fixture.appState.scriptApprovals.persisted.isEmpty)
    }

    @Test func resettingThePoisonRegistryLetsScriptsRunAgain() {
        let registry = PoisonRegistry()
        registry.poison("request/x/preRequest", source: "busy()")
        for _ in 0..<ScriptLimits.maximumAbandonedSessions {
            registry.recordAbandonedThread()
        }
        #expect(registry.isDisabledByRunaways)

        registry.reset()
        #expect(!registry.isDisabledByRunaways)
        #expect(!registry.isPoisoned("request/x/preRequest", source: "busy()"))
    }

    // MARK: Editing

    @Test func editsApproveWhatsTypedWithoutPilingUp() {
        let fixture = CollectionFixture()
        let owner = ScriptOwner.request(fixture.topLevelId)
        var scripts = ScriptSet()
        for source in ["c", "co", "con", "cons"] {
            scripts.preRequest = source
            fixture.appState.approveEditedScripts(scripts, of: owner)
            fixture.appState.setScripts(of: owner, to: scripts)
        }

        let key = ScriptApprovals.key(owner: owner, phase: .preRequest)
        #expect(fixture.appState.scriptApprovals.approved[key] == [ScriptApprovals.digest("cons")])
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[fixture.topLevelId]!).preRequest.map(\.source) == ["cons"])
    }

    @Test func anEditKeepsSourcesAllowedExplicitly() {
        let approvals = ScriptApprovals()
        let owner = ScriptOwner.collection(UUID())
        // Allowed on one branch, then on another, then edited: both branches' scripts stay allowed.
        approvals.approve("branch-a", owner: owner, phase: .preRequest)
        approvals.approve("branch-b", owner: owner, phase: .preRequest)
        approvals.approve("branch-b + edit", owner: owner, phase: .preRequest, byEditing: true)
        approvals.approve("branch-b + edits", owner: owner, phase: .preRequest, byEditing: true)

        #expect(approvals.isApproved("branch-a", owner: owner, phase: .preRequest))
        #expect(approvals.isApproved("branch-b", owner: owner, phase: .preRequest))
        #expect(!approvals.isApproved("branch-b + edit", owner: owner, phase: .preRequest))
        #expect(approvals.isApproved("branch-b + edits", owner: owner, phase: .preRequest))
    }

    @Test func allowApprovesOnlyThePhaseAsked() {
        let fixture = CollectionFixture()
        let owner = ScriptOwner.folder(fixture.folderId)
        fixture.appState.setScripts(of: owner, to: ScriptSet(preRequest: "p", postResponse: "q"))
        #expect(fixture.appState.unapprovedPhases(of: owner) == [.preRequest, .postResponse])

        fixture.appState.approveScripts(of: owner, phase: .postResponse)
        #expect(fixture.appState.unapprovedPhases(of: owner) == [.preRequest])
        fixture.appState.approveScripts(of: owner)
        #expect(fixture.appState.unapprovedPhases(of: owner).isEmpty)
    }

    // MARK: Sources From Elsewhere

    @Test func scriptsSetWithoutEditingDontRun() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .collection(fixture.collectionId), to: ScriptSet(preRequest: "c"))
        fixture.appState.setScripts(of: .request(fixture.deepId), to: ScriptSet(preRequest: "r"))
        fixture.appState.approveScripts(of: .request(fixture.deepId))

        let chain = fixture.appState.scriptChain(for: fixture.appState.requests[fixture.deepId]!)
        #expect(chain.preRequest.map(\.source) == ["r"])
    }

    @Test func aReloadedSourceDoesntRunButAnUnchangedOneDoes() throws {
        let fixture = CollectionFixture()
        let owner = ScriptOwner.request(fixture.topLevelId)
        fixture.appState.setScripts(of: owner, to: ScriptSet(preRequest: "allowed()"))
        fixture.appState.approveScripts(of: owner)

        // The file changes on disk, and the workspace is read again.
        var workspace = fixture.appState.workspaces[0]
        var requests = fixture.appState.requests
        requests[fixture.topLevelId]?.scripts.preRequest = "changed()"
        let (reloaded, reloadedRequests) = try WorkspaceDocumentFixtures.roundTrip(workspace, requests: Array(requests.values))
        workspace = reloaded
        for request in reloadedRequests { fixture.appState.requests[request.id] = request }
        fixture.appState.workspaces[0] = workspace

        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[fixture.topLevelId]!).isEmpty)
        #expect(fixture.appState.unapprovedPhases(of: owner) == [.preRequest])

        // Put back as it was (another checkout): already allowed.
        fixture.appState.requests[fixture.topLevelId]?.scripts.preRequest = "allowed()"
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[fixture.topLevelId]!).preRequest.map(\.source) == ["allowed()"])
    }

    @Test func importedScriptsDontRunUntilAllowed() throws {
        let json = #"""
        {
          "info": { "name": "Scripted", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
          "event": [{ "listen": "prerequest", "script": { "exec": ["console.log('collection');"] } }],
          "item": [{ "name": "R", "request": { "method": "GET", "url": "https://example.com" } }]
        }
        """#
        let result = try PostmanImporter.importCollection(json)
        let appState = AppState(persistsChanges: false)
        let workspace = Workspace(name: "Main")
        appState.workspaces = [workspace]
        let collectionId = try #require(appState.importCollection(result.collection, requests: result.requests, into: workspace.id, actionName: "Import"))
        let requestId = try #require(appState.workspaces[0].collections[0].items.requestIds().first)

        #expect(appState.scripts(of: .collection(collectionId))?.isEnabled == true)
        #expect(appState.scriptChain(for: appState.requests[requestId]!).isEmpty)
        appState.approveScripts(of: .collection(collectionId))
        #expect(appState.scriptChain(for: appState.requests[requestId]!).preRequest.count == 1)
    }

    // MARK: Reports

    @Test func skippedLevelsAreNoticedInTheReport() async throws {
        let workspaceId = UUID()
        var request = HTTPRequestModel(name: "Get", url: "https://example.com", workspaceId: workspaceId)
        request.scripts = ScriptSet(preRequest: "console.log('ran')")
        let collection = Collection(name: "API", items: [.request(id: request.id)], scripts: ScriptSet(postResponse: "console.log('collection')"))
        let appState = AppState(
            persistsChanges: false,
            environment: .test(sender: { request, _ in
            NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, statusText: "OK", requestId: request.id), setCookies: []))
        })
        )
        appState.workspaces = [Workspace(id: workspaceId, name: "Main", collections: [collection])]
        appState.requests = [request.id: request]

        let notices = appState.unapprovedScriptNotices(for: request)
        #expect(notices.count == 2)
        #expect(notices.contains { $0.contains("Collection “API”") && $0.contains("post-response") })
        #expect(notices.contains { $0.contains("Request “Get”") && $0.contains("pre-request") })

        appState.sendRequest(request.id)
        #expect(await eventually { appState.responses[request.id] != nil })
        let report = try #require(appState.responses[request.id]?.scriptReport)
        #expect(report.notices == notices)
        #expect(report.logs.isEmpty)

        appState.approveScripts(of: .request(request.id))
        #expect(appState.unapprovedScriptNotices(for: request).count == 1)
    }

    @Test func switchedOffLevelsArentNoticed() {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .request(fixture.topLevelId), to: ScriptSet(preRequest: "x", isEnabled: false))
        #expect(fixture.appState.unapprovedScriptNotices(for: fixture.appState.requests[fixture.topLevelId]!).isEmpty)
    }

    // MARK: Copies

    @Test func copiesMadeInRelayKeepTheirApproval() throws {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .request(fixture.topLevelId), to: ScriptSet(preRequest: "top()"))
        fixture.appState.setScripts(of: .folder(fixture.innerFolderId), to: ScriptSet(preRequest: "admin()"))
        fixture.appState.setScripts(of: .request(fixture.deepId), to: ScriptSet(postResponse: "deep()"))
        fixture.appState.approveAllScripts()

        let duplicate = try #require(fixture.appState.duplicateRequest(fixture.topLevelId))
        #expect(fixture.appState.unapprovedPhases(of: .request(duplicate)).isEmpty)
        #expect(fixture.appState.scriptChain(for: fixture.appState.requests[duplicate]!).preRequest.map(\.source) == ["top()"])

        let copiedFolder = try #require(fixture.appState.copyItem(fixture.folderId, to: .collection(fixture.otherCollectionId, index: 0)))
        let copiedTree = try #require(fixture.appState.collectionItem(withId: copiedFolder)?.folder)
        let copiedAdmin = try #require(copiedTree.children.compactMap(\.folder).first)
        let copiedDeep = try #require(copiedAdmin.children.first?.id)
        #expect(fixture.appState.unapprovedPhases(of: .folder(copiedAdmin.id)).isEmpty)
        #expect(fixture.appState.unapprovedPhases(of: .request(copiedDeep)).isEmpty)
    }

    @Test func copiesOfUnapprovedScriptsStayUnapproved() throws {
        let fixture = CollectionFixture()
        fixture.appState.setScripts(of: .request(fixture.topLevelId), to: ScriptSet(preRequest: "top()"))

        let duplicate = try #require(fixture.appState.duplicateRequest(fixture.topLevelId))
        #expect(fixture.appState.unapprovedPhases(of: .request(duplicate)) == [.preRequest])
    }

    // MARK: Pruning

    @Test func pruningDropsOwnersThatAreGone() {
        let approvals = ScriptApprovals()
        let kept = ScriptOwner.request(UUID())
        let gone = ScriptOwner.folder(UUID())
        approvals.approve("a", owner: kept, phase: .preRequest)
        approvals.approve("b", owner: kept, phase: .postResponse)
        approvals.approve("c", owner: gone, phase: .preRequest)

        approvals.prune(keepingOwners: [kept.storageKey])

        #expect(Set(approvals.approved.keys) == [
            ScriptApprovals.key(owner: kept, phase: .preRequest),
            ScriptApprovals.key(owner: kept, phase: .postResponse)
        ])
    }

    @Test func loadingPrunesOwnersAppStateDoesntHave() {
        let fixture = CollectionFixture()
        let approvals = ScriptApprovals()
        approvals.approve("f", owner: .folder(fixture.innerFolderId), phase: .preRequest)
        approvals.approve("r", owner: .request(fixture.draftAId), phase: .preRequest)
        approvals.approve("x", owner: .collection(UUID()), phase: .preRequest)

        fixture.appState.loadScriptApprovals(approvals.persisted)

        #expect(Set(fixture.appState.scriptApprovals.approved.keys) == [
            ScriptApprovals.key(owner: .folder(fixture.innerFolderId), phase: .preRequest),
            ScriptApprovals.key(owner: .request(fixture.draftAId), phase: .preRequest)
        ])
    }
}
