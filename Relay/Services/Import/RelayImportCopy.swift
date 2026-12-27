import Foundation

/// Fresh ids for a workspace or collection read from a Relay folder by Import → Relay Workspace… or
/// Relay Collection…. An import is a copy: the original may be open in Relay at the same time, and
/// nothing kept on this Mac by id (OAuth 2 tokens, script approvals, the active environment) should
/// carry over to it, so its scripts wait for Allow like any other import's.
nonisolated enum RelayImportCopy {
    /// The collection, its folders and its requests under new ids. Requests the tree doesn't
    /// reference are dropped. A spec link keeps its URL but not its path.
    static func collection(_ collection: Collection, requests: [HTTPRequestModel]) -> (collection: Collection, requests: [HTTPRequestModel]) {
        var requestIdMap: [UUID: UUID] = [:]
        var copy = collection
        copy.id = UUID()
        // The requests keep their `origin` and the collection its spec URL, which still describe
        // them; a spec's path is relative to a workspace folder the copy isn't in.
        copy.source?.path = nil
        copy.items = collection.items.map { $0.copiedWithFreshIds(requestIdMap: &requestIdMap) }
        let copiedRequests: [HTTPRequestModel] = requests.compactMap { request in
            guard let newId = requestIdMap[request.id] else { return nil }
            var request = request
            request.id = newId
            return request
        }
        return (copy, copiedRequests)
    }

    /// The workspace, its environments, collections, folders and requests under new ids.
    static func workspace(_ workspace: Workspace, requests: [HTTPRequestModel]) -> (workspace: Workspace, requests: [HTTPRequestModel]) {
        var copy = workspace
        copy.id = UUID()
        copy.environments = workspace.environments.map { environment in
            var environment = environment
            environment.id = UUID()
            return environment
        }
        var copiedRequests: [HTTPRequestModel] = []
        copy.collections = workspace.collections.map { collection in
            let copied = Self.collection(collection, requests: requests)
            copiedRequests += copied.requests
            return copied.collection
        }
        return (copy, copiedRequests)
    }

    /// `name`, or "`name` (Copy)" when `existing` already has it, as a copy made in Relay is named.
    static func name(_ name: String, avoiding existing: some Sequence<String>) -> String {
        Set(existing).contains(name) ? "\(name) (Copy)" : name
    }

    /// Why a folder with files that can't be read isn't imported, naming the first of them; nil
    /// when there are none.
    static func unreadableFilesMessage(_ issues: [WorkspaceFileIssue]) -> String? {
        guard let first = issues.first else { return nil }
        let others = issues.count - 1
        let more = others > 0 ? " (and \(others) other file\(others == 1 ? "" : "s"))" : ""
        return "\(first.path) \(first.message)\(more). Fix it, then try again."
    }
}
