import Foundation

/// What `CurlCommandParser` has read of a command so far. Each option's handler changes it, and
/// the parser turns it into a request once every word has been read.
nonisolated struct CurlParseState {
    /// How `-u`'s credentials are sent. `-u` and the scheme options can come in any order, so the
    /// auth is built once every option has been read.
    enum CredentialScheme: Equatable {
        case basic
        case digest
        case ntlm
        /// `--aws-sigv4`, with its `aws:amz[:REGION[:SERVICE]]` provider string.
        case awsSigV4(provider: String)
        /// `--negotiate`, which Relay doesn't have, so the credentials are dropped.
        case negotiate
    }

    /// A `-d` family option's value.
    struct DataPart {
        var value: String
        /// `--data-raw` and `--json` send a leading `@` as written rather than reading a file.
        var allowsAtPrefix: Bool
        /// `--data-urlencode`.
        var isURLEncoded: Bool
    }

    var url: String?
    var method: HTTPMethod?
    var requestsHead = false
    var usesGetData = false
    var headers: [KeyValuePair] = []
    var queryParams: [KeyValuePair] = []
    var dataParts: [DataPart] = []
    var multipartParts: [MultipartPart] = []
    var hasJSONOption = false
    var auth: AuthPolicy = .none
    var credentials: (username: String, password: String)?
    var credentialScheme: CredentialScheme = .basic
    var settings = RequestSettings()
    var warnings = ConversionWarnings()

    mutating func warn(_ warning: ConversionWarning) {
        warnings.warn(warning)
    }

    /// Takes `candidate` as the command's URL, refusing a second one.
    mutating func setURL(_ candidate: String) throws {
        guard url == nil else {
            throw ImportError.invalid("Relay imports one URL at a time. Remove additional URLs or --next.")
        }
        url = candidate
    }
}

