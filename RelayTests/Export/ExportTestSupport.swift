import Foundation
import Testing
@testable import Relay

/// Builds export sources and compares what an importer reads back with what was exported.
enum ExportTestSupport {
    static let workspaceId = UUID()

    static func request(
        _ name: String,
        method: HTTPMethod = .get,
        url: String = "https://api.example.com/items",
        headers: [KeyValuePair] = [],
        queryParams: [KeyValuePair] = [],
        body: RequestBody = .none,
        inactiveBodies: [RequestBody] = [],
        auth: AuthPolicy = .inherit,
        documentation: RequestDocumentation = RequestDocumentation(),
        scripts: ScriptSet = ScriptSet(),
        settings: RequestSettings = RequestSettings(),
        connection: ConnectionConfig? = nil
    ) -> HTTPRequestModel {
        HTTPRequestModel(
            name: name,
            method: method,
            url: url,
            headers: headers,
            queryParams: queryParams,
            body: body,
            inactiveBodies: inactiveBodies,
            auth: auth,
            documentation: documentation,
            scripts: scripts,
            settings: settings,
            connection: connection,
            workspaceId: workspaceId
        )
    }

    /// A collection export of `requests` at the top level, or of `items` when given.
    static func source(
        name: String = "Shop",
        requests: [HTTPRequestModel],
        items: [CollectionItem]? = nil,
        root: ExportLevel? = nil,
        isFolder: Bool = false,
        ancestors: [ExportLevel] = [],
        workspaceVariables: [KeyValuePair] = [],
        workspaceAuth: AuthPolicy = .inherit,
        workspaceSettings: RequestSettings = RequestSettings(),
        environments: [WorkspaceEnvironment] = [],
        activeEnvironmentId: UUID? = nil,
        globalVariables: [KeyValuePair] = [],
        globalAuth: AuthPolicy = .none
    ) -> ExportSource {
        ExportSource(
            id: UUID(),
            isFolder: isFolder,
            root: root ?? ExportLevel(name: name),
            items: items ?? requests.map { .request(id: $0.id) },
            requests: Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) }),
            ancestors: ancestors,
            workspaceName: "Main",
            workspaceVariables: workspaceVariables,
            workspaceAuth: workspaceAuth,
            workspaceSettings: workspaceSettings,
            environments: environments,
            activeEnvironmentId: activeEnvironmentId,
            globalVariables: globalVariables,
            globalAuth: globalAuth
        )
    }

    // MARK: Comparing

    /// The request as JSON with everything an import can't keep the same normalised: its id,
    /// workspace and dates, multipart part ids and saved message ids.
    static func canonical(_ request: HTTPRequestModel) throws -> String {
        var request = request
        request.id = UUID(uuid: (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        request.workspaceId = workspaceId
        request.createdAt = Date(timeIntervalSince1970: 0)
        request.updatedAt = Date(timeIntervalSince1970: 0)
        request.body = normalised(request.body)
        request.inactiveBodies = request.inactiveBodies.map(normalised)
        if case .webSocket(var config) = request.connection {
            let selectedIndex = config.messages.firstIndex { $0.id == config.selectedMessageId }
            for index in config.messages.indices {
                config.messages[index].id = indexedId(index)
            }
            config.selectedMessageId = selectedIndex.map(indexedId)
            request.connection = .webSocket(config)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.userInfo[.workspaceDocument] = true
        return String(decoding: try encoder.encode(request), as: UTF8.self)
    }

    private static func normalised(_ body: RequestBody) -> RequestBody {
        guard case .multipartFormData(let parts) = body else { return body }
        return .multipartFormData(parts.enumerated().map { index, part in
            var part = part
            part.id = indexedId(index)
            return part
        })
    }

    private static func indexedId(_ index: Int) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(index)))
    }

    /// Expects `imported` to be `original`, request by request, in order.
    static func expectSameRequests(
        _ imported: [HTTPRequestModel],
        _ original: [HTTPRequestModel],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(imported.count == original.count, sourceLocation: sourceLocation)
        for (lhs, rhs) in zip(imported, original) {
            let importedJSON = try canonical(lhs)
            let originalJSON = try canonical(rhs)
            #expect(importedJSON == originalJSON, "\(rhs.name)", sourceLocation: sourceLocation)
        }
    }

    /// Rows as `key=value` strings with their flags, which compare without row ids.
    static func rows(_ pairs: [KeyValuePair]) -> [String] {
        pairs.map { "\($0.key)=\($0.value)\($0.enabled ? "" : " (off)")\($0.secret ? " (secret)" : "")\($0.description.isEmpty ? "" : " — \($0.description)")" }
    }

    static func kinds(_ result: ExportResult) -> [ConversionWarning] {
        result.warnings.kinds
    }
}
