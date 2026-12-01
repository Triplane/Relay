import Foundation

/// A parsed spec plus the import's running list of warnings. Resolves local `$ref`s; external
/// references can't be followed (the sandbox only grants access to the one chosen file), so they
/// resolve to nothing and are reported once each.
nonisolated final class OpenAPIDocument {
    let root: DocumentValue
    private var warningList = ConversionWarnings()
    var warnings: [ImportWarning] { warningList.warnings }

    init(root: DocumentValue) {
        self.root = root
    }

    func warn(_ warning: ConversionWarning) {
        warningList.warn(warning)
    }

    /// Follows a chain of `$ref`s to the referenced value. Returns nil for broken, external or
    /// circular references.
    func resolve(_ value: DocumentValue?) -> DocumentValue? {
        var current = value
        var seen: Set<String> = []
        while let reference = current?["$ref"]?.stringValue {
            guard seen.insert(reference).inserted, seen.count <= 32 else {
                warn(.circularReference(reference))
                return nil
            }
            current = lookup(reference)
            if current == nil { return nil }
        }
        return current
    }

    /// Looks up a single reference without following further `$ref`s.
    func lookup(_ reference: String) -> DocumentValue? {
        guard reference.hasPrefix("#") else {
            warn(.externalReference(reference))
            return nil
        }

        var current: DocumentValue? = root
        let pointer = reference.dropFirst()
        guard !pointer.isEmpty else { return root }
        guard pointer.hasPrefix("/") else {
            warn(.nonPointerReference(reference))
            return nil
        }

        for rawSegment in pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let segment = (String(rawSegment).removingPercentEncoding ?? String(rawSegment))
                .replacingOccurrences(of: "~1", with: "/")
                .replacingOccurrences(of: "~0", with: "~")
            switch current {
            case .object(let object):
                current = object[segment]
            case .array(let array):
                current = Int(segment).flatMap { array.indices.contains($0) ? array[$0] : nil }
            default:
                current = nil
            }
            if current == nil { break }
        }

        if current == nil {
            warn(.missingReference(reference))
        }
        return current
    }
}
