import Foundation

/// Applies the MCP endpoint's HTTP rules — path, Host, Origin, bearer token, method and headers —
/// then hands the body to the dispatcher.
nonisolated struct MCPHTTPRouter: Sendable {
    static let endpointPath = "/mcp"
    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "[::1]"]

    var token: String
    var port: UInt16
    var dispatcher: MCPDispatcher

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.path == Self.endpointPath else {
            return .text(404, "Not found. The MCP endpoint is \(Self.endpointPath).")
        }

        // A DNS-rebinding page reaches 127.0.0.1 under its own host name, so only loopback names
        // are accepted.
        guard let host = request.headers["host"], isLoopbackHost(host) else {
            return .text(403, "Forbidden host.")
        }
        // Browsers always send Origin on cross-origin requests; CLI clients send none.
        if let origin = request.headers["origin"], !isLoopbackOrigin(origin) {
            return .text(403, "Forbidden origin.")
        }

        guard let authorization = request.headers["authorization"],
              authorization.count > 7,
              authorization.prefix(7).lowercased() == "bearer ",
              MCPToken.constantTimeEquals(String(authorization.dropFirst(7)), token) else {
            return .text(401, "Missing or invalid bearer token.", headers: [("WWW-Authenticate", "Bearer realm=\"Relay\"")])
        }

        guard request.method == "POST" else {
            // No server-to-client stream (GET) and no sessions to end (DELETE).
            return .text(405, "Only POST is supported.", headers: [("Allow", "POST")])
        }

        if let version = request.headers["mcp-protocol-version"],
           !MCPDispatcher.supportedProtocolVersions.contains(version) {
            return .text(400, "Unsupported MCP-Protocol-Version \(version).")
        }
        if let contentType = request.headers["content-type"],
           !contentType.lowercased().contains("application/json") {
            return .text(415, "Content-Type must be application/json.")
        }

        guard let response = await dispatcher.handle(request.body) else {
            return HTTPResponse(status: 202)
        }
        return .json(response)
    }

    private func isLoopbackHost(_ value: String) -> Bool {
        let lowered = value.lowercased()
        return Self.loopbackHosts.contains { lowered == "\($0):\(port)" }
    }

    private func isLoopbackOrigin(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              components.scheme == "http" || components.scheme == "https",
              let host = components.host?.lowercased() else {
            return false
        }
        return URLOrigin.isLoopback(host: host)
    }
}
