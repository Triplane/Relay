import SwiftUI

/// Splits a reply being written into the blocks that won't change and the one still growing, so
/// only the growing one is parsed again with each token. Pure.
nonisolated enum AgentStreamingMarkdown {
    /// Blocks end at a blank line, unless it's inside a code fence.
    static func split(_ text: String) -> (settled: String, tail: String) {
        var isInFence = false
        var boundary: String.Index?
        var lineStart = text.startIndex

        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[lineStart..<lineEnd].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                isInFence.toggle()
            } else if line.isEmpty, !isInFence, lineEnd < text.endIndex {
                boundary = text.index(after: lineEnd)
            }
            guard lineEnd < text.endIndex else { break }
            lineStart = text.index(after: lineEnd)
        }

        guard let boundary else { return ("", text) }
        return (String(text[..<boundary]), String(text[boundary...]))
    }
}

/// The reply as it arrives. It's the only view that reads each token, so nothing else in the
/// sidebar updates with them.
struct AgentStreamingResponse: View {
    let session: AgentSession

    var body: some View {
        let parts = AgentStreamingMarkdown.split(session.streamingText)
        if !session.streamingText.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if !parts.settled.isEmpty {
                    AgentChatResponse(text: parts.settled)
                }
                if !parts.tail.isEmpty {
                    AgentChatResponse(text: parts.tail)
                }
            }
        }
    }
}

/// The spinner while the agent waits on the model with nothing to show yet. Its own view, so the
/// spinner coming and going updates only this.
struct AgentThinkingRow: View {
    let session: AgentSession

    var body: some View {
        if let startedAt = session.thinkingStartedAt {
            AgentThinkingSpinner(startedAt: startedAt)
        }
    }
}

/// Asks before something that can't be taken back, then shows what the user decided.
struct AgentApprovalCard: View {
    let approval: AgentApproval
    let answer: (AgentApproval.State) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(approval.title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(verbatim: approval.target)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if let change = approval.change {
                AgentToolDiffChip(diff: change)
                    .accessibilityIdentifier("sidebar.agent.approval.change")
            }
            if !approval.notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(approval.notes, id: \.self) { note in
                        Text(verbatim: note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if approval.state == .pending {
                buttons
            } else {
                Text(outcome)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.cardStripe, in: RoundedRectangle(cornerRadius: AgentChatStyle.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AgentChatStyle.controlRadius)
                .strokeBorder(theme.cardBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.agent.approval")
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            Button { answer(.allowed) } label: { buttonLabel("Allow") }
                .buttonStyle(.beveledProminent)
                .accessibilityIdentifier("sidebar.agent.approval.allow")
            if approval.grantOrigin != nil {
                Button { answer(.allowedForChat) } label: { buttonLabel("Allow for This Chat") }
                    .buttonStyle(.beveled)
                    .accessibilityIdentifier("sidebar.agent.approval.allowForChat")
            }
            Button { answer(.denied) } label: { buttonLabel("Deny") }
                .buttonStyle(.beveled)
                .accessibilityIdentifier("sidebar.agent.approval.deny")
        }
    }

    /// The style draws its fill around the label, so the label is what has to take the full width.
    private func buttonLabel(_ title: LocalizedStringKey) -> some View {
        Text(title).frame(maxWidth: .infinity)
    }

    private var outcome: String {
        switch approval.state {
        case .pending: ""
        case .allowed: "Allowed"
        case .allowedForChat: "Allowed for This Chat"
        case .denied: "Denied"
        case .cancelled: "Stopped"
        case .interrupted: "Interrupted"
        }
    }
}

/// An error or a stopped turn, with a button when there's something to do about it.
struct AgentNoticeRow: View {
    let notice: AgentNotice
    let perform: (AgentNotice.Action) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.isError ? "exclamationmark.circle" : "info.circle")
                .foregroundStyle(notice.isError ? AnyShapeStyle(AgentChatStyle.removed) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(verbatim: notice.text)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action = notice.action {
                Button(action == .retry ? "Retry" : "Continue") { perform(action) }
                    .buttonStyle(.beveled)
                    .accessibilityIdentifier("sidebar.agent.notice.action")
            }
        }
        .accessibilityIdentifier("sidebar.agent.notice")
    }
}

/// App Review guideline 5.1.2(i): says what leaves the Mac and who gets it, before anything does.
struct AgentConsentSheet: View {
    let providerName: String
    let allow: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send Data to \(providerName)?")
                .font(.headline)
            Text("The Agent sends your messages to \(providerName), with the requests, responses and scripts it reads. Relay hides the secrets it knows about, but can't recognize every secret in a response.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.beveled)
                    .accessibilityIdentifier("sidebar.agent.consent.cancel")
                Button("Allow") {
                    allow()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.beveledProminent)
                .accessibilityIdentifier("sidebar.agent.consent.allow")
            }
        }
        .padding(20)
        .frame(width: 380)
        .accessibilityIdentifier("sidebar.agent.consent")
    }
}
