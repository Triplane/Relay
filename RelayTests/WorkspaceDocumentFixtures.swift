import Foundation
@testable import Relay

/// Round-trips workspaces through their folder documents, for tests of what the files keep.
enum WorkspaceDocumentFixtures {
    static func project(_ workspace: Workspace, requests: [HTTPRequestModel] = []) throws -> WorkspaceDocuments.Projection {
        try WorkspaceDocuments.project(workspace: workspace, requests: Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) }))
    }

    /// The workspace and requests read back from `workspace`'s documents, secrets included.
    static func roundTrip(_ workspace: Workspace, requests: [HTTPRequestModel] = []) throws -> (workspace: Workspace, requests: [HTTPRequestModel]) {
        let projection = try project(workspace, requests: requests)
        guard case .workspace(let assembled) = WorkspaceDocuments.assemble(files: projection.files, secrets: projection.secrets) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (assembled.workspace, assembled.requests)
    }

    /// Every document's text, joined, for checking what's written.
    static func allText(_ projection: WorkspaceDocuments.Projection) -> String {
        projection.files.keys.sorted().map { String(decoding: projection.files[$0]!, as: UTF8.self) }.joined(separator: "\n")
    }

    /// The text of the one document whose path ends with `suffix`.
    static func text(endingWith suffix: String, in projection: WorkspaceDocuments.Projection) -> String? {
        projection.files.first { $0.key.hasSuffix(suffix) }.map { String(decoding: $0.value, as: UTF8.self) }
    }
}

/// Whether two values encode to the same JSON: equality for models whose rows get fresh in-memory
/// ids each time they're decoded (`KeyValuePair`).
func encodesTheSame<T: Encodable>(_ lhs: T, _ rhs: T) -> Bool {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return (try? encoder.encode(lhs)) == (try? encoder.encode(rhs))
}
