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
        let appearance: CodeAppearance

        /// Whether the two keys show the same content, perhaps in different colors.
        func showsSameBody(as other: LoadKey) -> Bool {
            displayMode == other.displayMode && mimeType == other.mimeType && bodyData == other.bodyData
        }
    }

    /// Remembers the last body prepared inline, so re-rendering doesn't highlight it again. A
    /// reference type, so filling it while computing `body` doesn't invalidate the view.
    private final class InlineCache {
        var entry: (key: LoadKey, body: PreparedResponseBody)?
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
            appearance: CodeAppearance(colorScheme, theme: codeTheme)
        )
    }

    /// The body to show right now, or nil while a large body is still being prepared.
    private var preparedBody: PreparedResponseBody? {
        let key = loadKey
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
               response, displayMode: displayMode, appearance: key.appearance, waiting: .onlyIfIdle
           ) {
            inlineCache.entry = (key, prepared)
            return prepared
        }
        // While a body is prepared again for a new appearance, keep showing it in the old colors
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

    var body: some View {
        let preparedBody = preparedBody
        let showsPreview = showsPreview(preparedBody)

        CodePanel {
            BorderlessSelect(
                selection: $displayMode,
                options: DisplayMode.allCases,
                accessibilityLabel: "Display mode",
                title: { $0.title(showsPreview: showsPreview) }
            )

            Spacer(minLength: 8)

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
            if let preparedBody {
                bodyContent(preparedBody)
            } else {
                loadingContent
            }
        }
        .codePanelChrome()
        .padding(8)
        .task(id: loadKey) {
            await loadBody(for: loadKey)
        }
    }

    // MARK: - Loading

    private func loadBody(for key: LoadKey) async {
        guard loadedBody?.key != key, inlineCache.entry?.key != key else { return }

        showsLoadingIndicator = false
        let response = response
        let work = Task.detached(priority: .userInitiated) {
            PreparedResponseBody.prepare(response, displayMode: key.displayMode, appearance: key.appearance)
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
            HighlightedCodeView(code: code, backgroundColor: theme.cardContentBackground)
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

    let content: Content
    /// Whether the body decodes as UTF-8 text, and so can be copied as a string.
    let isText: Bool

    /// Prepares `response` for `displayMode`, returning nil if the current task is cancelled first.
    ///
    /// With `waiting` set to `.onlyIfIdle` it also returns nil rather than wait for a busy highlighter.
    static func prepare(
        _ response: HTTPResponseModel,
        displayMode: ResponseBodyView.DisplayMode,
        appearance: CodeAppearance,
        waiting: HighlightWaitPolicy = .wait
    ) -> PreparedResponseBody? {
        guard !response.bodyData.isEmpty else {
            return PreparedResponseBody(content: .empty, isText: false)
        }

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
