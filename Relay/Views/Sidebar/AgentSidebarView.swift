import BorderBeamKit
import SwiftUI

/// The sidebar's Agent mode: a conversation above the prompt field. Its title and History button
/// are in the sidebar's top bar (`AgentTopBar`), and its model picker in the prompt field. The chat
/// is `AgentController`'s, so a turn carries on while this view is gone. The model is
/// `IntelligenceController`'s, shared by every window and kept across chats and launches.
struct AgentSidebarView: View {
    @Binding var prompt: String
    let session: AgentSession
    @Environment(AgentController.self) private var agent
    @Environment(IntelligenceController.self) private var intelligence
    @Environment(WindowState.self) private var windowState
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFocused = false
    @State private var isPickingModel = false
    @State private var isShowingTools = false
    @State private var isBeamActive = false
    /// The provider a new message waits on consent for. A turn already in the session that needs
    /// consent (Retry, Continue) is `session.pendingConsent` instead.
    @State private var consentProvider: IntelligenceProvider?

    static let cornerRadius: CGFloat = 16
    static let sendButtonInset: CGFloat = 6
    /// Room under the text for the send button.
    static let bottomMargin: CGFloat = 26
    static let minimumFieldHeight: CGFloat = 64
    static let maximumFieldHeight: CGFloat = 200
    /// One turn of the beam, a little quicker than BorderBeamKit's 1.96s, so both turns take
    /// 3.2s.
    static let beamRotation: Double = 1.6
    /// How many turns it makes each time the sidebar appears.
    private static let beamTurns: Double = 2
    /// BorderBeamKit's fade-out (its `beam-spec.json`'s `fadeOutSeconds`, which it doesn't
    /// expose).
    private static let beamFadeOut: Double = 0.5

    var body: some View {
        // A container rather than a `Group`, whose modifiers would apply to each branch and restart
        // the load when the content switches.
        ZStack {
            if needsProvider {
                AgentNoProvidersView()
            } else {
                conversation
            }
        }
        // The Requests bottom bar is removed a moment after this view appears. Inside its safe
        // area, the content would start above the bar and then drop into place.
        .ignoresSafeArea(.container, edges: .bottom)
        .task {
            // So the model picker opens with current lists.
            intelligence.refreshModelsIfNeeded()
            await agent.load()
        }
        .sheet(item: consentPrompt) { prompt in
            AgentConsentSheet(providerName: prompt.provider.displayName) {
                intelligence.grantAgentConsent(prompt.provider.id)
                if prompt.resumesSession {
                    session.resumeAfterConsent()
                } else {
                    startTurn()
                }
            }
            .systemTheme()
        }
    }

    private struct ConsentPrompt: Identifiable {
        var provider: IntelligenceProvider
        /// Whether it's for the session's held-back turn rather than a new message.
        var resumesSession: Bool
        var id: String { "\(provider.id)-\(resumesSession)" }
    }

    /// The consent the sidebar is asking for. Dismissing the sheet without allowing drops it.
    private var consentPrompt: Binding<ConsentPrompt?> {
        Binding {
            if let consentProvider {
                return ConsentPrompt(provider: consentProvider, resumesSession: false)
            }
            if let pending = session.pendingConsent, let provider = intelligence.provider(pending.providerId) {
                return ConsentPrompt(provider: provider, resumesSession: true)
            }
            return nil
        } set: { prompt in
            guard prompt == nil else { return }
            consentProvider = nil
            // After Allow this finds nothing pending; after Cancel it drops the held-back turn.
            session.declineConsent()
        }
    }

    /// With no provider there's nothing to talk to, but a chat from before one was removed can
    /// still be read.
    private var needsProvider: Bool {
        intelligence.providers.isEmpty && session.conversation.messages.isEmpty
    }

