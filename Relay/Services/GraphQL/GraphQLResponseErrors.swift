import Foundation

/// The `errors` a GraphQL response carries, which usually arrive with HTTP status 200. Pure, so
/// it's unit-tested.
nonisolated enum GraphQLResponseErrors {
    struct Entry: Equatable, Sendable {
        var message: String
        /// The response path the error belongs to, such as "hero.friends[0].name"; nil for a
        /// request error.
        var path: String?
    }

    /// Bodies larger than this aren't parsed; a response that big is data, not an error report.
    static let maximumBytes = 8 * 1024 * 1024

    /// The errors in a response body, or empty when it isn't a GraphQL response with errors.
    static func parse(_ data: Data) -> [Entry] {
        guard !data.isEmpty, data.count <= maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errors = object["errors"] as? [Any] else { return [] }
        return errors.map { error in
            guard let error = error as? [String: Any] else {
                return Entry(message: String(describing: error))
            }
            let message = (error["message"] as? String) ?? "Unknown error"
            return Entry(message: message, path: (error["path"] as? [Any]).flatMap(formatPath))
        }
    }

    private static func formatPath(_ path: [Any]) -> String? {
        var text = ""
        for segment in path {
            if let index = segment as? Int {
                text += "[\(index)]"
            } else if let name = segment as? String {
                text += text.isEmpty ? name : ".\(name)"
            }
        }
        return text.isEmpty ? nil : text
    }
}
