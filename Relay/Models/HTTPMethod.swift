import AppKit
import SwiftUI

/// An HTTP request method. The seven standard verbs are static constants; any other RFC 9110
/// token (PROPFIND, PURGE, QUERY, …) is a custom method. Methods are stored uppercased, and
/// encode as a single string so on-disk JSON is unchanged from the old closed enum.
nonisolated struct HTTPMethod: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    let rawValue: String

    static let get = HTTPMethod(standard: "GET")
    static let post = HTTPMethod(standard: "POST")
    static let put = HTTPMethod(standard: "PUT")
    static let patch = HTTPMethod(standard: "PATCH")
    static let delete = HTTPMethod(standard: "DELETE")
    static let head = HTTPMethod(standard: "HEAD")
    static let options = HTTPMethod(standard: "OPTIONS")

    /// The methods offered in pickers and settings, in display order.
    static let standard: [HTTPMethod] = [.get, .post, .put, .patch, .delete, .head, .options]

    static let maximumLength = 32

    /// Uppercases `rawValue`, then accepts it only if it is a valid method Relay can send.
    init?(rawValue: String) {
        let normalized = rawValue.uppercased()
        guard Self.validationMessage(for: normalized) == nil else { return nil }
        self.rawValue = normalized
    }

    private init(standard rawValue: String) {
        self.rawValue = rawValue
    }

    var id: String { rawValue }

    var isStandard: Bool { Self.standard.contains(self) }

    var allowsRequestBody: Bool {
        !["GET", "HEAD", "TRACE"].contains(rawValue)
    }

    var color: Color {
        Color(nsColor: nsColor)
    }

    var nsColor: NSColor {
        switch rawValue {
        case "GET": .systemGreen
        case "POST": .systemBlue
        case "PUT": .systemOrange
        case "PATCH": .systemPurple
        case "DELETE": .systemRed
        case "HEAD", "OPTIONS", "TRACE": .systemGray
        default: .systemTeal
        }
    }

    var shortLabel: String {
        switch rawValue {
        case "PATCH": "PTCH"
        case "DELETE": "DEL"
        case "OPTIONS": "OPT"
        default: String(rawValue.prefix(4))
        }
    }

    /// Why `input` can't be used as a method, or nil if it can. Case is ignored.
    static func validationMessage(for input: String) -> String? {
        if input.isEmpty {
            return "Enter a method name."
        }
        if input.count > maximumLength {
            return "Methods can be at most \(maximumLength) characters."
        }
        if !input.unicodeScalars.allSatisfy(isTokenCharacter) {
            return "Methods can only contain letters, digits and !#$%&'*+-.^_`|~."
        }
        if input.uppercased() == "CONNECT" {
            return "CONNECT opens a proxy tunnel, which Relay can't send."
        }
        return nil
    }

    /// RFC 9110 `tchar`.
    private static func isTokenCharacter(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9":
            return true
        default:
            return "!#$%&'*+-.^_`|~".unicodeScalars.contains(scalar)
        }
    }
}
