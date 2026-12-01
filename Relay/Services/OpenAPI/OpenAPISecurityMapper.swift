import Foundation

/// What a security requirement turns into on a Relay request. Credentials are always variable
/// placeholders such as `{{bearerToken}}`; their names are listed in `variables`.
nonisolated struct OpenAPIMappedSecurity: Sendable {
    var auth: AuthConfig?
    var headers: [KeyValuePair] = []
    var queryParams: [KeyValuePair] = []
    /// Cookie `name=value` pairs, merged into the request's single Cookie header.
    var cookies: [(name: String, value: String)] = []
    var variables: [String] = []
}

/// Maps OpenAPI security schemes onto Relay's auth: bearer, basic, digest, API keys, and OAuth 2
/// for the authorization code and client credentials flows. An API key that can't be the request's
/// auth (another scheme already is, or it's a cookie) becomes a header, query parameter or cookie.
nonisolated struct OpenAPISecurityMapper {
    private let document: OpenAPIDocument
    private let schemes: [String: DocumentValue]
    private let variableNames: [String: [String]]

    init(document: OpenAPIDocument) {
        self.document = document

        var schemes: [String: DocumentValue] = [:]
        var variableNames: [String: [String]] = [:]
        var usedNames: Set<String> = []
        let declared = document.resolve(document.root["components"]?["securitySchemes"])?.objectValue?.entries ?? []

        for entry in declared {
            guard let scheme = document.resolve(entry.value) else { continue }
            schemes[entry.key] = scheme
            let baseNames = Self.baseVariableNames(for: scheme)
            let names = baseNames.map { base in
                usedNames.contains(base) ? "\(base)_\(Self.sanitizedVariableName(entry.key))" : base
            }
            usedNames.formUnion(names)
            variableNames[entry.key] = names
        }

        self.schemes = schemes
        self.variableNames = variableNames
    }

    /// Maps a `security` array. Returns nil when `requirements` is nil (nothing declared at this
    /// level); an empty array means the operation needs no authentication.
    func map(_ requirements: DocumentValue?) -> OpenAPIMappedSecurity? {
        guard let requirements else { return nil }
        let alternatives = requirements.arrayValue?.compactMap(\.objectValue) ?? []
        let nonEmpty = alternatives.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return OpenAPIMappedSecurity() }

        guard let chosen = nonEmpty.first(where: { $0.keys.allSatisfy(isSupported) }) else {
            let names = nonEmpty.flatMap(\.keys).filter { !isSupported($0) }
            document.warn(.unsupportedSecuritySchemes(Set(names).sorted()))
            return OpenAPIMappedSecurity()
        }
        if nonEmpty.count > 1 {
            document.warn(.alternativeSecuritySchemes)
        }

        // Schemes that only work as the request's auth go first, so an API key that's ANDed with
        // one doesn't take the auth slot.
        var mapped = OpenAPIMappedSecurity()
        let names = chosen.keys.filter { !isAPIKey($0) } + chosen.keys.filter(isAPIKey)
        for name in names {
            let scopes = chosen[name]?.arrayValue?.compactMap(\.stringValue) ?? []
            apply(name, scopes: scopes, to: &mapped)
        }
        return mapped
    }

    private func isAPIKey(_ name: String) -> Bool {
        schemes[name]?["type"]?.stringValue == "apiKey"
    }

    private func isSupported(_ name: String) -> Bool {
        guard let scheme = schemes[name] else { return false }
        switch scheme["type"]?.stringValue {
        case "http":
            let kind = scheme["scheme"]?.stringValue?.lowercased()
            return kind == "bearer" || kind == "basic" || kind == "digest"
        case "apiKey":
            let location = scheme["in"]?.stringValue
            return scheme["name"]?.stringValue?.isEmpty == false
                && (location == "header" || location == "query" || location == "cookie")
        case "oauth2", "openIdConnect":
            return true
        default:
            return false
        }
    }

    private func apply(_ name: String, scopes: [String], to mapped: inout OpenAPIMappedSecurity) {
        guard let scheme = schemes[name], let variables = variableNames[name] else { return }

        func setAuth(_ auth: AuthConfig) {
            if mapped.auth == nil {
                mapped.auth = auth
                mapped.variables += variables
            } else {
                document.warn(.conflictingAuthorizationSchemes)
            }
        }

        switch scheme["type"]?.stringValue {
        case "http":
            switch scheme["scheme"]?.stringValue?.lowercased() {
            case "basic":
                setAuth(.basic(username: "{{\(variables[0])}}", password: "{{\(variables[1])}}"))
            case "digest":
                setAuth(.digest(DigestAuth(username: "{{\(variables[0])}}", password: "{{\(variables[1])}}")))
            default:
                setAuth(.bearer(token: "{{\(variables[0])}}"))
            }
        case "apiKey":
            guard let parameterName = scheme["name"]?.stringValue else { return }
            let value = "{{\(variables[0])}}"
            let description = scheme["description"]?.stringValue ?? ""
            let location = scheme["in"]?.stringValue
            if mapped.auth == nil, location == "header" || location == "query" {
                mapped.auth = .apiKey(APIKeyAuth(key: parameterName, value: value, placement: location == "query" ? .query : .header))
                mapped.variables += variables
                return
            }
            switch location {
            case "header":
                mapped.headers.append(KeyValuePair(key: parameterName, value: value, description: description))
            case "query":
                mapped.queryParams.append(KeyValuePair(key: parameterName, value: value, description: description))
            default:
                mapped.cookies.append((parameterName, value))
            }
            mapped.variables += variables
        case "oauth2":
            if let oauth2 = oauth2(scheme, scopes: scopes, variables: variables) {
                setAuth(.oauth2(oauth2))
            } else {
                document.warn(.implicitOrPasswordFlowAsBearer(variable: variables[0]))
                setAuth(.bearer(token: "{{\(variables[0])}}"))
            }
        default:
            // OpenID Connect: the endpoints are in a discovery document an import can't fetch.
            var oauth2 = OAuth2Auth()
            oauth2.clientId = "{{\(variables[0])}}"
            oauth2.clientSecret = "{{\(variables[1])}}"
            oauth2.scope = (["openid"] + scopes.filter { $0 != "openid" }).joined(separator: " ")
            let discovery = scheme["openIdConnectUrl"]?.stringValue ?? "the provider's discovery document"
            document.warn(.openIDConnectWithoutEndpoints(discovery: discovery))
            setAuth(.oauth2(oauth2))
        }
    }

    /// An authorization code (with PKCE) or client credentials config from an OAuth 2 scheme's
    /// flows, preferring authorization code; nil when it only has implicit or password flows.
    private func oauth2(_ scheme: DocumentValue, scopes: [String], variables: [String]) -> OAuth2Auth? {
        // The variable names were chosen without resolving references; without client names
        // there's nothing to put the credentials in.
        guard variables.count >= 2 else { return nil }
        let flows = document.resolve(scheme["flows"])
        var oauth2 = OAuth2Auth()
        if let flow = document.resolve(flows?["authorizationCode"]) {
            oauth2.grantType = .authorizationCode
            oauth2.authorizationURL = flow["authorizationUrl"]?.stringValue ?? ""
            oauth2.tokenURL = flow["tokenUrl"]?.stringValue ?? ""
            oauth2.refreshURL = flow["refreshUrl"]?.stringValue ?? ""
        } else if let flow = document.resolve(flows?["clientCredentials"]) {
            oauth2.grantType = .clientCredentials
            oauth2.tokenURL = flow["tokenUrl"]?.stringValue ?? ""
            oauth2.refreshURL = flow["refreshUrl"]?.stringValue ?? ""
        } else {
            return nil
        }
        oauth2.clientId = "{{\(variables[0])}}"
        oauth2.clientSecret = "{{\(variables[1])}}"
        oauth2.scope = scopes.joined(separator: " ")
        return oauth2
    }

    private static func baseVariableNames(for scheme: DocumentValue) -> [String] {
        switch scheme["type"]?.stringValue {
        case "http":
            ["basic", "digest"].contains(scheme["scheme"]?.stringValue?.lowercased() ?? "") ? ["username", "password"] : ["bearerToken"]
        case "apiKey":
            ["apiKey"]
        case "oauth2":
            scheme["flows"]?["authorizationCode"] != nil || scheme["flows"]?["clientCredentials"] != nil
                ? ["clientId", "clientSecret"]
                : ["accessToken"]
        default:
            ["clientId", "clientSecret"]
        }
    }

    static func sanitizedVariableName(_ name: String) -> String {
        ImportPlan.sanitizedVariableName(name)
    }
}
