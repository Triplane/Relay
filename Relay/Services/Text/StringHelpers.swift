import Foundation

nonisolated extension String {
    /// Nil for an empty string, for `??` chains and `compactMap`.
    var nonEmpty: String? { isEmpty ? nil : self }
}

nonisolated enum ListText {
    /// Names for a warning or note: "a", "a and b", "a, b and c", and past five
    /// "a, b, c, d, e and 3 more".
    static func listed(_ names: [String], limit: Int = 5) -> String {
        guard names.count > limit else {
            guard names.count > 1 else { return names.first ?? "" }
            return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        return names.prefix(limit).joined(separator: ", ") + " and \(names.count - limit) more"
    }
}
