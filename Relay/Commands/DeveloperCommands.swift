import SwiftUI
import AppKit

/// The Developer menu, shown while Settings → General → Show Developer Menu is on
/// (`DeveloperPreferences.showsMenuKey`), as Safari's is: tools for looking inside Relay while
/// working on it. Items for a chat or a workspace act on the focused main window's.
struct DeveloperCommands: Commands {
    let appState: AppState
    let agent: AgentController
    let intelligence: IntelligenceController
    let mcpServer: MCPServerController
    @FocusedValue(\.windowState) private var windowState

    var body: some Commands {
        CommandMenu("Developer") {
            Section("Agent") {
                Button("Copy Chat as JSON", systemImage: "curlybraces") {
                    copyChatJSON()
                }
                .disabled(windowState == nil)

                Button("Copy Last Model Request", systemImage: "arrow.up.doc") {
                    copyLastModelRequest()
                }
                .disabled(windowState == nil)

                Button("Reset Agent Consent", systemImage: "hand.raised") {
                    intelligence.resetAgentConsents()
                }
                .disabled(intelligence.agentConsents.isEmpty)

                Button("Clear Model Cache", systemImage: "trash") {
                    intelligence.clearModelCache()
                }
            }

            Section("Data") {
                Button("Reveal Application Support in Finder", systemImage: "folder") {
                    reveal(appState.storage.baseURL)
                }

                Button("Reveal Workspace Folder in Finder", systemImage: "folder") {
                    if let id = windowState?.workspaceId, let url = appState.folderURL(of: id) {
                        reveal(url)
                    }
                }
                .disabled(workspaceFolderURL == nil)

                Button("Reload Workspace from Disk", systemImage: "arrow.clockwise") {
                    if let id = windowState?.workspaceId {
                        Task { await appState.reloadWorkspace(id) }
                    }
                }
                .disabled(workspaceFolderURL == nil)
            }

            Section("Scripts") {
                Button("Reset Script Approvals", systemImage: "checkmark.shield") {
                    appState.resetScriptApprovals()
                }

                Button("Reset Runaway Script Limit", systemImage: "gauge.with.needle") {
                    appState.environment.scriptRunner.poison.reset()
                    appState.codeGenerators.runtime.poison.reset()
                }
            }

            Section("MCP") {
                Button("Copy MCP Endpoint and Token", systemImage: "key") {
                    let token = mcpServer.ensureToken()
                    copy("\(mcpServer.endpointURL)\nAuthorization: Bearer \(token)")
                }
            }
        }
    }

    /// The focused window's workspace's folder, if it has one that exists.
    private var workspaceFolderURL: URL? {
        guard let id = windowState?.workspaceId, !appState.isWorkspaceUnavailable(id) else { return nil }
        return appState.folderURL(of: id)
    }

    /// The focused window's chat, if it's open and has messages.
    private var focusedChat: AgentSession? {
        guard let chatId = windowState?.agentChatId,
              let session = agent.openSession(id: chatId),
              session.hasMessages else { return nil }
        return session
    }

    /// The chat as the app holds it (messages, tool steps with their details and reasoning,
    /// approvals) plus the model's transcript (every tool call's arguments and the result the model
    /// was given).
    private func copyChatJSON() {
        guard let session = focusedChat else { return NSSound.beep() }
        let record = AgentChatRecord(conversation: session.conversation, transcript: session.transcript)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { return NSSound.beep() }
        copy(String(decoding: data, as: UTF8.self))
    }

    /// The last request the chat sent a model, recorded only while this menu is shown.
    private func copyLastModelRequest() {
        guard let snapshot = focusedChat?.lastModelRequest else { return NSSound.beep() }
        copy(snapshot.json.encodedString(pretty: true))
    }

    private func copy(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    private func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSSound.beep()
        }
    }
}
