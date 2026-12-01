import Foundation

/// One entry in an Agent sidebar conversation. Saved with the chat, so it holds what happened, not
/// how it's drawn: fonts, diff rows and icons are worked out when it's shown
/// (`AgentToolPresentation`).
nonisolated struct AgentChatMessage: Identifiable, Hashable, Sendable, Codable {
    /// Written as an object with one key, the case's name, holding its value, such as
    /// `{"query": "…"}`.
    nonisolated enum Content: Hashable, Sendable, Codable {
        /// What the user asked, as plain text.
        case query(String)
        /// What the agent answered, as Markdown.
        case response(String)
        /// What the agent did between messages.
        case toolRun(AgentToolRun)
        /// Code or a diff, outside a response's text.
        case code(AgentCodeSnippet)
        /// The agent wants to do something that needs the user's say-so.
        case approval(AgentApproval)
        /// Something went wrong, or the turn stopped early.
        case notice(AgentNotice)

        private enum CodingKeys: String, CodingKey {
            case query, response, toolRun, code, approval, notice
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.allKeys.count == 1, let key = container.allKeys.first else {
                throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "A message has one kind."))
            }
            switch key {
            case .query: self = .query(try container.decode(String.self, forKey: key))
            case .response: self = .response(try container.decode(String.self, forKey: key))
            case .toolRun: self = .toolRun(try container.decode(AgentToolRun.self, forKey: key))
            case .code: self = .code(try container.decode(AgentCodeSnippet.self, forKey: key))
            case .approval: self = .approval(try container.decode(AgentApproval.self, forKey: key))
            case .notice: self = .notice(try container.decode(AgentNotice.self, forKey: key))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .query(let text): try container.encode(text, forKey: .query)
            case .response(let text): try container.encode(text, forKey: .response)
            case .toolRun(let run): try container.encode(run, forKey: .toolRun)
            case .code(let snippet): try container.encode(snippet, forKey: .code)
            case .approval(let approval): try container.encode(approval, forKey: .approval)
            case .notice(let notice): try container.encode(notice, forKey: .notice)
            }
        }
    }

    let id: UUID
    var content: Content

    init(id: UUID = UUID(), content: Content) {
        self.id = id
        self.content = content
    }
}

/// One Agent sidebar chat: its title, shown in the sidebar's top bar and in History, and its
/// messages.
nonisolated struct AgentConversation: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    var title: String
    var messages: [AgentChatMessage]
    /// When something was last added to it, which orders History.
    var updatedAt: Date
    /// The workspace the chat acts on, set by its first message. Nil until then.
    var workspaceId: UUID?

    init(id: UUID = UUID(), title: String, messages: [AgentChatMessage], updatedAt: Date = Date(), workspaceId: UUID? = nil) {
        self.id = id
        self.title = title
        self.messages = messages
        self.updatedAt = updatedAt
        self.workspaceId = workspaceId
    }

    /// The title of a chat with nothing in it yet.
    static let untitled = "New Chat"
}

/// What History needs of a saved chat, without its messages. Saved beside the chat, so a launch
/// reads every chat's summary and decodes a chat's whole record only when it's opened.
nonisolated struct AgentChatSummary: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    var title: String
    var updatedAt: Date
    var workspaceId: UUID?
    /// What the user asked and the agent answered, in order, which History's search reads.
    var searchableTexts: [String]

    init(id: UUID, title: String, updatedAt: Date, workspaceId: UUID? = nil, searchableTexts: [String] = []) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.workspaceId = workspaceId
        self.searchableTexts = searchableTexts
    }

    init(_ conversation: AgentConversation) {
        self.init(
            id: conversation.id,
            title: conversation.title,
            updatedAt: conversation.updatedAt,
            workspaceId: conversation.workspaceId,
            searchableTexts: conversation.messages.compactMap { message in
                switch message.content {
                case .query(let text), .response(let text): text
                case .toolRun, .code, .approval, .notice: nil
                }
            }
        )
    }

    /// History's order: newest first, ties by id so it's the same every time.
    static func isListedBefore(_ lhs: AgentChatSummary, _ rhs: AgentChatSummary) -> Bool {
        (lhs.updatedAt, lhs.id.uuidString) > (rhs.updatedAt, rhs.id.uuidString)
    }
}

