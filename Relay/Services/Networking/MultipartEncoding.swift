import Foundation

/// Text that goes into a multipart/form-data part's headers. Part names come from the user after
/// variable resolution, and file names from disk, so either can hold a quote or a line break that
/// would otherwise end the parameter, add a header, or end the part early.
nonisolated enum MultipartEncoding {
    /// A `name` or `filename` parameter's value, to go between double quotes. Escaped as the
    /// WHATWG multipart/form-data algorithm (and RFC 7578 §4.2) does: `"`, CR and LF are
    /// percent-encoded, and nothing else changes.
    static func quotedParameter(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        // Unicode scalars, so a CRLF pair (one Character) is escaped as both its halves.
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": result += "%22"
            case "\r": result += "%0D"
            case "\n": result += "%0A"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// A header value with CR and LF removed, so it stays one header line.
    static func headerValue(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { $0 != "\r" && $0 != "\n" }))
    }
}
