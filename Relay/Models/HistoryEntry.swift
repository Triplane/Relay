import Foundation

nonisolated struct HistoryEntry: Codable, Identifiable, Sendable {
    var id: UUID
    var request: HTTPRequestModel
    var response: HTTPResponseModel?
    var timestamp: Date

    init(
        id: UUID = UUID(),
        request: HTTPRequestModel,
        response: HTTPResponseModel? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.request = request
        self.response = response
        self.timestamp = timestamp
    }

    var formattedTimestamp: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: timestamp, relativeTo: Date())
    }
}