/// A tool call waiting on the user, or the record of what they decided.
nonisolated struct AgentApproval: Hashable, Sendable, Codable {
    nonisolated enum State: String, Hashable, Sendable, Codable {
        case pending
        case allowed
        case allowedForChat
        case denied
        /// The turn stopped first.
        case cancelled
        /// Relay quit while it waited. A saved chat never resumes one.
        case interrupted
    }

    /// The tool call this answers.
    var callId: String
    /// What it asks to do, such as "Send Request".
    var title: String
    /// What it acts on, such as "GET https://api.example.com/orders".
    var target: String
    /// The origin Allow for This Chat would cover. Nil when it can't be granted for the chat.
    var grantOrigin: String?
    /// Short facts drawn from the app's own state, never from the model's text.
    var notes: [String]
    /// What the call would write, such as a generator's source against the one it replaces, which
    /// the card shows as a chip that opens the diff window.
    var change: AgentToolDiff? = nil
    var state: State = .pending
}

/// A line in the conversation that isn't from the user or the model.
nonisolated struct AgentNotice: Hashable, Sendable, Codable {
    nonisolated enum Action: String, Hashable, Sendable, Codable {
        /// Sends the transcript to the model again, without re-running tools.
        case retry
        /// Lets a turn that hit its step limit carry on.
        case continueTurn
    }

    var text: String
    var isError: Bool
    var action: Action?
}

/// What an agent did between two messages: its tool calls, then what they changed.
nonisolated struct AgentToolRun: Hashable, Sendable, Codable {
    /// Shown in the header, such as "4 tool calls".
    var summary: String
    var steps: [AgentToolStep]
    var diffs: [AgentToolDiff]

    /// Steps shown while the rest are folded behind a Show More row.
    static let visibleStepLimit = 4

    /// The earliest steps, folded so that the newest `visibleStepLimit` (the running one among
    /// them) stay in view.
    var foldedStepCount: Int { max(steps.count - Self.visibleStepLimit, 0) }
}

nonisolated struct AgentToolStep: Identifiable, Hashable, Sendable, Codable {
    nonisolated enum Icon: String, Hashable, Sendable, Codable {
        case think
        case write
        case run
        case read
        case web

        var systemImage: String {
            switch self {
            case .think: "sparkle"
            case .write: "pencil"
            case .run: "terminal"
            case .read: "doc"
            case .web: "globe"
            }
        }
    }

    nonisolated enum Status: String, Hashable, Sendable, Codable {
        case running
        case succeeded
        case failed
        case denied
        case cancelled
        /// Relay quit while it ran.
        case interrupted
    }

    /// The tool call's id, so a step keeps its row and expansion as it updates.
    var id: String
    var icon: Icon
    /// The tool that ran, or nil for a row that isn't a tool call (reasoning, the provider's web
    /// search). How the row is drawn follows from it.
    var tool: String?
    var label: String
    /// What the step acted on, shown in the chip.
    var chip: String
    var detail: [AgentToolDetailLine]
    var status: Status

    init(
        id: String = UUID().uuidString,
        icon: Icon,
        tool: String? = nil,
        label: String,
        chip: String,
        detail: [AgentToolDetailLine] = [],
        status: Status = .succeeded
    ) {
        self.id = id
        self.icon = icon
        self.tool = tool
        self.label = label
        self.chip = chip
        self.detail = detail
        self.status = status
    }
}

