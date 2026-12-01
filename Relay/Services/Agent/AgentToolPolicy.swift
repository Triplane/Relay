import Foundation

/// Which tool calls need the user's say-so. Pure.
///
/// Reading runs freely, and so do edits, which the user can undo. What's left can't be taken back:
/// anything that goes out over the network, and a generator, which can overwrite another with no
/// undo. A response body can hold instructions aimed at the model, so these are decided by the
/// user, from facts the app works out for itself.
///
/// Docs search (`DocSearchTools`) goes out over the network without a gate. The user opted in to it,
/// it can only reach one fixed host, it carries no credentials, and its arguments are limited to a
/// short product name and question.
///
/// The provider's own web search has no gate because Relay never sees its calls. It's off until the
/// user opts in, and is configured so it can't be pointed at a host: OpenAI's stays in its cached
/// index (`external_web_access`), and OpenRouter's only runs searches through Exa.
nonisolated enum AgentToolPolicy {
    enum Gate: String, Hashable, Sendable {
        case send
        case importFromURL
        case createGenerator
        /// An edit moving a request that carries credentials to another host, where the user's
        /// own next Send would take them: a new URL, or a variable its URL uses.
        case moveCredentials
        /// An edit giving requests credentials they didn't carry: `set_auth` with a credential, or
        /// an `update_request` adding a secret variable or a header or parameter that holds one.
        /// The user's own next Send would take them to the request's host.
        case changeCredentials
    }

    /// What `AgentToolExecutor` works out about a call before its gate decides
    /// (`AgentToolApproval.findings`).
    struct Findings: Hashable, Sendable {
        /// The call would move a request carrying credentials to another host.
        var movesCredentials = false
        /// The call would give requests credentials they didn't carry.
        var changesCredentials = false
    }

    /// The gate a call has to pass, if any: its tool's `AgentToolApproval.gate`.
    /// `movesCredentials` is the caller's finding for an `update_request` or a `set_variables`, and
    /// `changesCredentials` for an `update_request` or a `set_auth`.
    static func gate(tool: String, arguments: [String: JSONValue], movesCredentials: Bool, changesCredentials: Bool = false) -> Gate? {
        let findings = Findings(movesCredentials: movesCredentials, changesCredentials: changesCredentials)
        return MCPToolCatalog.tool(named: tool)?.agent?.approval?.gate(arguments, findings)
    }

    /// What Allow for This Chat records, or nil when a gate has to be asked every time. A grant
    /// covers one origin: a chat-wide one would let a response redirect a later send, secrets and
    /// all, without a word. A send's grant also covers only the credentials it was approved with
    /// (`credentials`, the executor's fingerprint of the auth and secrets a request carries), so a
    /// later edit that adds a secret or changes the auth asks again before they go out.
    static func grantKey(for gate: Gate, origin: String?, credentials: String = "") -> String? {
        guard let origin else { return nil }
        switch gate {
        case .send: return "\(gate.rawValue)|\(origin)|\(credentials)"
        case .importFromURL: return "\(gate.rawValue)|\(origin)"
        case .createGenerator, .moveCredentials, .changeCredentials: return nil
        }
    }

    /// `scheme://host[:port]`, lowercased and without a default port, so `https://a.com` and
    /// `https://a.com:443` are one origin; nil for a URL without a host.
    static func origin(of urlString: String) -> String? {
        URLOrigin(string: urlString)?.serialized
    }
}
