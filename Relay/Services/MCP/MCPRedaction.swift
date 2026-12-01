import Foundation

/// Takes secrets out of what tools hand to a model. Pure: `MCPToolHost` gathers the values to hide
/// (`redaction(for:)`), and this replaces them.
///
/// It's best-effort. It knows the values Relay holds and the names secrets usually go by, so a
/// secret that's neither, in a response body say, still gets through.
nonisolated struct MCPRedaction: Sendable {
    /// Replaces a hidden value. `update_request` reads it as "keep what's there".
    static let placeholder = "[redacted]"
    /// Replaces an auth credential in a request's description.
    static let secretPlaceholder = "[secret]"
    /// Shorter values would match ordinary text, so they're hidden only where one is a whole value.
    static let minimumSecretLength = 6

    /// Values hidden wherever they appear, each at least `minimumSecretLength` long.
    private let values: Set<String>
    /// Values the user declared secret, of any length, hidden where one is a whole JSON string or
    /// a whole header, query or form value.
    private let wholeValues: Set<String>
    /// `values` as one alternation, longest first, so where two start together the longer wins.
    private let pattern: NSRegularExpression?
    /// Whether one value can start inside another and run past its end, which `scrub` then looks
    /// for. Rare, and checked once here, because looking costs a search per character matched.
    private let valuesOverlap: Bool

    /// `secrets` are hidden wherever they appear, once long enough not to match ordinary text.
    /// `declaredSecrets` (secret variables' values and auth credentials) are too, and are also
    /// hidden whole at any length.
    init(secrets: some Sequence<String>, declaredSecrets: some Sequence<String> = [String]()) {
        var values = Set<String>()
        let wholeValues = Set(declaredSecrets.filter { !$0.isEmpty })
        for secret in Array(secrets) + Array(wholeValues) where secret.count >= Self.minimumSecretLength {
            values.insert(secret)
            // A value sent in a URL or form is percent-encoded.
            if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != secret {
                values.insert(encoded)
            }
        }
        self.init(values: values, wholeValues: wholeValues)
    }

    private init(values: Set<String>, wholeValues: Set<String>) {
        self.values = values
        self.wholeValues = wholeValues
        let alternation = values.sorted { ($0.utf16.count, $0) > ($1.utf16.count, $1) }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        pattern = alternation.isEmpty ? nil : try? NSRegularExpression(pattern: alternation)
        valuesOverlap = Self.overlap(values)
    }

    private static func overlap(_ values: Set<String>) -> Bool {
        let units = values.map { Array($0.utf16) }.filter { !$0.isEmpty }
        let byFirstUnit = Dictionary(grouping: units) { $0[0] }
        for value in units {
            for start in value.indices.dropFirst() {
                let tail = value[start...]
                for other in byFirstUnit[value[start]] ?? [] where other.count > tail.count && other.starts(with: tail) {
                    return true
                }
            }
        }
        return false
    }

    /// This redaction, also hiding `secrets` wherever they appear.
    func adding(_ secrets: some Sequence<String>) -> MCPRedaction {
        let added = MCPRedaction(secrets: secrets).values
        guard !added.isSubset(of: values) else { return self }
        return MCPRedaction(values: values.union(added), wholeValues: wholeValues)
    }

    /// `text` with every known secret in it replaced, in one pass. Where secrets overlap, one
    /// placeholder covers them all.
    func scrub(_ text: String) -> String {
        guard !values.isEmpty, !text.isEmpty else { return text }
        guard let pattern else {
            // Escaped literals always compile; should ICU refuse anyway, hide them one at a time.
            return values.sorted { $0.count > $1.count }.reduce(text) { $0.replacingOccurrences(of: $1, with: Self.placeholder) }
        }
        let source = text as NSString
        let length = source.length
        var output = ""
        var copied = 0
        while copied < length, let match = pattern.firstMatch(in: text, range: NSRange(location: copied, length: length - copied)) {
            // The search resumes after a match, so a secret starting inside it and running past
            // its end would otherwise show its tail.
            var end = NSMaxRange(match.range)
            var inner = match.range.location + 1
            while valuesOverlap, inner < end {
                if let overlap = pattern.firstMatch(in: text, options: .anchored, range: NSRange(location: inner, length: length - inner)) {
                    end = max(end, NSMaxRange(overlap.range))
                }
                inner += 1
            }
            output += source.substring(with: NSRange(location: copied, length: match.range.location - copied))
            output += Self.placeholder
            copied = end
        }
        guard !output.isEmpty else { return text }
        return output + source.substring(from: copied)
    }

    /// `value` with known secrets replaced in every string, whole declared secrets hidden, and the
    /// values of keys that usually hold a secret hidden.
    func scrub(_ value: JSONValue) -> JSONValue {
        scrub(value, insideStrings: true)
    }

    /// With `insideStrings` false, only whole values and sensitive keys are hidden: the caller has
    /// already scrubbed the text the strings came from.
    private func scrub(_ value: JSONValue, insideStrings: Bool) -> JSONValue {
        switch value {
        case .string(let text):
            if wholeValues.contains(text) { return .string(Self.placeholder) }
            return insideStrings ? .string(scrub(text)) : value
        case .array(let items):
            return .array(items.map { scrub($0, insideStrings: insideStrings) })
        case .object(let object):
            var result: [String: JSONValue] = [:]
            for (key, item) in object {
                if Self.isSensitiveJSONKey(key), case .string(let text) = item, !text.isEmpty {
                    result[key] = .string(Self.placeholder)
                } else {
                    result[key] = scrub(item, insideStrings: insideStrings)
                }
            }
            return .object(result)
        default:
            return value
        }
    }

    /// JSON text with secrets hidden, parsed once, keeping the author's formatting unless a key or
    /// a whole value had to be masked. Text that doesn't parse, such as JSON holding unquoted
    /// `{{tokens}}`, is scrubbed as text.
    func scrubJSONText(_ text: String) -> String {
        let scrubbedText = scrub(text)
        guard let parsed = try? JSONValue.decode(Data(scrubbedText.utf8)) else { return scrubbedText }
        // Without a backslash every string reads as it's written, so the text pass reached them
        // all; an escape could spell a secret the text pass couldn't see.
        let scrubbed = scrub(parsed, insideStrings: scrubbedText.contains("\\"))
        return scrubbed == parsed ? scrubbedText : scrubbed.encodedString(pretty: true)
    }

    /// A header, query or form row's value as a model may see it.
    func value(of name: String, _ value: String) -> String {
        if Self.isSensitiveName(name), !value.isEmpty, !Self.holdsOnlyReferences(value) {
            return Self.placeholder
        }
        if wholeValues.contains(value) {
            return Self.placeholder
        }
        return scrub(value)
    }

    /// The fields of an auth level: credentials shown only as the variables they refer to.
    static func describing(_ policy: AuthPolicy) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        policy.forEachField { field, value in
            guard !value.isEmpty else { return }
            let isHidden = field.kind == .secret && !WorkspaceSecrets.isReference(value)
            fields[field.name] = .string(isHidden ? secretPlaceholder : value)
        }
        return fields
    }

    static func isSensitiveName(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return FieldCipher.isSensitiveHeader(lowered)
            || sensitiveNameFragments.contains { lowered.contains($0) }
    }

    /// Whether a value is only variable references, perhaps after an auth scheme, as in
    /// `Bearer {{token}}`: it says nothing secret itself.
    static func holdsOnlyReferences(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        guard VariableResolver.pattern.firstMatch(in: value, range: range) != nil else { return false }
        var remainder = VariableResolver.pattern.stringByReplacingMatches(in: value, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["bearer", "basic", "token"] where remainder.lowercased() == scheme {
            remainder = ""
        }
        return !remainder.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    private static let sensitiveNameFragments = [
        "token", "secret", "api-key", "api_key", "apikey", "authorization", "x-auth", "auth-",
        "cookie", "session", "signature", "password",
    ]

    private static func isSensitiveJSONKey(_ key: String) -> Bool {
        let normalized = key.lowercased().filter { $0 != "_" && $0 != "-" }
        return sensitiveJSONKeys.contains(normalized)
    }

    private static let sensitiveJSONKeys: Set<String> = [
        "accesstoken", "refreshtoken", "idtoken", "token", "authorization", "password", "passwd",
        "secret", "clientsecret", "apikey", "sessionid", "privatekey",
    ]
}
