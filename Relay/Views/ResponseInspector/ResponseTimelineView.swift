import SwiftUI

struct ResponseTimelineView: View {
    let timing: ResponseTiming
    let responseSize: String
    /// The response was an event stream, so transfer is the time the stream was open.
    var isStream = false
    /// The redirects followed before the response, each drawn as its own row.
    var redirects: [RedirectHop] = []
    var finalStatusCode = 0

    /// One request in the redirect chain, placed on the send's time axis.
    private struct ChainRow: Identifiable {
        let id: Int
        let label: String
        let statusCode: Int
        let start: TimeInterval
        let duration: TimeInterval
    }

    /// Each redirect after the one before it, then the final response with whatever time is left.
    private var chainRows: [ChainRow] {
        var rows: [ChainRow] = []
        var start: TimeInterval = 0
        for (index, hop) in redirects.enumerated() {
            rows.append(ChainRow(id: index, label: Self.label(hop.statusCode, hop.url), statusCode: hop.statusCode, start: start, duration: hop.timing.total))
            start += hop.timing.total
        }
        rows.append(ChainRow(
            id: redirects.count,
            label: Self.label(finalStatusCode, redirects.last?.location ?? ""),
            statusCode: finalStatusCode,
            start: min(start, timing.total),
            duration: max(timing.total - start, 0)
        ))
        return rows
    }

    private var segments: [(String, TimeInterval, Color)] {
        [
            ("DNS Lookup", timing.dnsLookup, .blue),
            ("TCP Connect", timing.tcpConnection, .green),
            ("TLS Handshake", timing.tlsHandshake, .orange),
            ("Server Processing", timing.serverProcessing, .purple),
            (isStream ? "Streaming" : "Content Transfer", timing.contentTransfer, .cyan),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                HStack {
                    Text("Total Time:")
                        .font(.headline)
                    Text(timing.formattedTotal)
                        .font(.headline.monospaced())
                        .foregroundStyle(.secondary)
                }

                Divider()
                    .frame(height: 16)

                HStack {
                    Text("Response Size:")
                        .font(.headline)
                    Text(responseSize)
                        .font(.headline.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            if timing.total > 0, !redirects.isEmpty {
                redirectChain

                Divider()

                Text("Final Response")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if timing.total > 0 {
                // Bar chart
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(segments, id: \.0) { label, duration, color in
                        HStack(spacing: 8) {
                            Text(label)
                                .font(.caption)
                                .frame(width: 120, alignment: .trailing)
                                .foregroundStyle(.secondary)

                            GeometryReader { geo in
                                let fraction = timing.total > 0 ? duration / timing.total : 0
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(color)
                                    .frame(width: max(fraction * geo.size.width, duration > 0 ? 2 : 0))
                            }
                            .frame(height: 8)

                            Text(formatDuration(duration))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 70, alignment: .trailing)
                        }
                    }
                }

                Divider()

                // Waterfall view (horizontal stacked bar)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Waterfall")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    GeometryReader { geo in
                        HStack(spacing: 0) {
                            ForEach(segments, id: \.0) { _, duration, color in
                                let fraction = timing.total > 0 ? duration / timing.total : 0
                                Rectangle()
                                    .fill(color)
                                    .frame(width: max(fraction * geo.size.width, 0))
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .frame(height: 8)

                    // Legend
                    HStack(spacing: 12) {
                        ForEach(segments, id: \.0) { label, _, color in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 6, height: 6)
                                Text(label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Spacer()
        }
        .padding(16)
    }

    /// A waterfall of the redirect chain: one row per request, coloured by its status.
    private var redirectChain: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Redirect Chain")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            ForEach(chainRows) { row in
                HStack(spacing: 8) {
                    Text(row.label)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 120, alignment: .trailing)
                        .foregroundStyle(.secondary)
                        .help(row.label)

                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(HTTPStatusBadge.color(for: row.statusCode))
                            .frame(width: max(row.duration / timing.total * geo.size.width, 2))
                            .offset(x: min(row.start / timing.total, 1) * geo.size.width)
                    }
                    .frame(height: 8)
                    .clipped()

                    Text(formatDuration(row.duration))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("response-redirects-timeline-\(row.id)")
            }
        }
    }

    /// A row's label: the status and the host it came from, such as "301 example.com".
    private static func label(_ statusCode: Int, _ url: String) -> String {
        let host = URLComponents(string: url)?.host ?? url
        return host.isEmpty ? "\(statusCode)" : "\(statusCode) \(host)"
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        if duration == 0 { return "0 ms" }
        if duration < 1 {
            return String(format: "%.1f ms", duration * 1000)
        }
        return String(format: "%.2f s", duration)
    }
}
