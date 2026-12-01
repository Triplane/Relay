import Foundation
@testable import Relay

/// `AppState`s for tests: they never save, so a debounced save can't prune the test host's data.
@MainActor
enum TestAppState {
    /// An `AppState` holding one empty workspace.
    static func make(
        workspaceName: String = "Tests",
        sender: AppState.RequestSender? = nil,
        oauth2Transport: @escaping OAuth2Client.Transport = OAuth2Client.urlSessionTransport,
        connectionDriver: ConnectionDriverFactory? = nil
    ) -> (appState: AppState, workspace: Workspace) {
        let appState = AppState(persistsChanges: false, environment: .test(sender: sender, oauth2Transport: oauth2Transport, connectionDriver: connectionDriver))
        let workspace = Workspace(name: workspaceName)
        appState.workspaces = [workspace]
        return (appState, workspace)
    }

    /// `make`, plus a draft of `kind` sending to `url`.
    static func withDraft(
        url: String,
        kind: HTTPRequestModel.Kind = .http,
        workspaceName: String = "Tests",
        sender: AppState.RequestSender? = nil,
        connectionDriver: ConnectionDriverFactory? = nil
    ) -> (appState: AppState, draftId: UUID, workspaceId: UUID) {
        let (appState, workspace) = make(workspaceName: workspaceName, sender: sender, connectionDriver: connectionDriver)
        let draftId = appState.createDraft(in: workspace.id, kind: kind)
        appState.requests[draftId]?.url = url
        return (appState, draftId, workspace.id)
    }
}

extension AppState.Environment {
    /// The live environment with whatever a test replaces; nil keeps the live one.
    static func test(
        sender: AppState.RequestSender? = nil,
        oauth2Transport: OAuth2Client.Transport? = nil,
        scriptRunner: RequestScriptRunner? = nil,
        connectionDriver: ConnectionDriverFactory? = nil
    ) -> AppState.Environment {
        var environment = AppState.Environment.live
        if let sender { environment.sender = sender }
        if let oauth2Transport { environment.oauth2Transport = oauth2Transport }
        if let scriptRunner { environment.scriptRunner = scriptRunner }
        if let connectionDriver { environment.connectionDriver = connectionDriver }
        return environment
    }
}
