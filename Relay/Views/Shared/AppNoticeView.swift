import SwiftUI

/// A message at the bottom of a main window, such as "Reloaded Payments API after changes on
/// disk." A passing one fades out after a few seconds; a persistent one, such as a save failure,
/// stays with a close button until it's dismissed or resolved.
struct AppNoticeView: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            if let notice = appState.notice {
                HStack(spacing: 6) {
                    Label {
                        Text(notice.message)
                    } icon: {
                        Image(systemName: notice.systemImage)
                            .foregroundStyle(notice.kind == .failure ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    }
                    if let update = notice.specUpdate {
                        Button("Review…") {
                            windowState.specUpdateSummary = update
                            withAnimation { appState.notice = nil }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.accentColor)
                        .accessibilityIdentifier("app-notice-review")
                    }
                    if notice.isPersistent {
                        Button {
                            withAnimation { appState.notice = nil }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss")
                        .accessibilityIdentifier("app-notice-dismiss")
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .glassEffect(theme.glass, in: .capsule)
                .padding(.bottom, BottomBarMetrics.height + 12)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(notice.isPersistent)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("app-notice")
                .task(id: notice.id) {
                    guard !notice.isPersistent else { return }
                    try? await Task.sleep(for: .seconds(4))
                    guard appState.notice?.id == notice.id else { return }
                    withAnimation { appState.notice = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: appState.notice)
    }
}