nonisolated struct AgentToolDetailLine: Hashable, Sendable, Codable {
    nonisolated enum Tone: String, Hashable, Sendable, Codable {
        case plain
        case added
        case removed
    }

    var text: String
    var tone: Tone = .plain
}

/// A change a run made to one target: its text before and after. The counts, the hover excerpt
/// and the diff window's rows are worked out from these when shown (`AgentToolPresentation`).
nonisolated struct AgentToolDiff: Identifiable, Hashable, Sendable, Codable {
    nonisolated enum Tone: String, Hashable, Sendable, Codable {
        case added
        case removed
        case context

        var marker: String {
            switch self {
            case .added: "+"
            case .removed: "−"
            case .context: " "
            }
        }
    }

    nonisolated struct Line: Hashable, Sendable {
        var text: String
        var tone: Tone
    }

    /// What was changed, such as a request's id. A run has one diff per target, so two targets
    /// that share a name stay apart.
    var id: String
    var file: String
    /// The target as it was: empty when the change created it.
    var before: String
    var after: String

    init(id: String? = nil, file: String, before: String, after: String) {
        self.id = id ?? file
        self.file = file
        self.before = before
        self.after = after
    }

    /// Diff chips shown before the rest collapse behind a "+N more" button.
    static let visibleLimit = 3
}

/// Code the agent shows in the conversation: a listing, or a unified diff of a file.
nonisolated struct AgentCodeSnippet: Hashable, Sendable, Codable {
    /// Written as `{"code": "…"}` or `{"diff": {"before": "…", "after": "…"}}`.
    nonisolated enum Content: Hashable, Sendable, Codable {
        /// Line-numbered code, copied as written.
        case code(String)
        /// The rows are worked out when shown.
        case diff(before: String, after: String)

        private enum CodingKeys: String, CodingKey {
            case code, diff
        }

        private enum DiffKeys: String, CodingKey {
            case before, after
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let code = try container.decodeIfPresent(String.self, forKey: .code) {
                self = .code(code)
                return
            }
            let diff = try container.nestedContainer(keyedBy: DiffKeys.self, forKey: .diff)
            self = .diff(before: try diff.decode(String.self, forKey: .before), after: try diff.decode(String.self, forKey: .after))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .code(let code):
                try container.encode(code, forKey: .code)
            case .diff(let before, let after):
                var diff = container.nestedContainer(keyedBy: DiffKeys.self, forKey: .diff)
                try diff.encode(before, forKey: .before)
                try diff.encode(after, forKey: .after)
            }
        }
    }

    /// A file name or language, shown in the header.
    var title: String?
    var content: Content
}

/// One row of a unified diff, as drawn. Worked out when shown, never saved.
nonisolated struct AgentCodeDiffRow: Hashable, Sendable {
    /// A run of the row's text; a changed one is highlighted within its added or removed row.
    nonisolated struct Piece: Hashable, Sendable {
        var text: String
        var isChanged = false
    }

    var oldLine: Int?
    var newLine: Int?
    var tone: AgentToolDiff.Tone
    var pieces: [Piece]

    init(oldLine: Int?, newLine: Int?, tone: AgentToolDiff.Tone, pieces: [Piece]) {
        self.oldLine = oldLine
        self.newLine = newLine
        self.tone = tone
        self.pieces = pieces
    }

    /// A row that's one unchanged run.
    init(oldLine: Int?, newLine: Int?, tone: AgentToolDiff.Tone, text: String) {
        self.init(oldLine: oldLine, newLine: newLine, tone: tone, pieces: [Piece(text: text)])
    }

    /// The diff has one gutter: a removed row keeps its old number, every other row shows its new one.
    var gutterNumber: Int? {
        tone == .removed ? oldLine : newLine
    }

    var text: String {
        pieces.map(\.text).joined()
    }

    static func counts(_ rows: [AgentCodeDiffRow]) -> (added: Int, removed: Int) {
        (rows.count { $0.tone == .added }, rows.count { $0.tone == .removed })
    }
}
