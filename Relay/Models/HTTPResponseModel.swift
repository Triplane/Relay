import Foundation

nonisolated struct RequestSnapshot: Codable, Sendable {
    var method: String
    var url: String
    var headers: [KeyValuePair]
    var queryParams: [KeyValuePair]
    /// The body with its variables resolved. Nil for a body-less handshake, in history when it's
    /// the same as the entry's request body, and for entries recorded before it was kept.
    var body: RequestBody? = nil
}

nonisolated struct HTTPResponseModel: Codable, Identifiable, Sendable {
    var id: UUID
    var statusCode: Int
    var statusText: String
    var headers: [KeyValuePair]
    var bodyData: Data
    var timing: ResponseTiming
    var size: Int64
    var mimeType: String?
    var httpVersion: String?
    var requestSnapshot: RequestSnapshot?
    var requestId: UUID
    var timestamp: Date
    /// What the send's scripts produced. Nil when no scripts ran.
    var scriptReport: ScriptReport?
    /// The messages of a streamed response, such as server-sent events. Nil for an ordinary
    /// response; `bodyData` holds the raw stream either way.
    var transcript: MessageTranscript?
    /// The redirects followed before this response, in order. Nil when there were none.
    var redirects: [RedirectHop]?
    /// An untrusted certificate that was accepted, or why the send failed. Nil when there's
    /// nothing to say.
    var connection: ConnectionInfo?

    init(
        id: UUID = UUID(),
        statusCode: Int = 0,
        statusText: String = "",
        headers: [KeyValuePair] = [],
        bodyData: Data = Data(),
        timing: ResponseTiming = ResponseTiming(),
        size: Int64 = 0,
        mimeType: String? = nil,
        httpVersion: String? = nil,
        requestSnapshot: RequestSnapshot? = nil,
        requestId: UUID,
        timestamp: Date = Date(),
        scriptReport: ScriptReport? = nil,
        transcript: MessageTranscript? = nil,
        redirects: [RedirectHop]? = nil,
        connection: ConnectionInfo? = nil
    ) {
        self.id = id
        self.statusCode = statusCode
        self.statusText = statusText
        self.headers = headers
        self.bodyData = bodyData
        self.timing = timing
        self.size = size
        self.mimeType = mimeType
        self.httpVersion = httpVersion
        self.requestSnapshot = requestSnapshot
        self.requestId = requestId
        self.timestamp = timestamp
        self.scriptReport = scriptReport
        self.transcript = transcript
        self.redirects = redirects
        self.connection = connection
    }

    var bodyString: String? {
        String(data: bodyData, encoding: .utf8)
    }

    /// The body re-indented, as sent otherwise (`JSONFormatter`), or nil when it isn't JSON.
    var prettyPrintedJSON: String? {
        String(data: bodyData, encoding: .utf8).flatMap(JSONFormatter.format)
    }

    var isJSON: Bool {
        mimeType?.contains("json") == true
    }

    /// HTML or XHTML.
    var isHTML: Bool {
        mimeType?.contains("html") == true
    }

    var isXML: Bool {
        mimeType?.contains("xml") == true || mimeType?.contains("html") == true
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .binary)
    }

    var statusCategory: StatusCategory {
        switch statusCode {
        case 100..<200: .informational
        case 200..<300: .success
        case 300..<400: .redirect
        case 400..<500: .clientError
        case 500..<600: .serverError
        default: .unknown
        }
    }

    enum StatusCategory {
        case informational, success, redirect, clientError, serverError, unknown
    }

    /// What the status badge says about a response that never arrived (status 0); nil for one
    /// that did. `statusText` holds the details. Read from fields history keeps, so older
    /// entries get it too: a pre-request script that stopped the send leaves its report, with
    /// an error unless it skipped the request, and post-response scripts don't run on status 0.
    var failureTitle: String? {
        guard statusCode == 0 else { return nil }
        if scriptReport?.skippedRequest == true { return "Request Skipped" }
        if scriptReport?.errors.isEmpty == false { return "Script Error" }
        return "Connection Failure"
    }
}
