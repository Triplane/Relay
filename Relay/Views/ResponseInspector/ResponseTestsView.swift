import AppKit
import SwiftUI

/// One test or assertion run against a response, as the Tests tab shows it.
struct ResponseTestResult: Identifiable {
    enum Kind {
        /// A `test()` block in a script.
        case test
        /// An `assert` call outside a test.
        case assertion
    }

    enum Status {
        case passed, failed, skipped

        var icon: String {
            switch self {
            case .passed: "checkmark.circle.fill"
            case .failed: "xmark.circle.fill"
            case .skipped: "minus.circle"
            }
        }

        var color: Color {
            switch self {
            case .passed: .green
            case .failed: .red
            case .skipped: .secondary
            }
        }
    }

    let id: UUID
    let kind: Kind
    let name: String
    let status: Status
    /// Why it failed or was skipped.
    var message: String?
    var duration: TimeInterval?
    var origin: ScriptOrigin?
    var line: Int?

    init(id: UUID = UUID(), kind: Kind, name: String, status: Status, message: String? = nil, duration: TimeInterval? = nil, origin: ScriptOrigin? = nil, line: Int? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.status = status
        self.message = message
        self.duration = duration
        self.origin = origin
        self.line = line
    }

    init(_ result: ScriptTestResult) {
        let status: Status = switch result.status {
        case .passed: .passed
        case .failed: .failed
        case .skipped: .skipped
        }
        self.init(
            id: result.id,
            kind: result.kind == .assertion ? .assertion : .test,
            name: result.name,
            status: status,
            message: result.message,
            duration: result.duration,
            origin: result.origin,
            line: result.line
        )
    }
}

/// The response inspector's Tests tab: the results of the scripts' tests and top-level asserts,
/// filterable by status, then their console output and any errors.
struct ResponseTestsView: View {
    @Environment(\.theme) private var theme
    let report: ScriptReport?
    /// Shows a script line, for an origin a row points at.
    var onReveal: (ScriptOrigin, Int?) -> Void = { _, _ in }

    @State private var filter: Filter = .all
    @State private var isTestsExpanded = true
    @State private var isAssertionsExpanded = true
    @State private var isConsoleExpanded = true
    @State private var isFailuresPresented = false

    private var results: [ResponseTestResult] {
        (report?.tests ?? []).map { ResponseTestResult($0) }
    }

    enum Filter: CaseIterable {
        case all, passed, failed, skipped

        var title: String {
            switch self {
            case .all: "All"
            case .passed: "Passed"
            case .failed: "Failed"
            case .skipped: "Skipped"
            }
        }

        func includes(_ result: ResponseTestResult) -> Bool {
            switch self {
            case .all: true
            case .passed: result.status == .passed
            case .failed: result.status == .failed
            case .skipped: result.status == .skipped
            }
        }
    }

    var body: some View {
        if report?.isEmpty ?? true {
            EmptyStateView(
                icon: "checklist",
                title: "No Tests",
                subtitle: "Add tests to the request's scripts to check its responses."
            )
        } else {
            CodePanel {
                BorderlessSelect(
                    selection: $filter,
                    options: Filter.allCases,
                    accessibilityLabel: "Show",
                    title: { "\($0.title) (\(count(matching: $0)))" }
                )
                .accessibilityIdentifier("response-tests-filter")

                Spacer(minLength: 8)

                if !results.isEmpty {
                    summary
                }

                CodePanelIconButton(
                    systemImage: "doc.on.doc",
                    label: "Copy Results",
                    tooltipDescription: "Copy the test results and console output to the clipboard.",
                    confirmsWithCheckmark: true,
                    action: copyResults
                )
            } content: {
                content
            }
        }
    }

    // MARK: - Summary

