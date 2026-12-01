import Foundation

/// Where certificates are kept: globals, or one workspace.
enum CertificateScope: Hashable {
    case globals
    case workspace(UUID)

    var level: Level {
        switch self {
        case .globals: .globals
        case .workspace(let id): .workspace(id)
        }
    }
}

// Client and CA certificates are set on globals and on each workspace. A send uses its
// workspace's first, then the globals' (`certificateSelection(forWorkspace:)`).
extension AppState {
    func certificates(of scope: CertificateScope) -> CertificateSettings? {
        value(.certificates, at: scope.level)
    }

    /// Replaces a scope's certificates as a single undo step.
    func setCertificates(
        _ certificates: CertificateSettings,
        of scope: CertificateScope,
        actionName: String = "Edit Certificates",
        undoWith undo: UndoRegistrar? = nil
    ) {
        set(.certificates, at: scope.level, to: certificates, actionName: actionName, undoWith: undo)
    }
}

extension AppState {
    /// Drops cached identities of client certificates no workspace or globals hold any more,
    /// however they went: edited, undone, reloaded or with their workspace.
    func retainClientIdentities() {
        var ids = Set(globals.certificates.clientCertificates.map(\.id))
        for workspace in workspaces {
            ids.formUnion(workspace.certificates.clientCertificates.map(\.id))
        }
        ClientIdentityLoader.retainIdentities(for: ids)
    }
}
