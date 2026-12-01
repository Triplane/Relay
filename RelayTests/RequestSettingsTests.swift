import Foundation
import Security
import Testing
@testable import Relay

struct RequestSettingsCodingTests {
    @Test func writesOnlyTheFieldsThatAreSet() throws {
        let settings = RequestSettings(followsRedirects: false, verifiesCertificates: false)
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])

        #expect(Set(object.keys) == ["followsRedirects", "verifiesCertificates"])
        #expect(try JSONDecoder().decode(RequestSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func ownersLeaveEmptySettingsOutAndReadOlderFiles() throws {
        let workspaceId = UUID()
        let plain = HTTPRequestModel(workspaceId: workspaceId)
        #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("settings"))
        let workspace = Workspace(collections: [Collection(items: [.folder(name: "F")])])
        #expect(!WorkspaceDocumentFixtures.allText(try WorkspaceDocumentFixtures.project(workspace)).contains("settings"))

        var request = plain
        request.settings = RequestSettings(timeout: 5)
        let decoded = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(request))
        #expect(decoded.settings == RequestSettings(timeout: 5))

        let older = try JSONDecoder().decode(HTTPRequestModel.self, from: JSONEncoder().encode(plain))
        #expect(older.settings.isEmpty)
    }

    @Test func aFieldANewerBuildWroteDifferentlyInherits() throws {
        let json = #"{"timeout":"soon","followsRedirects":false,"maximumRedirects":500}"#
        let settings = try JSONDecoder().decode(RequestSettings.self, from: Data(json.utf8))

        #expect(settings.timeout == nil)
        #expect(settings.followsRedirects == false)
        #expect(settings.maximumRedirects == RequestSettings.validMaximumRedirects.upperBound)
    }

    @Test func resolvingClampsValuesTypedOutOfRange() {
        var settings = RequestSettings()
        settings.timeout = 0.01
        settings.maximumRedirects = 0
        let resolved = ResolvedRequestSettings.defaults(in: UserDefaults(suiteName: UUID().uuidString)!).applying(settings)

        #expect(resolved.timeout == RequestPreferences.validTimeouts.lowerBound)
        #expect(resolved.maximumRedirects == RequestSettings.validMaximumRedirects.lowerBound)
    }

    @Test func defaultsComeFromNetworkPreferences() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let fresh = ResolvedRequestSettings.defaults(in: defaults)
        #expect(fresh.followsRedirects)
        #expect(fresh.maximumRedirects == 10)
        #expect(fresh.verifiesCertificates)
        #expect(!fresh.followsOriginalMethod)
        #expect(!fresh.keepsAuthorizationAcrossOrigins)

        defaults.set(false, forKey: NetworkPreferences.verifiesCertificatesKey)
        defaults.set(99, forKey: NetworkPreferences.maximumRedirectsKey)
        defaults.set(12.0, forKey: RequestPreferences.defaultTimeoutKey)
        let changed = ResolvedRequestSettings.defaults(in: defaults)
        #expect(!changed.verifiesCertificates)
        #expect(changed.maximumRedirects == RequestSettings.validMaximumRedirects.upperBound)
        #expect(changed.timeout == 12)
    }
}

/// Settings set on the workspace, collection, folders and request, over fixed defaults.
@MainActor
struct RequestSettingsInheritanceTests {
    private let fixture = CollectionFixture()
    private var appState: AppState { fixture.appState }

    private static let defaults = ResolvedRequestSettings(
        timeout: 30,
        followsRedirects: true,
        maximumRedirects: 10,
        followsOriginalMethod: false,
        keepsAuthorizationAcrossOrigins: false,
        verifiesCertificates: true,
        usesProxy: true
    )

    init() {
        fixture.appState.environment.requestSettingsDefaults = Self.defaults
    }

    private func resolved(_ id: UUID) -> ResolvedRequestSettings {
        appState.resolvedRequestSettings(for: appState.requests[id]!)
    }

    @Test func eachFieldIsDecidedByTheInnermostLevelThatSetsIt() {
        appState.setRequestSettings(of: .workspace(fixture.workspaceId), to: RequestSettings(timeout: 60, verifiesCertificates: false))
        appState.setRequestSettings(of: .collection(fixture.collectionId), to: RequestSettings(maximumRedirects: 3))
        appState.setRequestSettings(of: .folder(fixture.folderId), to: RequestSettings(timeout: 5, followsRedirects: false))
        appState.setRequestSettings(of: .folder(fixture.innerFolderId), to: RequestSettings(followsRedirects: true))

        let deep = resolved(fixture.deepId)
        #expect(deep.timeout == 5)
        #expect(deep.followsRedirects)
        #expect(deep.maximumRedirects == 3)
        #expect(!deep.verifiesCertificates)

        #expect(!resolved(fixture.firstNestedId).followsRedirects)
        #expect(resolved(fixture.topLevelId).timeout == 60)

        appState.setRequestSettings(of: .request(fixture.deepId), to: RequestSettings(timeout: 1, verifiesCertificates: true))
        #expect(resolved(fixture.deepId).timeout == 1)
        #expect(resolved(fixture.deepId).verifiesCertificates)
    }

