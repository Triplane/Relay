import Foundation

/// Where each entity of a workspace lives in its folder, and how file names are chosen.
///
/// ```
/// relay-workspace.json
/// environments/<slug>.json
/// collections/<slug>/collection.json
/// collections/<slug>/<request slug>.json
/// collections/<slug>/<folder slug>/folder.json
/// ```
///
/// Names are kebab-case ASCII slugs of the entity's name. Siblings compare without case (APFS is
/// case-insensitive) and a clash gets a numeric suffix. An entity keeps the name it was loaded or
/// last saved with until it's renamed in Relay, so a file renamed by hand stays where it is.
nonisolated enum WorkspaceFileLayout {
    static let workspaceFile = "relay-workspace.json"
    static let environmentsDirectory = "environments"
    static let collectionsDirectory = "collections"
    static let collectionFile = "collection.json"
    static let folderFile = "folder.json"
    static let fileExtension = "json"
    static let maximumSlugLength = 64

    /// Stems no request may take inside a collection: they'd read as a collection's or folder's
    /// own document.
    static let reservedRequestStems: Set<String> = ["collection", "folder"]

    /// What an entity was last loaded or saved as, so the next save can keep its file name and its
    /// `order` unless they need to change.
    struct Record: Hashable, Sendable {
        /// The file name without `.json`, or the directory name.
        var component: String
        /// The entity's name when it got `component`.
        var name: String
        var order: Int?
    }

    // MARK: - Slugs

    /// `List Refunds` → `list-refunds`: folded to ASCII and lowercased, with every run of other
    /// characters (`/`, `:`, dots and spaces included) turned into one hyphen and none at either
    /// end, capped at `maximumSlugLength`.
    static func slug(_ name: String, fallback: String) -> String {
        let ascii = name.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? name
        var slug = ""
        var pendingHyphen = false
        for scalar in ascii.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if pendingHyphen, !slug.isEmpty { slug.append("-") }
                pendingHyphen = false
                slug.unicodeScalars.append(scalar)
            } else {
                pendingHyphen = true
            }
        }
        if slug.count > maximumSlugLength {
            slug = String(slug.prefix(maximumSlugLength))
            while slug.hasSuffix("-") { slug.removeLast() }
        }
        return slug.isEmpty ? fallback : slug
    }

    // MARK: - Sibling Names

    /// A sibling to name: its id, its current name and the slug to fall back to.
    struct Sibling {
        var id: UUID
        var name: String
        var fallback: String
    }

    /// Names for one directory's siblings of one kind (files or directories). A sibling whose name
    /// hasn't changed since `previous` keeps its component, so saving never renames a file by
    /// itself; the rest get their slug, suffixed `-2`, `-3`… past any clash with a sibling or a
    /// `reserved` stem.
    static func names(for siblings: [Sibling], previous: [UUID: Record], reserved: Set<String> = []) -> [UUID: String] {
        var taken = Set(reserved.map { $0.lowercased() })
        var result: [UUID: String] = [:]
        var fresh: [Sibling] = []
        for sibling in siblings {
            if let record = previous[sibling.id], record.name == sibling.name,
               isUsableComponent(record.component), taken.insert(record.component.lowercased()).inserted {
                result[sibling.id] = record.component
            } else {
                fresh.append(sibling)
            }
        }
        for sibling in fresh {
            let base = slug(sibling.name, fallback: sibling.fallback)
            var candidate = base
            var suffix = 2
            while !taken.insert(candidate.lowercased()).inserted {
                candidate = "\(base)-\(suffix)"
                suffix += 1
            }
            result[sibling.id] = candidate
        }
        return result
    }

    /// Whether a component read from disk can be written back as is: not hidden, and a single
    /// path component.
    private static func isUsableComponent(_ component: String) -> Bool {
        !component.isEmpty && !component.hasPrefix(".") && !component.contains("/") && !component.contains(":")
    }

    // MARK: - Order

    /// `order` values for siblings in their new sequence, keeping as many of their previous values
    /// as stay in increasing order, so moving one sibling usually rewrites only its file. Gaps are
    /// filled between the kept neighbours; when there's no room, every sibling is renumbered from 0.
    static func orders(previous: [Int?]) -> [Int] {
        let kept = longestIncreasingRun(previous)
        var result = [Int?](repeating: nil, count: previous.count)
        for index in kept { result[index] = previous[index] }

        var index = 0
        while index < result.count {
            guard result[index] == nil else { index += 1; continue }
            var end = index
            while end < result.count, result[end] == nil { end += 1 }
            let count = end - index
            let lower = index > 0 ? result[index - 1] : nil
            let upper = end < result.count ? result[end] : nil
            let start: Int
            switch (lower, upper) {
            case (nil, nil): start = 0
            case (let lower?, nil): start = lower + 1
            case (nil, let upper?): start = upper - count
            case (let lower?, let upper?):
                guard upper - lower - 1 >= count else { return Array(previous.indices) }
                start = lower + 1
            }
            for offset in 0..<count { result[index + offset] = start + offset }
            index = end
        }
        return result.map { $0! }
    }

    /// Indices of the longest strictly increasing subsequence of the non-nil values, earliest
    /// first.
    private static func longestIncreasingRun(_ values: [Int?]) -> [Int] {
        let present = values.indices.filter { values[$0] != nil }
        guard !present.isEmpty else { return [] }
        var tails: [Int] = []
        var predecessor = [Int: Int]()
        for index in present {
            let value = values[index]!
            var low = 0, high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if values[tails[mid]]! < value { low = mid + 1 } else { high = mid }
            }
            if low > 0 { predecessor[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var run: [Int] = []
        var current: Int? = tails.last
        while let index = current {
            run.append(index)
            current = predecessor[index]
        }
        return run.reversed()
    }

    // MARK: - Paths

    /// Whether a relative path is somewhere a document can be: the workspace document, or under
    /// `environments/` or `collections/`. Everything else in the folder is never read or touched.
    static func isDocumentLocation(_ path: String) -> Bool {
        path == workspaceFile
            || path.hasPrefix(environmentsDirectory + "/")
            || path.hasPrefix(collectionsDirectory + "/")
    }

    static func join(_ components: String...) -> String {
        join(components)
    }

    static func join(_ components: [String]) -> String {
        components.filter { !$0.isEmpty }.joined(separator: "/")
    }

    static func file(_ stem: String, in directory: String) -> String {
        join(directory, "\(stem).\(fileExtension)")
    }
}
