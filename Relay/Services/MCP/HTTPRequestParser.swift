import Foundation

/// An incremental HTTP/1.1 request parser: call it with everything received so far, and it says
/// whether a full request is there yet. Supports `Content-Length` bodies only — MCP clients don't
/// send chunked requests.
nonisolated enum HTTPRequestParser {
    struct Limits: Sendable {
        var maxHeaderBytes = 32 * 1024
        var maxHeaderCount = 100
        var maxBodyBytes = 4 * 1024 * 1024
    }

    enum Outcome: Sendable {
        case needMoreData
        /// A complete request, and how many bytes of the buffer it used.
        case request(HTTPRequest, consumed: Int)
        case failure(status: Int, reason: String)
    }

    private static let headerTerminator = Data("\r\n\r\n".utf8)

    static func parse(_ buffer: Data, limits: Limits = Limits()) -> Outcome {
        guard let terminator = buffer.range(of: headerTerminator) else {
            if buffer.count > limits.maxHeaderBytes {
                return .failure(status: 431, reason: "Request headers are too large.")
            }
            return .needMoreData
        }

        let headerLength = terminator.lowerBound - buffer.startIndex
        guard headerLength <= limits.maxHeaderBytes else {
            return .failure(status: 431, reason: "Request headers are too large.")
        }
        guard let head = String(data: buffer[buffer.startIndex..<terminator.lowerBound], encoding: .utf8) else {
            return .failure(status: 400, reason: "Request headers are not valid UTF-8.")
        }

        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3,
              !requestLine[0].isEmpty, !requestLine[1].isEmpty,
              requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0" else {
            return .failure(status: 400, reason: "Malformed request line.")
        }

        guard lines.count <= limits.maxHeaderCount else {
            return .failure(status: 431, reason: "Too many request headers.")
        }

        var headers: [String: String] = [:]
        var contentLength: Int?
        for line in lines {
            // Obsolete line folding is a request-smuggling vector; RFC 9112 allows rejecting it.
            guard let first = line.first, first != " ", first != "\t",
                  let colon = line.firstIndex(of: ":") else {
                return .failure(status: 400, reason: "Malformed header line.")
            }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, !name.contains(" ") else {
                return .failure(status: 400, reason: "Malformed header name.")
            }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            if name == "content-length" {
                guard let length = Int(value), length >= 0, String(length) == value else {
                    return .failure(status: 400, reason: "Invalid Content-Length.")
                }
                if let contentLength, contentLength != length {
                    return .failure(status: 400, reason: "Conflicting Content-Length headers.")
                }
                contentLength = length
            }
            headers[name] = value
        }

        if headers["transfer-encoding"] != nil {
            return .failure(status: 501, reason: "Transfer-Encoding is not supported; send a Content-Length.")
        }

        let method = String(requestLine[0])
        let bodyLength: Int
        if let contentLength {
            bodyLength = contentLength
        } else if method == "POST" || method == "PUT" || method == "PATCH" {
            return .failure(status: 411, reason: "A Content-Length header is required.")
        } else {
            bodyLength = 0
        }

        guard bodyLength <= limits.maxBodyBytes else {
            return .failure(status: 413, reason: "The request body is too large.")
        }

        let bodyStart = terminator.upperBound
        let available = buffer.endIndex - bodyStart
        guard available >= bodyLength else { return .needMoreData }

        let body = Data(buffer[bodyStart..<(bodyStart + bodyLength)])
        let request = HTTPRequest(
            method: method,
            target: String(requestLine[1]),
            version: String(requestLine[2]),
            headers: headers,
            body: body
        )
        return .request(request, consumed: (bodyStart - buffer.startIndex) + bodyLength)
    }
}