    @Test func theSourceOfAnInheritedFieldIsTheInnermostLevelSettingIt() {
        appState.setRequestSettings(of: .workspace(fixture.workspaceId), to: RequestSettings(timeout: 60))
        appState.setRequestSettings(of: .folder(fixture.folderId), to: RequestSettings(timeout: 5))

        let levels = Array(appState.requestSettingsLevels(for: .request(fixture.deepId)).dropLast())
        #expect(levels.map(\.owner) == [.workspace(fixture.workspaceId), .collection(fixture.collectionId), .folder(fixture.folderId), .folder(fixture.innerFolderId)])
        #expect(levels.source(of: \.timeout)?.owner == .folder(fixture.folderId))
        #expect(levels.source(of: \.verifiesCertificates) == nil)
    }

    @Test func draftsSkipFoldersAndCollectionsAndUnassignedRequestsGetTheDefaults() {
        appState.setRequestSettings(of: .workspace(fixture.workspaceId), to: RequestSettings(timeout: 60))
        appState.setRequestSettings(of: .collection(fixture.collectionId), to: RequestSettings(timeout: 5))
        let draft = HTTPRequestModel(name: "Draft", workspaceId: fixture.workspaceId)
        appState.requests[draft.id] = draft
        appState.draftIds.append(draft.id)
        #expect(resolved(draft.id).timeout == 60)

        let unassigned = HTTPRequestModel(workspaceId: HTTPRequestModel.unassignedWorkspaceId)
        #expect(appState.resolvedRequestSettings(for: unassigned) == Self.defaults)
    }

    @Test func eachSetterIsOneUndoStep() {
        let registrar = fixture.registrar
        fixture.perform { appState.setRequestSettings(of: .workspace(fixture.workspaceId), to: RequestSettings(timeout: 60), undoWith: registrar) }
        fixture.perform { appState.setRequestSettings(of: .collection(fixture.collectionId), to: RequestSettings(timeout: 20), undoWith: registrar) }
        fixture.perform { appState.setRequestSettings(of: .folder(fixture.innerFolderId), to: RequestSettings(timeout: 7), undoWith: registrar) }
        fixture.perform { appState.setRequestSettings(of: .request(fixture.deepId), to: RequestSettings(timeout: 2), undoWith: registrar) }
        #expect(resolved(fixture.deepId).timeout == 2)

        fixture.undoManager.undo()
        #expect(resolved(fixture.deepId).timeout == 7)
        fixture.undoManager.undo()
        #expect(resolved(fixture.deepId).timeout == 20)
        fixture.undoManager.undo()
        #expect(resolved(fixture.deepId).timeout == 60)
        fixture.undoManager.undo()
        #expect(resolved(fixture.deepId).timeout == 30)

        fixture.undoManager.redo()
        fixture.undoManager.redo()
        #expect(resolved(fixture.deepId).timeout == 20)
    }

    @Test func sendsCarryTheResolvedSettings() async {
        let captured = CapturedTransports()
        let appState = AppState(
            persistsChanges: false,
            environment: .test(sender: { request, context in
            await captured.record(context.transport)
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: HTTPResponseModel(statusCode: 200, requestId: request.id), setCookies: []))
        })
        )
        appState.environment.requestSettingsDefaults = Self.defaults
        let workspace = Workspace(name: "W", settings: RequestSettings(timeout: 9, maximumRedirects: 4, verifiesCertificates: false))
        appState.workspaces = [workspace]
        let request = HTTPRequestModel(url: "https://example.com", settings: RequestSettings(followsRedirects: false), workspaceId: workspace.id)
        appState.requests[request.id] = request
        appState.draftIds = [request.id]

        appState.sendRequest(request.id)
        await waitUntil { await captured.count > 0 }

        let transport = await captured.first
        #expect(transport?.timeout == 9)
        #expect(transport?.redirects == RedirectPolicy(follows: false, maximum: 4))
        #expect(transport?.verifiesCertificates == false)
    }

    private func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private actor CapturedTransports {
    private var transports: [TransportOptions?] = []

    func record(_ transport: TransportOptions?) { transports.append(transport) }
    var count: Int { transports.count }
    var first: TransportOptions? { transports.first ?? nil }
}

