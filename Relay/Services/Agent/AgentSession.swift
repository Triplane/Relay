import Foundation
import Observation

/// What a turn needs from the window that started it.
struct AgentTurnContext {
    /// The sending window's undo stack. It's weak inside, so a closed window just records nothing.
    var undo: UndoRegistrar?
    /// The request open in that window when asked, so "this request" means something.
    var currentRequest: () -> UUID?
}

/// Thrown by a session's loop factory when the provider the turn would call hasn't been agreed to
/// (App Review guideline 5.1.2(i)): no request data may reach it until the user consents.
struct AgentConsentRequired: Error, Equatable {
    var providerId: UUID
}

/// One chat: its conversation, the transcript the model sees, and the turn running on it, if any.
/// Owned by `AgentController`, not by a window, so a turn outlives the sidebar that started it and
/// two windows on one chat see the same thing.
@Observable
final class AgentSession: AgentLoopHost {
    typealias LoopFactory = (AgentSession, AgentTurnContext) throws -> AgentLoop

    private(set) var conversation: AgentConversation
    private(set) var transcript: [AgentWireMessage]
    /// The reply being written. Separate from `conversation`, so only the view showing it updates
    /// with each token.
    private(set) var streamingText = ""
    private(set) var isRunning = false
    /// While a saved chat is being read from disk. It can't take a message until it's in.
    private(set) var isLoading = false
    /// Bumped whenever something new should come into view.
    private(set) var scrollTick = 0
    /// Since when the agent has been waiting on the model with nothing to show yet, or nil when it
    /// isn't. Shown below the messages, never saved.
    private(set) var thinkingStartedAt: Date?
    var isThinking: Bool { thinkingStartedAt != nil }
    /// A turn held back until the user agrees to send the chat to a provider. The sidebar shows
    /// `AgentConsentSheet` for it; `resumeAfterConsent()` or `declineConsent()` settles it.
    private(set) var pendingConsent: PendingConsent?

    struct PendingConsent: Equatable {
        var providerId: UUID
        fileprivate var resume: Resume

        fileprivate enum Resume: Equatable {
            /// The turn whose query is already in the transcript.
            case turn
            /// A notice's button, whose notice is still showing.
            case perform(AgentNotice.Action, noticeId: UUID)
        }
    }

    /// The last request the chat sent a model, kept only while the Developer menu is shown
    /// (`RecordingModelClient`). In memory, never saved.
    @ObservationIgnored var lastModelRequest: AgentModelRequestSnapshot?

    @ObservationIgnored var loopFactory: LoopFactory?
    /// Called when there's something new to save.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var lastContext: AgentTurnContext?
    @ObservationIgnored private var currentRunId: UUID?
    /// A cut-off reply left on screen by an error, which Retry replaces.
    @ObservationIgnored private var partialResponseId: UUID?
    @ObservationIgnored private var approvals: [String: CheckedContinuation<AgentApproval.State, Never>] = [:]
    /// What Allow for This Chat has covered. In memory only, so a relaunch asks again.
    @ObservationIgnored private var grants: Set<String> = []
    /// The current model call's web searches: the provider's ids and their rows.
    @ObservationIgnored private var webSearchSteps: [String: String] = [:]

    init(conversation: AgentConversation, transcript: [AgentWireMessage] = [], isLoading: Bool = false) {
        self.conversation = conversation
        self.transcript = transcript
        self.isLoading = isLoading
    }

    /// Fills in a saved chat once it's read, or leaves it empty if it couldn't be.
    func finishLoading(_ record: AgentChatRecord?) {
        guard isLoading else { return }
        isLoading = false
        if let record {
            conversation = record.conversation
            transcript = record.transcript
        }
        scrollTick += 1
    }

    var hasPendingApproval: Bool {
        conversation.messages.contains {
            if case .approval(let approval) = $0.content { return approval.state == .pending }
            return false
        }
    }

    var hasMessages: Bool { !conversation.messages.isEmpty }

    // MARK: - Turns

