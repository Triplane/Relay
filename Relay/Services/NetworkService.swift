import Foundation

nonisolated final class NetworkService: NSObject, @unchecked Sendable {
    static let shared = NetworkService()

    /// Why a request couldn't be turned into a `URLRequest`.
    enum RequestBuildError: Error, Equatable, LocalizedError {
        case invalidURL
        case unreadableFile(partName: String, path: String)
        /// Auth that couldn't be applied, such as a JWT whose key doesn't read.
        case auth(String)
        /// GraphQL variables that aren't a JSON object once resolved.
        case graphQLVariables(String)
        /// A WebSocket URL whose scheme isn't `ws`, `wss`, `http` or `https`.
        case webSocketScheme

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                "Invalid URL"
            case .webSocketScheme:
                "A WebSocket URL starts with ws:// or wss://"
            case .auth(let message), .graphQLVariables(let message):
                message
            case .unreadableFile(let partName, let path):
                "Couldn’t read file “\((path as NSString).lastPathComponent)” for part “\(partName)”. Choose the file again."
            }
        }
    }

    /// How multipart file parts are encoded. Sending reads the file; previews write a placeholder
    /// so they never fail on an unreadable file or read a large one on every render.
    enum FileBodies {
        case read
        case placeholder
    }

    /// `URLProtocol` classes sessions consult first; tests use them to stand in for a server.
    private let protocolClasses: [AnyClass]

    /// Tests pass `protocolClasses` to answer requests without a network.
    init(protocolClasses: [AnyClass] = []) {
        self.protocolClasses = protocolClasses
        super.init()
    }

    /// How long a send may go without receiving anything: `request` until the response turns out to
    /// be an event stream, `streaming` after that.
    struct IdleTimeouts: Sendable {
        var request: TimeInterval
        var streaming: TimeInterval

        static func configured() -> IdleTimeouts {
            IdleTimeouts(
                request: RequestPreferences.configuredTimeout(),
                streaming: RequestPreferences.configuredStreamingTimeout()
            )
        }
    }

    /// What a send needs besides the resolved request.
    struct SendContext: Sendable {
        /// Variables that didn't resolve, for logging; the request is sent as it is.
        var missingVariables: [String] = []
        /// Jar cookies to send.
        var cookies: [StoredCookie] = []
        /// Whether to capture `Set-Cookie` responses into the jar.
        var captureCookies = false
        /// Tokens fetched for this send, such as an OAuth 2 access token.
        var credentials = AuthCredentials.none
        /// The clock and randomness signers and JWTs use; tests fix them.
        var signing = AuthSigningEnvironment.system
        /// Receives an event stream's head and messages while it's still arriving.
        var streamObserver: (@Sendable (StreamUpdate) -> Void)?
        /// Lets the user end an event stream and keep what arrived.
        var streamControl: StreamControl?
        /// The timeout, redirect policy and certificate verification the request's settings
        /// resolve to; nil uses Settings → Network's defaults.
        var transport: TransportOptions?
        /// Replaces the idle timeouts `transport` and Settings → Requests give; tests shorten them.
        var idleTimeouts: IdleTimeouts?
        /// The default `User-Agent` and timeout; `AppState` passes Settings → Requests'.
        var requestDefaults = RequestBuildDefaults.standard
    }

    /// A response that arrived: the response plus any cookies captured from it (parsed from
    /// `Set-Cookie`, including across the redirect chain). The captured cookies are returned
    /// rather than persisted into history so they stay out of the stored `HTTPResponseModel`.
    struct SendResult: Sendable {
        let response: HTTPResponseModel
        let setCookies: [StoredCookie]
        /// The request as it went out: its final headers (auth included) and query parameters.
        var sentRequest: RequestSnapshot? = nil
    }

    /// Why a send got no HTTP response.
    struct SendFailure: Error, Sendable {
        enum Reason: Sendable, Equatable {
            /// The request couldn't be built: a bad URL, body or auth setting.
            case build
            /// Settings → Network's custom proxy has no host.
            case misconfiguredProxy
            /// A client certificate for the host couldn't be loaded.
            case clientCertificate
            /// URLSession answered with something other than HTTP.
            case notHTTP
            /// The send was cancelled.
            case cancelled
            /// URLSession failed: the network, TLS, a timeout or too many redirects.
            case transport(URLError.Code)
            /// Anything else, such as an OAuth 2 token that couldn't be fetched.
            case other
        }

        var reason: Reason
        /// What the response's status text shows.
        var message: String
        /// The id of the request that was sent.
        var requestId: UUID
        /// What the connection got as far as: a certificate that failed, a proxy, a client
        /// certificate the server asked for.
        var connection: ConnectionInfo?

        init(_ reason: Reason, _ message: String, requestId: UUID, connection: ConnectionInfo? = nil) {
            self.reason = reason
            self.message = message
            self.requestId = requestId
            self.connection = connection
        }

        init(_ reason: Reason, _ error: Error, requestId: UUID, connection: ConnectionInfo? = nil) {
            self.init(reason, error.localizedDescription, requestId: requestId, connection: connection)
        }
    }

    /// What a send ended with: a response, or a failure without one.
    enum SendOutcome: Sendable {
        case received(SendResult)
        case failed(SendFailure)

        /// The outcome as a response model: a failure is a status-0 response whose status text says
        /// why, which is how history and the inspector show it. The one place that conversion is
        /// made.
        var response: HTTPResponseModel {
            switch self {
            case .received(let result):
                result.response
            case .failed(let failure):
                HTTPResponseModel(statusCode: 0, statusText: failure.message, requestId: failure.requestId, connection: failure.connection)
            }
        }

        var setCookies: [StoredCookie] {
            if case .received(let result) = self { result.setCookies } else { [] }
        }

        /// The request as it went out; nil when nothing was sent.
        var sentRequest: RequestSnapshot? {
            if case .received(let result) = self { result.sentRequest } else { nil }
        }

        var failure: SendFailure? {
            if case .failed(let failure) = self { failure } else { nil }
        }
    }

    /// Loads a request Relay built itself, such as an OAuth 2 token request, the way `transport`
    /// says: its proxy, certificate verification, redirect policy and timeout. Failures throw.
    func load(_ urlRequest: URLRequest, transport: TransportOptions) async throws -> (Data, HTTPURLResponse) {
        if case .misconfigured(let message) = transport.proxy {
            throw URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: message])
        }
        try transport.checkClientCertificate(for: urlRequest.url)
        let delegate = SessionDelegate(
            challenges: transport.challengeResponder(),
            redirects: transport.redirects,
            proxy: nil
        )
        let configuration = sessionConfiguration(transport: transport, cookies: [], captureCookies: false, for: nil)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let timeout = transport.timeout ?? RequestPreferences.configuredTimeout()
        var request = urlRequest
        request.timeoutInterval = timeout
        let loaded = try await delegate.load(request, in: session, timeouts: IdleTimeouts(request: timeout, streaming: timeout), observer: nil, control: nil)
        guard let response = loaded.response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (loaded.body, response)
    }

    /// The session configuration a send uses: `transport`'s proxy, the test `protocolClasses`, and
    /// an isolated cookie store seeded with `cookies` for `url`, which keeps what the server sets
    /// only with `captureCookies`. Connections use it too.
    func sessionConfiguration(transport: TransportOptions, cookies: [StoredCookie], captureCookies: Bool, for url: URL?) -> URLSessionConfiguration {
        let configuration = transport.sessionConfiguration()
        if !protocolClasses.isEmpty {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }
        configuration.httpShouldSetCookies = captureCookies
        configuration.httpCookieAcceptPolicy = captureCookies ? .always : .never
        if let storage = configuration.httpCookieStorage, let url, !cookies.isEmpty {
            storage.setCookies(cookies.compactMap { $0.httpCookie() }, for: url, mainDocumentURL: nil)
        }
        return configuration
    }

    /// The NTLM settings URLSession answers the server's challenge with, if the request uses NTLM.
    static func ntlm(of request: HTTPRequestModel) -> NTLMAuth? {
        if case .custom(.ntlm(let ntlm)) = request.auth { ntlm } else { nil }
    }

    /// Sends with no cookies, credentials or settings, for tests and benchmarks.
    func send(_ request: HTTPRequestModel) async -> HTTPResponseModel {
        await send(request, context: SendContext()).response
    }

    /// Sends a request that has already been variable-resolved. `context.missingVariables` are
    /// logged only; the request is sent as it is. `context.cookies` seeds an isolated, ephemeral
    /// cookie store so URLSession performs RFC 6265 domain/path/secure/expiry matching (and
    /// cross-redirect handling) natively — never the process-shared `HTTPCookieStorage.shared` —
    /// and with `captureCookies` the cookies the server sets are returned in the result.
    func send(_ request: HTTPRequestModel, context: SendContext) async -> SendOutcome {
        let missingVariables = context.missingVariables
        let cookies = context.cookies
        let captureCookies = context.captureCookies
        let credentials = context.credentials
        let signing = context.signing
        let streamObserver = context.streamObserver
        let streamControl = context.streamControl
        let requestId = request.id

        if !missingVariables.isEmpty {
            let names = missingVariables.map { "{{\($0)}}" }.joined(separator: ", ")
            NSLog("[Relay] Sending request with unresolved variables: \(names)")
        }

        var urlRequest: URLRequest
        var sentRequest: RequestSnapshot
        do {
            let built = try buildRequest(from: request, defaults: context.requestDefaults, fileBodies: .read, credentials: credentials, signing: signing)
            urlRequest = built.urlRequest
            sentRequest = RequestSnapshot(
                method: urlRequest.httpMethod ?? request.method.rawValue,
                url: request.url,
                headers: requestHeaders(for: urlRequest, cookies: cookies),
                queryParams: built.queryParams,
                body: request.body
            )
        } catch {
            return .failed(SendFailure(.build, error, requestId: requestId))
        }

        let transport = context.transport ?? .configured()
        if case .misconfigured(let message) = transport.proxy {
            return .failed(SendFailure(.misconfiguredProxy, message, requestId: requestId))
        }
        do {
            try transport.checkClientCertificate(for: urlRequest.url)
        } catch {
            return .failed(SendFailure(.clientCertificate, error, requestId: requestId))
        }
        let sessionDelegate = SessionDelegate(
            challenges: transport.challengeResponder(ntlm: Self.ntlm(of: request)),
            redirects: transport.redirects,
            proxy: transport.proxy.displayName
        )
        let configuration = sessionConfiguration(transport: transport, cookies: cookies, captureCookies: captureCookies, for: urlRequest.url)
        let session = URLSession(configuration: configuration, delegate: sessionDelegate, delegateQueue: nil)
        // A session holds its delegate strongly until it is invalidated.
        defer { session.finishTasksAndInvalidate() }

        // URLSession fixes a task's timeout when it starts, before anyone knows whether the response
        // will stream, so it gets the longer of the two and the delegate's watchdog enforces the
        // one that applies.
        let timeouts = context.idleTimeouts ?? IdleTimeouts(
            request: transport.timeout ?? RequestPreferences.configuredTimeout(),
            streaming: RequestPreferences.configuredStreamingTimeout()
        )
        urlRequest.timeoutInterval = max(urlRequest.timeoutInterval, timeouts.request, timeouts.streaming)

        let startTime = CFAbsoluteTimeGetCurrent()

        do {
            // Cancelling the calling Swift task cancels the data task.
            var loaded = try await sessionDelegate.load(urlRequest, in: session, timeouts: timeouts, observer: streamObserver, control: streamControl)

            // Redirects followed before a Digest retry, which the response keeps with the retry's own.
            var earlierRedirects: [RedirectHop] = []

            // Digest goes out without credentials and answers the server's challenge, unless the
            // user typed their own Authorization header.
            if case .custom(.digest(let digest)) = request.auth, urlRequest.value(forHTTPHeaderField: "Authorization") == nil {
                let originalURL = urlRequest.url
                var attempt = 0
                while let challenged = loaded.response as? HTTPURLResponse {
                    // Answer as the request that drew the challenge, after any redirect changed
                    // its URL, method or body, and only on the origin the user sent to: another
                    // host gets no answer derived from the password, as it gets no Authorization.
                    let challengedRequest = loaded.finalRequest ?? urlRequest
                    guard RedirectPolicy.sameOrigin(challenged.url ?? challengedRequest.url, originalURL)
                            || transport.redirects.keepsAuthorizationAcrossOrigins,
                          let retry = try DigestAuthenticator.retry(after: challenged, to: challengedRequest, auth: digest, attempt: attempt, environment: signing)
                    else { break }
                    urlRequest = retry
                    earlierRedirects += loaded.redirects
                    loaded = try await sessionDelegate.load(retry, in: session, timeouts: timeouts, observer: streamObserver, control: streamControl)
                    attempt += 1
                }
                sentRequest.headers = requestHeaders(for: urlRequest, cookies: cookies)
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - startTime

            let data = loaded.body
            guard let httpResponse = loaded.response as? HTTPURLResponse else {
                return .failed(SendFailure(.notHTTP, "Not an HTTP response", requestId: requestId))
            }

            var timing = extractTiming(from: sessionDelegate, elapsed: elapsed)
            let redirects = timedRedirects(earlierRedirects + loaded.redirects, from: sessionDelegate)
            if let stream = loaded.stream {
                // A stopped stream has no response end in its metrics; transfer is how long it was open.
                timing.contentTransfer = stream.openDuration
            }
            let headers = httpResponse.allHeaderFields.map { key, value in
                KeyValuePair(key: "\(key)", value: "\(value)")
            }

            let mimeType = httpResponse.mimeType
            let httpVersion = extractHTTPVersion(from: sessionDelegate)

            // Read captured cookies back out of the isolated storage. This captures cookies
            // set across the whole redirect chain and avoids the lossy comma-join that
            // `allHeaderFields` applies to duplicate `Set-Cookie` headers.
            let setCookies: [StoredCookie] = captureCookies
                ? (configuration.httpCookieStorage?.cookies ?? []).map(StoredCookie.init(httpCookie:))
                : []

            return .received(SendResult(
                response: HTTPResponseModel(
                    statusCode: httpResponse.statusCode,
                    statusText: HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode),
                    headers: headers,
                    bodyData: data,
                    timing: timing,
                    size: Int64(data.count),
                    mimeType: mimeType,
                    httpVersion: httpVersion,
                    requestId: requestId,
                    transcript: loaded.stream?.transcript,
                    redirects: redirects.isEmpty ? nil : redirects,
                    connection: sessionDelegate.connectionInfo(failure: nil)
                ),
                setCookies: setCookies,
                sentRequest: sentRequest
            ))
        } catch let error as URLError where error.code == .cancelled {
            return .failed(SendFailure(.cancelled, "Request Cancelled", requestId: requestId))
        } catch is CancellationError {
            return .failed(SendFailure(.cancelled, "Request Cancelled", requestId: requestId))
        } catch let error as URLError {
            return .failed(SendFailure(.transport(error.code), error, requestId: requestId, connection: sessionDelegate.connectionInfo(failure: error)))
        } catch {
            return .failed(SendFailure(.other, error, requestId: requestId))
        }
    }

    // MARK: - Request Building

    func requestHeaders(for request: HTTPRequestModel, defaults: RequestBuildDefaults, cookies: [StoredCookie] = []) -> [KeyValuePair] {
        guard let urlRequest = try? buildRequest(from: request, defaults: defaults, fileBodies: .placeholder).urlRequest else { return [] }
        return requestHeaders(for: urlRequest, cookies: cookies)
    }

    /// The request as raw HTTP text, built by the send path. Only tests call it: it's the reference
    /// `RawGeneratorParityTests` holds `relaygen-raw.js` to, so the Raw generator can't drift from
    /// what's sent.
    func rawRequestPreview(
        for request: HTTPRequestModel,
        cookies: [StoredCookie] = [],
        defaultUserAgent: String?
    ) -> String {
        guard let urlRequest = try? buildRequest(
                  from: request,
                  defaults: RequestBuildDefaults(userAgent: defaultUserAgent, timeout: RequestPreferences.fallbackTimeout),
                  fileBodies: .placeholder
              ).urlRequest,
              let url = urlRequest.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return ""
        }

        var requestTarget = components.percentEncodedPath
        if requestTarget.isEmpty {
            requestTarget = "/"
        }
        if let query = components.percentEncodedQuery {
            requestTarget += "?\(query)"
        }

        var headers = requestHeaders(for: urlRequest, cookies: cookies)
        if !containsHeader("Host", in: headers), let host = RequestEncoding.hostHeaderValue(from: components) {
            headers.append(KeyValuePair(key: "Host", value: host))
        }
        if !containsHeader("Content-Length", in: headers), let body = urlRequest.httpBody {
            headers.append(KeyValuePair(key: "Content-Length", value: String(body.count)))
        }
        headers.sort { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }

        let method = urlRequest.httpMethod ?? request.method.rawValue
        let headerLines = headers.map { "\($0.key): \($0.value)" }
        var preview = (["\(method) \(requestTarget) HTTP/1.1"] + headerLines)
            .joined(separator: "\n")
        preview += "\n\n"

        if let body = urlRequest.httpBody {
            preview += String(decoding: body, as: UTF8.self)
        }

        return preview
    }

    /// An isolated in-memory cookie store, emptied and reused by every `requestHeaders` call rather
    /// than making an ephemeral configuration each time. The lock serialises its users.
    private static let matchingStorageLock = NSLock()
    private static let matchingStorage = URLSessionConfiguration.ephemeral.httpCookieStorage

    /// The headers `urlRequest` goes out with, including the `Cookie` header URLSession adds from
    /// `cookies`.
    func requestHeaders(for urlRequest: URLRequest, cookies: [StoredCookie]) -> [KeyValuePair] {

        var headers = (urlRequest.allHTTPHeaderFields ?? [:])
            .map { KeyValuePair(key: $0.key, value: $0.value) }

        // Reflect the Cookie header that URLSession would synthesize from the jar, so the
        // snapshot shows what was actually sent. Uses the same matching engine (an isolated
        // ephemeral storage) for consistency. Skips if a manual Cookie header is present.
        let hasManualCookie = headers.contains { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame }
        if !cookies.isEmpty, !hasManualCookie, let url = urlRequest.url {
            Self.matchingStorageLock.withLock {
                guard let storage = Self.matchingStorage else { return }
                storage.removeCookies(since: .distantPast)
                storage.setCookies(cookies.compactMap { $0.httpCookie() }, for: url, mainDocumentURL: nil)
                let matched = storage.cookies(for: url) ?? []
                if !matched.isEmpty,
                   let cookieValue = HTTPCookie.requestHeaderFields(with: matched)["Cookie"],
                   !cookieValue.isEmpty {
                    headers.append(KeyValuePair(key: "Cookie", value: cookieValue))
                }
            }
        }

        return headers
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
    }

    private func containsHeader(_ name: String, in headers: [KeyValuePair]) -> Bool {
        headers.contains { $0.key.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The body the send path would put on the wire. Only tests call it, alongside
    /// `rawRequestPreview`.
    func requestBody(for request: HTTPRequestModel) -> Data? {
        (try? buildRequest(from: request, defaults: .standard, fileBodies: .placeholder))?.urlRequest.httpBody
    }

    /// The opening handshake of a resolved WebSocket request, and the snapshot of what it sends.
    ///
    /// The handshake is an HTTP GET, so it's built, signed and matched against the jar as the
    /// `http(s)` URL the server sees: OAuth 1, Hawk and AWS signatures and certificate ports all
    /// key on that scheme. Only then does the URL take its `ws(s)` scheme for the task. The jar's
    /// cookies go in an explicit `Cookie` header (unless the user typed one), since a WebSocket
    /// task's cookie handling isn't something to depend on.
    func buildHandshake(
        from request: HTTPRequestModel,
        cookies: [StoredCookie],
        defaults: RequestBuildDefaults,
        credentials: AuthCredentials = .none,
        signing: AuthSigningEnvironment = .system
    ) throws -> (urlRequest: URLRequest, sentRequest: RequestSnapshot) {
        var httpForm = request
        httpForm.url = RequestEncoding.handshakeURL(for: request.url)
        guard let scheme = URLComponents(string: httpForm.url)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw RequestBuildError.webSocketScheme
        }
        let built = try buildRequest(from: httpForm, defaults: defaults, fileBodies: .placeholder, credentials: credentials, signing: signing)
        var urlRequest = built.urlRequest
        let headers = requestHeaders(for: urlRequest, cookies: cookies)
        if urlRequest.value(forHTTPHeaderField: "Cookie") == nil,
           let cookie = headers.first(where: { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame }) {
            urlRequest.setValue(cookie.value, forHTTPHeaderField: "Cookie")
        }
        urlRequest.url = urlRequest.url.map { RequestEncoding.replacingScheme(of: $0, webSocket: true) }
        let sentURL = RequestEncoding.replacingScheme(of: httpForm.url, webSocket: true)
        return (urlRequest, RequestSnapshot(method: "GET", url: sentURL, headers: headers, queryParams: built.queryParams))
    }

    /// The `URLRequest` for a resolved request, auth applied, and the query parameters it carries:
    /// the request's own plus any its auth adds. Sending, previews, code export and the response's
    /// snapshot all build through here.
    func buildRequest(
        from request: HTTPRequestModel,
        defaults: RequestBuildDefaults,
        fileBodies: FileBodies,
        credentials: AuthCredentials = .none,
        signing: AuthSigningEnvironment = .system
    ) throws -> (urlRequest: URLRequest, queryParams: [KeyValuePair]) {
        // Auth headers go ahead of the user's, so a header the user typed wins.
        let authed: HTTPRequestModel
        do {
            authed = try AuthApplier.applyingMaterial(to: request, environment: signing, credentials: credentials)
        } catch {
            throw RequestBuildError.auth(error.localizedDescription)
        }
        let request = authed
        guard let components = RequestEncoding.resolvedComponents(for: request),
              let url = components.url else { throw RequestBuildError.invalidURL }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.timeoutInterval = defaults.timeout

        // Headers
        let enabledHeaders = RequestEncoding.enabledPairs(request.headers)
        for header in enabledHeaders {
            urlRequest.setValue(header.value, forHTTPHeaderField: header.key)
        }
        if urlRequest.value(forHTTPHeaderField: "User-Agent") == nil,
           let defaultUserAgent = defaults.userAgent,
           !defaultUserAgent.isEmpty {
            urlRequest.setValue(defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }

        // Body
        let boundary = "Relay-\(UUID().uuidString)"
        switch request.body {
        case .none:
            break
        case .json(let json):
            urlRequest.httpBody = json.data(using: .utf8)
        case .formURLEncoded(let pairs):
            let encoded = RequestEncoding.formURLEncodedBody(pairs)
            urlRequest.httpBody = encoded.data(using: .utf8)
        case .multipartFormData(let parts):
            var bodyData = Data()
            for part in RequestEncoding.enabledParts(parts) {
                bodyData.append(Data("--\(boundary)\r\n".utf8))
                let name = MultipartEncoding.quotedParameter(part.name)
                if part.isFile {
                    let fileName = part.fileName ?? part.fileURL?.lastPathComponent ?? "file"
                    let fileData: Data
                    switch fileBodies {
                    case .read:
                        do {
                            fileData = try part.readFileData()
                        } catch {
                            throw RequestBuildError.unreadableFile(partName: part.name, path: part.value)
                        }
                    case .placeholder:
                        fileData = Data("<contents of \(fileName)>".utf8)
                    }
                    let contentType = MultipartEncoding.headerValue(part.contentType ?? "application/octet-stream")
                    bodyData.append(Data("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(MultipartEncoding.quotedParameter(fileName))\"\r\n".utf8))
                    bodyData.append(Data("Content-Type: \(contentType)\r\n\r\n".utf8))
                    bodyData.append(fileData)
                } else {
                    bodyData.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
                    bodyData.append(Data(part.value.utf8))
                }
                bodyData.append(Data("\r\n".utf8))
            }
            bodyData.append(Data("--\(boundary)--\r\n".utf8))
            urlRequest.httpBody = bodyData
        case .raw(let text, _):
            urlRequest.httpBody = text.data(using: .utf8)
        case .graphQL(let graphQL):
            do {
                urlRequest.httpBody = Data(try graphQL.validatedPayload().utf8)
            } catch {
                throw RequestBuildError.graphQLVariables(error.message)
            }
            if urlRequest.value(forHTTPHeaderField: "Accept") == nil {
                urlRequest.setValue(RequestEncoding.graphQLAccept, forHTTPHeaderField: "Accept")
            }
        }
        if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil,
           let contentType = RequestEncoding.defaultContentType(for: request.body, multipartBoundary: boundary) {
            urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        // Signatures cover the finished request, so they come last.
        let unsignedURL = urlRequest.url
        do {
            try AuthApplier.sign(&urlRequest, auth: request.auth, environment: signing)
        } catch {
            throw RequestBuildError.auth(error.localizedDescription)
        }
        // A signer that rewrote the query (into its canonical order, or with its own parameters)
        // decides what was sent.
        if urlRequest.url != unsignedURL, let url = urlRequest.url {
            let sentParams = RFC3986.decodedPairs(ofQuery: URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
                .map { KeyValuePair(key: $0.name, value: $0.value) }
            return (urlRequest, sentParams)
        }

        return (urlRequest, request.queryParams)
    }

    private func extractHTTPVersion(from delegate: SessionDelegate) -> String? {
        Self.httpVersion(of: delegate.metrics)
    }

    /// The HTTP version the last transaction in `metrics` used, such as "HTTP/2".
    static func httpVersion(of metrics: URLSessionTaskMetrics?) -> String? {
        guard let protocolName = metrics?.transactionMetrics.last?.networkProtocolName else {
            return nil
        }
        switch protocolName {
        case "h2": return "HTTP/2"
        case "h3": return "HTTP/3"
        case "http/1.0": return "HTTP/1.0"
        case "http/1.1": return "HTTP/1.1"
        default: return protocolName.uppercased()
        }
    }

    private func extractTiming(from delegate: SessionDelegate, elapsed: TimeInterval) -> ResponseTiming {
        guard let transaction = delegate.metrics?.transactionMetrics.last else {
            return ResponseTiming(total: elapsed)
        }
        var timing = Self.stages(of: transaction)
        timing.total = elapsed
        return timing
    }

    /// `hops` with their timings, each from the transaction that got its 3xx. The metrics can hold
    /// other transactions too (an NTLM handshake, say), so hops are matched by status and URL, in
    /// order.
    private func timedRedirects(_ hops: [RedirectHop], from delegate: SessionDelegate) -> [RedirectHop] {
        guard !hops.isEmpty, let transactions = delegate.metrics?.transactionMetrics else { return hops }
        var next = transactions.startIndex
        return hops.map { hop in
            var hop = hop
            let match = transactions[next...].firstIndex { transaction in
                guard let response = transaction.response as? HTTPURLResponse else { return false }
                return response.statusCode == hop.statusCode && response.url?.absoluteString == hop.url
            }
            if let match {
                hop.timing = Self.stages(of: transactions[match])
                next = transactions.index(after: match)
            }
            return hop
        }
    }

    /// One transaction's stages, with `total` from its fetch starting to its response ending.
    static func stages(of transaction: URLSessionTaskTransactionMetrics) -> ResponseTiming {
        let dnsLookup: TimeInterval
        if let start = transaction.domainLookupStartDate,
           let end = transaction.domainLookupEndDate {
            dnsLookup = end.timeIntervalSince(start)
        } else {
            dnsLookup = 0
        }

        // Separate TCP connect from TLS to avoid double-counting.
        // connectStart -> secureConnectionStart is the pure TCP handshake,
        // connectStart -> connectEnd is used when there is no TLS.
        let tcpConnection: TimeInterval
        if let connectStart = transaction.connectStartDate {
            if let secureStart = transaction.secureConnectionStartDate {
                tcpConnection = secureStart.timeIntervalSince(connectStart)
            } else if let connectEnd = transaction.connectEndDate {
                tcpConnection = connectEnd.timeIntervalSince(connectStart)
            } else {
                tcpConnection = 0
            }
        } else {
            tcpConnection = 0
        }

        let tlsHandshake: TimeInterval
        if let start = transaction.secureConnectionStartDate,
           let end = transaction.secureConnectionEndDate {
            tlsHandshake = end.timeIntervalSince(start)
        } else {
            tlsHandshake = 0
        }

        let serverProcessing: TimeInterval
        if let start = transaction.requestEndDate,
           let end = transaction.responseStartDate {
            serverProcessing = end.timeIntervalSince(start)
        } else {
            serverProcessing = 0
        }

        let contentTransfer: TimeInterval
        if let start = transaction.responseStartDate,
           let end = transaction.responseEndDate {
            contentTransfer = end.timeIntervalSince(start)
        } else {
            contentTransfer = 0
        }

        let total: TimeInterval
        if let start = transaction.fetchStartDate,
           let end = transaction.responseEndDate {
            total = end.timeIntervalSince(start)
        } else {
            total = 0
        }

        return ResponseTiming(
            dnsLookup: dnsLookup,
            tcpConnection: tcpConnection,
            tlsHandshake: tlsHandshake,
            serverProcessing: serverProcessing,
            contentTransfer: contentTransfer,
            total: total
        )
    }
}

// MARK: - Session Delegate

/// What a data task produced. `stream` is set when the response was an event stream.
private struct LoadedResponse: Sendable {
    let response: URLResponse
    let body: Data
    let stream: StreamOutcome?
    /// The redirects followed on the way to `response`, without timings.
    let redirects: [RedirectHop]
    /// The last redirect's request, the one `response` answers, with the method and body the
    /// redirect left it; nil when there was no redirect.
    var finalRequest: URLRequest? = nil

    struct StreamOutcome: Sendable {
        let transcript: MessageTranscript
        /// Seconds from the response head to the end of the stream.
        let openDuration: TimeInterval
    }
}

/// Collects a send's metrics, answers its authentication challenges, and loads its data tasks,
/// parsing event streams as they arrive.
private final class SessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let transport: TransportRecorder
    private let redirects: RedirectPolicy
    private let lock = NSLock()
    private var loads: [Int: TaskLoad] = [:]

    init(challenges: ChallengeResponder, redirects: RedirectPolicy, proxy: String?) {
        self.transport = TransportRecorder(challenges: challenges, proxy: proxy)
        self.redirects = redirects
    }

    /// What the response should say about how it was reached, or nil when there's nothing.
    func connectionInfo(failure: URLError?) -> ConnectionInfo? {
        transport.connectionInfo(failure: failure)
    }

    /// The last task's metrics.
    var metrics: URLSessionTaskMetrics? {
        transport.metrics
    }

    /// Runs one data task to completion. A response that isn't an event stream is buffered, as
    /// `URLSession.data(for:)` would; an event stream is parsed as it arrives and reported to
    /// `observer`, and ends normally when the server closes it, the user stops it through
    /// `control`, or it goes quiet for `timeouts.streaming`.
    func load(
        _ request: URLRequest,
        in session: URLSession,
        timeouts: NetworkService.IdleTimeouts,
        observer: (@Sendable (StreamUpdate) -> Void)?,
        control: StreamControl?
    ) async throws -> LoadedResponse {
        let task = session.dataTask(with: request)
        let load = TaskLoad(task: task, timeouts: timeouts, observer: observer)
        lock.withLock { loads[task.taskIdentifier] = load }
        defer { _ = lock.withLock { loads.removeValue(forKey: task.taskIdentifier) } }
        control?.onStop { [weak load] in load?.stop() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                load.start(continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func load(for task: URLSessionTask) -> TaskLoad? {
        lock.withLock { loads[task.taskIdentifier] }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        load(for: dataTask)?.receive(response)
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let load = load(for: task) else {
            completionHandler(request)
            return
        }
        switch redirects.decide(statusCode: response.statusCode, original: task.originalRequest, proposed: request, followed: load.redirectCount) {
        case .follow(let next):
            load.redirect(response, from: task.currentRequest, to: next)
            completionHandler(next)
        case .stop:
            completionHandler(nil)
        case .exceedLimit:
            load.failAtRedirectLimit(redirects.maximum)
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        load(for: dataTask)?.receive(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        load(for: task)?.complete(with: error)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        transport.record(metrics)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        transport.answer(challenge)
    }
}

/// The state of one data task: its body, and for an event stream its parser, transcript and idle
/// watchdog. Delegate callbacks, the watchdog and `stop()` arrive on different queues, so
/// everything is behind `lock`.
private nonisolated final class TaskLoad: @unchecked Sendable {
    private enum Mode {
        /// No response yet.
        case pending
        case buffer
        case stream
    }

    private static let watchdogQueue = DispatchQueue(label: "Relay.NetworkService.watchdog", qos: .utility)
    private static let flushInterval: TimeInterval = 1.0 / 30

    private let lock = NSLock()
    private let timeouts: NetworkService.IdleTimeouts
    private let observer: (@Sendable (StreamUpdate) -> Void)?
    /// Delivers observer updates in order.
    private let delivery = DispatchQueue(label: "Relay.NetworkService.stream-delivery", qos: .userInitiated)

    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<LoadedResponse, any Error>?
    private var finished = false
    /// The task completed before `start` had the continuation, as a cancel landing between the
    /// caller's `Task.isCancelled` check and `start` can make it: `start` finishes with this.
    private var completedEarly = false
    private var earlyError: (any Error)?
    private var response: URLResponse?
    private var mode = Mode.pending
    private var body = Data()
    private var redirects: [RedirectHop] = []
    private var finalRequest: URLRequest?
    /// Set when a redirect past the limit was refused; the send fails with it.
    private var redirectLimitError: RedirectLimitError?

    private var parser = ServerSentEventParser()
    private var transcript = MessageTranscript()
    private var bodyCapped = false
    private var receivedBytes: Int64 = 0
    private var openedAt: CFAbsoluteTime = 0
    private var pending: [TranscriptMessage] = []
    private var flushScheduled = false

    private var watchdog: DispatchSourceTimer?
    private var lastActivity = CFAbsoluteTimeGetCurrent()
    private var watchdogFired = false
    private var stopped = false

    init(task: URLSessionTask, timeouts: NetworkService.IdleTimeouts, observer: (@Sendable (StreamUpdate) -> Void)?) {
        self.task = task
        self.timeouts = timeouts
        self.observer = observer
    }

    deinit {
        watchdog?.cancel()
    }

    func start(_ continuation: CheckedContinuation<LoadedResponse, any Error>) {
        let timer = DispatchSource.makeTimerSource(queue: Self.watchdogQueue)
        timer.setEventHandler { [weak self] in self?.checkIdle() }
        let (task, completedEarly, earlyError) = lock.withLock {
            self.continuation = continuation
            if self.completedEarly { return (nil as URLSessionTask?, true, self.earlyError) }
            lastActivity = CFAbsoluteTimeGetCurrent()
            watchdog = timer
            timer.schedule(deadline: .now() + timeouts.request)
            return (self.task, false, nil)
        }
        if completedEarly {
            complete(with: earlyError)
            return
        }
        timer.resume()
        task?.resume()
    }

    /// Ends an event stream at the user's request, keeping what arrived. Before the response turns
    /// out to be a stream it's an ordinary cancel.
    func stop() {
        let task = lock.withLock {
            guard !finished else { return nil as URLSessionTask? }
            stopped = mode == .stream
            return self.task
        }
        task?.cancel()
    }

    private var idleLimit: TimeInterval {
        mode == .stream ? timeouts.streaming : timeouts.request
    }

    private func checkIdle() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        let idle = CFAbsoluteTimeGetCurrent() - lastActivity
        let remaining = idleLimit - idle
        guard remaining <= 0.001 else {
            watchdog?.schedule(deadline: .now() + remaining)
            lock.unlock()
            return
        }
        watchdogFired = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func receive(_ response: URLResponse) {
        lock.lock()
        self.response = response
        lastActivity = CFAbsoluteTimeGetCurrent()
        guard let http = response as? HTTPURLResponse, Self.isEventStream(http) else {
            mode = .buffer
            lock.unlock()
            return
        }
        mode = .stream
        openedAt = lastActivity
        watchdog?.schedule(deadline: .now() + timeouts.streaming)
        let head = StreamHead(
            statusCode: http.statusCode,
            headers: http.allHeaderFields.map { KeyValuePair(key: "\($0.key)", value: "\($0.value)") },
            mimeType: http.mimeType
        )
        lock.unlock()
        if let observer {
            delivery.async { observer(.head(head)) }
        }
    }

    /// Records a redirect that's about to be followed. It counts as activity for the watchdog.
    func redirect(_ response: HTTPURLResponse, from request: URLRequest?, to next: URLRequest) {
        let hop = RedirectHop(
            method: request?.httpMethod ?? "GET",
            url: response.url?.absoluteString ?? request?.url?.absoluteString ?? "",
            statusCode: response.statusCode,
            headers: response.allHeaderFields.map { KeyValuePair(key: "\($0.key)", value: "\($0.value)") },
            nextMethod: next.httpMethod ?? "GET",
            location: next.url?.absoluteString ?? ""
        )
        lock.withLock {
            redirects.append(hop)
            finalRequest = next
            lastActivity = CFAbsoluteTimeGetCurrent()
        }
    }

    var redirectCount: Int {
        lock.withLock { redirects.count }
    }

    /// Refuses a redirect past the limit: the redirect response still arrives, and the send fails.
    func failAtRedirectLimit(_ maximum: Int) {
        lock.withLock { redirectLimitError = RedirectLimitError(maximum: maximum) }
    }

    func receive(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        lastActivity = CFAbsoluteTimeGetCurrent()
        guard mode == .stream else {
            body.append(chunk)
            return
        }

        receivedBytes += Int64(chunk.count)
        let room = TranscriptLimits.maximumStreamedBodyBytes - body.count
        if chunk.count <= room {
            body.append(chunk)
        } else {
            if room > 0 { body.append(chunk.prefix(room)) }
            if !bodyCapped {
                bodyCapped = true
                let limit = ByteCountFormatter.string(fromByteCount: Int64(TranscriptLimits.maximumStreamedBodyBytes), countStyle: .binary)
                addLocked([TranscriptMessage(
                    offset: lastActivity - openedAt,
                    direction: .system,
                    kind: .notice,
                    text: "The raw body is kept up to \(limit); later bytes are still parsed into events."
                )])
            }
        }
        addLocked(parser.consume(chunk, at: lastActivity - openedAt))
        scheduleFlushLocked()
    }

    func complete(with error: (any Error)?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        guard let continuation else {
            completedEarly = true
            earlyError = error
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        watchdog?.cancel()
        watchdog = nil
        task = nil

        let result: Result<LoadedResponse, any Error>
        if mode == .stream, let response {
            let openDuration = CFAbsoluteTimeGetCurrent() - openedAt
            addLocked(parser.finish(at: openDuration))
            if let reason = endReason(for: error) {
                transcript.endReason = reason
                result = .success(LoadedResponse(
                    response: response,
                    body: body,
                    stream: LoadedResponse.StreamOutcome(transcript: transcript, openDuration: openDuration),
                    redirects: redirects,
                    finalRequest: finalRequest
                ))
            } else {
                result = .failure(error ?? URLError(.cancelled))
            }
        } else if let error {
            result = .failure(watchdogFired ? Self.timedOut : error)
        } else if let redirectLimitError {
            result = .failure(redirectLimitError)
        } else if let response {
            result = .success(LoadedResponse(response: response, body: body, stream: nil, redirects: redirects, finalRequest: finalRequest))
        } else {
            result = .failure(URLError(.badServerResponse))
        }
        let flushes = mode == .stream && observer != nil
        lock.unlock()

        if flushes {
            delivery.async { self.flush() }
        }
        continuation.resume(with: result)
    }

    /// Why a stream ended, or nil when it was cancelled and should be abandoned.
    private func endReason(for error: (any Error)?) -> MessageTranscript.EndReason? {
        if stopped { return .stoppedByUser }
        if watchdogFired { return .idleTimeout }
        guard let error else { return .serverClosed }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return nil
            case .timedOut: return .idleTimeout
            default: break
            }
        }
        return .error(error.localizedDescription)
    }

    private func addLocked(_ messages: [TranscriptMessage]) {
        guard !messages.isEmpty else { return }
        transcript.append(contentsOf: messages, limits: .live)
        if observer != nil {
            pending.append(contentsOf: messages)
        }
    }

    private func scheduleFlushLocked() {
        guard observer != nil, !flushScheduled else { return }
        flushScheduled = true
        delivery.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in
            self?.flush()
        }
    }

    private func flush() {
        guard let observer else { return }
        let (messages, bytes) = lock.withLock {
            flushScheduled = false
            defer { pending = [] }
            return (pending, receivedBytes)
        }
        if !messages.isEmpty { observer(.messages(messages)) }
        observer(.bytes(bytes))
    }

    private static let timedOut = URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "The request timed out."])

    /// `text/event-stream`, ignoring case and parameters.
    static func isEventStream(_ response: HTTPURLResponse) -> Bool {
        response.mimeType?.lowercased() == "text/event-stream"
    }
}
