import Foundation

/// A workspace as Relay holds it in memory: its collection trees nested inside it, with the
/// requests themselves in `AppState.requests`. On disk it's a folder of documents, one file per
/// entity (`WorkspaceDocuments`), whether Relay stores it or the user chose the folder.
nonisolated struct Workspace: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var collections: [Collection]
    var variables: [KeyValuePair]
    /// Named variable sets, in the order the user arranged them. Which one is active is local
    /// selection state kept in `app-state.json`, not part of the workspace.
    var environments: [WorkspaceEnvironment]
    var auth: AuthPolicy
    /// Request settings for every request in the workspace, unless a collection, folder or the
    /// request sets its own.
    var settings: RequestSettings
    /// Client and CA certificates for the workspace's requests, checked before the global ones.
    /// Client certificates stay on this Mac; trusted CA certificates are written to the folder.
    var certificates: CertificateSettings

    init(
        id: UUID = UUID(),
        name: String = "My Workspace",
        collections: [Collection] = [],
        variables: [KeyValuePair] = [],
        environments: [WorkspaceEnvironment] = [],
        auth: AuthPolicy = .inherit,
        settings: RequestSettings = RequestSettings(),
        certificates: CertificateSettings = CertificateSettings()
    ) {
        self.id = id
        self.name = name
        self.collections = collections
        self.variables = variables
        self.environments = environments
        self.auth = auth
        self.settings = settings
        self.certificates = certificates
    }
}