    /// Starts a turn with what the user asked. The chat takes on `workspaceId` the first time.
    func send(_ prompt: String, workspaceId: UUID, context: AgentTurnContext) {
        guard !isRunning, !isLoading else { return }
        if conversation.workspaceId == nil { conversation.workspaceId = workspaceId }
        if conversation.title == AgentConversation.untitled {
            conversation.title = Self.title(from: prompt)
        }
        lastContext = context
        partialResponseId = nil
        closeRun()
        appendMessage(.query(prompt))
        transcript.append(.user(prompt))
        guard let loop = makeLoop(resuming: .turn) else { return }
        start(loop)
    }

    /// Stops the turn. What's been written so far stays.
    func stop() {
        turnTask?.cancel()
    }

    /// Acts on a notice's button: asks the model again from the transcript, without re-running tools.
    func perform(_ action: AgentNotice.Action, noticeId: UUID) {
        guard !isRunning, lastContext != nil else { return }
        // Built before the notice goes, so a refusal (no consent, no key) leaves it to try again.
        guard let loop = makeLoop(resuming: .perform(action, noticeId: noticeId)) else { return }
        removeMessage(noticeId)
        if action == .retry, let partialResponseId {
            removeMessage(partialResponseId)
            self.partialResponseId = nil
        }
        start(loop)
    }

    /// Carries on with the turn that waited for consent, once the user has given it. If consent
    /// still isn't there (it was revoked meanwhile), it asks again.
    func resumeAfterConsent() {
        guard let pending = pendingConsent, !isRunning else { return }
        pendingConsent = nil
        switch pending.resume {
        case .turn:
            guard let loop = makeLoop(resuming: .turn) else { return }
            start(loop)
        case .perform(let action, let noticeId):
            perform(action, noticeId: noticeId)
        }
    }

    /// Drops the turn that waited for consent. A query already in the transcript gets a Retry
    /// notice, so the chat can go on once the user changes their mind.
    func declineConsent() {
        guard let pending = pendingConsent else { return }
        pendingConsent = nil
        if pending.resume == .turn {
            appendNotice("The chat wasn't sent.", isError: false, action: .retry)
        }
    }

    /// Asks again with `context`, for a chat loaded from disk, which has no window attached yet.
    func adopt(_ context: AgentTurnContext) {
        lastContext = context
    }

    /// Builds the turn's loop. Nil when it can't run: consent is missing (`pendingConsent` is set
    /// for the sidebar to ask), or another reason is shown as a notice. Nothing reaches the model.
    private func makeLoop(resuming resume: PendingConsent.Resume) -> AgentLoop? {
        guard let context = lastContext, let loopFactory else { return nil }
        do {
            return try loopFactory(self, context)
        } catch let consent as AgentConsentRequired {
            pendingConsent = PendingConsent(providerId: consent.providerId, resume: resume)
        } catch {
            appendNotice(error.localizedDescription, isError: true, action: nil)
        }
        return nil
    }

    private func start(_ loop: AgentLoop) {
        isRunning = true
        turnTask = Task {
            do {
                switch try await loop.run(host: self) {
                case .answered(let truncated):
                    if truncated { appendNotice("The model ran out of room, so its reply may be cut off.", isError: false, action: nil) }
                case .reachedStepLimit:
                    appendNotice("The agent reached its step limit.", isError: false, action: .continueTurn)
                }
            } catch is CancellationError {
                endCancelledTurn()
            } catch {
                endFailedTurn(error)
            }
            hideThinking()
            streamingText = ""
            isRunning = false
            turnTask = nil
            changed()
        }
    }

    private func endCancelledTurn() {
        let partial = streamingText
        if !partial.isEmpty {
            appendMessage(.response(partial))
            transcript.append(.assistant(text: partial, toolCalls: []))
        }
        settleRunningSteps(as: .cancelled)
        transcript = transcript.repaired(reason: "Error: The user stopped this before it finished.")
    }

    private func endFailedTurn(_ error: Error) {
        if !streamingText.isEmpty {
            partialResponseId = appendMessage(.response(streamingText))
        }
        settleRunningSteps(as: .failed)
        transcript = transcript.repaired()
        appendNotice(error.localizedDescription, isError: true, action: .retry)
    }