    private var conversation: some View {
        AgentMessagesView(session: session, context: turnContext)
            // Another chat starts again at its latest message, with its own scroll position and
            // collapsed tool runs; the prompt field (and its beam) stays as it is.
            .id(session.conversation.id)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                promptField
                    .padding(8)
            }
            .task {
                await playBeam()
            }
    }

    private var turnContext: AgentTurnContext {
        AgentTurnContext(
            undo: windowState.undoRegistrar,
            currentRequest: { [weak windowState] in windowState?.currentRequestId }
        )
    }

    private var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        !trimmedPrompt.isEmpty && !session.isRunning && windowState.workspaceId != nil && agent.canSend(in: session)
    }

    private func send() {
        guard canSend, let model = intelligence.resolvedAgentModel, let provider = intelligence.provider(model.providerID) else { return }
        if intelligence.needsAgentConsent(provider.id) {
            consentProvider = provider
        } else {
            startTurn()
        }
    }

    private func startTurn() {
        guard canSend, let workspaceId = windowState.workspaceId else { return }
        let text = trimmedPrompt
        prompt = ""
        session.send(text, workspaceId: workspaceId, context: turnContext)
    }

    /// Two turns of the beam each time the sidebar appears, fading in as it starts and out as it
    /// ends, then nothing, so it greets rather than distracts. It stays off under Reduce Motion.
    private func playBeam() async {
        guard !reduceMotion else { return }
        isBeamActive = true
        // Turned off one fade-out early, so the beam is gone just as it completes its last turn.
        try? await Task.sleep(for: .seconds(Self.beamRotation * Self.beamTurns - Self.beamFadeOut))
        isBeamActive = false
    }

    private var promptField: some View {
        InsetTextEditorRepresentable(
            text: $prompt,
            minHeight: Self.minimumFieldHeight,
            maxHeight: Self.maximumFieldHeight,
            bottomMargin: Self.bottomMargin,
            onFocusChange: { isFocused = $0 },
            onReturn: send
        )
        // The field holds its height for its text, rather than taking the whole column.
        .fixedSize(horizontal: false, vertical: true)
        // Past its maximum height the text scrolls; it stops short of the send button's strip
        // rather than passing under the button.
        .mask {
            Rectangle().padding(.bottom, Self.bottomMargin)
        }
        .uiTarget("sidebar.agent.prompt")
        .overlay(alignment: .topLeading) {
            if prompt.isEmpty {
                Text("Ask Agent")
                    .font(Font(InsetTextEditorRepresentable.font))
                    .foregroundStyle(Color(nsColor: .placeholderTextColor))
                    .padding(.vertical, InsetTextEditorRepresentable.verticalInset)
                    .padding(.horizontal, InsetTextEditorRepresentable.lineFragmentPadding)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 4) {
                Button {
                    isShowingTools = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .tooltip("Tools")
                .accessibilityLabel("Tools")
                .accessibilityIdentifier("sidebar.agent.toolSettingsButton")
                .popover(isPresented: $isShowingTools, arrowEdge: .top) {
                    AgentToolsPopover()
                }

                Spacer(minLength: 4)

                // Ahead of the spacer, so a long model name is cut off only when there's no room.
                AgentModelPickerButton(model: intelligence.resolvedAgentModel) { isPickingModel = true }
                    .layoutPriority(1)
                if session.isRunning {
                    Button(action: session.stop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Stop")
                    .accessibilityIdentifier("sidebar.agent.stopButton")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                    .uiTarget("sidebar.agent.sendButton")
                }
            }
            .padding(Self.sendButtonInset)
        }
        .sheet(isPresented: $isPickingModel) {
            AgentModelPickerSheet(currentId: intelligence.resolvedAgentModel?.id) {
                intelligence.chooseAgentModel($0)
            }
                .systemTheme()
        }
        .glassEffect(theme.glass, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
        // Two turns of a beam around the field's edge as the sidebar appears (`playBeam`). Once
        // it has faded out, BorderBeamKit removes its layers, so nothing keeps animating.
        .borderBeam(
            .md,
            theme: .auto,
            duration: Self.beamRotation,
            active: isBeamActive,
            borderRadius: Self.cornerRadius
        )
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .stroke(theme.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// What the Agent sidebar shows until a provider is connected.
private struct AgentNoProvidersView: View {
    @Environment(SettingsNavigation.self) private var settingsNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentUnavailableView {
            Label("No AI Providers", systemImage: SettingsView.Pane.intelligence.icon)
        } description: {
            Text("Connect a provider to use the agent.")
        } actions: {
            Button("Add Provider…", action: openProviders)
                .buttonStyle(.glass)
                .accessibilityIdentifier("sidebar.agent.noProviders.addProvider")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.agent.noProviders")
    }

    /// Settings is a plain `Window` scene (see `RelayApp`), so `SettingsLink` can't open it.
    private func openProviders() {
        settingsNavigation.show(SettingsView.Location(pane: .intelligence))
        openWindow(id: "settings")
    }
}

/// The conversation's messages, scrolling above the prompt field.
private struct AgentMessagesView: View {
    let session: AgentSession
    let context: AgentTurnContext
    @State private var scrollPosition = ScrollPosition()
    /// Whether new content scrolls into view: until the user scrolls away from the end.
    @State private var isFollowing = true

    /// How near the end still counts as being at it.
    private static let followDistance: CGFloat = 48

    var body: some View {
        ScrollView {
            // Not lazy: a tool run's expanded rows would collapse after scrolling out of view.
            VStack(alignment: .leading, spacing: 16) {
                ForEach(session.conversation.messages) { message in
                    switch message.content {
                    case .query(let text):
                        AgentChatQuery(text: text)
                    case .response(let text):
                        AgentChatResponse(text: text)
                    case .toolRun(let run):
                        AgentToolChips(run: run)
                    case .code(let snippet):
                        AgentCodeBlock(snippet: snippet)
                    case .approval(let approval):
                        AgentApprovalCard(approval: approval) { session.answerApproval(approval.callId, with: $0) }
                    case .notice(let notice):
                        AgentNoticeRow(notice: notice) { action in
                            session.adopt(context)
                            session.perform(action, noticeId: message.id)
                        }
                    }
                }
                AgentThinkingRow(session: session)
                AgentStreamingResponse(session: session)
            }
            .padding(12)
        }
        // A short conversation starts at the top; a long one opens at its latest message. There's
        // no bottom anchor for size changes, which would move a tool row out from under the
        // pointer as it expands: what's new scrolls itself into view through `scrollPosition`.
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($scrollPosition)
        // Only the user's own scrolling changes this, so a row growing under the pointer doesn't.
        .onScrollPhaseChange { oldPhase, newPhase, context in
            guard oldPhase != .idle || newPhase != .idle else { return }
            let geometry = context.geometry
            let distance = geometry.contentSize.height + geometry.contentInsets.bottom
                - geometry.contentOffset.y - geometry.containerSize.height
            isFollowing = distance <= Self.followDistance
        }
        .background {
            AgentScrollFollower(session: session, isFollowing: $isFollowing, scrollPosition: $scrollPosition)
        }
        .accessibilityIdentifier("sidebar.agent.messages")
    }
}

/// Keeps the end of the chat in view as it grows. A view of its own so that reading the tick, which
/// changes with every token, doesn't update the message list.
private struct AgentScrollFollower: View {
    let session: AgentSession
    @Binding var isFollowing: Bool
    @Binding var scrollPosition: ScrollPosition

    var body: some View {
        Color.clear
            .onChange(of: session.scrollTick) {
                if isFollowing { scrollPosition.scrollTo(edge: .bottom) }
            }
            .onChange(of: session.isRunning) { _, isRunning in
                // Sending is a clear sign of wanting to see the answer.
                if isRunning { isFollowing = true }
            }
    }
}
