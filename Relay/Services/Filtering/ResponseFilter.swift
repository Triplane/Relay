import Foundation

/// Narrows a response body to what a JSONPath expression (JSON) or an XPath expression (XML and
/// HTML) selects, as the response inspector's filter bar shows it. Pure and safe off the main
/// actor; `apply` checks for cancellation as it goes.
nonisolated enum ResponseFilter {
    enum Kind: Equatable, Sendable {
        case jsonPath
        case xPath(isHTML: Bool)

        /// The filter field's placeholder, an example expression.
        var prompt: String {
            switch self {
            case .jsonPath: "path.to.property"
            case .xPath: "/path/to/element"
            }
        }

        /// The filter field's accessibility label, which says what the placeholder shows.
        var fieldLabel: String {
            switch self {
            case .jsonPath: "JSONPath Filter"
            case .xPath: "XPath Filter"
            }
        }
    }

    /// What a filter shows: the selected values as text.
    struct Output: Sendable, Equatable {
        let text: String
        let language: CodeLanguage
        /// How many values the expression selected.
        let count: Int
    }

    struct Failure: Error, Sendable, Equatable {
        let message: String
        /// Whether the expression failed only because it isn't finished (`$.a.`, `//a[`), so the
        /// filter bar can hold the message back while it's being typed.
        var isIncomplete = false
    }

    /// The output is cut off past this, as `$..*` on a large document repeats every value at each
    /// level it's nested in.
    static let maximumOutputBytes = 16 * 1024 * 1024

    /// The filter that suits the response's body, or nil for a body that can't be filtered.
    static func kind(for response: HTTPResponseModel) -> Kind? {
        guard !response.bodyData.isEmpty else { return nil }
        if response.isHTML { return .xPath(isHTML: true) }
        if response.isXML { return .xPath(isHTML: false) }
        if response.isJSON { return .jsonPath }
        // A body sent without a JSON content type that starts like JSON.
        let first = response.bodyData.prefix(1024).first { ![0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF].contains($0) }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[") ? .jsonPath : nil
    }

    /// The body narrowed by `expression`, a failure saying why it couldn't be, or nil if the
    /// current task is cancelled first.
    static func apply(_ expression: String, kind: Kind, to body: Data) -> Result<Output, Failure>? {
        switch kind {
        case .jsonPath: applyJSONPath(expression, to: body)
        case .xPath(let isHTML): applyXPath(expression, to: body, isHTML: isHTML)
        }
    }

    // MARK: JSONPath

    private static func applyJSONPath(_ expression: String, to body: Data) -> Result<Output, Failure>? {
        let path: JSONPath
        do {
            path = try JSONPath(expression)
        } catch {
            return .failure(Failure(message: error.summary, isIncomplete: error.isIncomplete))
        }

        let document: JSONDocument
        do {
            document = try JSONDocument(data: body)
        } catch .cancelled {
            return nil
        } catch .tooDeep {
            return .failure(Failure(message: "The body is nested too deeply to filter."))
        } catch {
            return .failure(Failure(message: "The body isn’t valid JSON."))
        }

        let nodes = path.evaluate(document.root)
        guard !Task.isCancelled else { return nil }

        // A query naming one value shows it; anything else shows the list it selected.
        let text: String
        if path.isSingular, nodes.count == 1 {
            text = document.text(of: nodes[0])
        } else {
            var bytes: [UInt8] = [UInt8(ascii: "[")]
            for (index, node) in nodes.enumerated() {
                if index > 0 { bytes.append(UInt8(ascii: ",")) }
                bytes.append(contentsOf: document.bytes[node.range])
                guard bytes.count <= maximumOutputBytes else {
                    return .failure(Failure(message: "Too many results to show."))
                }
            }
            bytes.append(UInt8(ascii: "]"))
            text = String(decoding: bytes, as: UTF8.self)
        }
        guard !Task.isCancelled else { return nil }
        // A single string, number or literal isn't formatted, and is still JSON.
        return .success(Output(text: JSONFormatter.format(text) ?? text, language: .json, count: nodes.count))
    }

    // MARK: XPath

    private static func applyXPath(_ expression: String, to body: Data, isHTML: Bool) -> Result<Output, Failure>? {
        let document: XMLDocument
        do {
            document = try XMLDocument(data: body, options: isHTML ? [.documentTidyHTML] : [])
        } catch {
            return .failure(Failure(message: isHTML ? "The body couldn’t be read as HTML." : "The body isn’t valid XML."))
        }
        guard !Task.isCancelled else { return nil }

        let objects: [Any]
        do {
            // XQuery takes any XPath expression and, unlike `nodes(forXPath:)`, also gives the
            // numbers and strings of expressions such as `count(//item)`.
            objects = try document.objects(forXQuery: expression)
        } catch {
            return .failure(Failure(message: xPathMessage(for: error), isIncomplete: isIncompleteXPath(expression)))
        }
        guard !Task.isCancelled else { return nil }

        var hasMarkup = false
        var size = 0
        var parts: [String] = []
        for object in objects {
            let part: String
            if let node = object as? XMLNode {
                switch node.kind {
                case .element, .document:
                    hasMarkup = true
                    part = node.xmlString(options: [.nodePrettyPrint])
                default:
                    part = node.stringValue ?? node.xmlString
                }
            } else {
                part = String(describing: object)
            }
            size += part.utf8.count
            guard size <= maximumOutputBytes else {
                return .failure(Failure(message: "Too many results to show."))
            }
            parts.append(part)
        }
        return .success(Output(text: parts.joined(separator: "\n"), language: hasMarkup ? .xml : .plainText, count: objects.count))
    }

    /// The first line of an XQuery error, without the framework's prefix.
    /// Whether an expression that failed looks unfinished: a string, `[` or `(` left open, or
    /// ending in something that needs more after it. Foundation's errors don't say where they went
    /// wrong, so this reads the text.
    static func isIncompleteXPath(_ expression: String) -> Bool {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        var quote: Character?
        var brackets = 0
        var parentheses = 0
        for character in trimmed {
            if let open = quote {
                if character == open { quote = nil }
                continue
            }
            switch character {
            case "'", "\"": quote = character
            case "[": brackets += 1
            case "]": brackets -= 1
            case "(": parentheses += 1
            case ")": parentheses -= 1
            default: break
            }
        }
        if quote != nil || brackets > 0 || parentheses > 0 { return true }
        if "/@[(,=<>!|+-:".contains(last) { return true }
        // An operator word after a space, as in `//a[@b and`.
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        return words.count > 1 && ["and", "or", "div", "mod"].contains(String(words[words.count - 1]))
    }

    private static func xPathMessage(for error: Error) -> String {
        let description = (error as NSError).localizedDescription
        let line = description.split(whereSeparator: \.isNewline).first.map(String.init) ?? description
        return line.isEmpty ? "Invalid XPath." : "Invalid XPath: \(line)"
    }
}
