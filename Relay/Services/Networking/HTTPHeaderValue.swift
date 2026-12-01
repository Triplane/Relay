import Foundation

nonisolated enum HTTPHeaderValue {
    /// `text` as an RFC 9110 quoted-string: in double quotes, with `\` and `"` escaped by a
    /// backslash. Digest, OAuth 1 and Hawk parameters use it. Multipart names don't: browsers
    /// percent-encode those (`MultipartEncoding.quotedParameter`).
    static func quotedString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
