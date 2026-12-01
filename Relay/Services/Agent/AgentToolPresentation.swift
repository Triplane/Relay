import Foundation
import Synchronization

/// Turns tool calls into the sidebar's rows and chips, and works out how saved rows and diffs are
/// drawn. Pure, apart from a small cache of worked-out diffs.
nonisolated enum AgentToolPresentation {
    private static let maximumDetailLines = 8
    private static let maximumDiffLines = 12
    private static let maximumReasoningWords = 6
    /// Past this many lines a side, a diff is just "all removed, all added".
    private static let maximumDiffedLines = 2_000

    /// How a tool's calls are shown: an `MCPTool.Agent`'s `presentation`, or a docs search tool's.
    struct Spec: Sendable {
        typealias Arguments = [String: JSONValue]
        /// The lines under a finished call, from its result's structured content.
        typealias Detail = @Sendable (_ structured: Arguments, _ result: MCPToolResult) -> [String]

        var icon: AgentToolStep.Icon
        var label: @Sendable (Arguments) -> String
        var chip: Chip
        var isChipMonospaced: Bool
        var detail: Detail

        init(_ icon: AgentToolStep.Icon, _ label: String, chip: Chip = .target, monospaced: Bool = false, detail: @escaping Detail = { _, _ in [] }) {
            self.init(icon, label: { _ in label }, chip: chip, monospaced: monospaced, detail: detail)
        }

        init(_ icon: AgentToolStep.Icon, label: @escaping @Sendable (Arguments) -> String, chip: Chip = .target, monospaced: Bool = false, detail: @escaping Detail = { _, _ in [] }) {
            self.icon = icon
            self.label = label
            self.chip = chip
            self.isChipMonospaced = monospaced
            self.detail = detail
        }
    }

    /// What a row's chip says. Nil shows the tool's name.
    struct Chip: Sendable {
        var text: @Sendable (_ arguments: Spec.Arguments, _ target: String?) -> String?

        /// What the call acts on, by name.
        static let target = Chip { _, target in target }

        static func target(or fallback: String) -> Chip {
            Chip { _, target in target ?? fallback }
        }

        static func fixed(_ text: String) -> Chip {
            Chip { _, _ in text }
        }

        static func argument(_ key: String, orTarget: Bool = false) -> Chip {
            Chip { arguments, target in arguments[key]?.stringValue ?? (orTarget ? target : nil) }
        }

        /// The first of `keys` that's given, else `fallback`.
        static func argument(_ keys: [String], or fallback: String) -> Chip {
            Chip { arguments, _ in keys.lazy.compactMap { arguments[$0]?.stringValue }.first ?? fallback }
        }

        /// The generator a call names, from its `id` or its source's manifest.
        static let generatorId = Chip { arguments, _ in AgentToolPresentation.generatorId(in: arguments) ?? "Generator" }
    }

    /// How `tool`'s calls are shown, or nil for a name Relay doesn't know.
    static func spec(for tool: String) -> Spec? {
        MCPToolCatalog.tool(named: tool)?.agent?.presentation ?? DocSearchTools.presentations[tool]
    }

    /// A row for a call that's about to run. `target` is what it acts on, by name.
    static func step(id: String, tool: String, arguments: [String: JSONValue], target: String?) -> AgentToolStep {
        guard let spec = spec(for: tool) else {
            return AgentToolStep(id: id, icon: .run, tool: tool, label: tool, chip: target ?? tool, status: .running)
        }
        return AgentToolStep(
            id: id,
            icon: spec.icon,
            tool: tool,
            label: spec.label(arguments),
            chip: spec.chip.text(arguments, target) ?? tool,
            status: .running
        )
    }

    /// The id a generator call names: its `id` argument, else the one its source's manifest
    /// declares, read without running it.
    static func generatorId(in arguments: [String: JSONValue]) -> String? {
        if let id = arguments["id"]?.stringValue, !id.isEmpty { return id }
        guard let source = arguments["source"]?.stringValue,
              let manifest = source.range(of: "manifest"),
              let match = source[manifest.upperBound...].firstMatch(of: /\bid\s*:\s*['"`]([^'"`\n]{1,64})['"`]/) else { return nil }
        return String(match.output.1)
    }

    /// A row for what the provider's web search is doing or did.
    static func webSearchStep(_ event: AgentWebSearchEvent) -> AgentToolStep {
        let label = switch event.kind {
        case .search: "Search Web"
        case .openPage: "Open Page"
        case .findInPage: "Find in Page"
        }
        let status: AgentToolStep.Status = switch event.state {
        case .running: .running
        case .completed: .succeeded
        case .failed: .failed
        }
        return AgentToolStep(
            id: event.id,
            icon: .web,
            label: label,
            chip: event.target ?? "Web",
            detail: event.sources.prefix(maximumDetailLines).map { AgentToolDetailLine(text: $0) },
            status: status
        )
    }

    /// A row for a search known only from the pages its reply cites.
    static func webSearchStep(citations: [String]) -> AgentToolStep {
        AgentToolStep(
            icon: .web,
            label: "Search Web",
            chip: count(citations.count, "source"),
            detail: citations.prefix(maximumDetailLines).map { AgentToolDetailLine(text: $0) },
            status: .succeeded
        )
    }

    /// A row for what the model thought about before acting.
    static func reasoningStep(_ reasoning: String) -> AgentToolStep {
        let trimmed = reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        let chip = words.prefix(maximumReasoningWords).joined(separator: " ") + (words.count > maximumReasoningWords ? "…" : "")
        return AgentToolStep(
            icon: .think,
            label: "Thinking",
            chip: chip,
            detail: trimmed.split(whereSeparator: \.isNewline).prefix(maximumDetailLines).map { AgentToolDetailLine(text: String($0)) }
        )
    }

    /// `step` once its tool has finished.
    static func finished(_ step: AgentToolStep, tool: String, result: MCPToolResult) -> AgentToolStep {
        var step = step
        if result.isError {
            step.status = .failed
            step.detail = [AgentToolDetailLine(text: firstLine(of: result.text))]
            return step
        }
        step.status = .succeeded
        step.detail = detail(tool: tool, result: result)
        return step
    }

    /// Whether a row's chip is drawn as code: as its tool's spec says, and for a tool Relay doesn't
    /// know. Reasoning and web search rows aren't.
    static func isChipMonospaced(_ step: AgentToolStep) -> Bool {
        guard let tool = step.tool else { return false }
        return spec(for: tool)?.isChipMonospaced ?? true
    }

    /// Whether a row's detail lines are drawn as code. What a tool returned, and the pages a search
    /// used, are; reasoning, and why a call failed or didn't run, are prose.
    static func isDetailMonospaced(_ step: AgentToolStep) -> Bool {
        guard step.tool != nil else { return step.icon != .think }
        switch step.status {
        case .failed, .denied, .cancelled: return false
        case .running, .succeeded, .interrupted: return true
        }
    }

    private static func firstLine(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    }

    private static func detail(tool: String, result: MCPToolResult) -> [AgentToolDetailLine] {
        let lines = spec(for: tool)?.detail(result.structuredContent?.objectValue ?? [:], result) ?? []
        return lines.prefix(maximumDetailLines).map { AgentToolDetailLine(text: $0) }
    }

    // MARK: - Details

    /// "N nouns", from an integer field of the result.
    static func counting(_ key: String, _ noun: String) -> Spec.Detail {
        { structured, _ in [count(structured[key]?.intValue ?? 0, noun)] }
    }

    /// "N nouns", from the length of an array field of the result.
    static func counting(items key: String, _ noun: String) -> Spec.Detail {
        { structured, _ in [count(structured[key]?.arrayValue?.count ?? 0, noun)] }
    }

    /// A request's method and URL.
    static let requestDetail: Spec.Detail = { structured, _ in
        let method = structured["method"]?.stringValue ?? ""
        let url = structured["url"]?.stringValue ?? ""
        return ["\(method) \(url)"]
    }

    static let missingVariablesDetail: Spec.Detail = { structured, _ in
        guard let missing = structured["missingVariables"]?.arrayValue?.compactMap(\.stringValue), !missing.isEmpty else { return [] }
        return ["Missing: " + missing.joined(separator: ", ")]
    }

    /// What a generator's test run found.
    static let generatorTestDetail: Spec.Detail = { structured, _ in
        var lines: [String] = []
        let tested = structured["testedWith"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if tested.count == 1 { lines.append("Tested with \(tested[0])") }
        if tested.count > 1 { lines.append("Tested with \(tested.count) sample requests") }
        let warnings = structured["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if !tested.isEmpty {
            lines.append(warnings.isEmpty ? "No warnings" : count(warnings.count, "warning"))
        }
        return lines + warnings.map { "⚠︎ " + $0 }
    }

    /// The status and time of a send, and its tests.
    static let sendDetail: Spec.Detail = { structured, _ in
        guard let status = structured["status"]?.intValue else { return [] }
        let text = structured["statusText"]?.stringValue ?? ""
        let time = structured["timeMs"]?.intValue ?? 0
        var lines = ["\(status) \(text) in \(time) ms"]
        if let scripts = structured["scripts"]?.objectValue {
            let passed = scripts["passed"]?.intValue ?? 0
            let failed = scripts["failed"]?.intValue ?? 0
            if passed > 0 { lines.append("✓ \(count(passed, "test")) passed") }
            if failed > 0 { lines.append("✗ \(count(failed, "test")) failed") }
        }
        return lines
    }

    /// "Write N Lines", for the scripts a `set_scripts` call writes.
    static let scriptLinesLabel: @Sendable (Spec.Arguments) -> String = { arguments in
        let lines = [arguments["preRequest"], arguments["postResponse"]]
            .compactMap { $0?.stringValue }
            .reduce(0) { $0 + $1.split(separator: "\n", omittingEmptySubsequences: false).count }
        return "Write \(lines) \(lines == 1 ? "Line" : "Lines")"
    }

    static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }

    /// The header of a run with this many calls.
    static func summary(_ steps: [AgentToolStep]) -> String {
        let calls = steps.count { $0.icon != .think }
        guard calls > 0 else { return "Thinking" }
        return count(calls, "tool call")
    }

    // MARK: - Diffs

    /// A chip for a change, or nil if nothing changed. `id` keeps one chip per target in a run.
    static func diff(id: String, file: String, before: String?, after: String) -> AgentToolDiff? {
        let before = before ?? ""
        guard before != after else { return nil }
        return AgentToolDiff(id: id, file: file, before: before, after: after)
    }

    /// One chip for two changes to a target: the diff from where the first started to where the
    /// last ended.
    static func merged(_ earlier: AgentToolDiff, with later: AgentToolDiff) -> AgentToolDiff {
        AgentToolDiff(id: earlier.id, file: earlier.file, before: earlier.before, after: later.after)
    }

    /// What a diff shows, worked out from its text.
    struct RenderedDiff: Sendable {
        var added: Int
        var removed: Int
        /// The changed lines with a line of context either side, for the hover preview.
        var excerpt: [AgentToolDiff.Line]
        /// Every row, for the diff window and code blocks.
        var rows: [AgentCodeDiffRow]
    }

    private struct DiffKey: Hashable, Sendable {
        var before: String
        var after: String
    }

    /// Diffs already worked out, since a chip and its tooltip are drawn many times. Small, and
    /// emptied when full: the chips on screen fill it again at once.
    private static let renderedDiffs = Mutex<[DiffKey: RenderedDiff]>([:])
    private static let maximumRenderedDiffs = 64

    /// `before` against `after`, as drawn.
    static func rendered(before: String, after: String) -> RenderedDiff {
        let key = DiffKey(before: before, after: after)
        if let cached = renderedDiffs.withLock({ $0[key] }) { return cached }
        let rows = lineDiff(old: lines(before), new: lines(after))
        let rendered = RenderedDiff(
            added: rows.count { $0.tone == .added },
            removed: rows.count { $0.tone == .removed },
            excerpt: excerpt(rows),
            rows: rows.map { AgentCodeDiffRow(oldLine: $0.oldLine, newLine: $0.newLine, tone: $0.tone, text: $0.text) }
        )
        renderedDiffs.withLock { cache in
            if cache.count >= maximumRenderedDiffs { cache.removeAll() }
            cache[key] = rendered
        }
        return rendered
    }

    private static func lines(_ text: String) -> [String] {
        text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// The changed lines with one line of context either side, capped for the hover preview.
    private static func excerpt(_ rows: [DiffRow]) -> [AgentToolDiff.Line] {
        let changed = rows.indices.filter { rows[$0].tone != .context }
        var included = Set<Int>()
        for index in changed {
            included.formUnion([index - 1, index, index + 1])
        }
        return rows.indices.filter { included.contains($0) }
            .prefix(maximumDiffLines)
            .map { AgentToolDiff.Line(text: rows[$0].text, tone: rows[$0].tone) }
    }

    struct DiffRow: Equatable {
        var oldLine: Int?
        var newLine: Int?
        var tone: AgentToolDiff.Tone
        var text: String
    }

    /// A longest-common-subsequence diff of two lists of lines.
    static func lineDiff(old: [String], new: [String]) -> [DiffRow] {
        guard old.count <= maximumDiffedLines, new.count <= maximumDiffedLines else {
            return old.enumerated().map { DiffRow(oldLine: $0.offset + 1, newLine: nil, tone: .removed, text: $0.element) }
                + new.enumerated().map { DiffRow(oldLine: nil, newLine: $0.offset + 1, tone: .added, text: $0.element) }
        }

        var lengths = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                lengths[i][j] = old[i] == new[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }

        var rows: [DiffRow] = []
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, old[i] == new[j] {
                rows.append(DiffRow(oldLine: i + 1, newLine: j + 1, tone: .context, text: old[i]))
                i += 1
                j += 1
            } else if i < old.count, j == new.count || lengths[i + 1][j] >= lengths[i][j + 1] {
                rows.append(DiffRow(oldLine: i + 1, newLine: nil, tone: .removed, text: old[i]))
                i += 1
            } else {
                rows.append(DiffRow(oldLine: nil, newLine: j + 1, tone: .added, text: new[j]))
                j += 1
            }
        }
        return rows
    }
}

/// A diff as drawn, worked out from its saved text when shown.
nonisolated extension AgentToolDiff {
    private var rendered: AgentToolPresentation.RenderedDiff {
        AgentToolPresentation.rendered(before: before, after: after)
    }

    var added: Int { rendered.added }
    var removed: Int { rendered.removed }
    /// The excerpt shown in the hover preview.
    var lines: [Line] { rendered.excerpt }
    /// Every row of the change, for the diff window.
    var rows: [AgentCodeDiffRow] { rendered.rows }

    /// VoiceOver can't see the preview, so this reads it out.
    var accessibilityDescription: String {
        lines.map { "\($0.tone.marker) \($0.text)" }.joined(separator: "\n")
    }
}
