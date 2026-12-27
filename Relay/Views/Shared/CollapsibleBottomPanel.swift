import AppKit
import SwiftUI

/// Bars along the bottom of the window's columns share one height so they line up.
enum BottomBarMetrics {
    static let height: CGFloat = 40
}

/// How tall a `CollapsibleBottomPanel`'s panel is, not counting its status bar.
nonisolated enum BottomPanelLayout {
    static let minimumPanelHeight: CGFloat = 72
    static let minimumPrimaryHeight: CGFloat = 160

    /// `height`, or without one what makes the panel and its status bar half the container, less
    /// `resizeTranslation` (a drag down shrinks the panel), within what the container has room for.
    static func panelHeight(
        _ height: CGFloat?,
        resizeTranslation: CGFloat = 0,
        containerHeight: CGFloat,
        statusBarHeight: CGFloat
    ) -> CGFloat {
        let proposedHeight = (height ?? containerHeight / 2 - statusBarHeight) - resizeTranslation
        let maximumHeight = max(0, containerHeight - statusBarHeight - minimumPrimaryHeight)
        let minimumHeight = min(minimumPanelHeight, maximumHeight)
        return min(max(proposedHeight, minimumHeight), maximumHeight)
    }
}

struct CollapsibleBottomPanel<PrimaryContent: View, StatusContent: View, PanelContent: View>: View {
    @Binding private var isExpanded: Bool
    /// Nil until the user resizes the panel, which is half the container until then.
    @Binding private var panelHeight: CGFloat?

    private let primaryContent: PrimaryContent
    private let statusContent: StatusContent
    private let panelContent: PanelContent

    @GestureState private var resizeTranslation: CGFloat = 0
    @Environment(\.theme) private var theme

    private let statusBarHeight = BottomBarMetrics.height

    init(
        isExpanded: Binding<Bool>,
        panelHeight: Binding<CGFloat?>,
        @ViewBuilder primaryContent: () -> PrimaryContent,
        @ViewBuilder statusContent: () -> StatusContent,
        @ViewBuilder panelContent: () -> PanelContent
    ) {
        _isExpanded = isExpanded
        _panelHeight = panelHeight
        self.primaryContent = primaryContent()
        self.statusContent = statusContent()
        self.panelContent = panelContent()
    }

    var body: some View {
        GeometryReader { geometry in
            let resolvedPanelHeight = BottomPanelLayout.panelHeight(
                panelHeight,
                resizeTranslation: resizeTranslation,
                containerHeight: geometry.size.height,
                statusBarHeight: statusBarHeight
            )

            VStack(spacing: 0) {
                primaryContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)

                statusBar(containerHeight: geometry.size.height)

                if isExpanded {
                    panelContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .codePanelChrome()
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, maxHeight: resolvedPanelHeight)
                        .frame(height: resolvedPanelHeight)
                        .background(WindowBackgroundMaterial())
                        .transition(.move(edge: .bottom))
                }
            }
        }
    }

    private func statusBar(containerHeight: CGFloat) -> some View {
        ZStack {
            if isExpanded {
                Color.clear
                    .contentShape(Rectangle())
                    .onHover { isHovering in
                        if isHovering {
                            NSCursor.resizeUpDown.set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
                    .gesture(resizeGesture(containerHeight: containerHeight))
                    .accessibilityHidden(true)
            }

            HStack(spacing: 8) {
                statusContent
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "rectangle.bottomhalf.inset.filled")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isExpanded ? theme.accentColor : Color.secondary)
                        .frame(width: 40, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Hide Bottom Panel" : "Show Bottom Panel")
                .accessibilityLabel(isExpanded ? "Hide Bottom Panel" : "Show Bottom Panel")
                .accessibilityIdentifier("request-editor-bottom-panel-toggle")
            }
            .padding(.horizontal, 8)
        }
        .frame(height: statusBarHeight)
        .background(WindowBackgroundMaterial())
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func resizeGesture(containerHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($resizeTranslation) { value, state, _ in
                state = value.translation.height
            }
            .onEnded { value in
                // A click on the bar isn't a resize.
                guard value.translation.height != 0 else { return }
                panelHeight = BottomPanelLayout.panelHeight(
                    panelHeight,
                    resizeTranslation: value.translation.height,
                    containerHeight: containerHeight,
                    statusBarHeight: statusBarHeight
                )
            }
    }
}
