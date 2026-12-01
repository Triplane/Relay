import AppKit
import SwiftUI

/// Settings → MCP: turns the local MCP server on and off and shows how to connect clients to it.
struct MCPSettingsView: View {
    @Environment(MCPServerController.self) private var server

    @State private var portText = ""
    @State private var isTokenRevealed = false
    @State private var isConfirmingRegenerate = false

    var body: some View {
        Form {
            Section {
                Toggle("Enable MCP Server", isOn: Binding(
                    get: { server.isEnabled },
                    set: { server.setEnabled($0) }
                ))
                .accessibilityIdentifier("mcp-enabled-toggle")

                HStack {
                    Text("Port")
                    Spacer()
                    TextField("", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onSubmit(applyPort)
                        .accessibilityIdentifier("mcp-port-field")
                    Button("Apply", action: applyPort)
                        .disabled(!isPortChanged || parsedPort == nil)
                }
                if !portText.isEmpty && parsedPort == nil {
                    Text("Choose a port between \(MCPPreferences.validPorts.lowerBound) and \(MCPPreferences.validPorts.upperBound).")
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                LabeledContent("Status") {
                    statusView
                }
                .accessibilityIdentifier("mcp-status")
            } header: {
                Text("Server")
            }

            Section {
                HStack(spacing: 8) {
                    Text(isTokenRevealed ? (server.token ?? "") : maskedToken)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        isTokenRevealed.toggle()
                    } label: {
                        Image(systemName: isTokenRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SubtleIconButtonStyle())
                    .help(isTokenRevealed ? "Hide Token" : "Show Token")
                    .accessibilityLabel(isTokenRevealed ? "Hide Token" : "Show Token")
                    .accessibilityIdentifier("mcp-token-reveal")

                    CopyIconButton(label: "Copy Token", description: "Copy the bearer token to the clipboard.") {
                        server.ensureToken()
                    }
                    .accessibilityIdentifier("mcp-token-copy")
                    Button("Regenerate…") { isConfirmingRegenerate = true }
                        .accessibilityIdentifier("mcp-token-regenerate")
                }
                if let warning = server.tokenStorageWarning {
                    Text(warning)
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Authentication")
            } footer: {
                Text("Anyone with this token can read your requests and send them with your credentials.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Reveal Credentials in Generated Code", isOn: Binding(
                    get: { server.revealsCredentialsInCode },
                    set: { server.setRevealsCredentialsInCode($0) }
                ))
                .accessibilityIdentifier("settings.mcp.reveal-credentials")
            } header: {
                Text("Privacy")
            } footer: {
                Text("When off, generated code keeps its variables and leaves out credentials and cookies.")
                    .foregroundStyle(.secondary)
            }

            Section("Client Configuration") {
                snippet(
                    title: "Claude Code",
                    text: server.claudeCommand,
                    identifier: "mcp-snippet-claude-copy"
                )
                snippet(
                    title: "JSON (Claude Desktop, Cursor and others)",
                    text: server.jsonConfig,
                    identifier: "mcp-snippet-json-copy"
                )
            }
        }
        .formStyle(.grouped)
        .onAppear {
            server.ensureToken()
            portText = String(server.port)
        }
        .confirmationDialog(
            "Regenerate the MCP token?",
            isPresented: $isConfirmingRegenerate
        ) {
            Button("Regenerate", role: .destructive) { server.regenerateToken() }
        } message: {
            Text("Connected clients stop working until they're updated with the new token.")
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var statusView: some View {
        switch server.status {
        case .stopped:
            statusLabel("Stopped", color: .secondary)
        case .starting:
            statusLabel("Starting…", color: .yellow)
        case .running(let port):
            statusLabel("Running on 127.0.0.1:\(port)", color: .green)
        case .failed(let message):
            HStack(spacing: 8) {
                statusLabel(message, color: .red)
                Button("Retry") { server.restart() }
                    .accessibilityIdentifier("mcp-retry")
            }
        }
    }

    private func statusLabel(_ text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Port

    private var parsedPort: Int? {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)),
              MCPPreferences.validPorts.contains(port) else { return nil }
        return port
    }

    private var isPortChanged: Bool {
        parsedPort != server.port
    }

    private func applyPort() {
        guard let port = parsedPort, isPortChanged else { return }
        server.applyPort(port)
    }

    // MARK: - Token and snippets

    private var maskedToken: String {
        guard let token = server.token else { return "" }
        return MCPToken.prefix + String(repeating: "•", count: max(0, min(24, token.count - MCPToken.prefix.count)))
    }

    private func snippet(title: String, text: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                CopyIconButton(label: "Copy \(title)", description: "Copy this to the clipboard.") { text }
                    .accessibilityIdentifier(identifier)
            }
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
