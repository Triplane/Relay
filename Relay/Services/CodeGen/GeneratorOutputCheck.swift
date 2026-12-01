import Foundation

/// Spots the mistakes a generator makes most often, from its output alone. Pure.
///
/// A test run only fails when the script throws or returns something other than a string, so
/// output such as `Bytes::from("undefined")` would otherwise pass. These are warnings, not errors:
/// each check is a heuristic, kept narrow enough that Relay's built-in generators raise none on the
/// sample requests (`GeneratorOutputCheckTests`).
nonisolated enum GeneratorOutputCheck {
    /// The text that stands in for a credential an agent isn't shown. A generator that tests for one
    /// only ever sees it in an agent's test run: the user's export gets the real value.
    static let placeholders = [MCPRedaction.placeholder, ExportRequest.Auth.redactedValue]

    static func warnings(code: String, request: ExportRequest, language: String) -> [String] {
        var warnings: [String] = []
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ["The output is empty."]
        }
        let input = (try? JSONEncoder().encode(request)).map { String(decoding: $0, as: UTF8.self) } ?? ""

        // JavaScript's own text for a value that was never set. Only flagged when the request
        // doesn't hold the same text, and for JavaScript output only in quotes, where a real
        // `undefined` wouldn't be.
        let isJavaScript = ["javascript", "typescript", "js", "ts"].contains(language.lowercased())
        let jsArtifacts: [(text: String, reason: String)] = [
            ("[object Object]", "an object was turned into a string where a field of it was meant"),
            ("NaN", "a number was computed from something that isn't one")
        ]
        if !input.contains("undefined") {
            let quoted = ["\"undefined\"", "'undefined'", "`undefined`"].contains { code.contains($0) }
            if quoted || (!isJavaScript && containsWord("undefined", in: code)) {
                warnings.append("The output contains “undefined”: the generator read a field the request doesn't have. Check the field names against the request model in create_generator's description.")
            }
        }
        for artifact in jsArtifacts where !input.contains(artifact.text) && containsWord(artifact.text, in: code) {
            warnings.append("The output contains “\(artifact.text)”: \(artifact.reason).")
        }

        // A join on '\\n' rather than '\n' puts the whole program on one line.
        let lineCount = trimmed.split(separator: "\n", omittingEmptySubsequences: false).count
        let escapedNewlines = code.components(separatedBy: "\\n").count - 1
        if lineCount <= 2, escapedNewlines >= 3, !request.body.containsEscapedNewlines {
            warnings.append("The output is on \(lineCount == 1 ? "one line" : "two lines") but contains \(escapedNewlines) literal “\\n” sequences: the lines are probably joined with an escaped '\\\\n' rather than '\\n'.")
        }

        if let host = request.urlParts.host.nonEmpty, !code.contains(host), !code.contains(request.url) {
            warnings.append("The output doesn't contain the request's host (\(host)).")
        }

        if request.kind == .http, request.method != "GET",
           code.range(of: request.method, options: .caseInsensitive) == nil {
            warnings.append("The output doesn't mention the request's method (\(request.method)).")
        }

        if let missing = missingBody(request.body, in: code) {
            warnings.append(missing)
        }
        return warnings
    }

    /// Warnings about the source itself: comparisons with a placeholder only ever match in an
    /// agent's test run.
    static func sourceWarnings(_ source: String) -> [String] {
        placeholders.filter { source.contains($0) }.map { placeholder in
            "The source mentions “\(placeholder)”, which stands in for a value the agent isn't shown. The user's export gets the real value, so code that tests for it never runs."
        }
    }

    // MARK: - Helpers

    /// A note when none of a body's content reaches the output, or nil.
    private static func missingBody(_ body: ExportRequest.Body, in code: String) -> String? {
        let samples: [String]
        switch body.type {
        case .form:
            samples = (body.params ?? []).flatMap { [$0.name, $0.value] }
        case .multipart:
            samples = (body.parts ?? []).map(\.name)
        case .none:
            return nil
        case .json, .raw:
            samples = [body.text ?? ""]
        }
        let words = Set(samples.flatMap(distinctiveWords))
        guard !words.isEmpty, !words.contains(where: { code.contains($0) }) else { return nil }
        return "The request has a \(body.type.rawValue) body, but none of it appears in the output. For json, raw and form bodies the serialized text is req.body.text; form fields are req.body.params and multipart parts req.body.parts."
    }

    /// Runs of letters and digits long enough not to appear by chance, which survive any escaping.
    private static func distinctiveWords(_ text: String) -> [String] {
        text.split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
            .filter { $0.count >= 4 }
    }

    private static func containsWord(_ word: String, in text: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: word, range: searchRange) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            let isBoundary = { (character: Character?) in character.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true }
            if isBoundary(before), isBoundary(after) { return true }
            searchRange = range.upperBound..<text.endIndex
        }
        return false
    }
}

private nonisolated extension ExportRequest.Body {
    /// Whether the body's own text holds a backslash-n, which would reach the output legitimately.
    var containsEscapedNewlines: Bool {
        (text ?? "").contains("\\n")
    }
}
