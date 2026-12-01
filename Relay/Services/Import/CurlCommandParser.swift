import Foundation

/// One imported cURL command: a single draft, not a collection, so it isn't an `ImportResult`.
nonisolated struct CurlImportResult: Hashable, Sendable {
    let request: HTTPRequestModel
    let warnings: [ImportWarning]
}

/// Converts one cURL command into Relay's request model without invoking a
/// shell, reading referenced files, accessing the network, or expanding shell
/// variables.
nonisolated enum CurlCommandParser {
    static func parse(_ command: String, workspaceId: UUID) throws -> CurlImportResult {
        // A backtick is refused by the tokenizer where it's command substitution, and kept inside
        // single quotes, where a shell keeps it too.
        let tokenized = try tokenize(command)
        var tokens = tokenized.tokens
        guard !tokens.isEmpty else {
            throw ImportError.invalid("Enter a cURL command to import.")
        }

        if tokens.first == "$" {
            tokens.removeFirst()
        }
        guard let executable = tokens.first,
              ["curl", "curl.exe"].contains(URL(fileURLWithPath: executable).lastPathComponent.lowercased()) else {
            throw ImportError.invalid("The command must start with curl.")
        }
        tokens.removeFirst()
        tokens = expandGroupedShortFlags(tokens)

        var state = CurlParseState()
        if tokenized.usesShellVariables {
            state.warn(.shellVariables)
        }

        // Each option's work is its `CurlOption` handler; this loop only finds options and their
        // values.
        var index = 0
        var parsesOptions = true
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if parsesOptions && token == "--" {
                parsesOptions = false
                continue
            }
            guard parsesOptions && token.hasPrefix("-") && token != "-" else {
                try state.setURL(token)
                continue
            }

            let (name, attachedValue) = splitOption(token)
            guard let option = CurlOption.named(name) else {
                throw ImportError.invalid("Unsupported cURL option: \(name).")
            }
            switch option.handler {
            case .refused:
                throw ImportError.invalid("\(name) changes routing, credentials, or payload behavior that Relay cannot import safely.")
            case .flag(let handle):
                try handle(&state, name)
            case .value(let handle):
                let value: String
                if let attachedValue {
                    value = attachedValue
                } else {
                    guard index < tokens.count else {
                        throw ImportError.invalid("\(name) requires a value.")
                    }
                    value = tokens[index]
                    index += 1
                }
                try handle(&state, name, value)
            }
        }

        return try request(from: state, workspaceId: workspaceId)
    }

    /// The draft `state` describes, once every word of the command has been read.
    private static func request(from parsed: CurlParseState, workspaceId: UUID) throws -> CurlImportResult {
        var state = parsed
        guard var requestURL = state.url, !requestURL.isEmpty else {
            throw ImportError.invalid("The cURL command does not contain a URL.")
        }
        let extracted = RequestEncoding.extractQuery(from: requestURL)
        requestURL = extracted.url
        state.queryParams.insert(contentsOf: extracted.params, at: 0)

        for part in state.dataParts where !part.allowsAtPrefix && part.value.hasPrefix("@") {
            throw ImportError.invalid("File and stdin request bodies are not supported. Paste the body inline.")
        }
        guard state.dataParts.isEmpty || state.multipartParts.isEmpty else {
            throw ImportError.invalid("Relay cannot import a command that mixes --data and --form bodies.")
        }

        if state.usesGetData {
            for part in state.dataParts {
                state.queryParams.append(contentsOf: parseDataPart(part))
            }
            state.dataParts.removeAll()
        }

        let hasBody = !state.dataParts.isEmpty || !state.multipartParts.isEmpty
        let inferredMethod: HTTPMethod
        if let method = state.method {
            inferredMethod = method
        } else if state.requestsHead {
            inferredMethod = .head
        } else if state.usesGetData {
            inferredMethod = .get
        } else if hasBody {
            inferredMethod = .post
        } else {
            inferredMethod = .get
        }

        if hasBody && !inferredMethod.allowsRequestBody {
            throw ImportError.invalid("Relay cannot represent a \(inferredMethod.rawValue) request with a body. Use --get to move data into the query string.")
        }

        if state.hasJSONOption {
            addHeaderIfMissing("Content-Type", value: "application/json", to: &state.headers)
            addHeaderIfMissing("Accept", value: "application/json", to: &state.headers)
        }

        if let credentials = state.credentials, state.auth == .none {
            switch state.credentialScheme {
            case .digest:
                state.auth = .custom(.digest(DigestAuth(username: credentials.username, password: credentials.password)))
            case .ntlm:
                // `DOMAIN\user` keeps its domain apart, as Relay's NTLM auth does.
                let parts = credentials.username.split(separator: "\\", maxSplits: 1).map(String.init)
                state.auth = .custom(.ntlm(parts.count == 2
                    ? NTLMAuth(username: parts[1], password: credentials.password, domain: parts[0])
                    : NTLMAuth(username: credentials.username, password: credentials.password)))
            case .awsSigV4(let provider):
                state.auth = .custom(.awsSigV4(awsSigV4(provider: provider, credentials: credentials, url: requestURL, headers: &state.headers)))
            case .negotiate:
                break
            case .basic:
                state.auth = .basic(username: credentials.username, password: credentials.password)
            }
        }

        // curl 7.86 and later speak WebSocket to a ws:// or wss:// URL: that's a WebSocket request,
        // which has no method or body of its own.
        if RequestEncoding.isWebSocketScheme(URLComponents(string: requestURL)?.scheme) {
            if let method = state.method, method != .get {
                state.warn(.droppedWebSocketMethod(method.rawValue))
            }
            if hasBody {
                state.warn(.droppedWebSocketBody)
            }
            let request = HTTPRequestModel(
                url: requestURL,
                headers: state.headers,
                queryParams: state.queryParams,
                auth: state.auth,
                settings: state.settings,
                connection: .webSocket(.starter()),
                workspaceId: workspaceId
            )
            return CurlImportResult(request: request, warnings: state.warnings.warnings)
        }

        let body = makeBody(
            dataParts: state.dataParts,
            multipartParts: state.multipartParts,
            headers: state.headers,
            forcesJSON: state.hasJSONOption
        )
        let request = HTTPRequestModel(
            method: inferredMethod,
            url: requestURL,
            headers: state.headers,
            queryParams: state.queryParams,
            body: body,
            auth: state.auth,
            settings: state.settings,
            workspaceId: workspaceId
        )
        return CurlImportResult(request: request, warnings: state.warnings.warnings)
    }

    /// AWS SigV4 from `--aws-sigv4 "aws:amz[:REGION[:SERVICE]]"` and `-u KEY:SECRET`. A missing
    /// region or service is read from an `amazonaws.com` host (`service.region.amazonaws.com`),
    /// and an `x-amz-security-token` header becomes the session token.
    private static func awsSigV4(
        provider: String,
        credentials: (username: String, password: String),
        url: String,
        headers: inout [KeyValuePair]
    ) -> AWSSigV4Auth {
        var auth = AWSSigV4Auth()
        auth.accessKeyId = credentials.username
        auth.secretAccessKey = credentials.password
        let parts = provider.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 2 { auth.region = parts[2] }
        if parts.count > 3 { auth.service = parts[3] }
        if auth.region.isEmpty || auth.service.isEmpty,
           let host = URLComponents(string: url)?.host?.lowercased(), host.hasSuffix(".amazonaws.com") {
            let labels = host.dropLast(".amazonaws.com".count).split(separator: ".").map(String.init)
            if auth.service.isEmpty, let service = labels.first { auth.service = service }
            if auth.region.isEmpty, labels.count >= 2 { auth.region = labels[labels.count - 1] }
        }
        if let index = headers.firstIndex(where: { $0.key.caseInsensitiveCompare("x-amz-security-token") == .orderedSame }) {
            auth.sessionToken = headers.remove(at: index).value
        }
        return auth
    }

    private static func splitOption(_ token: String) -> (String, String?) {
        if token.hasPrefix("--"), let equals = token.firstIndex(of: "=") {
            return (String(token[..<equals]), String(token[token.index(after: equals)...]))
        }
        // A short option that takes a value may have it in the same word (`-XPOST`).
        if !token.hasPrefix("--"), token.count > 2,
           CurlOption.shortOptionsTakingValues.contains(String(token.prefix(2))) {
            return (String(token.prefix(2)), String(token.dropFirst(2)))
        }
        return (token, nil)
    }

    private static func expandGroupedShortFlags(_ tokens: [String]) -> [String] {
        let groupableFlags = Set("LsSvifkIGO")
        return tokens.flatMap { token in
            guard token.hasPrefix("-"), !token.hasPrefix("--"), token.count > 2 else {
                return [token]
            }
            let flags = token.dropFirst()
            guard flags.allSatisfy({ groupableFlags.contains($0) }) else {
                return [token]
            }
            return flags.map { "-\($0)" }
        }
    }

    static func parseHeader(_ value: String) throws -> KeyValuePair {
        if let colon = value.firstIndex(of: ":") {
            let name = value[..<colon].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw ImportError.invalid("A header name cannot be empty.") }
            let headerValue = value[value.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return KeyValuePair(key: name, value: headerValue)
        }
        if value.hasSuffix(";") {
            let name = String(value.dropLast()).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw ImportError.invalid("A header name cannot be empty.") }
            return KeyValuePair(key: name, value: "")
        }
        throw ImportError.invalid("Headers must use the form 'Name: value'.")
    }

    static func parseMultipart(_ value: String, allowsLiteralAt: Bool) throws -> MultipartPart {
        guard let equals = value.firstIndex(of: "=") else {
            throw ImportError.invalid("Multipart fields must use the form name=value.")
        }
        let name = String(value[..<equals])
        var fieldValue = String(value[value.index(after: equals)...])
        guard !name.isEmpty else { throw ImportError.invalid("A multipart field name cannot be empty.") }
        if !allowsLiteralAt && (fieldValue.hasPrefix("@") || fieldValue.hasPrefix("<")) {
            throw ImportError.invalid("File-backed multipart fields are not supported. Add the file in Relay after importing.")
        }
        var contentType: String?
        if !allowsLiteralAt, let typeRange = fieldValue.range(of: ";type=", options: [.caseInsensitive, .backwards]) {
            contentType = String(fieldValue[typeRange.upperBound...])
            fieldValue = String(fieldValue[..<typeRange.lowerBound])
        }
        return MultipartPart(name: name, value: fieldValue, contentType: contentType)
    }

    static func parseQueryArgument(_ value: String) -> KeyValuePair {
        let isAlreadyEncoded = value.hasPrefix("+")
        let normalized = isAlreadyEncoded ? String(value.dropFirst()) : value
        if let equals = normalized.firstIndex(of: "=") {
            return KeyValuePair(
                key: RequestEncoding.decodeQueryComponent(String(normalized[..<equals]), plusAsSpace: isAlreadyEncoded),
                value: RequestEncoding.decodeQueryComponent(String(normalized[normalized.index(after: equals)...]), plusAsSpace: isAlreadyEncoded)
            )
        }
        return KeyValuePair(key: RequestEncoding.decodeQueryComponent(normalized, plusAsSpace: isAlreadyEncoded), value: "")
    }

    private static func parseDataPart(
        _ part: CurlParseState.DataPart
    ) -> [KeyValuePair] {
        guard part.isURLEncoded else { return RequestEncoding.decodeFormPairs(part.value) }
        return part.value.split(separator: "&", omittingEmptySubsequences: false).map { component in
            let text = String(component)
            if let equals = text.firstIndex(of: "=") {
                return KeyValuePair(
                    key: String(text[..<equals]),
                    value: String(text[text.index(after: equals)...])
                )
            }
            return KeyValuePair(key: text, value: "")
        }
    }

    private static func makeBody(
        dataParts: [CurlParseState.DataPart],
        multipartParts: [MultipartPart],
        headers: [KeyValuePair],
        forcesJSON: Bool
    ) -> RequestBody {
        if !multipartParts.isEmpty { return .multipartFormData(multipartParts) }
        guard !dataParts.isEmpty else { return .none }

        let payload = dataParts.map(\.value).joined(separator: "&")
        let contentType = headers.last(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value
        if forcesJSON || contentType.map(ImportBuilderSupport.isJSONMediaType) == true {
            // A GraphQL payload ({"query": …, "variables": …}) opens in the GraphQL editor.
            if let graphQL = GraphQLBody(payload: payload) {
                return .graphQL(graphQL)
            }
            return .json(payload)
        }

        let isFormContent = contentType == nil || contentType?.lowercased().contains("application/x-www-form-urlencoded") == true
        let everyPartIsPair = dataParts.allSatisfy { $0.value.contains("=") || $0.isURLEncoded }
        if isFormContent && everyPartIsPair {
            return .formURLEncoded(dataParts.flatMap(parseDataPart))
        }
        return .raw(payload, contentType: contentType ?? "application/x-www-form-urlencoded")
    }

    private static func addHeaderIfMissing(_ name: String, value: String, to headers: inout [KeyValuePair]) {
        guard !headers.contains(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        headers.append(KeyValuePair(key: name, value: value))
    }

    /// The words of a command, as a shell would split them, and whether it uses a shell variable
    /// (a `$name` outside single quotes), which Relay leaves as written.
    struct Tokenized: Equatable {
        var tokens: [String]
        var usesShellVariables: Bool
    }

    /// Splits a command the way Bash would, without running anything: single quotes keep
    /// everything literally, double quotes keep a backslash except before `$`, `` ` ``, `"`, `\`
    /// and a newline, `$'…'` decodes Bash's ANSI-C escapes (Chrome's and Edge's Copy as cURL write
    /// bodies with line breaks, quotes or non-ASCII text this way), and a backslash before a
    /// newline joins lines outside single quotes. Command substitution (a backtick or `$(` outside
    /// single quotes) and shell operators are refused. Works on Unicode scalars, so a CRLF pair is
    /// two characters as it is to a shell.
    static func tokenize(_ command: String) throws -> Tokenized {
        enum Quote { case none, single, double, ansiC }
        let scalars = Array(command.unicodeScalars)
        var quote = Quote.none
        var tokens: [String] = []
        var current = String.UnicodeScalarView()
        var tokenStarted = false
        var usesShellVariables = false
        // Bytes from `\xHH` and `\NNN` escapes in `$'…'`, decoded as UTF-8 once the run ends.
        var pendingBytes: [UInt8] = []
        var index = 0

        func scalar(at offset: Int) -> Unicode.Scalar? {
            index + offset < scalars.count ? scalars[index + offset] : nil
        }
        func flushBytes() {
            guard !pendingBytes.isEmpty else { return }
            current.append(contentsOf: String(decoding: pendingBytes, as: UTF8.self).unicodeScalars)
            pendingBytes = []
        }
        func append(_ character: Unicode.Scalar) {
            flushBytes()
            current.append(character)
        }
        /// How many scalars a line continuation starting at the backslash takes, or 0 if there
        /// isn't one.
        func continuationLength() -> Int {
            if scalar(at: 1) == "\n" { return 2 }
            if scalar(at: 1) == "\r", scalar(at: 2) == "\n" { return 3 }
            return 0
        }
        /// Whether the `$` here starts a variable (`$name`, `${name}`, `$1`, …) rather than
        /// standing for itself, as a prompt's or a trailing one does.
        func startsVariable() -> Bool {
            guard let next = scalar(at: 1) else { return false }
            return next == "_" || next == "{" || CharacterSet.alphanumerics.contains(next)
                || "@*#?!-".unicodeScalars.contains(next)
        }
        func isSubstitution(_ character: Unicode.Scalar) -> Bool {
            character == "`" || (character == "$" && scalar(at: 1) == "(")
        }
        /// Reads up to `maximum` digits of `radix` after the escape letter.
        func digits(radix: Int, maximum: Int, from start: Int) -> (value: UInt32, count: Int)? {
            var value: UInt32 = 0
            var count = 0
            while count < maximum, start + count < scalars.count,
                  let digit = Int(String(scalars[start + count]), radix: radix) {
                value = value * UInt32(radix) + UInt32(digit)
                count += 1
            }
            return count == 0 ? nil : (value, count)
        }

        while index < scalars.count {
            let character = scalars[index]
            switch quote {
            case .single:
                if character == "'" { quote = .none } else { append(character) }
            case .ansiC:
                if character == "'" {
                    flushBytes()
                    quote = .none
                } else if character == "\\" {
                    guard let next = scalar(at: 1) else {
                        throw ImportError.invalid("The command ends with an incomplete escape.")
                    }
                    index += 2
                    switch next {
                    case "n": append("\n")
                    case "t": append("\t")
                    case "r": append("\r")
                    case "a": append("\u{07}")
                    case "b": append("\u{08}")
                    case "e", "E": append("\u{1B}")
                    case "f": append("\u{0C}")
                    case "v": append("\u{0B}")
                    case "\\", "'", "\"", "?": append(next)
                    case "x":
                        if let (value, count) = digits(radix: 16, maximum: 2, from: index) {
                            pendingBytes.append(UInt8(value))
                            index += count
                        } else {
                            append("\\")
                            append("x")
                        }
                    case "u", "U":
                        if let (value, count) = digits(radix: 16, maximum: next == "u" ? 4 : 8, from: index),
                           let decoded = Unicode.Scalar(value) {
                            append(decoded)
                            index += count
                        } else {
                            append("\\")
                            append(next)
                        }
                    case "0"..."7":
                        // `\NNN`, one to three octal digits, the first already read.
                        index -= 1
                        let (value, count) = digits(radix: 8, maximum: 3, from: index) ?? (0, 1)
                        pendingBytes.append(UInt8(truncatingIfNeeded: value))
                        index += count
                    default:
                        // Bash keeps an escape it doesn't know as written.
                        append("\\")
                        append(next)
                    }
                    continue
                } else {
                    append(character)
                }
            case .double:
                if character == "\"" {
                    quote = .none
                } else if character == "\\" {
                    let continuation = continuationLength()
                    if continuation > 0 {
                        index += continuation
                        continue
                    }
                    if let next = scalar(at: 1), "$`\"\\".unicodeScalars.contains(next) {
                        append(next)
                        index += 2
                        continue
                    }
                    append(character)
                } else if isSubstitution(character) {
                    throw ImportError.invalid("Shell command substitution is not supported.")
                } else {
                    if character == "$", startsVariable() { usesShellVariables = true }
                    append(character)
                }
            case .none:
                if character.properties.isWhitespace {
                    if tokenStarted {
                        flushBytes()
                        tokens.append(String(current))
                        current = String.UnicodeScalarView()
                        tokenStarted = false
                    }
                } else if character == "'" {
                    quote = .single
                    tokenStarted = true
                } else if character == "$", scalar(at: 1) == "'" {
                    quote = .ansiC
                    tokenStarted = true
                    index += 2
                    continue
                } else if character == "\"" {
                    quote = .double
                    tokenStarted = true
                } else if character == "\\" {
                    let continuation = continuationLength()
                    if continuation > 0 {
                        index += continuation
                        continue
                    }
                    guard let next = scalar(at: 1) else {
                        throw ImportError.invalid("The command ends with an incomplete escape.")
                    }
                    append(next)
                    tokenStarted = true
                    index += 2
                    continue
                } else if isSubstitution(character) {
                    throw ImportError.invalid("Shell command substitution is not supported.")
                } else if "|;&<>".unicodeScalars.contains(character) {
                    throw ImportError.invalid("Shell operators and multiple commands are not supported.")
                } else {
                    if character == "$", startsVariable() { usesShellVariables = true }
                    append(character)
                    tokenStarted = true
                }
            }
            index += 1
        }

        guard quote == .none else { throw ImportError.invalid("The command contains an unterminated quote.") }
        flushBytes()
        if tokenStarted { tokens.append(String(current)) }
        return Tokenized(tokens: tokens, usesShellVariables: usesShellVariables)
    }
}