struct ChallengeResponderTests {
    /// A self-signed certificate for `self-signed.relay.test`, which no system root trusts.
    private static let selfSigned = """
    MIIDJTCCAg2gAwIBAgIUTIdudwhI08MbaWauplxLhcXZBIswDQYJKoZIhvcNAQELBQAwITEfMB0GA1UEAwwWc2VsZi1zaWduZWQu\
    cmVsYXkudGVzdDAgFw0yNjEwMTkxOTIwNDlaGA8yMTI2MDkyNTE5MjA0OVowITEfMB0GA1UEAwwWc2VsZi1zaWduZWQucmVsYXku\
    dGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAKB5lPVtMAeorYfGCYi60ZZRQ10s8QmrVj4ib+iOqPJGPqiwWrtn\
    +U7FvNvgg1zXSgu/Dqwo7LA7oQ6Fb0SzgSN3xOFMbbbga90l2m52St8tu+MXp4V6H3hNoHteas5wJ6MDcVtuPaOZuuNAnEGE+lhy\
    Lt6SlttE/bYGN35oUuKHvhb/1s+rGDLazQ+XETNfKrWRLhXKJFHiaT1iaMq90hWj8DHglbTQn8nkZrO1wrJfRoVTEC0fRd4GSGkm\
    PKzIbCVfCL6OAi3sDvymxx3b6GjykuxhA/wBfgjO2PjbIiQCZ85AG+YDTJrLmEfrfvbxgOC80mXlUKpn6G2jkBRUvYUCAwEAAaNT\
    MFEwHQYDVR0OBBYEFGovStkAGf+ZmAkOSC39u8Brn9AfMB8GA1UdIwQYMBaAFGovStkAGf+ZmAkOSC39u8Brn9AfMA8GA1UdEwEB\
    /wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEBACd1lw2UtKIsze5pORtpn2Vi9RlvBlWHiy4ZSNpFEhKvMhboo3MRMOugxMrXE8mT\
    h6KVz4LBqTQvj5830BNhlBzV2TfKVvfdOvjhKWwHoBqCFXI8svaxXMsR6ugXRNkGWe3qfVPvGOgxbwkRrWYOAuUQxkZRRU7Zb+GF\
    d7E+KG5vFZB7McW0iJYevV0IikNfNwLEkJMo+p1A31npOpl54a2rAKDWOtmQGJE/z5WEb2pljOap4wBUyI0Vh9QhqrzTXbaR9dtj\
    axZWtNZ5Iz0nrpAXny7nRIJDtN4DThV7fbYg+YDqCD+xpTevUguemETkCJHFXqP6lIcCZkDDNPYY0Dk=
    """

    private func untrustedTrust() throws -> SecTrust {
        let data = try #require(Data(base64Encoded: Self.selfSigned))
        let certificate = try #require(SecCertificateCreateWithData(nil, data as CFData))
        var trust: SecTrust?
        let status = SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "self-signed.relay.test" as CFString), &trust)
        #expect(status == errSecSuccess)
        return try #require(trust)
    }

    @Test func withVerificationTheSystemDecides() throws {
        let answer = ChallengeResponder().answerServerTrust(try untrustedTrust(), host: "self-signed.relay.test", port: 443)
        #expect(answer.disposition == .performDefaultHandling)
        #expect(answer.credential == nil)
        #expect(!answer.acceptedUntrustedCertificate)
    }

    @Test func withoutVerificationAnUntrustedCertificateIsAcceptedAndNoted() throws {
        let answer = ChallengeResponder(verifiesCertificates: false).answerServerTrust(try untrustedTrust(), host: "self-signed.relay.test", port: 443)
        #expect(answer.disposition == .useCredential)
        #expect(answer.credential != nil)
        #expect(answer.acceptedUntrustedCertificate)
    }

    @Test func certificateFailuresAreRecognisedForTheHint() {
        #expect(ConnectionInfo(errorCode: URLError.serverCertificateUntrusted.rawValue).failedCertificateVerification)
        #expect(ConnectionInfo(errorCode: URLError.secureConnectionFailed.rawValue).failedCertificateVerification)
        #expect(!ConnectionInfo(errorCode: URLError.timedOut.rawValue).failedCertificateVerification)
        #expect(!ConnectionInfo().failedCertificateVerification)
    }

    @Test func connectionInfoIsLeftOutOfResponsesWithNothingToSay() throws {
        let plain = try JSONEncoder().encode(HTTPResponseModel(statusCode: 200, requestId: UUID()))
        #expect(!String(decoding: plain, as: UTF8.self).contains("connection"))

        let noted = HTTPResponseModel(statusCode: 200, requestId: UUID(), connection: ConnectionInfo(acceptedUntrustedCertificate: true))
        let decoded = try JSONDecoder().decode(HTTPResponseModel.self, from: JSONEncoder().encode(noted))
        #expect(decoded.connection == ConnectionInfo(acceptedUntrustedCertificate: true))
    }
}