    /// A count of each status, after the icon its rows use, as one button that lists the
    /// failures in a popover.
    private var summary: some View {
        Button {
            isFailuresPresented.toggle()
        } label: {
            HStack(spacing: 10) {
                ForEach([ResponseTestResult.Status.passed, .failed, .skipped], id: \.self) { status in
                    let count = results.filter { $0.status == status }.count
                    if count > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: status.icon)
                                .font(.system(size: 11))
                                .foregroundStyle(status.color)
                            Text("\(count)")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            // As tall as the bar's icon buttons.
            .padding(.horizontal, 8)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleIconButtonStyle(isActive: isFailuresPresented))
        .tooltip(
            "Failures",
            description: "\(summaryText). See which tests failed and why.",
            isEnabled: !isFailuresPresented
        )
        .accessibilityLabel("\(summaryText). Show failures")
        .accessibilityIdentifier("response-tests-failures-button")
        .popover(isPresented: $isFailuresPresented, arrowEdge: .bottom) {
            ResponseTestFailuresPopover(
                failures: results.filter { $0.status == .failed },
                summary: summaryText
            ) {
                filter = .failed
                isFailuresPresented = false
            }
        }
    }

    private var summaryText: String {
        let counted = results.filter { $0.status != .skipped }
        let passed = counted.filter { $0.status == .passed }.count
        return "\(passed) of \(counted.count) passed"
    }

    private func count(matching filter: Filter) -> Int {
        results.filter(filter.includes).count
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let tests = results.filter { $0.kind == .test && filter.includes($0) }
        let assertions = results.filter { $0.kind == .assertion && filter.includes($0) }
        let errors = report?.errors ?? []
        let notices = report?.notices ?? []
        let logs = report?.logs ?? []

        if tests.isEmpty && assertions.isEmpty && errors.isEmpty && notices.isEmpty && (logs.isEmpty || filter != .all) {
            EmptyStateView(
                icon: "checklist",
                title: "No \(filter.title) Tests",
                subtitle: "Nothing matches this filter."
            )
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    if !notices.isEmpty {
                        ScriptNoticesView(notices: notices)
                    }
                    if !errors.isEmpty {
                        ScriptErrorsCard(errors: errors, onReveal: onReveal)
                    }
                    if !tests.isEmpty {
                        section("Tests", results: tests, isExpanded: $isTestsExpanded)
                    }
                    if !assertions.isEmpty {
                        section("Assertions", results: assertions, isExpanded: $isAssertionsExpanded)
                    }
                    if !logs.isEmpty && filter == .all {
                        consoleSection(logs)
                    }
                }
                .padding(8)
            }
        }
    }

    private func section(_ title: String, results: [ResponseTestResult], isExpanded: Binding<Bool>) -> some View {
        DisclosureCard(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(Self.sectionSummary(results))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        } content: {
            LazyVStack(spacing: 0) {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                    ResponseTestRow(result: result, onReveal: onReveal)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(index.isMultiple(of: 2) ? Color.clear : theme.cardStripe)
                        )
                        .padding(.horizontal, 8)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func consoleSection(_ logs: [ScriptLogEntry]) -> some View {
        DisclosureCard(isExpanded: $isConsoleExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Console")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(logs.count == 1 ? "1 line" : "\(logs.count) lines")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        } content: {
            LazyVStack(spacing: 0) {
                ForEach(Array(logs.enumerated()), id: \.element.id) { index, log in
                    ScriptConsoleRow(entry: log, onReveal: onReveal)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(index.isMultiple(of: 2) ? Color.clear : theme.cardStripe)
                        )
                        .padding(.horizontal, 8)
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("response-tests-console")
    }

    /// "3 passed, 1 failed", leaving out statuses with none.
    private static func sectionSummary(_ results: [ResponseTestResult]) -> String {
        let parts: [(String, ResponseTestResult.Status)] = [("passed", .passed), ("failed", .failed), ("skipped", .skipped)]
        return parts.compactMap { word, status in
            let count = results.filter { $0.status == status }.count
            return count > 0 ? "\(count) \(word)" : nil
        }
        .joined(separator: ", ")
    }

    // MARK: - Actions

    private func copyResults() {
        var lines: [String] = []
        if !results.isEmpty {
            lines.append(summaryText)
        }
        lines += results.map { result in
            let mark = switch result.status {
            case .passed: "✓"
            case .failed: "✗"
            case .skipped: "–"
            }
            var line = "\(mark) \(result.name)"
            if let message = result.message { line += " — \(message)" }
            return line
        }
        lines += (report?.errors ?? []).map { "Error: \($0.summary)" }
        let logs = report?.logs ?? []
        if !logs.isEmpty {
            lines.append("")
            lines.append("Console:")
            lines += logs.map { "[\($0.level.rawValue)] \($0.message)" }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n") + "\n", forType: .string)
    }
}

/// Where a result, log line or error came from, as a link that shows the line in its script.
private struct ScriptOriginLink: View {
    let origin: ScriptOrigin
    let line: Int?
    let onReveal: (ScriptOrigin, Int?) -> Void

    var body: some View {
        Button {
            onReveal(origin, line)
        } label: {
            Text(label)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("Show this line in the \(origin.phase.label) script")
    }

    private var label: String {
        let owner = origin.ownerName.isEmpty ? origin.owner.kindLabel : origin.ownerName
        return line.map { "\(owner):\($0)" } ?? owner
    }
}

/// Things to know about the scripts that aren't their output, such as truncated output.
private struct ScriptNoticesView: View {
    let notices: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(notices, id: \.self) { notice in
                Label(notice, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

/// Exceptions and timeouts that stopped a script, shown first because they're easy to miss.
private struct ScriptErrorsCard: View {
    let errors: [ScriptErrorEntry]
    let onReveal: (ScriptOrigin, Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(errors) { error in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: error.kind == .exception ? "xmark.octagon.fill" : "clock.badge.exclamationmark")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(error.kind == .exception && !error.name.isEmpty ? "\(error.name): \(error.message)" : error.message)
                            .font(.system(size: 12))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(error.origin.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ScriptOriginLink(origin: error.origin, line: error.line, onReveal: onReveal)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red.opacity(0.25), lineWidth: 0.5))
        .accessibilityIdentifier("response-tests-errors")
    }
}

/// One `console` line.
private struct ScriptConsoleRow: View {
    let entry: ScriptLogEntry
    let onReveal: (ScriptOrigin, Int?) -> Void
    @State private var isExpanded = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ScriptLogLevelBadge(level: entry.level)

            Text(entry.message)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(entry.level == .error ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .lineLimit(isExpanded ? nil : 6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture(count: 2) { isExpanded.toggle() }

            ScriptOriginLink(origin: entry.origin, line: entry.line, onReveal: onReveal)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
    }

}

/// A console line's level, drawn like a `MethodBadge`.
private struct ScriptLogLevelBadge: View {
    let level: ScriptLogEntry.Level

    @Environment(\.appearsActive) private var appearsActive

    private var color: Color {
        // Like the method badges, the colours drop out while the window is inactive.
        guard appearsActive else { return .gray }
        return switch level {
        case .log: .gray
        case .debug: .purple
        case .info: .blue
        case .warn: .orange
        case .error: .red
        }
    }

    var body: some View {
        Text(level.rawValue.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
            // Wide enough for the longest level, so the messages line up.
            .frame(width: 44, alignment: .center)
            .background(color.opacity(0.1))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(color.opacity(0.3), lineWidth: 3)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel(level.rawValue)
    }
}

/// The failed tests and assertions in a compact scrolling list, styled like the request editor's
/// Variables popover.
private struct ResponseTestFailuresPopover: View {
    let failures: [ResponseTestResult]
    let summary: String
    /// Filters the Tests tab to its failures.
    let showInList: () -> Void

    private static let iconWidth: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Failures")
                    .font(.headline)
                countBadge(failures.count)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            if failures.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(.green)
                    Text("All tests passed")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(failures.enumerated()), id: \.element.id) { index, failure in
                            row(failure)
                                // Zebra stripes, full width under the row's padding.
                                .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: .infinity)
            }

            footer
        }
        // A fixed size keeps the footer at the bottom and gives the empty state room to centre
        // itself; the list scrolls.
        .frame(width: 380, height: 300, alignment: .top)
        .accessibilityIdentifier("response-tests-failures-popover")
    }

    private func row(_ failure: ResponseTestResult) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: failure.status.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(failure.status.color)
                .frame(width: Self.iconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(failure.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let message = failure.message {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(message)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(summary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(action: showInList) {
                Text("Show in List")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SubtleIconButtonStyle())
            .disabled(failures.isEmpty)
            .help("Show only the failed tests")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: BottomBarMetrics.height)
        // The same wash as the Variables popover's breadcrumb bar.
        .background(Color.primary.opacity(0.05))
        .overlay(alignment: .top) {
            Divider()
        }
    }

    /// A count in a capsule, like the Variables popover's.
    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.primary.opacity(0.15)))
            .accessibilityLabel("\(count) \(count == 1 ? "failure" : "failures")")
    }
}

private struct ResponseTestRow: View {
    let result: ResponseTestResult
    var onReveal: (ScriptOrigin, Int?) -> Void = { _, _ in }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: result.status.icon)
                .font(.system(size: 12))
                .foregroundStyle(result.status.color)
                .accessibilityLabel(statusLabel)

            VStack(alignment: .leading, spacing: 3) {
                Text(result.name)
                    .font(.system(size: 13))
                    .foregroundStyle(result.status == .skipped ? .secondary : .primary)
                if let message = result.message {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(result.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let duration = result.duration {
                Text(String(format: "%.1f ms", duration * 1000))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            if let origin = result.origin {
                ScriptOriginLink(origin: origin, line: result.line, onReveal: onReveal)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
    }

    private var statusLabel: String {
        switch result.status {
        case .passed: "Passed"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }
}
