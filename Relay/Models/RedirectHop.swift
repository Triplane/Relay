import Foundation

/// One redirect a send followed on its way to the final response: the request that was
/// redirected, the 3xx answer, and where it led.
nonisolated struct RedirectHop: Codable, Hashable, Sendable {
    /// The redirected request's method and URL.
    var method: String
    var url: String
    var statusCode: Int
    /// The 3xx response's headers, `Location` and `Set-Cookie` included.
    var headers: [KeyValuePair]
    /// The next request's method and URL: `Location` resolved against `url`, and a POST turned
    /// into a GET by a 301, 302 or 303.
    var nextMethod: String
    var location: String
    /// This hop's stages, from its fetch starting to its response ending. Zero when URLSession
    /// reported no metrics for it.
    var timing: ResponseTiming

    init(
        method: String,
        url: String,
        statusCode: Int,
        headers: [KeyValuePair] = [],
        nextMethod: String,
        location: String,
        timing: ResponseTiming = ResponseTiming()
    ) {
        self.method = method
        self.url = url
        self.statusCode = statusCode
        self.headers = headers
        self.nextMethod = nextMethod
        self.location = location
        self.timing = timing
    }
}
