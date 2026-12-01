import SwiftUI

/// Keeps content filling the available height when it fits, then allows it to
/// retain its intrinsic height and scroll when the container becomes shorter.
struct VerticallyScrollableContent<Content: View>: View {
    private let alignment: Alignment
    private let padding: CGFloat
    private let content: Content

    /// `padding` insets the content inside the scroll view, so it scrolls through the inset
    /// to the edges instead of being clipped short of them.
    init(
        alignment: Alignment = .center,
        padding: CGFloat = 0,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                content
                    .padding(padding)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: geometry.size.height,
                        alignment: alignment
                    )
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
