import Foundation

/// Reads and writes OpenCollection `auth` values. The spec writes `inherit` as a plain string and
/// every other type as an object with a `type`; there's no "none" type, so an item without `auth`
/// has none (Bruno reads it that way). Both directions return what OpenCollection or Relay can't
/// keep as warnings beside the value.
nonisolated enum OpenCollectionAuth {
    private static let unsupportedNames: [String: String] = [
        "wsse": "WSSE",
        "akamai-edgegrid": "Akamai EdgeGrid",
    ]

    /// Decodes an `auth` value. An AWS credentials profile and OAuth 2 parameters Bruno sends in
    /// a place Relay doesn't (headers, or the refresh request) aren't imported.
    static func decode(_ auth: DocumentValue?) -> (ImportedAuth, [ConversionWarning]) {
        guard let auth, !auth.isNull else { return (.none, []) }
        if let text = auth.stringValue {
            switch text.lowercased() {
            case "inherit": return (.inherit, [])
            case "none", "": return (.none, [])
            default: return (.unsupported(unsupportedNames[text.lowercased()] ?? text), [])
            }
        }
        guard auth.objectValue != nil else { return (.none, []) }
        let type = auth["type"]?.stringValue?.lowercased() ?? ""

        switch type {
        case "awsv4":
            return (decodeAWS(auth), text(auth["profileName"]).isEmpty ? [] : [.droppedAWSProfiles])
        case "oauth2":
            return oauth2(auth)
        default:
            return (decode(type: type, auth: auth), [])
        }
    }

    private static func decode(type: String, auth: DocumentValue) -> ImportedAuth {
        switch type {
        case "inherit":
            return .inherit
        case "none", "":
            return .none
        case "bearer":
            return .config(.bearer(token: text(auth["token"])))
        case "basic":
            return .config(.basic(username: text(auth["username"]), password: text(auth["password"])))
        case "apikey":
            guard !text(auth["key"]).isEmpty else { return .incompleteAPIKey }
            return .config(.apiKey(APIKeyAuth(
                key: text(auth["key"]),
                value: text(auth["value"]),
                placement: text(auth["placement"]).lowercased() == "query" ? .query : .header
            )))
        case "digest":
            return .config(.digest(DigestAuth(username: text(auth["username"]), password: text(auth["password"]))))
        case "ntlm":
            return .config(.ntlm(NTLMAuth(username: text(auth["username"]), password: text(auth["password"]), domain: text(auth["domain"]))))
        case "oauth1":
            var oauth1 = OAuth1Auth()
            oauth1.consumerKey = text(auth["consumerKey"])
            oauth1.consumerSecret = text(auth["consumerSecret"])
            oauth1.token = text(auth["accessToken"])
            oauth1.tokenSecret = text(auth["accessTokenSecret"])
            oauth1.signatureMethod = OAuth1Auth.SignatureMethod(rawValue: text(auth["signatureMethod"]).uppercased()) ?? .hmacSHA1
            oauth1.privateKey = privateKeyText(auth["privateKey"])
            oauth1.callback = text(auth["callbackUrl"])
            oauth1.verifier = text(auth["verifier"])
            oauth1.realm = text(auth["realm"])
            oauth1.timestamp = text(auth["timestamp"])
            oauth1.nonce = text(auth["nonce"])
            oauth1.includesVersion = auth["version"] == nil || !text(auth["version"]).isEmpty
            oauth1.placement = OAuth1Auth.Placement(rawValue: text(auth["placement"]).lowercased()) ?? .header
            oauth1.includesBodyHash = auth["includeBodyHash"]?.boolValue == true
            return .config(.oauth1(oauth1))
        default:
            return .unsupported(unsupportedNames[type] ?? type)
        }
    }

    private static func decodeAWS(_ auth: DocumentValue) -> ImportedAuth {
        var aws = AWSSigV4Auth()
        aws.accessKeyId = text(auth["accessKeyId"])
        aws.secretAccessKey = text(auth["secretAccessKey"])
        aws.sessionToken = text(auth["sessionToken"])
        aws.region = text(auth["region"])
        aws.service = text(auth["service"])
        return .config(.awsSigV4(aws))
    }

    /// The two flows Relay runs. Field meanings follow Bruno's reader
    /// (`bruno-filestore/src/formats/yml/common/auth-oauth2.ts`): PKCE is off unless a `pkce`
    /// block is present and not disabled, and the token placement's `header` value is the prefix.
    private static func oauth2(_ auth: DocumentValue) -> (ImportedAuth, [ConversionWarning]) {
        var oauth2 = OAuth2Auth()
        switch text(auth["flow"]).lowercased() {
        case "client_credentials":
            oauth2.grantType = .clientCredentials
        case "authorization_code":
            oauth2.grantType = .authorizationCode
            if let pkce = auth["pkce"], pkce.objectValue != nil {
                oauth2.usesPKCE = pkce["disabled"]?.boolValue != true
                oauth2.pkceMethod = text(pkce["method"]).lowercased() == "plain" ? .plain : .s256
            } else {
                oauth2.usesPKCE = false
            }
        case "resource_owner_password_credentials":
            return (.unsupported("OAuth 2.0 (password grant)"), [])
        case "implicit":
            return (.unsupported("OAuth 2.0 (implicit grant)"), [])
        case let other:
            return (.unsupported(other.isEmpty ? "OAuth 2.0" : "OAuth 2.0 (\(other))"), [])
        }

        oauth2.authorizationURL = text(auth["authorizationUrl"])
        oauth2.tokenURL = text(auth["accessTokenUrl"])
        oauth2.refreshURL = text(auth["refreshTokenUrl"])
        oauth2.redirectURI = text(auth["callbackUrl"])
        oauth2.clientId = text(auth["credentials"]?["clientId"])
        oauth2.clientSecret = text(auth["credentials"]?["clientSecret"])
        oauth2.clientAuthentication = text(auth["credentials"]?["placement"]).lowercased() == "body" ? .body : .basicHeader
        oauth2.scope = text(auth["scope"])
        oauth2.state = text(auth["state"])

        let tokenConfig = auth["tokenConfig"]
        if let placement = tokenConfig?["placement"] {
            if let prefix = placement["header"] {
                oauth2.placement = .header
                oauth2.headerPrefix = text(prefix)
            } else if let name = placement["query"] {
                oauth2.placement = .query
                let name = text(name)
                if !name.isEmpty { oauth2.queryParamName = name }
            }
        }
        oauth2.sendsIDToken = text(tokenConfig?["source"]) == "id_token"
        if let fetches = auth["settings"]?["autoFetchToken"]?.boolValue { oauth2.fetchesAutomatically = fetches }
        if let refreshes = auth["settings"]?["autoRefreshToken"]?.boolValue { oauth2.refreshesAutomatically = refreshes }

        // Relay adds authorization parameters to the authorization URL and token parameters to the
        // token request's body; Bruno can also send either in headers. Bruno reads a parameter
        // without a placement as a header.
        let parameters = auth["additionalParameters"]
        var droppedParameters = false
        for row in parameters?["authorizationRequest"]?.arrayValue ?? [] {
            guard let pair = parameter(row) else { continue }
            if placement(of: row) == "query" { oauth2.authorizationParams.append(pair) } else { droppedParameters = true }
        }
        for row in parameters?["accessTokenRequest"]?.arrayValue ?? [] {
            guard let pair = parameter(row) else { continue }
            if placement(of: row) == "body" { oauth2.tokenParams.append(pair) } else { droppedParameters = true }
        }
        if !(parameters?["refreshTokenRequest"]?.arrayValue ?? []).isEmpty { droppedParameters = true }
        // Relay has fields for these two, which Bruno sends as extra parameters.
        for name in ["audience", "resource"] {
            guard let index = oauth2.tokenParams.firstIndex(where: { $0.key == name }) else { continue }
            let value = oauth2.tokenParams.remove(at: index).value
            if name == "audience" { oauth2.audience = value } else { oauth2.resource = value }
        }
        return (.config(.oauth2(oauth2)), droppedParameters ? [.droppedOAuth2ExtraParameters] : [])
    }

    private static func parameter(_ row: DocumentValue) -> KeyValuePair? {
        let name = text(row["name"])
        guard !name.isEmpty else { return nil }
        return KeyValuePair(key: name, value: text(row["value"]))
    }

    private static func placement(of row: DocumentValue) -> String {
        text(row["placement"]).lowercased().nonEmpty ?? "header"
    }

    /// OAuth 1's private key is a string or `{type: text|file, value}`. A file can't be read, so it
    /// becomes empty.
    private static func privateKeyText(_ value: DocumentValue?) -> String {
        if let text = value?.stringValue { return text }
        guard text(value?["type"]) != "file" else { return "" }
        return text(value?["value"])
    }

    private static func text(_ value: DocumentValue?) -> String {
        value?.scalarText ?? ""
    }
}

