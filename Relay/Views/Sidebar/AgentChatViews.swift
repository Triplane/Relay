import SwiftUI

/// What the user asked, in a chat bubble at the trailing edge.
struct AgentChatQuery: View {
    let text: String
    @Environment(\.theme) private var theme

    /// Keeps a bubble from reaching the leading edge, as in Messages.
    private static let leadingInset: CGFloat = 32
    private static let horizontalPadding: CGFloat = 12
    /// With a line of body text, makes a bubble's height twice its corner radius, so a one-line
    /// bubble is a capsule like `bubble.svg`.
    private static let verticalPadding: CGFloat = 6.5

    var body: some View {
        Text(verbatim: text)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
            .padding(.bottom, ChatBubbleShape.tailOverhang)
            .background(theme.tertiaryBackground, in: ChatBubbleShape())
            .padding(.leading, Self.leadingInset)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier("sidebar.agent.query")
    }
}

/// What the agent answered: rich text directly on the sidebar, with no bubble. Its code is shown in
/// an `AgentCodeBlock`, headed by the fence's language.
struct AgentChatResponse: View {
    /// Markdown.
    let text: String

    var body: some View {
        MarkdownView(text) { language, code in
            AnyView(AgentCodeBlock(snippet: AgentCodeSnippet(
                title: language.isEmpty ? nil : language,
                content: .code(code)
            )))
        }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("sidebar.agent.response")
    }
}

/// A rounded rectangle with a tail curling from its bottom trailing corner, drawn from `bubble.svg`
/// at half size. The tail hangs below the rectangle, inside the shape's bottom `tailOverhang` points,
/// so give the content that much more padding at the bottom.
nonisolated struct ChatBubbleShape: Shape {
    static let cornerRadius: CGFloat = 14.5
    static let tailOverhang: CGFloat = 5.5

    func path(in rect: CGRect) -> Path {
        var bubble = rect
        bubble.size.height = max(rect.height - Self.tailOverhang, 0)
        let radius = min(Self.cornerRadius, bubble.width / 2, bubble.height / 2)
        // One outline, not two overlapping ones, so a translucent fill doesn't darken where they meet.
        return Path(roundedRect: bubble, cornerRadius: radius, style: .circular)
            .union(tail(corner: CGPoint(x: bubble.maxX, y: bubble.maxY)))
    }

    /// `bubble.svg`'s tail, given as offsets from the bubble's bottom trailing corner.
    private func tail(corner: CGPoint) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: corner.x + x, y: corner.y + y)
        }
        var path = Path()
        path.move(to: point(-16.5, -0.5))
        path.addCurve(to: point(-7, 5.5), control1: point(-16.5, -0.5), control2: point(-10.05, 5.5))
        path.addCurve(to: point(-8, 1.5), control1: point(-5, 5.5), control2: point(-8, 4))
        path.addCurve(to: point(-6.5, -2.5), control1: point(-8, -1), control2: point(-6.5, -2.5))
        path.closeSubpath()
        return path
    }
}
