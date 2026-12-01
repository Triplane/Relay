import SwiftUI

/// Finds chats in History. Pure, so it's tested without a view.
nonisolated enum AgentHistorySearch {
    /// The chats matching `query`, newest first. Every word of the query has to appear in the
    /// title or in something the user or agent wrote, ignoring case and diacritics; an empty query
    /// matches everything. It reads the chats' summaries, which hold that text, so no chat is
    /// opened to search it.
    static func results(_ chats: [AgentChatSummary], matching query: String) -> [AgentChatSummary] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = terms.isEmpty ? chats : chats.filter { chat in
            let texts = [chat.title] + chat.searchableTexts
            return terms.allSatisfy { term in
                texts.contains { $0.localizedStandardContains(term) }
            }
        }
        // `sorted` isn't stable, so ties keep their order through their index.
        return matches.enumerated()
            .sorted { ($0.element.updatedAt, $1.offset) > ($1.element.updatedAt, $0.offset) }
            .map(\.element)
    }

    /// When a chat was last updated, as History lists it: the time today, "Yesterday", the
    /// weekday within the last week, then the date, with the year once it isn't this year's.
    static func dateLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        var calendar = calendar
        calendar.locale = locale
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(style.hour().minute())
        }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days == 1 {
            return String(localized: "Yesterday")
        }
        if days > 1, days < 7 {
            return date.formatted(style.weekday(.wide))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(style.month(.abbreviated).day())
        }
        return date.formatted(style.month(.abbreviated).day().year())
    }
}

/// The Agent sidebar's History sheet: the chats, newest first, in an `AgentPickerSheet`. Choosing
/// one shows it in the sidebar.
struct AgentHistoryView: View {
    let conversations: [AgentChatSummary]
    /// The chat the sidebar is showing, selected when the sheet opens.
    let currentId: AgentChatSummary.ID?
    let open: (AgentChatSummary) -> Void
    let delete: (AgentChatSummary) -> Void

    var body: some View {
        AgentPickerSheet(
            searchPrompt: "Search History",
            items: conversations,
            currentId: currentId,
            sections: { conversations, query in
                [AgentPickerSection(id: "chats", title: nil, items: AgentHistorySearch.results(conversations, matching: query))]
            },
            emptyTitle: "No Chats",
            emptySymbol: "bubble.left.and.bubble.right",
            choose: open,
            row: { conversation, isSelected in
                HStack(spacing: 12) {
                    Text(verbatim: conversation.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    AgentPickerDetail(
                        text: AgentHistorySearch.dateLabel(for: conversation.updatedAt),
                        isSelected: isSelected
                    )
                }
                .contextMenu {
                    Button("Delete Chat", role: .destructive) { delete(conversation) }
                }
            },
            accessibilityPrefix: "sidebar.agent.history"
        )
    }
}
