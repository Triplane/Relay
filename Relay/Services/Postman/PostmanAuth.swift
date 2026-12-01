import Foundation

/// Reads and writes Postman `auth` blocks. Both directions return what Postman or Relay can't keep
/// as warnings beside the value.
nonisolated enum PostmanAuth {
    private static let unsupportedNames: [String: String] = [
        "edgegrid": "Akamai EdgeGrid",
        "akamai": "Akamai EdgeGrid",
        "asap": "ASAP"
    ]

    /// Decodes an `auth` block. Reads both the v2.1 form (`"bearer": [{"key": "token", "value": …}]`)
    /// and the v2.0 form (`"bearer": {"token": …}`). An OAuth 2 token Postman fetched and saved in
    /// the block isn't imported.
    static func decode(_ auth: DocumentValue?) -> (ImportedAuth, [ConversionWarning]) {
        guard let auth, auth.objectValue != nil else { return (.inherit, []) }
        let type = auth["type"]?.stringValue?.lowercased() ?? "inherit"
        let fields = Fields(auth: auth, type: type)
        let warnings: [ConversionWarning] = type == "oauth2" && !fields["accessToken"].isEmpty ? [.droppedOAuth2Tokens] : []
        return (decode(type: type, fields: fields), warnings)
    }

    private static func decode(type: String, fields: Fields) -> ImportedAuth {
        switch type {
        case "inherit":
            return .inherit
        case "noauth":
            return .none
        case "bearer":
            return .config(.bearer(token: fields["token"]))
        case "basic":
            return .config(.basic(username: fields["username"], password: fields["password"]))
        case "apikey":
            guard !fields["key"].isEmpty else { return .incompleteAPIKey }
            return .config(.apiKey(APIKeyAuth(
                key: fields["key"],
                value: fields["value"],
                placement: fields["in"].lowercased() == "query" ? .query : .header
            )))
        case "digest":
            return .config(.digest(DigestAuth(username: fields["username"], password: fields["password"])))
        case "ntlm":
            return .config(.ntlm(NTLMAuth(username: fields["username"], password: fields["password"], domain: fields["domain"])))
        case "awsv4":
            var aws = AWSSigV4Auth()
            aws.accessKeyId = fields["accessKey"]
            aws.secretAccessKey = fields["secretKey"]
            aws.sessionToken = fields["sessionToken"]
            aws.region = fields["region"]
            aws.service = fields["service"]
            aws.placement = fields.bool("addAuthDataToQuery") ? .query : .header
            return .config(.awsSigV4(aws))
        case "hawk":
            var hawk = HawkAuth()
            hawk.id = fields["authId"]
            hawk.key = fields["authKey"]
            hawk.algorithm = fields["algorithm"].lowercased() == "sha1" ? .sha1 : .sha256
            hawk.ext = fields["extraData"]
            hawk.app = fields["app"]
            hawk.dlg = fields["delegation"]
            hawk.timestamp = fields["timestamp"]
            hawk.nonce = fields["nonce"]
            hawk.includesPayloadHash = fields.bool("includePayloadHash")
            return .config(.hawk(hawk))
        case "oauth1":
            var oauth1 = OAuth1Auth()
            oauth1.consumerKey = fields["consumerKey"]
            oauth1.consumerSecret = fields["consumerSecret"]
            oauth1.token = fields["token"]
            oauth1.tokenSecret = fields["tokenSecret"]
            oauth1.signatureMethod = OAuth1Auth.SignatureMethod(rawValue: fields["signatureMethod"].uppercased()) ?? .hmacSHA1
            oauth1.privateKey = fields["privateKey"]
            oauth1.callback = fields["callback"]
            oauth1.verifier = fields["verifier"]
            oauth1.realm = fields["realm"]
            oauth1.timestamp = fields["timestamp"]
            oauth1.nonce = fields["nonce"]
            oauth1.includesVersion = fields["version"] != "" || !fields.has("version")
            // Postman's other option adds the data to the body for form requests and the URL
            // otherwise; Relay's body placement falls back to the header instead.
            oauth1.placement = fields.has("addParamsToHeader") && !fields.bool("addParamsToHeader") ? .query : .header
            oauth1.includesBodyHash = fields.bool("includeBodyHash")
            oauth1.includesEmptyParameters = fields.bool("addEmptyParamsToSign")
            return .config(.oauth1(oauth1))
        case "jwt":
            var jwt = JWTAuth()
            jwt.algorithm = JWTAuth.Algorithm(rawValue: fields["algorithm"].uppercased()) ?? .hs256
            jwt.secret = fields["secret"]
            jwt.secretIsBase64 = fields.bool("isSecretBase64Encoded")
            jwt.privateKey = fields["privateKey"]
            jwt.payload = fields["payload"].isEmpty ? "{}" : fields["payload"]
            jwt.extraHeader = fields["header"].isEmpty ? "{}" : fields["header"]
            jwt.placement = fields["addTokenTo"].lowercased().hasPrefix("query") ? .query : .header
            if fields.has("headerPrefix") { jwt.headerPrefix = fields["headerPrefix"] }
            if !fields["queryParamKey"].isEmpty { jwt.queryParamName = fields["queryParamKey"] }
            return .config(.jwt(jwt))
        case "oauth2":
            return oauth2(fields)
        default:
            return .unsupported(unsupportedNames[type] ?? type)
        }
    }

    private static func oauth2(_ fields: Fields) -> ImportedAuth {
        var oauth2 = OAuth2Auth()
        switch fields["grant_type"].lowercased() {
        case "client_credentials":
            oauth2.grantType = .clientCredentials
        case "authorization_code", "":
            oauth2.grantType = .authorizationCode
            oauth2.usesPKCE = false
        case "authorization_code_with_pkce":
            oauth2.grantType = .authorizationCode
            oauth2.usesPKCE = true
            oauth2.pkceMethod = fields["challengeAlgorithm"].lowercased() == "plain" ? .plain : .s256
        case "password_credentials":
            return .unsupported("OAuth 2.0 (password grant)")
        case "implicit":
            return .unsupported("OAuth 2.0 (implicit grant)")
        case let other:
            return .unsupported("OAuth 2.0 (\(other))")
        }
        oauth2.authorizationURL = fields["authUrl"]
        oauth2.tokenURL = fields["accessTokenUrl"]
        oauth2.refreshURL = fields["refreshTokenUrl"]
        oauth2.redirectURI = fields["redirect_uri"]
        oauth2.clientId = fields["clientId"]
        oauth2.clientSecret = fields["clientSecret"]
        oauth2.scope = fields["scope"]
        oauth2.state = fields["state"]
        oauth2.clientAuthentication = fields["client_authentication"].lowercased() == "body" ? .body : .basicHeader
        oauth2.placement = fields["addTokenTo"].lowercased().hasPrefix("query") ? .query : .header
        if fields.has("headerPrefix") { oauth2.headerPrefix = fields["headerPrefix"] }
        oauth2.authorizationParams = fields.pairs("authRequestParams")
        oauth2.tokenParams = fields.pairs("tokenRequestParams")
        // Postman keeps audience and resource as extra parameters; Relay has fields for them.
        for name in ["audience", "resource"] {
            guard let index = oauth2.tokenParams.firstIndex(where: { $0.key == name }) else { continue }
            let value = oauth2.tokenParams.remove(at: index).value
            if name == "audience" { oauth2.audience = value } else { oauth2.resource = value }
        }
        return .config(.oauth2(oauth2))
    }

    /// An auth block's parameters, in either schema's form.
    private struct Fields {
        let auth: DocumentValue
        let type: String

        private func raw(_ key: String) -> DocumentValue? {
            switch auth[type] {
            case .array(let rows): rows.first { $0["key"]?.stringValue == key }?["value"]
            case .object(let object): object[key]
            default: nil
            }
        }

        func has(_ key: String) -> Bool { raw(key) != nil }

        subscript(key: String) -> String {
            raw(key)?.scalarText ?? ""
        }

        func bool(_ key: String) -> Bool {
            if case .bool(let value) = raw(key) { return value }
            return self[key].lowercased() == "true"
        }

        /// Rows like `[{"key", "value", "enabled"}]`, as OAuth 2's extra parameters are stored.
        func pairs(_ key: String) -> [KeyValuePair] {
            guard case .array(let rows) = raw(key) else { return [] }
            return rows.compactMap { row in
                guard let name = row["key"]?.scalarText, !name.isEmpty else { return nil }
                var enabled = true
                if case .bool(let value) = row["enabled"] { enabled = value }
                return KeyValuePair(key: name, value: row["value"]?.scalarText ?? "", enabled: enabled)
            }
        }
    }
}

