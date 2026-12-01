import SwiftUI
import AppKit

struct RelayCommands: Commands {
    let appState: AppState
    let workspaceManagerNavigation: WorkspaceManagerNavigation
    @FocusedValue(\.windowState) private var windowState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Settings is a plain `Window` scene (see `RelayApp`), so the standard menu item has to be
        // provided by hand.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gear") {
                openWindow(id: "settings")
            }
            // macOS 27 hides menu item images by default; this maps to `preferredImageVisibility = .visible`.
            .labelStyle(.titleAndIcon)
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Window", systemImage: "plus") {
                inheritWorkspaceInNextWindow()
                openWindow(id: "main")
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Tab") {
                openMainWindowTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Divider()

            Button("New Draft Request", systemImage: "document.badge.plus") {
                windowState?.createDraft()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(windowState == nil)

            Button("New WebSocket Draft", systemImage: "point.3.connected.trianglepath.dotted") {
                windowState?.createDraft(kind: .webSocket)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift, .option])
            .disabled(windowState == nil)

            Button("New Collection", systemImage: "folder.badge.plus") {
                if let windowState, let workspaceId = windowState.workspaceId {
                    appState.createCollection(in: workspaceId, undoWith: windowState.undoRegistrar)
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(windowState?.workspaceId == nil || appState.isWorkspaceReadOnly(windowState?.workspaceId))

            Divider()

            Button("Open Workspace…", systemImage: "folder") {
                windowState?.showOpenWorkspace()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(windowState == nil)

            Divider()

            // Every import is a copy; only Open Workspace… keeps a folder where it is.
            Menu {
                Button("Relay Collection…", systemImage: "folder.badge.plus") {
                    windowState?.showImportRelayCollection()
                }
                .disabled(windowState?.workspaceId == nil || appState.isWorkspaceReadOnly(windowState?.workspaceId))

                Button("Relay Workspace…", systemImage: "square.stack") {
                    windowState?.showImportRelayWorkspace()
                }

                Divider()

                Button("cURL Command…", systemImage: "terminal") {
                    windowState?.showCurlImport()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("OpenAPI Spec…", systemImage: "doc.text") {
                    windowState?.showAPIImport(.openAPI)
                }

                Button("Postman Collection…", systemImage: "envelope") {
                    windowState?.showAPIImport(.postman)
                }

                Button("OpenCollection…", systemImage: "folder") {
                    windowState?.showAPIImport(.openCollection)
                }
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .disabled(windowState == nil)

            Menu {
                Button("To Postman…", systemImage: "envelope") {
                    if let target = windowState?.exportTargetForMenu {
                        windowState?.showExport(target, format: .postman)
                    }
                }

                Button("To OpenCollection…", systemImage: "folder") {
                    if let target = windowState?.exportTargetForMenu {
                        windowState?.showExport(target, format: .openCollection)
                    }
                }
            } label: {
                Label("Export Collection", systemImage: "square.and.arrow.up")
            }
            .disabled(windowState?.exportTargetForMenu == nil)

            Divider()
        }

        CommandMenu("Request") {
            // ⌘↩ sends, or for a WebSocket connects, and once it's open sends the selected message.
            Button(primaryActionTitle, systemImage: primaryActionImage) {
                windowState?.performPrimaryAction()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(windowState?.canPerformPrimaryAction == false)

            // While a stream is open this stops it and keeps its events; a connection disconnects.
            Button(stopActionTitle, systemImage: "xmark") {
                windowState?.stopCurrentRequest()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!(windowState?.isCurrentRequestLoading ?? false) && windowState?.currentConnection == nil)

            if !appState.connections.isEmpty {
                Button("Disconnect All", systemImage: "bolt.slash") {
                    appState.disconnectAll(code: AppState.normalClosure)
                }
            }

            Divider()

            Button("Duplicate Request", systemImage: "plus.square.on.square") {
                if let requestId = windowState?.currentRequestId {
                    if let newId = appState.duplicateRequest(requestId, undoWith: windowState?.undoRegistrar) {
                        windowState?.selectRequest(newId)
                    }
                }
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(windowState?.currentRequestId == nil)

            Divider()

            Menu {
                let collections = windowState?.collectionsForSavingCurrentRequest ?? []
                if collections.isEmpty {
                    Text("No collections")
                } else {
                    ForEach(collections) { collection in
                        Button(collection.name) {
                            if let workspaceId = windowState?.workspaceId {
                                windowState?.saveCurrentRequestToCollection(collection.id, workspaceId: workspaceId)
                            }
                        }
                    }
                }
            } label: {
                Label("Save to Collection", systemImage: "folder.badge.plus")
            }
            .disabled(!(windowState?.canSaveCurrentRequestToCollection ?? false))

            Button("Convert to Draft", systemImage: "doc.badge.plus") {
                windowState?.convertCurrentRequestToDraft()
            }
            .disabled(!(windowState?.canConvertCurrentRequestToDraft ?? false))

            Divider()

            environmentMenu
        }

        // After AppKit's Show Tab Bar and Show All Tabs, which the menu already separates from
        // this group, so only the divider after it is added.
        CommandGroup(after: .toolbar) {
            ForEach(SidebarMode.allCases) { mode in
                Toggle(mode.title, isOn: sidebarModeCheckmark(mode))
                    .keyboardShortcut(KeyEquivalent(mode.shortcutDigit), modifiers: [.command, .option])
                    .disabled(windowState == nil)
            }
            Divider()
            jumpToMenu
            Divider()
        }

        // Replaces the item that would look for an Apple Help Book, which Relay doesn't have.
        CommandGroup(replacing: .help) {
            Button("Relay Help") {
                openWindow(id: "help")
            }
            .keyboardShortcut("?", modifiers: .command)
            Divider()
            Button("Acknowledgements") {
                openWindow(id: "acknowledgements")
            }
            Button("Show Getting Started") {
                windowState?.showOnboarding()
            }
            .disabled(windowState == nil)
        }
    }

    private var primaryActionTitle: String {
        guard let windowState, windowState.isCurrentRequestConnection, !windowState.isViewingHistory else { return "Send Request" }
        return windowState.currentConnection?.isOpen == true ? "Send Message" : "Connect"
    }

    private var primaryActionImage: String {
        primaryActionTitle == "Connect" ? "bolt.horizontal" : "paperplane"
    }

    private var stopActionTitle: String {
        if windowState?.currentConnection != nil { return "Disconnect" }
        return windowState?.currentLiveStream != nil ? "Stop Stream" : "Cancel Request"
    }

    /// Checked for the sidebar's current mode; choosing it switches to it.
    private func sidebarModeCheckmark(_ mode: SidebarMode) -> Binding<Bool> {
        Binding(
            get: { windowState?.sidebarMode == mode },
            set: { isOn in
                if isOn { windowState?.sidebarMode = mode }
            }
        )
    }

    /// Selects a request editor tab with ⌘1–⌘7. History shows a read-only overview instead of the tabs.
    private var jumpToMenu: some View {
        let kind = windowState?.currentRequest?.kind ?? .http
        return Menu("Jump to") {
            ForEach(RequestTab.allCases) { tab in
                Button(tab.title(for: kind), systemImage: tab.icon) {
                    windowState?.selectedRequestTab = tab
                }
                .keyboardShortcut(KeyEquivalent(tab.shortcutDigit), modifiers: .command)
            }
        }
        .disabled(windowState == nil || windowState?.isViewingHistory == true)
    }

    /// Switches the focused window's workspace's environment, mirroring the sidebar's workspace menu.
    private var environmentMenu: some View {
        Menu {
            if let workspace = windowState?.workspace {
                Picker("Environment", selection: Binding(
                    get: { appState.activeEnvironment(in: workspace)?.id },
                    set: { appState.setActiveEnvironment($0, in: workspace.id) }
                )) {
                    Text("No Environment").tag(UUID?.none)
                    ForEach(workspace.environments) { environment in
                        Text(environment.name).tag(Optional(environment.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                Divider()

                Button("Manage Environments…") {
                    workspaceManagerNavigation.show(.environments(workspace.id, environmentId: nil))
                    openWindow(id: "workspace-manager")
                }
            }
        } label: {
            Label("Environment", systemImage: "square.3.layers.3d")
        }
        .disabled(windowState?.workspace == nil)
    }

    /// The next main window to open starts on the focused window's workspace. With no main window
    /// focused, it falls back to the last-active one.
    private func inheritWorkspaceInNextWindow() {
        guard let windowState else { return }
        appState.pendingNewWindow = PendingNewWindow(workspaceId: windowState.workspaceId)
    }

    private func openMainWindowTab() {
        inheritWorkspaceInNextWindow()
        guard windowState != nil, let currentWindow = NSApp.keyWindow else {
            openWindow(id: "main")
            return
        }

        guard let windowController = currentWindow.windowController else {
            openWindow(id: "main")
            return
        }

        // Let SwiftUI create the window, then attach that managed window as the tab.
        windowController.newWindowForTab(nil)

        guard let newWindow = NSApp.keyWindow, newWindow !== currentWindow else {
            return
        }

        currentWindow.addTabbedWindow(newWindow, ordered: .above)
        newWindow.makeKeyAndOrderFront(nil)
    }
}