    /// Ends a turn for good as Relay quits.
    func cancelForTermination() async {
        let task = turnTask
        task?.cancel()
        await task?.value
    }

    // MARK: - AgentLoopHost

    func append(_ message: AgentWireMessage) {
        transcript.append(message)
        changed()
    }

    func modelCallWillStart() {
        streamingText = ""
        webSearchSteps = [:]
        showThinking()
    }

    func modelDidProduce(_ delta: AgentModelDelta) {
        switch delta {
        case .text(let text):
            hideThinking()
            streamingText += text
            scrollTick += 1
        case .reasoning:
            break
        case .webSearch(let event):
            show(event)
        }
    }

    private func show(_ event: AgentWebSearchEvent) {
        let step = AgentToolPresentation.webSearchStep(event)
        if let id = webSearchSteps[event.id] {
            finishStep(id: id) { _ in
                var updated = step
                updated.id = id
                return updated
            }
        } else {
            webSearchSteps[event.id] = beginStep(step)
        }
        // The model carries on writing once a search ends.
        if event.state != .running, streamingText.isEmpty { showThinking() }
    }

    func modelCallDidFinish(_ reply: AgentModelReply) {
        hideThinking()
        streamingText = ""
        if !reply.reasoning.isEmpty {
            _ = beginStep(AgentToolPresentation.reasoningStep(reply.reasoning))
        }
        if webSearchSteps.isEmpty, !reply.citations.isEmpty {
            _ = beginStep(AgentToolPresentation.webSearchStep(citations: reply.citations))
        }
        if !reply.text.isEmpty {
            closeRun()
            appendMessage(.response(reply.text))
        }
        changed()
    }

    // MARK: - Steps

    /// Adds a row to the run in progress, starting one if need be, and returns its id. Some servers
    /// reuse call ids between replies, so a repeat is told apart.
    @discardableResult
    func beginStep(_ step: AgentToolStep) -> String {
        hideThinking()
        var step = step
        updateCurrentRun { run in
            if run.steps.contains(where: { $0.id == step.id }) {
                step.id += "-\(UUID().uuidString)"
            }
            run.steps.append(step)
        }
        return step.id
    }

    func finishStep(id: String, _ update: (AgentToolStep) -> AgentToolStep) {
        updateCurrentRun { run in
            guard let index = run.steps.firstIndex(where: { $0.id == id }) else { return }
            run.steps[index] = update(run.steps[index])
        }
    }

    /// Adds a change to the run's chips. One target keeps one chip, showing its changes as one.
    func addDiff(_ diff: AgentToolDiff) {
        updateCurrentRun { run in
            if let index = run.diffs.firstIndex(where: { $0.id == diff.id }) {
                run.diffs[index] = AgentToolPresentation.merged(run.diffs[index], with: diff)
            } else {
                run.diffs.append(diff)
            }
        }
    }

    func addCode(_ snippet: AgentCodeSnippet) {
        closeRun()
        appendMessage(.code(snippet))
    }

    private func updateCurrentRun(_ update: (inout AgentToolRun) -> Void) {
        if currentRunId == nil {
            currentRunId = appendMessage(.toolRun(AgentToolRun(summary: "", steps: [], diffs: [])))
        }
        guard let id = currentRunId, let index = conversation.messages.firstIndex(where: { $0.id == id }),
              case .toolRun(var run) = conversation.messages[index].content else { return }
        update(&run)
        run.summary = AgentToolPresentation.summary(run.steps)
        conversation.messages[index].content = .toolRun(run)
        changed()
    }

    /// The next step starts a new run, below whatever's added next.
    private func closeRun() {
        currentRunId = nil
    }

    private func settleRunningSteps(as status: AgentToolStep.Status) {
        for index in conversation.messages.indices {
            guard case .toolRun(var run) = conversation.messages[index].content,
                  run.steps.contains(where: { $0.status == .running }) else { continue }
            for step in run.steps.indices where run.steps[step].status == .running {
                run.steps[step].status = status
            }
            conversation.messages[index].content = .toolRun(run)
        }
    }

