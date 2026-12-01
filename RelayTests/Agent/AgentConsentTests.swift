import Foundation
import Testing
@testable import Relay

/// Agent consent (App Review guideline 5.1.2(i)) holds on every way into a turn, not only the
/// sidebar's Send button: nothing reaches a provider the user hasn't agreed to.
@MainActor
struct AgentConsentTests {
    let fixture: MCPFixture
    let intelligence: IntelligenceController
    let client: ScriptedModelClient
    let agent: AgentController
    let providerId: UUID
    let context = AgentTurnContext(undo: nil, currentRequest: { nil })

    init() async throws {
        fixture = await MCPFixture()
        let server = StubIntelligenceServer { _ in (200, StubIntelligenceServer.modelsJSON) }
        intelligence = IntelligenceController(
            keyStore: InMemorySecretStore(),
            defaults: try #require(UserDefaults(suiteName: "AgentConsentTests.\(UUID().uuidString)")),
            transport: server.transport,
            modelCache: InMemoryIntelligenceModelCache()
        )
        providerId = intelligence.addProvider(.openAI)
        await intelligence.setKey("sk-test", for: providerId)?.value
        var provider = try #require(intelligence.provider(providerId))
        provider.defaultModel = "gpt-5"
        intelligence.update(provider)
        // A failure first, so the chat ends with a Retry notice; then answers.
        let client = ScriptedModelClient([.failure(AgentModelError.rateLimited(nil))])
        self.client = client
        agent = AgentController(
            appState: fixture.appState,
            intelligence: intelligence,
            store: InMemoryAgentChatStore(),
            clientFactory: { _, _, _ in client }
        )
    }

    private func settle(_ session: AgentSession) async {
        for _ in 0..<500 where session.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func retryNotice(in session: AgentSession) -> UUID? {
        session.conversation.messages.last { message in
            if case .notice(let notice) = message.content { return notice.action == .retry }
            return false
        }?.id
    }

    @Test func sendWithoutConsentWaitsForIt() async throws {
        let session = agent.session(id: UUID())
        session.send("Hello", workspaceId: fixture.workspace.id, context: context)

        #expect(client.requests.isEmpty)
        #expect(session.pendingConsent?.providerId == providerId)
        #expect(!session.isRunning)

        intelligence.grantAgentConsent(providerId)
        session.resumeAfterConsent()
        await settle(session)
        #expect(client.requests.count == 1)
        #expect(session.pendingConsent == nil)
    }

    @Test func decliningLeavesARetryAndSendsNothing() async throws {
        let session = agent.session(id: UUID())
        session.send("Hello", workspaceId: fixture.workspace.id, context: context)
        session.declineConsent()

        #expect(client.requests.isEmpty)
        #expect(session.pendingConsent == nil)
        #expect(retryNotice(in: session) != nil)
    }

    @Test func retryAfterConsentIsRevokedAsksAgain() async throws {
        intelligence.grantAgentConsent(providerId)
        let session = agent.session(id: UUID())
        session.send("Hello", workspaceId: fixture.workspace.id, context: context)
        await settle(session)
        #expect(client.requests.count == 1)
        let noticeId = try #require(retryNotice(in: session))

        intelligence.revokeAgentConsent(providerId)
        session.perform(.retry, noticeId: noticeId)

        #expect(client.requests.count == 1, "Nothing was sent")
        #expect(session.pendingConsent?.providerId == providerId)
        #expect(retryNotice(in: session) == noticeId, "The notice stays, so Retry can be tried again")

        intelligence.grantAgentConsent(providerId)
        session.resumeAfterConsent()
        await settle(session)
        #expect(client.requests.count == 2)
        #expect(retryNotice(in: session) == nil)
    }

    @Test func continueWithoutConsentSendsNothing() async throws {
        intelligence.grantAgentConsent(providerId)
        let session = agent.session(id: UUID())
        session.send("Hello", workspaceId: fixture.workspace.id, context: context)
        await settle(session)
        intelligence.revokeAgentConsent(providerId)

        session.perform(.continueTurn, noticeId: UUID())

        #expect(client.requests.count == 1)
        #expect(session.pendingConsent != nil)
    }

    @Test func aChatLoadedFromDiskCantSkipConsent() async throws {
        let conversation = AgentConversation(title: "Saved", messages: [
            AgentChatMessage(content: .query("Hello")),
            AgentChatMessage(content: .notice(AgentNotice(text: "Failed.", isError: true, action: .retry)))
        ], workspaceId: fixture.workspace.id)
        let store = InMemoryAgentChatStore(records: [AgentChatRecord(conversation: conversation, transcript: [.user("Hello")])])
        let client = self.client
        let agent = AgentController(appState: fixture.appState, intelligence: intelligence, store: store, clientFactory: { _, _, _ in client })
        await agent.load()
        let session = try #require(await agent.open(conversation.id))

        session.adopt(context)
        session.perform(.retry, noticeId: conversation.messages[1].id)

        #expect(client.requests.isEmpty)
        #expect(session.pendingConsent?.providerId == providerId)
    }

    @Test func aLocalProviderNeedsNoConsent() async throws {
        let local = intelligence.addProvider(.ollama)
        var provider = try #require(intelligence.provider(local))
        provider.defaultModel = "llama3"
        intelligence.update(provider)
        intelligence.setDefault(local)

        let session = agent.session(id: UUID())
        session.send("Hello", workspaceId: fixture.workspace.id, context: context)
        await settle(session)

        #expect(session.pendingConsent == nil)
        #expect(client.requests.count == 1)
    }
}
