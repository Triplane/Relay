import Foundation

/// One thing Relay credits: its name, what's known about it and its license text.
nonisolated struct Acknowledgement: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let version: String?
    let license: String?
    let note: String?
    let text: String

    /// The line under the name: version, license and note, whichever exist.
    var subtitle: String {
        [version.map { "Version \($0)" }, license, note].compactMap(\.self).joined(separator: " · ")
    }
}

/// The content of the Acknowledgements window, read from license files in the app bundle. Two are
/// generated with the libraries they cover and two are maintained by hand, all in one format: a
/// heading between lines of 78 `=`, then the text.
nonisolated struct AcknowledgementLibrary: Sendable {
    struct Section: Identifiable, Sendable {
        let title: String
        let entries: [Acknowledgement]

        var id: String { title }
    }

    let sections: [Section]

    private static let sources = [
        (title: "Libraries", resources: ["relay-acknowledgements-libraries"] + AppExtras.libraryAcknowledgements),
        (title: "Script Libraries", resources: ["relay-vendor-licenses"]),
        (title: "Dynamic Variables", resources: ["relay-dynamic-data-licenses"]),
        (title: "Artwork and Themes", resources: ["relay-acknowledgements-artwork"]),
    ]

    /// Nil if any file is missing: a partial list would leave out something Relay has to credit.
    static let bundled: AcknowledgementLibrary? = {
        var sections: [Section] = []
        for source in sources {
            var entries: [Acknowledgement] = []
            for resource in source.resources {
                guard
                    let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
                    let text = try? String(contentsOf: url, encoding: .utf8)
                else { return nil }
                entries += parse(text, idPrefix: resource)
            }
            // One file keeps its own order; entries from several are put in order by name.
            if source.resources.count > 1 {
                entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            sections.append(Section(title: source.title, entries: entries))
        }
        return AcknowledgementLibrary(sections: sections)
    }()

    var entries: [Acknowledgement] { sections.flatMap(\.entries) }

    func entry(id: Acknowledgement.ID?) -> Acknowledgement? {
        entries.first { $0.id == id }
    }

    private static let rule = String(repeating: "=", count: 78)

    /// The longest heading: a name line and a continuation or note line.
    private static let maximumHeadingLines = 2

    /// Splits a license file into entries. Text before the first heading is the file's own preamble.
    static func parse(_ text: String, idPrefix: String) -> [Acknowledgement] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)

        var headings: [(start: Int, end: Int)] = []
        var index = 0
        while index < lines.count {
            let closing = lines[index] == rule
                ? lines[(index + 1)...].prefix(maximumHeadingLines + 1).firstIndex(of: rule)
                : nil
            if let closing, closing > index + 1 {
                headings.append((index, closing))
                index = closing
            }
            index += 1
        }

        return headings.enumerated().map { position, heading in
            let bodyEnd = position + 1 < headings.count ? headings[position + 1].start : lines.count
            let body = lines[(heading.end + 1)..<bodyEnd]
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let details = lines[(heading.start + 1)..<heading.end]
            let title = parseTitle(details.first ?? "")
            return Acknowledgement(
                id: "\(idPrefix)#\(position)",
                name: title.name,
                version: title.version,
                license: title.license,
                note: details.dropFirst().first { $0.hasPrefix("Note: ") }.map { String($0.dropFirst(6)) },
                text: body
            )
        }
    }

    /// Reads `name [version] [(license)]`, ignoring what the generated files add after it:
    /// `, as bundled in …` or `: the variable list …`.
    private static func parseTitle(_ line: String) -> (name: String, version: String?, license: String?) {
        var head = line
        if let bundled = head.range(of: ", as bundled in") {
            head = String(head[..<bundled.lowerBound])
        }

        var license: String?
        if let open = head.firstIndex(of: "("), let close = head[open...].firstIndex(of: ")") {
            license = String(head[head.index(after: open)..<close])
            head = String(head[..<open])
        }

        var words = head.split(separator: " ").map(String.init)
        var version: String?
        if words.count > 1, words.last?.first?.isNumber == true {
            version = words.removeLast()
        }
        return (words.joined(separator: " "), version, license)
    }
}