// MARK: - Export

nonisolated extension PostmanAuth {
    /// A policy as a v2.1 `auth` block, the inverse of `decode`: nil to inherit, `noauth` for none.
    /// What Postman can't hold comes back as warnings.
    static func encode(_ policy: AuthPolicy) -> (DocumentValue?, [ConversionWarning]) {
        switch policy {
        case .inherit:
            return (nil, [])
        case .none, .custom(.none):
            return (.fields([("type", .string("noauth"))]), [])
        case .custom(let config):
            return encode(config)
        }
    }

    private static func encode(_ config: AuthConfig) -> (DocumentValue, [ConversionWarning]) {
        let (type, rows): (String, [Row]) = switch config {
        case .none:
            ("noauth", [])
        case .bearer(let token):
            ("bearer", [.text("token", token)])
        case .basic(let username, let password):
            ("basic", [.text("username", username), .text("password", password)])
        case .apiKey(let auth):
            ("apikey", [.text("key", auth.key), .text("value", auth.value), .text("in", auth.placement == .query ? "query" : "header")])
        case .digest(let auth):
            ("digest", [.text("username", auth.username), .text("password", auth.password)])
        case .ntlm(let auth):
            ("ntlm", [.text("username", auth.username), .text("password", auth.password), .text("domain", auth.domain)])
        case .awsSigV4(let auth):
            ("awsv4", awsRows(auth))
        case .hawk(let auth):
            ("hawk", [
                .text("authId", auth.id), .text("authKey", auth.key), .text("algorithm", auth.algorithm.rawValue),
                .text("extraData", auth.ext), .text("app", auth.app), .text("delegation", auth.dlg),
                .text("timestamp", auth.timestamp), .text("nonce", auth.nonce), .bool("includePayloadHash", auth.includesPayloadHash),
            ])
        case .oauth1(let auth):
            ("oauth1", [
                .text("consumerKey", auth.consumerKey), .text("consumerSecret", auth.consumerSecret),
                .text("token", auth.token), .text("tokenSecret", auth.tokenSecret),
                .text("signatureMethod", auth.signatureMethod.rawValue), .text("privateKey", auth.privateKey),
                .text("callback", auth.callback), .text("verifier", auth.verifier), .text("realm", auth.realm),
                .text("timestamp", auth.timestamp), .text("nonce", auth.nonce),
                .text("version", auth.includesVersion ? "1.0" : ""),
                // Postman's alternative to the header is the body for form requests and the URL
                // otherwise, which is where Relay's query and body placements put them.
                .bool("addParamsToHeader", auth.placement == .header),
                .bool("includeBodyHash", auth.includesBodyHash), .bool("addEmptyParamsToSign", auth.includesEmptyParameters),
            ])
        case .jwt(let auth):
            ("jwt", jwtRows(auth))
        case .oauth2(let auth):
            ("oauth2", oauth2Rows(auth))
        case .unsupported:
            ("noauth", [])
        }
        let block: DocumentValue = rows.isEmpty
            ? .fields([("type", .string(type))])
            : .fields([("type", .string(type)), (type, .array(rows.map(\.value)))])
        return (block, losses(config))
    }

    /// What Postman can't hold of `config`.
    private static func losses(_ config: AuthConfig) -> [ConversionWarning] {
        var warnings: [ConversionWarning] = []
        switch config {
        case .awsSigV4(let auth):
            if auth.placement == .query, auth.expiresIn != AWSSigV4Auth().expiresIn {
                warnings.append(.droppedAWSExpiry)
            }
        case .jwt(let auth):
            if auth.addsIssuedAt || !auth.expiresIn.trimmingCharacters(in: .whitespaces).isEmpty {
                warnings.append(.droppedJWTTimeClaims)
            }
        case .oauth2(let auth):
            let defaults = OAuth2Auth()
            if auth.placement == .query, auth.queryParamName != defaults.queryParamName {
                warnings.append(.droppedOAuth2TokenParameterNames)
            }
            if auth.sendsIDToken {
                warnings.append(.oauth2IDTokenSentAsAccessToken)
            }
            if auth.refreshesAutomatically != defaults.refreshesAutomatically || auth.fetchesAutomatically != defaults.fetchesAutomatically {
                warnings.append(.droppedOAuth2AutoFetch)
            }
        case .unsupported:
            warnings.append(.droppedNewerAuth)
        default:
            break
        }
        return warnings
    }

    private static func awsRows(_ auth: AWSSigV4Auth) -> [Row] {
        [
            .text("accessKey", auth.accessKeyId), .text("secretKey", auth.secretAccessKey), .text("sessionToken", auth.sessionToken),
            .text("region", auth.region), .text("service", auth.service), .bool("addAuthDataToQuery", auth.placement == .query),
        ]
    }

    private static func jwtRows(_ auth: JWTAuth) -> [Row] {
        [
            .text("algorithm", auth.algorithm.rawValue), .text("secret", auth.secret),
            .bool("isSecretBase64Encoded", auth.secretIsBase64), .text("privateKey", auth.privateKey),
            .text("payload", auth.payload), .text("header", auth.extraHeader),
            .text("addTokenTo", auth.placement == .query ? "queryParam" : "header"),
            .text("headerPrefix", auth.headerPrefix), .text("queryParamKey", auth.queryParamName),
        ]
    }

    private static func oauth2Rows(_ auth: OAuth2Auth) -> [Row] {
        var rows: [Row] = []
        switch auth.grantType {
        case .clientCredentials:
            rows.append(.text("grant_type", "client_credentials"))
        case .authorizationCode where auth.usesPKCE:
            rows.append(.text("grant_type", "authorization_code_with_pkce"))
            rows.append(.text("challengeAlgorithm", auth.pkceMethod.rawValue))
        case .authorizationCode:
            rows.append(.text("grant_type", "authorization_code"))
        }
        rows += [
            .text("authUrl", auth.authorizationURL), .text("accessTokenUrl", auth.tokenURL),
            .text("refreshTokenUrl", auth.refreshURL), .text("redirect_uri", auth.redirectURI),
            .text("clientId", auth.clientId), .text("clientSecret", auth.clientSecret),
            .text("scope", auth.scope), .text("state", auth.state),
            .text("client_authentication", auth.clientAuthentication == .body ? "body" : "header"),
            .text("addTokenTo", auth.placement == .query ? "queryParams" : "header"),
            .text("headerPrefix", auth.headerPrefix),
        ]
        // Postman keeps audience and resource as extra token parameters.
        var tokenParams = auth.tokenParams
        if !auth.audience.isEmpty { tokenParams.append(KeyValuePair(key: "audience", value: auth.audience)) }
        if !auth.resource.isEmpty { tokenParams.append(KeyValuePair(key: "resource", value: auth.resource)) }
        if !auth.authorizationParams.isEmpty { rows.append(.pairs("authRequestParams", auth.authorizationParams)) }
        if !tokenParams.isEmpty { rows.append(.pairs("tokenRequestParams", tokenParams)) }
        return rows
    }

    /// One `{key, value, type}` row of a v2.1 auth block.
    private struct Row {
        var value: DocumentValue

        static func text(_ key: String, _ value: String) -> Row {
            Row(value: .fields([("key", .string(key)), ("value", .string(value)), ("type", .string("string"))]))
        }

        static func bool(_ key: String, _ value: Bool) -> Row {
            Row(value: .fields([("key", .string(key)), ("value", .bool(value)), ("type", .string("boolean"))]))
        }

        static func pairs(_ key: String, _ pairs: [KeyValuePair]) -> Row {
            let rows = pairs.filter { !$0.key.isEmpty }.map { pair in
                DocumentValue.fields([("key", .string(pair.key)), ("value", .string(pair.value)), ("enabled", .bool(pair.enabled))])
            }
            return Row(value: .fields([("key", .string(key)), ("value", .array(rows)), ("type", .string("any"))]))
        }
    }
}
