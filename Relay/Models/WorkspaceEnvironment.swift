import Foundation

/// A named set of variables in a workspace, such as Staging or Production. The workspace's active
/// environment shadows its collection, workspace and global variables; folder variables shadow it.
nonisolated struct WorkspaceEnvironment: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var variables: [KeyValuePair]

    init(id: UUID = UUID(), name: String = "New Environment", variables: [KeyValuePair] = []) {
        self.id = id
        self.name = name
        self.variables = variables
    }
}
