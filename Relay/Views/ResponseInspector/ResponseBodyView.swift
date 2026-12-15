import SwiftUI
import UniformTypeIdentifiers

struct ResponseBodyView: View {
    @Environment(\.theme) private var theme
    let response: HTTPResponseModel

    @State private var displayMode: DisplayMode = .pretty
    /// The most recently prepared body, tagged with what it was prepared for so a stale result is
    /// never shown for a different response or display mode.
    @State private var loadedBody: (key: LoadKey, body: PreparedResponseBody)?
    @State private var showsLoadingIndicator = false
    @State private var inlineCache = InlineCache()
    @State private var search = CodeSearch()
    @State private var isFilterPresented = false
    @State private var filterText = ""
    /// What the body is filtered by: the field's text once typing pauses, or at once on Return.
    @State private var appliedFilter = ""
    /// Whether an incomplete expression's error shows: after a longer pause in typing, or on Return.
    @State private var showsIncompleteFilterError = false
    @State private var filterFocusRequest = false
    /// The body read for completing filter expressions, while the filter bar is open.
    @State private var filterCompleter: FilterCompleter?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(CodeTheme.storageKey) private var codeTheme: CodeTheme = .defaultTheme

    enum DisplayMode: String, CaseIterable, Sendable {
        case pretty = "Pretty"
        case raw = "Raw"

        /// The name in the picker. Pretty is called Preview for a body shown as a picture or a
        /// file, which has nothing to pretty-print.
        func title(showsPreview: Bool) -> String {
            self == .pretty && showsPreview ? "Preview" : rawValue
        }
    }

    /// Keyed on the body bytes rather than the response id, which copies of a response share.
    /// Comparing is cheap: `Data` checks the length first, and otherwise does a single `memcmp`.
    private struct LoadKey: Equatable {
        let bodyData: Data
        let mimeType: String?
        let displayMode: DisplayMode
        /// A JSONPath or XPath expression, or empty for the whole body.
        let filter: String
        let appearance: CodeAppearance

        /// Whether the two keys show the same body, perhaps in different colors or filtered
        /// differently, so one can stand in for the other while it's prepared.
        func showsSameBody(as other: LoadKey) -> Bool {
            displayMode == other.displayMode && mimeType == other.mimeType && bodyData == other.bodyData
        }
    }

    /// Remembers the last body prepared inline, so re-rendering doesn't highlight it again. A
    /// reference type, so filling it while computing `body` doesn't invalidate the view.
    private final class InlineCache {
        var entry: (key: LoadKey, body: PreparedResponseBody)?
        /// The last body a filter expression narrowed, shown while the expression is invalid.
        var lastFiltered: (key: LoadKey, body: PreparedResponseBody)?
    }

    /// Bodies up to this size are tried inline first, since loading them asynchronously flashes an
    /// empty pane while switching quickly between entries. Text is only highlighted inline up to
    /// `SyntaxHighlighter.inlineByteLimit`; larger text falls through to the asynchronous load.
    private static let inlinePreparationLimit = 16 * 1024

    private var loadKey: LoadKey {
        LoadKey(
            bodyData: response.bodyData,
            mimeType: response.mimeType,
            displayMode: displayMode,
            filter: activeFilter,
            appearance: CodeAppearance(colorScheme, theme: codeTheme)
        )
    }

    /// How the body can be filtered, or nil when it can't.
    private var filterKind: ResponseFilter.Kind? {
        ResponseFilter.kind(for: response)
    }

    /// What filter completions are drawn from: the body, while the filter bar is open.
    private struct CompletionSource: Equatable {
        let bodyData: Data
        let kind: ResponseFilter.Kind
    }

    private var completionSource: CompletionSource? {
        guard isFilterPresented, let filterKind else { return nil }
        return CompletionSource(bodyData: response.bodyData, kind: filterKind)
    }