/// One cURL option Relay understands: its names, whether it takes a value, and what it does.
///
/// Every option Relay reads, ignores or refuses is listed in `CurlOption.all`; any other is
/// unsupported.
nonisolated struct CurlOption: Sendable {
    typealias FlagHandler = @Sendable (inout CurlParseState, _ option: String) throws -> Void
    typealias ValueHandler = @Sendable (inout CurlParseState, _ option: String, _ value: String) throws -> Void

    enum Handler: Sendable {
        /// Takes no value. A value attached with `=` is ignored.
        case flag(FlagHandler)
        /// Takes the next word, or the value attached with `=` (or, for a short option, the rest
        /// of its word).
        case value(ValueHandler)
        /// Refused before its value is read: it changes routing, credentials or the payload in a
        /// way Relay can't import safely.
        case refused(takesValue: Bool)
    }

    let names: [String]
    let handler: Handler

    var takesValue: Bool {
        switch handler {
        case .flag: false
        case .value: true
        case .refused(let takesValue): takesValue
        }
    }

    static func flag(_ names: String..., handler: @escaping FlagHandler) -> CurlOption {
        CurlOption(names: names, handler: .flag(handler))
    }

    static func value(_ names: String..., handler: @escaping ValueHandler) -> CurlOption {
        CurlOption(names: names, handler: .value(handler))
    }

    /// Read and left out with a warning.
    static func ignored(_ names: String..., takesValue: Bool) -> CurlOption {
        let warn: FlagHandler = { state, option in state.warn(.ignoredCurlOption(option)) }
        return CurlOption(names: names, handler: takesValue ? .value { state, option, _ in try warn(&state, option) } : .flag(warn))
    }

    /// The option named `name`, if Relay knows it.
    static func named(_ name: String) -> CurlOption? {
        byName[name]
    }

    /// Short options that take a value, which may follow in the same word (`-XPOST`).
    static let shortOptionsTakingValues: Set<String> = Set(
        all.flatMap(\.names).filter { name in
            name.count == 2 && !name.hasPrefix("--") && byName[name]?.takesValue == true
        }
    )

    private static let byName: [String: CurlOption] = {
        var options: [String: CurlOption] = [:]
        for option in all {
            for name in option.names {
                precondition(options[name] == nil, "cURL option \(name) is listed twice")
                options[name] = option
            }
        }
        return options
    }()

    static let all: [CurlOption] = [
        // MARK: Left out

        .ignored(
            "--compressed", "-s", "--silent", "-S", "--show-error",
            "-v", "--verbose", "-i", "--include", "-f", "--fail", "--fail-with-body",
            "-#", "--progress-bar", "--no-progress-meter", "-O", "--remote-name",
            "-N", "--no-buffer",
            takesValue: false
        ),
        .ignored(
            "--connect-timeout", "--retry", "--retry-delay", "--retry-max-time",
            "-o", "--output", "--output-dir", "-w", "--write-out", "--cacert", "--capath",
            "-c", "--cookie-jar",
            takesValue: true
        ),
        // Machine settings rather than part of the request, so they're left out with a pointer to
        // where Relay sets them.
        .value("-x", "--proxy", "--preproxy", "-U", "--proxy-user", "--noproxy") { state, option, _ in
            state.warn(.droppedProxyOption(option))
        },
        .value("-E", "--cert", "--key", "--cert-type", "--key-type", "--pass") { state, option, _ in
            state.warn(.droppedCertificateOption(option))
        },
        CurlOption(names: ["-T", "--upload-file", "-K", "--config", "--request-target", "--resolve",
                           "--connect-to", "--interface", "--unix-socket", "--abstract-unix-socket"],
                   handler: .refused(takesValue: true)),
        CurlOption(names: ["--next"], handler: .refused(takesValue: false)),

        // MARK: URL and method

        .value("--url") { state, _, value in
            try state.setURL(value)
        },
        .value("-X", "--request") { state, _, value in
            guard let method = HTTPMethod(rawValue: value) else {
                let reason = HTTPMethod.validationMessage(for: value) ?? ""
                throw ImportError.invalid("“\(value)” isn't a valid HTTP method. \(reason)")
            }
            state.method = method
        },
        .flag("-I", "--head") { state, _ in
            state.requestsHead = true
        },
        .flag("-G", "--get") { state, _ in
            state.usesGetData = true
        },

        // MARK: Settings

        // Relay follows redirects unless its settings say otherwise.
        .flag("-L", "--location") { _, _ in },
        .flag("--location-trusted") { state, _ in
            state.settings.keepsAuthorizationAcrossOrigins = true
        },
        .value("--max-redirs") { state, _, value in
            guard let maximum = Int(value) else {
                throw ImportError.invalid("--max-redirs needs a whole number of redirects.")
            }
            if maximum <= 0 {
                // cURL refuses every redirect at 0 and allows any number at -1.
                if maximum == 0 { state.settings.followsRedirects = false }
            } else {
                state.settings.maximumRedirects = RequestSettings.clampedMaximumRedirects(maximum)
            }
        },
        .flag("--post301", "--post302") { state, _ in
            state.settings.followsOriginalMethod = true
        },
        .flag("--post303") { state, _ in
            state.settings.followsOriginalMethod = true
            state.warn(.unsupportedPost303)
        },
        .flag("-k", "--insecure") { state, _ in
            state.settings.verifiesCertificates = false
        },
        .value("-m", "--max-time") { state, option, value in
            guard let seconds = Double(value), seconds > 0, seconds.isFinite else {
                throw ImportError.invalid("\(option) needs a number of seconds.")
            }
            state.settings.timeout = RequestSettings.clampedTimeout(seconds)
            state.warn(.importedTimeout(option: option))
        },

        // MARK: Headers

        .value("-H", "--header") { state, _, value in
            guard !value.hasPrefix("@") else {
                throw ImportError.invalid("Header files are not supported. Paste the header value directly.")
            }
            state.headers.append(try CurlCommandParser.parseHeader(value))
        },
        .value("-A", "--user-agent") { state, _, value in
            state.headers.append(KeyValuePair(key: "User-Agent", value: value))
        },
        .value("-e", "--referer") { state, _, value in
            state.headers.append(KeyValuePair(key: "Referer", value: value))
        },
        .value("-b", "--cookie") { state, _, value in
            guard !value.hasPrefix("@"), value.contains("=") || value.contains(";") else {
                throw ImportError.invalid("Cookie files are not supported. Paste inline cookies as name=value pairs.")
            }
            state.headers.append(KeyValuePair(key: "Cookie", value: value))
        },

        // MARK: Auth

        .value("-u", "--user") { state, _, value in
            guard !value.hasPrefix("@") else {
                throw ImportError.invalid("Credential files are not supported.")
            }
            let pieces = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if pieces.count == 1 {
                state.warn(.passwordPrompt)
            }
            state.credentials = (String(pieces[0]), pieces.count == 2 ? String(pieces[1]) : "")
        },
        .flag("--basic") { state, _ in
            state.credentialScheme = .basic
        },
        .flag("--digest") { state, _ in
            state.credentialScheme = .digest
        },
        .flag("--ntlm") { state, _ in
            state.credentialScheme = .ntlm
        },
        .value("--aws-sigv4") { state, _, value in
            state.credentialScheme = .awsSigV4(provider: value)
        },
        .flag("--anyauth") { state, _ in
            state.warn(.anyAuthAsBasic)
        },
        .flag("--negotiate") { state, _ in
            state.warn(.droppedNegotiateAuth)
            state.credentialScheme = .negotiate
        },
        .value("--oauth2-bearer") { state, _, value in
            state.auth = .bearer(token: value)
        },

        // MARK: Body and query

        .value("-d", "--data", "--data-ascii", "--data-binary") { state, _, value in
            state.dataParts.append(.init(value: value, allowsAtPrefix: false, isURLEncoded: false))
        },
        .value("--data-raw") { state, _, value in
            state.dataParts.append(.init(value: value, allowsAtPrefix: true, isURLEncoded: false))
        },
        .value("--data-urlencode") { state, _, value in
            let prefixBeforeEquals = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? value
            guard !prefixBeforeEquals.contains("@") else {
                throw ImportError.invalid("File-backed URL-encoded data is not supported. Paste the value inline.")
            }
            state.dataParts.append(.init(value: value, allowsAtPrefix: false, isURLEncoded: true))
        },
        .value("--json") { state, _, value in
            state.dataParts.append(.init(value: value, allowsAtPrefix: true, isURLEncoded: false))
            state.hasJSONOption = true
        },
        .value("--url-query") { state, _, value in
            let normalized = value.hasPrefix("+") ? String(value.dropFirst()) : value
            let prefixBeforeEquals = normalized.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? normalized
            guard !prefixBeforeEquals.contains("@") else {
                throw ImportError.invalid("File-backed URL query values are not supported.")
            }
            state.queryParams.append(CurlCommandParser.parseQueryArgument(value))
        },
        .value("-F", "--form") { state, _, value in
            state.multipartParts.append(try CurlCommandParser.parseMultipart(value, allowsLiteralAt: false))
        },
        .value("--form-string") { state, _, value in
            state.multipartParts.append(try CurlCommandParser.parseMultipart(value, allowsLiteralAt: true))
        },
    ]
}
