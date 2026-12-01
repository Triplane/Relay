import SwiftUI

extension View {
    /// Dims text slightly while its window is inactive, as macOS does for sidebar rows and
    /// window titles.
    func dimsWhenWindowInactive() -> some View {
        modifier(InactiveWindowDimming())
    }
}

private struct InactiveWindowDimming: ViewModifier {
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content.opacity(appearsActive ? 1 : 0.7)
    }
}