    /// The expression the body is shown filtered by, or empty while the filter bar is closed.
    private var activeFilter: String {
        guard isFilterPresented, filterKind != nil else { return "" }
        return appliedFilter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The body to show right now, or nil while a large body is still being prepared.
    private var preparedBody: PreparedResponseBody? {
        let key = loadKey
        guard let prepared = latestPreparedBody(for: key) else { return nil }
        switch prepared.filterOutcome {
        case .matched:
            inlineCache.lastFiltered = (key, prepared)
            return prepared
        case .failed(_, let isIncomplete):
            // An expression being typed is invalid for a keystroke at a time (`$.a.`), so keep
            // showing what the last valid one selected rather than flashing back to the whole
            // body, and hold back the error while it's only incomplete.
            let holdsError = isIncomplete && !showsIncompleteFilterError
            guard let last = inlineCache.lastFiltered,
                  last.key.showsSameBody(as: key),
                  last.key.appearance == key.appearance else {
                guard holdsError else { return prepared }
                var shown = prepared
                shown.filterOutcome = nil
                return shown
            }
            var shown = last.body
            if !holdsError {
                shown.filterOutcome = prepared.filterOutcome
            }
            return shown
        case nil:
            return prepared
        }
    }

    /// The body prepared for `key`, or a stand-in while it's prepared.
    private func latestPreparedBody(for key: LoadKey) -> PreparedResponseBody? {
        if let loadedBody, loadedBody.key == key {
            return loadedBody.body
        }
        if let cached = inlineCache.entry, cached.key == key {
            return cached.body
        }
        // Inline preparation never waits for the highlighter; if it is busy the body loads
        // asynchronously instead.
        if response.bodyData.count <= Self.inlinePreparationLimit,
           let prepared = PreparedResponseBody.prepare(
               response, displayMode: displayMode, filter: key.filter, appearance: key.appearance, waiting: .onlyIfIdle
           ) {
            inlineCache.entry = (key, prepared)
            return prepared
        }
        // While a body is prepared again for a new appearance or filter, keep showing it as it was
        // rather than blanking the pane.
        if let loadedBody, loadedBody.key.showsSameBody(as: key) {
            return loadedBody.body
        }
        if let cached = inlineCache.entry, cached.key.showsSameBody(as: key) {
            return cached.body
        }
        return nil
    }

    /// Whether the body is a picture or a file rather than text. The content type decides until the
    /// body has been prepared, so the label doesn't change once it loads.
    private func showsPreview(_ preparedBody: PreparedResponseBody?) -> Bool {
        if response.hasPreviewableContentType { return true }
        switch preparedBody?.content {
        case .image, .binary: return true
        case .code, .empty, nil: return false
        }
    }

    /// Whether the body is text to search. An open search stays while the next body loads, so
    /// sending again doesn't take the field away.
    private func showsSearch(_ preparedBody: PreparedResponseBody?) -> Bool {
        switch preparedBody?.content {
        case .code: true
        case nil: search.isPresented
        case .empty, .image, .binary: false
        }
    }

    var body: some View {
        let preparedBody = preparedBody
        let showsPreview = showsPreview(preparedBody)
        let filterKind = filterKind

        CodePanel {
            BorderlessSelect(
                selection: $displayMode,
                options: DisplayMode.allCases,
                accessibilityLabel: "Display mode",
                title: { $0.title(showsPreview: showsPreview) }
            )

            if showsSearch(preparedBody) {
                CodePanelSeparator()
                // Takes the free space, so it stands in for the spacer.
                CodeSearchBar(search: search, identifierPrefix: "response-body-search")
            } else {
                Spacer(minLength: 8)
            }

            if filterKind != nil {
                CodePanelIconButton(
                    systemImage: "line.3.horizontal.decrease",
                    label: "Filter",
                    isActive: isFilterPresented,
                    action: toggleFilter
                )
                .accessibilityIdentifier("response-body-filter-button")
            }

            if preparedBody?.isText == true {
                CodePanelIconButton(
                    systemImage: "doc.on.doc",
                    label: "Copy Response",
                    tooltipDescription: "Copy the raw response body to the clipboard.",
                    confirmsWithCheckmark: true,
                    action: copyBody
                )
            }

            if !response.bodyData.isEmpty {
                CodePanelIconButton(
                    systemImage: "square.and.arrow.down",
                    label: "Save Response",
                    tooltipDescription: "Save the raw response body to a file.",
                    action: saveToFile
                )
            }
        } content: {
            VStack(spacing: 0) {
                Group {
                    if let preparedBody {
                        bodyContent(preparedBody)
                    } else {
                        loadingContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isFilterPresented, let filterKind {
                    Divider()
                    filterBar(kind: filterKind, outcome: preparedBody?.filterOutcome)
                }
            }
        }
        .codePanelChrome()
        .padding(8)
        .task(id: loadKey) {
            await loadBody(for: loadKey)
        }
        .task(id: filterText) {
            showsIncompleteFilterError = false
            // Filter once typing pauses, rather than on every half-typed expression.
            if filterText != appliedFilter {
                try? await Task.sleep(for: Self.filterDebounce)
                guard !Task.isCancelled else { return }
                appliedFilter = filterText
            }
            try? await Task.sleep(for: Self.incompleteFilterErrorDelay)
            guard !Task.isCancelled else { return }
            showsIncompleteFilterError = true
        }
        .task(id: completionSource) {
            await loadCompleter(for: completionSource)
        }
    }

    // MARK: - Filter

    private static let filterDebounce: Duration = .milliseconds(300)
    /// How much longer typing has to pause before an incomplete expression's error shows.
    private static let incompleteFilterErrorDelay: Duration = .milliseconds(1500)

    private func filterBar(kind: ResponseFilter.Kind, outcome: PreparedResponseBody.FilterOutcome?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            FilterExpressionField(
                text: $filterText,
                prompt: kind.prompt,
                label: kind.fieldLabel,
                completer: filterCompleter,
                focusRequest: filterFocusRequest,
                onFocusRequestFulfilled: { filterFocusRequest = false },
                onSubmit: {
                    appliedFilter = filterText
                    showsIncompleteFilterError = true
                },
                onCancel: closeFilter
            )
            .frame(maxWidth: .infinity)
            .frame(height: CodeSearchBar.fieldHeight)
            .accessibilityIdentifier("response-body-filter-field")

            if !activeFilter.isEmpty, let outcome {
                filterStatus(outcome)
            }

            Button(action: closeFilter) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: Metrics.FontSize.smallIcon, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SubtleIconButtonStyle())
            .tooltip("Close Filter")
            .accessibilityLabel("Close Filter")
            .accessibilityIdentifier("response-body-filter-close")
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .frame(height: 40)
    }

    @ViewBuilder
    private func filterStatus(_ outcome: PreparedResponseBody.FilterOutcome) -> some View {
        Group {
            switch outcome {
            case .matched(let count):
                Text(Self.resultCount(count))
                    .foregroundStyle(.secondary)
            case .failed(let message, _):
                Text(message)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .truncationMode(.tail)
                    .tooltip(message)
            }
        }
        .font(.system(size: Metrics.FontSize.secondary))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 4)
        .accessibilityIdentifier("response-body-filter-status")
    }

    static func resultCount(_ count: Int) -> String {
        switch count {
        case 0: "No Results"
        case 1: "1 Result"
        default: "\(count.formatted()) Results"
        }
    }

    private func toggleFilter() {
        if isFilterPresented {
            closeFilter()
        } else {
            isFilterPresented = true
            filterFocusRequest = true
        }
    }

    /// Shows the whole body again, keeping the expression for the next time the filter opens.
    private func closeFilter() {
        isFilterPresented = false
        filterFocusRequest = false
    }

    /// Reads the body for completions off the main actor, or lets it go once the bar closes.
    private func loadCompleter(for source: CompletionSource?) async {
        guard let source else {
            filterCompleter = nil
            return
        }
        if let filterCompleter, filterCompleter.kind == source.kind, filterCompleter.body == source.bodyData { return }
        filterCompleter = nil
        let work = Task.detached(priority: .utility) {
            FilterCompleter(kind: source.kind, body: source.bodyData)
        }
        let completer = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled, let completer else { return }
        filterCompleter = completer
    }

    // MARK: - Loading

    private func loadBody(for key: LoadKey) async {
        guard loadedBody?.key != key, inlineCache.entry?.key != key else { return }

        showsLoadingIndicator = false
        let response = response
        let work = Task.detached(priority: .userInitiated) {
            PreparedResponseBody.prepare(response, displayMode: key.displayMode, filter: key.filter, appearance: key.appearance)
        }
        // A spinner that appears for a load that finishes a moment later reads as flicker, so it
        // only fades in once the load is visibly taking time.
        let indicatorDelay = Task {
            try await Task.sleep(for: .milliseconds(150))
            withAnimation(.easeIn(duration: 0.15)) {
                showsLoadingIndicator = true
            }
        }

        let prepared = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        indicatorDelay.cancel()

        guard !Task.isCancelled, let prepared else { return }
        loadedBody = (key, prepared)
        showsLoadingIndicator = false
    }

    private var loadingContent: some View {
        ZStack {
            if showsLoadingIndicator {
                ProgressView()
                    .controlSize(.regular)
                    .transition(.opacity)
                    .accessibilityLabel("Loading Response Body")
                    .accessibilityIdentifier("response-body-loading")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Content

    @ViewBuilder
    private func bodyContent(_ preparedBody: PreparedResponseBody) -> some View {
        switch preparedBody.content {
        case .empty:
            EmptyStateView(
                icon: "DocWithSlash",
                usesSystemIcon: false,
                title: "Empty Response",
                subtitle: "The response body is empty."
            )
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(
                    maxWidth: image.size.width,
                    maxHeight: image.size.height
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
        case .code(let code):
            HighlightedCodeView(code: code, backgroundColor: theme.cardContentBackground, search: search)
        case .binary:
            VStack(spacing: 8) {
                Image(nsImage: fileIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 48, height: 48)
                Text("Binary Data (\(response.formattedSize))")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Button("Save to File…") {
                    saveToFile()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var fileIcon: NSImage {
        NSWorkspace.shared.icon(for: response.contentType ?? .data)
    }

    private func copyBody() {
        guard let bodyString = response.bodyString else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(bodyString, forType: .string)
    }

    private func saveToFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "response"
        if let mimeType = response.mimeType {
            if mimeType.contains("json") {
                panel.nameFieldStringValue = "response.json"
            } else if mimeType.contains("xml") {
                panel.nameFieldStringValue = "response.xml"
            } else if mimeType.contains("html") {
                panel.nameFieldStringValue = "response.html"
            }
        }
        if panel.runModal() == .OK, let url = panel.url {
            try? response.bodyData.write(to: url)
        }
    }
}

// MARK: - Prepared Body

/// A response body decoded, formatted and highlighted for display. Preparing one can take a long
/// time for a large body, so it is built off the main thread.
nonisolated struct PreparedResponseBody: @unchecked Sendable {
    enum Content {
        case empty
        case image(NSImage)
        case code(HighlightedCode)
        case binary
    }

    /// What a filter made of the body.
    enum FilterOutcome: Equatable {
        /// The body shows what the expression selected, this many values.
        case matched(Int)
        /// The expression couldn't be applied, so the body shows whole. `isIncomplete` when it
        /// failed only because it isn't finished.
        case failed(String, isIncomplete: Bool)
    }

    let content: Content
    /// Whether the body decodes as UTF-8 text, and so can be copied as a string.
    let isText: Bool
    /// Set when the body was prepared with a filter.
    var filterOutcome: FilterOutcome?

    init(content: Content, isText: Bool) {
        self.content = content
        self.isText = isText
    }

    /// Prepares `response` for `displayMode`, narrowed by `filter` (a JSONPath or XPath expression,
    /// or empty for none), returning nil if the current task is cancelled first.
    ///
    /// With `waiting` set to `.onlyIfIdle` it also returns nil rather than wait for a busy highlighter.
    static func prepare(
        _ response: HTTPResponseModel,
        displayMode: ResponseBodyView.DisplayMode,
        filter: String = "",
        appearance: CodeAppearance,
        waiting: HighlightWaitPolicy = .wait
    ) -> PreparedResponseBody? {
        guard !response.bodyData.isEmpty else {
            return PreparedResponseBody(content: .empty, isText: false)
        }

        var filterOutcome: FilterOutcome?
        if !filter.isEmpty, let kind = ResponseFilter.kind(for: response) {
            guard let result = ResponseFilter.apply(filter, kind: kind, to: response.bodyData) else { return nil }
            switch result {
            case .success(let output):
                guard var prepared = code(output.text, language: output.language, isText: true, appearance: appearance, waiting: waiting) else {
                    return nil
                }
                prepared.filterOutcome = .matched(output.count)
                return prepared
            case .failure(let failure):
                filterOutcome = .failed(failure.message, isIncomplete: failure.isIncomplete)
            }
        }
        var prepared = prepareWhole(response, displayMode: displayMode, appearance: appearance, waiting: waiting)
        prepared?.filterOutcome = filterOutcome
        return prepared
    }

    /// The whole body, as `prepare` shows it without a filter.
    private static func prepareWhole(
        _ response: HTTPResponseModel,
        displayMode: ResponseBodyView.DisplayMode,
        appearance: CodeAppearance,
        waiting: HighlightWaitPolicy
    ) -> PreparedResponseBody? {

        let bodyString = response.bodyString
        let isText = bodyString != nil

        if displayMode == .pretty {
            if response.contentType?.conforms(to: .image) == true,
               let image = NSImage(data: response.bodyData) {
                return PreparedResponseBody(content: .image(image), isText: isText)
            }
            guard !Task.isCancelled else { return nil }

            if let prettyJSON = response.prettyPrintedJSON {
                return code(prettyJSON, language: .json, isText: isText, appearance: appearance, waiting: waiting)
            }
            guard !Task.isCancelled else { return nil }

            if response.isHTML, let bodyString {
                // Formatting is linear but lengthens the text, so on the main thread it only runs
                // for a body small enough to highlight there too; anything larger loads off it.
                if waiting == .onlyIfIdle, response.bodyData.count > SyntaxHighlighter.inlineByteLimit {
                    return nil
                }
                let formatted = HTMLFormatter.format(bodyString)
                guard !Task.isCancelled else { return nil }
                return code(formatted ?? bodyString, language: .xml, isText: isText, appearance: appearance, waiting: waiting)
            }

            if response.isXML, let bodyString {
                return code(bodyString, language: .xml, isText: isText, appearance: appearance, waiting: waiting)
            }
        }

        if let bodyString {
            return code(bodyString, language: .plainText, isText: isText, appearance: appearance, waiting: waiting)
        }
        return PreparedResponseBody(content: .binary, isText: false)
    }

    private static func code(
        _ text: String,
        language: CodeLanguage,
        isText: Bool,
        appearance: CodeAppearance,
        waiting: HighlightWaitPolicy
    ) -> PreparedResponseBody? {
        guard let highlighted = HighlightedCode.make(text, language: language, appearance: appearance, waiting: waiting) else {
            return nil
        }
        return PreparedResponseBody(content: .code(highlighted), isText: isText)
    }
}

nonisolated extension HTTPResponseModel {
    var contentType: UTType? {
        guard let mimeType = mimeType?.split(separator: ";", maxSplits: 1).first else {
            return nil
        }
        return UTType(mimeType: String(mimeType).trimmingCharacters(in: .whitespaces))
    }

    /// Whether the content type is media, a document or an archive, which is shown as a picture or
    /// a file rather than as text.
    var hasPreviewableContentType: Bool {
        if let mimeType = mimeType?.lowercased(),
           ["image/", "audio/", "video/", "font/"].contains(where: { mimeType.hasPrefix($0) }) {
            return true
        }
        guard let contentType else { return false }
        return [UTType.image, .audiovisualContent, .pdf, .font, .archive].contains { contentType.conforms(to: $0) }
    }
}
