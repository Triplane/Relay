import Foundation
import Testing
@testable import Relay

/// Drafts keep the order the user gives them across launches.
struct DraftOrderPersistenceTests {
    private func draft(createdSecondsAgo seconds: TimeInterval) -> HTTPRequestModel {
        HTTPRequestModel(workspaceId: UUID(), createdAt: Date(timeIntervalSinceNow: -seconds))
    }

    @Test func withoutSavedOrderDraftsFollowCreationOrder() {
        let older = draft(createdSecondsAgo: 60)
        let newer = draft(createdSecondsAgo: 1)

        #expect(AppState.orderedDraftIds(loaded: [newer, older], savedOrder: nil) == [older.id, newer.id])
    }

    @Test func savedOrderWinsAndUnknownDraftsFollowInCreationOrder() {
        let a = draft(createdSecondsAgo: 50)
        let b = draft(createdSecondsAgo: 40)
        let c = draft(createdSecondsAgo: 30)
        let d = draft(createdSecondsAgo: 20)
        let missing = UUID()

        let order = AppState.orderedDraftIds(loaded: [a, b, c, d], savedOrder: [c.id, missing, a.id, c.id])

        #expect(order == [c.id, a.id, b.id, d.id])
    }

    @Test func legacyAppStateWithoutDraftOrderDecodes() throws {
        let workspaceId = UUID()
        let json = #"{"lastWorkspaceId":"\#(workspaceId.uuidString)"}"#
        let state = try JSONDecoder().decode(StorageService.PersistedAppState.self, from: Data(json.utf8))

        #expect(state.lastWorkspaceId == workspaceId)
        #expect(state.draftOrder == nil)
    }

    @Test func draftOrderRoundTripsThroughStorage() async throws {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayDraftOrderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseURL) }
        let storage = StorageService(
            baseURL: baseURL,
            dataKeyStore: InMemorySecretStore()
        )
        let first = draft(createdSecondsAgo: 30)
        let second = draft(createdSecondsAgo: 10)
        try await storage.saveDraft(first)
        try await storage.saveDraft(second)
        try await storage.saveAppState(StorageService.PersistedAppState(lastWorkspaceId: nil, draftOrder: [second.id, first.id]))

        let loaded = try await storage.loadAllDrafts()
        let savedOrder = try await storage.loadAppState()?.draftOrder

        #expect(AppState.orderedDraftIds(loaded: loaded, savedOrder: savedOrder) == [second.id, first.id])
    }
}