// MARK: - Export

nonisolated extension OpenCollectionAuth {
    /// What to write under an exported item's `auth`, the inverse of `decode`: nil to leave the
    /// key out, which means none. What OpenCollection can't hold comes back as warnings, one item
    /// at a time: auth it has no form for is left out, as `.droppedAuth(name:itemCount: 1)`.
    static func encode(_ policy: AuthPolicy) -> (DocumentValue?, [ConversionWarning]) {
        switch policy {
        case .inherit: (.string("inherit"), [])
        case .none, .custom(.none): (nil, [])
        case .custom(let config): (encode(config), losses(config))
        }
    }

    /// What OpenCollection can't hold of `config`.
    private static func losses(_ config: AuthConfig) -> [ConversionWarning] {
        switch config {
        case .jwt: [.droppedAuth(name: "JWT Bearer", itemCount: 1)]
        case .hawk: [.droppedAuth(name: "Hawk", itemCount: 1)]
        case .unsupported: [.droppedAuth(name: "Newer Relay", itemCount: 1)]
        case .awsSigV4(let aws) where aws.placement == .query: [.droppedSettings(["AWS Signature query placement"], .bruno)]
        case .oauth1(let oauth1) where oauth1.includesEmptyParameters: [.droppedSettings(["OAuth 1.0 empty-parameter signing"], .bruno)]
        default: []
        }
    }

    private static func encode(_ config: AuthConfig) -> DocumentValue? {
        switch config {
        case .none, .jwt, .hawk, .unsupported:
            return nil
        case .bearer(let token):
            return .fields([("type", .string("bearer")), ("token", .string(token))])
        case .basic(let username, let password):
            return .fields([("type", .string("basic")), ("username", .string(username)), ("password", .string(password))])
        case .apiKey(let auth):
            return .fields([
                ("type", .string("apikey")), ("key", .string(auth.key)), ("value", .string(auth.value)),
                ("placement", .string(auth.placement == .query ? "query" : "header")),
            ])
        case .digest(let auth):
            return .fields([("type", .string("digest")), ("username", .string(auth.username)), ("password", .string(auth.password))])
        case .ntlm(let auth):
            return .fields([
                ("type", .string("ntlm")), ("username", .string(auth.username)), ("password", .string(auth.password)),
                ("domain", .string(auth.domain)),
            ])
        case .awsSigV4(let auth):
            return .fields([
                ("type", .string("awsv4")), ("accessKeyId", .string(auth.accessKeyId)),
                ("secretAccessKey", .string(auth.secretAccessKey)), ("sessionToken", .string(auth.sessionToken)),
                ("service", .string(auth.service)), ("region", .string(auth.region)),
            ])
        case .oauth1(let auth):
            return .fields([
                ("type", .string("oauth1")),
                ("consumerKey", .string(auth.consumerKey)), ("consumerSecret", .string(auth.consumerSecret)),
                ("accessToken", .string(auth.token)), ("accessTokenSecret", .string(auth.tokenSecret)),
                ("signatureMethod", .string(auth.signatureMethod.rawValue)), ("privateKey", .string(auth.privateKey)),
                ("callbackUrl", .string(auth.callback)), ("verifier", .string(auth.verifier)), ("realm", .string(auth.realm)),
                ("timestamp", .string(auth.timestamp)), ("nonce", .string(auth.nonce)),
                ("version", .string(auth.includesVersion ? "1.0" : "")),
                ("placement", .string(auth.placement.rawValue)),
                ("includeBodyHash", .bool(auth.includesBodyHash)),
            ])
        case .oauth2(let auth):
            return oauth2(auth)
        }
    }

    private static func oauth2(_ auth: OAuth2Auth) -> DocumentValue {
        let placement: DocumentValue = auth.placement == .query
            ? .fields([("query", .string(auth.queryParamName))])
            : .fields([("header", .string(auth.headerPrefix))])
        var tokenParams = auth.tokenParams.filter { $0.enabled && !$0.key.isEmpty }
        if !auth.audience.isEmpty { tokenParams.append(KeyValuePair(key: "audience", value: auth.audience)) }
        if !auth.resource.isEmpty { tokenParams.append(KeyValuePair(key: "resource", value: auth.resource)) }
        func parameters(_ pairs: [KeyValuePair], placement: String) -> DocumentValue? {
            .list(pairs.filter { $0.enabled && !$0.key.isEmpty }.map { pair in
                .fields([("name", .string(pair.key)), ("value", .string(pair.value)), ("placement", .string(placement))])
            })
        }
        let additional = DocumentValue.fields([
            ("authorizationRequest", parameters(auth.authorizationParams, placement: "query")),
            ("accessTokenRequest", parameters(tokenParams, placement: "body")),
        ])
        let isAuthorizationCode = auth.grantType == .authorizationCode
        return .fields([
            ("type", .string("oauth2")),
            ("flow", .string(auth.grantType.rawValue)),
            ("authorizationUrl", isAuthorizationCode ? .string(auth.authorizationURL) : .text(auth.authorizationURL)),
            ("accessTokenUrl", .string(auth.tokenURL)),
            ("refreshTokenUrl", .text(auth.refreshURL)),
            ("callbackUrl", isAuthorizationCode ? .string(auth.redirectURI) : .text(auth.redirectURI)),
            ("credentials", .fields([
                ("clientId", .string(auth.clientId)),
                ("clientSecret", .string(auth.clientSecret)),
                ("placement", .string(auth.clientAuthentication == .body ? "body" : "basic_auth_header")),
            ])),
            ("scope", .text(auth.scope)),
            ("state", .text(auth.state)),
            ("pkce", isAuthorizationCode && auth.usesPKCE ? .fields([("disabled", .bool(false)), ("method", .string(auth.pkceMethod.rawValue))]) : nil),
            ("tokenConfig", .fields([
                ("placement", placement),
                ("source", auth.sendsIDToken ? .string("id_token") : nil),
            ])),
            ("settings", .fields([
                ("autoFetchToken", .bool(auth.fetchesAutomatically)),
                ("autoRefreshToken", .bool(auth.refreshesAutomatically)),
            ])),
            ("additionalParameters", additional.objectValue?.isEmpty == true ? nil : additional),
        ])
    }
}
