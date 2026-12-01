import Foundation

nonisolated extension Array where Element == KeyValuePair {
    /// The index of the row a script's `key` refers to: the last enabled row with that key, which is
    /// the one variable resolution uses.
    func scriptRowIndex(forKey key: String) -> Int? {
        lastIndex { $0.enabled && $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == key }
    }

    /// The rows with `key` set to `value`: the effective row keeps its id, description and secret
    /// flag (a secret without a value on this Mac gets this one), and a new enabled row is appended
    /// when there's none.
    func upsertingScriptValue(key: String, value: String) -> [KeyValuePair] {
        var rows = self
        if let index = rows.scriptRowIndex(forKey: key) {
            rows[index].value = value
        } else {
            rows.append(KeyValuePair(key: key, value: value))
        }
        return rows
    }

    /// The rows without any enabled row for `key`. Disabled rows are left alone, as they don't
    /// take part in resolution.
    func removingScriptValue(key: String) -> [KeyValuePair] {
        filter { !($0.enabled && $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == key) }
    }
}

/// Undo for variable tables that scripts also write to.
nonisolated enum VariableRows {
    /// Reverts an edit that changed `original` into `applied`, keeping anything changed since.
    ///
    /// Undo used to restore the whole table, so undoing a manual edit after a script had set a value
    /// silently dropped it. Rows are matched by id: a row the edit changed is restored only while
    /// it's still exactly what the edit left, rows the edit added are removed only while untouched,
    /// rows it deleted come back, and rows added since (by scripts) are kept.
    static func revert(current: [KeyValuePair], applied: [KeyValuePair], original: [KeyValuePair]) -> [KeyValuePair] {
        // Nothing changed since the edit: restore exactly, order included.
        if current == applied { return original }

        let currentById = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let appliedById = Dictionary(applied.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let originalIds = Set(original.map(\.id))

        var result: [KeyValuePair] = []
        for row in original {
            if let now = currentById[row.id] {
                // Still there: restore it unless something changed it after the edit.
                result.append(now == appliedById[row.id] ? row : now)
            } else if appliedById[row.id] != nil {
                // The edit kept it and it was removed later: leave it removed.
                continue
            } else {
                // The edit deleted it: bring it back.
                result.append(row)
            }
        }
        for row in current where !originalIds.contains(row.id) {
            // Added by the edit and untouched since: undo removes it. Otherwise it's newer work.
            if let added = appliedById[row.id], added == row { continue }
            result.append(row)
        }
        return result
    }
}