    // MARK: - Approvals

    /// Shows `approval` and waits for the answer. Stopping the turn answers it `.cancelled`.
    func requestApproval(_ approval: AgentApproval) async -> AgentApproval.State {
        hideThinking()
        closeRun()
        appendMessage(.approval(approval))
        let callId = approval.callId
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                    updateApproval(callId, state: .cancelled)
                } else {
                    approvals[callId] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.answerApproval(callId, with: .cancelled) }
        }
    }

    /// The user's answer. A second answer, from another window, finds nothing left to resume.
    func answerApproval(_ callId: String, with state: AgentApproval.State) {
        guard let continuation = approvals.removeValue(forKey: callId) else { return }
        updateApproval(callId, state: state)
        continuation.resume(returning: state)
    }

    private func updateApproval(_ callId: String, state: AgentApproval.State) {
        guard let index = conversation.messages.lastIndex(where: {
            if case .approval(let approval) = $0.content { return approval.callId == callId && approval.state == .pending }
            return false
        }), case .approval(var approval) = conversation.messages[index].content else { return }
        approval.state = state
        conversation.messages[index].content = .approval(approval)
        changed()
    }

    func hasGrant(_ key: String) -> Bool { grants.contains(key) }
    func addGrant(_ key: String) { grants.insert(key) }

    // MARK: - Messages

    @discardableResult
    private func appendMessage(_ content: AgentChatMessage.Content) -> UUID {
        let message = AgentChatMessage(content: content)
        conversation.messages.append(message)
        conversation.updatedAt = Date()
        changed()
        return message.id
    }

    private func removeMessage(_ id: UUID) {
        conversation.messages.removeAll { $0.id == id }
        changed()
    }

    private func appendNotice(_ text: String, isError: Bool, action: AgentNotice.Action?) {
        hideThinking()
        closeRun()
        appendMessage(.notice(AgentNotice(text: text, isError: isError, action: action)))
    }

    private func showThinking() {
        guard thinkingStartedAt == nil else { return }
        thinkingStartedAt = Date()
        scrollTick += 1
    }

    private func hideThinking() {
        guard thinkingStartedAt != nil else { return }
        thinkingStartedAt = nil
    }

    private func changed() {
        scrollTick += 1
        onChange?()
    }

    private static func title(from prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 80 ? String(trimmed.prefix(80)) + "…" : trimmed
    }
}

/// A chat as it's kept on disk.
nonisolated struct AgentChatRecord: Codable, Hashable, Sendable {
    var conversation: AgentConversation
    var transcript: [AgentWireMessage]

    /// This chat as it should be after a relaunch: nothing is still running or waiting, and the
    /// model's transcript is one a provider will accept. Approvals are never resumed.
    func settled() -> AgentChatRecord {
        var record = self
        record.conversation.messages = conversation.messages.map { message in
            var message = message
            switch message.content {
            case .approval(var approval) where approval.state == .pending:
                approval.state = .interrupted
                message.content = .approval(approval)
            case .toolRun(var run):
                for index in run.steps.indices where run.steps[index].status == .running {
                    run.steps[index].status = .interrupted
                }
                message.content = .toolRun(run)
            default:
                break
            }
            return message
        }
        record.transcript = transcript.repaired(reason: "Error: Relay quit before this finished.")
        return record
    }
}

/// Where chats are kept. A protocol so tests needn't touch the disk.
nonisolated protocol AgentChatStoring: Sendable {
    /// Whether the chat was written. Without an encryption key it isn't.
    func saveAgentChat(_ record: AgentChatRecord) async -> Bool
    /// The summary of every chat that could be read. An unreadable file is left where it is.
    func loadAgentChatSummaries() async -> [AgentChatSummary]
    /// The whole chat, or nil if it can't be read.
    func loadAgentChat(id: UUID) async -> AgentChatRecord?
    func deleteAgentChat(id: UUID) async
}
