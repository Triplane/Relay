import AppKit
import Foundation

/// Updating collections from their OpenAPI specs from a window: the sidebar's badge and menu items
/// and the request menu's Reset to Spec. Each update is one undo step on this window, and its result
/// is a notice or, when requests were kept, the summary sheet (`OpenAPISyncSummaryView`).
extension WindowState {
    /// Shows how an update went: the summary sheet when it kept requests, else a notice.
    func present(_ outcome: SpecUpdateOutcome) {
        switch outcome {
        case .updated(let update):
            if update.report.hasKeptRequests {
                specUpdateSummary = update
            } else {
                appState.notice = AppNotice(message: update.report.noticeMessage, systemImage: "arrow.triangle.2.circlepath")
            }
        case .upToDate(let message):
            appState.notice = AppNotice(message: message, systemImage: "checkmark.circle")
        case .failed(let message):
            appState.report(message)
        }
    }

    /// The badge and Update > From URL.
    func updateCollectionFromSpecURL(_ collectionId: UUID) {
        Task {
            present(await appState.updateCollectionFromSpecURL(collectionId, undoWith: undoRegistrar))
        }
    }

    /// Update > Check for Updates.
    func checkSpecForUpdates(_ collectionId: UUID) {
        Task { await appState.checkSpecForUpdates(collectionId) }
    }

    /// Update > From OpenAPI Spec…: asks for a spec file, starting at the linked file when there is
    /// one, and updates the collection from it. The collection's link is left as it is.
    func chooseSpecFileAndUpdate(_ collectionId: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImportLoader.supportedTypes(for: .openAPI)
        panel.allowsMultipleSelection = false
        panel.message = "Choose an OpenAPI spec"
        panel.prompt = "Update"
        if let location = appState.specFileLocation(of: collectionId) {
            panel.directoryURL = location.deletingLastPathComponent()
            panel.nameFieldStringValue = location.lastPathComponent
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let (text, baseURL) = try await ImportLoader.load(.file(url))
                let digest = SpecSource.digest(ofSpecText: text)
                present(await appState.applySpecText(text, sourceURL: baseURL, digest: digest, to: collectionId, link: nil, undoWith: undoRegistrar))
            } catch {
                appState.report(error.localizedDescription)
            }
        }
    }

    /// Allow Access…: asks for the collection's linked spec file, which this Mac can't read yet.
    func allowSpecFileAccess(_ collectionId: UUID) {
        guard let location = appState.specFileLocation(of: collectionId) else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.directoryURL = location.deletingLastPathComponent()
        panel.nameFieldStringValue = location.lastPathComponent
        panel.message = "Choose \(location.lastPathComponent)"
        panel.prompt = "Allow Access"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == location.resolvingSymlinksInPath().path else {
            appState.report("Choose \(location.lastPathComponent) at \(location.deletingLastPathComponent().path).")
            return
        }
        appState.grantSpecFileAccess(url, to: collectionId)
    }

    /// Whether Reset to Spec can read a request's spec again: its collection is linked to a URL or
    /// a file this Mac can read.
    func canResetToSpec(_ requestId: UUID) -> Bool {
        guard appState.requests[requestId]?.origin != nil, !appState.isRequestReadOnly(requestId),
              let collectionId = appState.collectionId(containing: requestId),
              let source = appState.collectionPlacement(collectionId)?.collection.source else { return false }
        return source.url != nil || appState.specFileURL(of: collectionId) != nil
    }

    /// Reset to Spec: reads the collection's linked spec again and gives the request the spec's
    /// version, keeping its settings and scripts. One undo step.
    func resetRequestToSpec(_ requestId: UUID) {
        guard let collectionId = appState.collectionId(containing: requestId),
              let source = appState.collectionPlacement(collectionId)?.collection.source else { return }
        Task {
            let text: String
            let sourceURL: URL?
            if source.path != nil, case .success(let file) = await appState.readLinkedSpecFile(collectionId) {
                (text, sourceURL) = (file.text, file.url)
            } else if let urlText = source.url, let url = URL(string: urlText) {
                do {
                    guard let fetched = try await appState.environment.specFetcher(url, nil, nil).text else {
                        appState.report("The server sent no spec.")
                        return
                    }
                    (text, sourceURL) = (fetched, url)
                } catch {
                    appState.report("Couldn't read the spec: \(error.localizedDescription)")
                    return
                }
            } else {
                appState.report("Couldn't read the spec.")
                return
            }
            do {
                let spec = try await Task.detached { try OpenAPIImporter.importSpec(text, sourceURL: sourceURL) }.value
                if appState.resetRequestsToSpec([requestId], from: spec, undoWith: undoRegistrar).isEmpty {
                    appState.report("The spec no longer has this request's operation.")
                }
            } catch {
                appState.report("Couldn't read the spec: \(error.localizedDescription)")
            }
        }
    }
}
