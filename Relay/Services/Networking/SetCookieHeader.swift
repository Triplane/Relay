import Foundation

/// Splits `Set-Cookie` headers that `HTTPURLResponse` has joined with commas. Cookies' `Expires`
/// dates contain commas too ("Wed, 21 Oct 2037 …"), so a comma only separates two cookies when
/// what follows it starts a new `name=value`: a token with no spaces, then `=`.
nonisolated enum SetCookieHeader {
    static func split(_ joined: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var index = joined.startIndex
        while index < joined.endIndex {
            let character = joined[index]
            if character == ",", startsCookie(joined[joined.index(after: index)...]) {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
            index = joined.index(after: index)
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts.filter { !$0.isEmpty }
    }

    /// The cookies a response's `Set-Cookie` headers set, each parsed on its own.
    static func cookies(from response: HTTPURLResponse, for url: URL) -> [HTTPCookie] {
        guard let joined = response.value(forHTTPHeaderField: "Set-Cookie") else { return [] }
        return split(joined).flatMap { HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": $0], for: url) }
    }

    private static func startsCookie(_ rest: Substring) -> Bool {
        let trimmed = rest.drop { $0 == " " || $0 == "\t" }
        guard let equals = trimmed.firstIndex(of: "=") else { return false }
        let name = trimmed[..<equals]
        return !name.isEmpty && !name.contains { $0 == " " || $0 == ";" || $0 == "," || $0 == "\t" }
    }
}
