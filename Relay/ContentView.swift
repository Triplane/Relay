import SwiftUI

/// When a window's background spec checks run again: its workspace changed, or the load finished.
private struct SpecCheckTrigger: Hashable {
    var workspaceId: UUID?
    var hasLoaded: Bool
}

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(MCPServerController.self) private var mcpServer
    @Environment(\.undoManager) private var undoManager
    @State private var windowState: WindowState?
    /// The window's workspace, so a relaunch restores each window to its own.
    @SceneStorage("workspaceId") private var storedWorkspaceId: String?

    var body: some View {
        Group {
            if let windowState {
                @Bindable var windowState = windowState

                NavigationSplitView {
                    SidebarView()
                        .sidebarTint()
                        .navigationSplitViewColumnWidth(min: 300, ideal: 300, max: 450)
                } content: {
                    RequestEditorView()
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                            windowState.updateRequestToolbarLayout(editorWidth: width)
                        }
                        .windowToolbarBackground()
                        .navigationSplitViewColumnWidth(min: 516, ideal: 550, max: .infinity)
                } detail: {
                    ResponseInspectorView()
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                            windowState.updateRequestToolbarLayout(inspectorWidth: width)
                        }
                        .windowToolbarBackground()
                        // The editor's divider would otherwise cut through the toolbar's band and
                        // the tab bars under it, which meet over a divider that runs across both.
                        // Between the tab bars, a short rule stands in for it, a little longer than
                        // a code panel's, since the bars are taller.
                        .background {
                            SplitViewDividerCover(
                                belowToolbar: TabBarMetrics.bandHeight,
                                separatorHeight: CodePanelSeparator.height + 8
                            )
                        }
                        .navigationSplitViewColumnWidth(min: 440, ideal: 440, max: .infinity)
                }
                .navigationTitle(requestTitle)
                .toolbar(removing: .title)
                .environment(windowState)
                .focusedSceneValue(\.windowState, windowState)
                .sheet(isPresented: $windowState.isShowingCurlImport) {
                    CurlImportView()
                        .environment(windowState)
                        .systemTheme()
                }
                .sheet(item: $windowState.apiImport) { request in
                    APIImportView(request: request)
                        .environment(windowState)
                        .systemTheme()
                }
                .sheet(item: $windowState.collectionExport) { request in
                    CollectionExportView(request: request)
                        .environment(windowState)
                        .systemTheme()
                }
                .sheet(item: $windowState.specUpdateSummary) { update in
                    OpenAPISyncSummaryView(update: update)
                        .environment(windowState)
                        .systemTheme()
                }
                // Linked spec URLs are checked when a window first shows a workspace and when Relay
                // becomes active; nothing is applied (`AppState+OpenAPISync`).
                .task(id: SpecCheckTrigger(workspaceId: windowState.workspaceId, hasLoaded: appState.hasLoadedFromDisk)) {
                    guard appState.hasLoadedFromDisk else { return }
                    appState.checkLinkedSpecsInBackground(in: windowState.workspaceId)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    guard appState.hasLoadedFromDisk else { return }
                    appState.checkLinkedSpecsInBackground(in: windowState.workspaceId)
                    appState.checkLinkedSpecFiles()
                }
                .alert(
                    "Couldn't Import File",
                    isPresented: Binding(
                        get: { windowState.droppedFileImportError != nil },
                        set: { if !$0 { windowState.droppedFileImportError = nil } }
                    ),
                    presenting: windowState.droppedFileImportError
                ) { _ in
                    Button("OK") {}
                } message: { message in
                    Text(message)
                }
                .alert(
                    windowState.workspaceFolderAlert?.title ?? "",
                    isPresented: Binding(
                        get: { windowState.workspaceFolderAlert != nil },
                        set: { if !$0 { windowState.workspaceFolderAlert = nil } }
                    ),
                    presenting: windowState.workspaceFolderAlert
                ) { _ in
                    Button("OK") {}
                } message: { alert in
                    Text(alert.message)
                }
                .overlay(alignment: .bottom) {
                    AppNoticeView()
                        .environment(windowState)
                }
                .background {
                    OnboardingSheetPresenter(
                        isPresented: $windowState.isShowingOnboarding,
                        mcpServer: mcpServer,
                        onImport: { windowState.showAPIImport($0) }
                    )
                }
                .dropDestination(for: URL.self) { urls, _ in
                    // Dropping a spec or Postman collection anywhere in the window opens the matching importer with it.
                    windowState.handleDroppedFiles(urls)
                }
                .background {
                    WindowWorkspaceBridge(windowState: windowState, storedWorkspaceId: $storedWorkspaceId)
                }
            }
        }
        .onAppear {
            if windowState == nil {
                let pending = appState.pendingNewWindow
                appState.pendingNewWindow = nil
                let workspaceId = WindowState.initialWorkspaceId(
                    restored: storedWorkspaceId.flatMap(UUID.init(uuidString:)),
                    inherited: pending?.workspaceId,
                    lastActive: appState.lastActiveWorkspaceId,
                    existing: appState.workspaces.map(\.id)
                )
                let ws = WindowState(appState: appState, workspaceId: workspaceId)
                ws.undoRegistrar.undoManager = undoManager
                if let item = pending?.item { apply(item, to: ws) }
                ws.isShowingOnboarding = OnboardingLaunch.shouldPresent()
                windowState = ws
            }
        }
        .onChange(of: undoManager) { _, newValue in
            windowState?.undoRegistrar.undoManager = newValue
        }
    }

    private var requestTitle: String {
        guard let windowState else { return "New Request" }

        if let requestId = windowState.currentRequestId,
           let request = windowState.request(withId: requestId) {
            if appState.isDraft(requestId) || windowState.isViewingPhantom {
                return request.draftToolbarTitle
            }
            if !windowState.isViewingHistory {
                return request.requestToolbarTitle
            }
            let url = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty {
                return url
            }
            return request.name
        }

        return "New Request"
    }

    /// Selects the item a new window was opened for ("Open in New Window").
    private func apply(_ request: NewWindowRequest, to windowState: WindowState) {
        switch request {
        case .request(let id), .draft(let id):
            windowState.selectRequest(id)
        case .history(let id):
            if let entry = appState.history.first(where: { $0.id == id }) {
                windowState.selectHistoryEntry(entry)
            }
        }
    }
}

/// Keeps a window's scene storage and key-window state in step with its `WindowState`. A separate
/// view, so `ContentView`'s body doesn't depend on the workspace and re-render on a switch.
private struct WindowWorkspaceBridge: View {
    let windowState: WindowState
    @Binding var storedWorkspaceId: String?
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Color.clear
            .onChange(of: windowState.workspaceId, initial: true) { _, workspaceId in
                storedWorkspaceId = workspaceId?.uuidString
            }
            .onChange(of: appearsActive, initial: true) { _, isActive in
                windowState.isKeyWindow = isActive
            }
    }
}
