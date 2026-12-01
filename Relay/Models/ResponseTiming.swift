import Foundation

nonisolated struct ResponseTiming: Codable, Hashable, Sendable {
    var dnsLookup: TimeInterval
    var tcpConnection: TimeInterval
    var tlsHandshake: TimeInterval
    var serverProcessing: TimeInterval
    var contentTransfer: TimeInterval
    var total: TimeInterval

    init(
        dnsLookup: TimeInterval = 0,
        tcpConnection: TimeInterval = 0,
        tlsHandshake: TimeInterval = 0,
        serverProcessing: TimeInterval = 0,
        contentTransfer: TimeInterval = 0,
        total: TimeInterval = 0
    ) {
        self.dnsLookup = dnsLookup
        self.tcpConnection = tcpConnection
        self.tlsHandshake = tlsHandshake
        self.serverProcessing = serverProcessing
        self.contentTransfer = contentTransfer
        self.total = total
    }

    var formattedTotal: String {
        if total < 1 {
            return String(format: "%.0f ms", total * 1000)
        } else {
            return String(format: "%.2f s", total)
        }
    }
}
