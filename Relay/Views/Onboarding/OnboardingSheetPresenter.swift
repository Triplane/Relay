import AppKit
import SwiftUI

/// Presents `OnboardingView` as an AppKit sheet on the window this view lives in. A SwiftUI
/// `.sheet` draws its content over the sheet's own glass background, which flattens the Continue
/// button's Liquid Glass; an AppKit sheet with an opaque window background keeps it.
struct OnboardingSheetPresenter: NSViewRepresentable {
    @Binding var isPresented: Bool
    /// Passed in because the sheet's hosting view is outside the window's SwiftUI environment.
    let mcpServer: MCPServerController
    /// Opens the importer for a format, once the sheet has closed.
    let onImport: (ImportFormat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onMoveToWindow = { [weak coordinator = context.coordinator] in
            coordinator?.update()
        }
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        context.coordinator.isPresented = $isPresented
        context.coordinator.mcpServer = mcpServer
        context.coordinator.onImport = onImport
        context.coordinator.update()
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        coordinator.dismiss()
    }

    /// Reports when it joins a window, since the binding can turn on before it has one.
    final class AnchorView: NSView {
        var onMoveToWindow: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onMoveToWindow?()
        }
    }

    final class Coordinator {
        weak var anchor: NSView?
        var isPresented: Binding<Bool>?
        var mcpServer: MCPServerController?
        var onImport: ((ImportFormat) -> Void)?
        /// The importer to open once the sheet has ended; the window can't show it before then.
        private var pendingImport: ImportFormat?
        private var sheet: NSWindow?
        /// Waits for a window restored at launch to come on screen; a sheet begun on a window that
        /// isn't visible yet would appear detached from it.
        private var visibilityObserver: NSObjectProtocol?

        func update() {
            if isPresented?.wrappedValue == true {
                present()
            } else {
                dismiss()
            }
        }

        private func present() {
            guard sheet == nil, visibilityObserver == nil, let window = anchor?.window, let mcpServer else { return }
            guard window.isVisible else {
                visibilityObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, window.isVisible else { return }
                        self.stopObservingVisibility()
                        self.update()
                    }
                }
                return
            }

            let content = NSHostingView(rootView: OnboardingView(
                onFinish: { [weak self] in
                    self?.dismiss()
                },
                onImport: { [weak self] format in
                    self?.pendingImport = format
                    self?.dismiss()
                }
            )
            .environment(mcpServer)
            // The sheet still inherits the window's theme and tint, as they were when it opened,
            // which wouldn't follow a theme picked on the Appearance step. Put it on the System
            // theme like any other sheet; OnboardingView tints itself with the chosen theme.
            .systemTheme())
            let sheet = NSWindow(
                contentRect: NSRect(origin: .zero, size: content.fittingSize),
                styleMask: [.titled, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            // Set before the sheet appears so it doesn't flash; OnboardingView keeps it in step
            // with the Appearance step's picker.
            sheet.appearance = RelayApp.AppearanceMode.current().nsAppearance
            sheet.contentView = content
            self.sheet = sheet

            window.beginSheet(sheet) { [weak self] _ in
                guard let self else { return }
                self.sheet = nil
                if self.isPresented?.wrappedValue == true {
                    self.isPresented?.wrappedValue = false
                }
                if let format = self.pendingImport {
                    self.pendingImport = nil
                    self.onImport?(format)
                }
            }
        }

        func dismiss() {
            stopObservingVisibility()
            guard let sheet else { return }
            if let parent = sheet.sheetParent {
                parent.endSheet(sheet)
            } else {
                self.sheet = nil
            }
        }

        private func stopObservingVisibility() {
            if let visibilityObserver {
                NotificationCenter.default.removeObserver(visibilityObserver)
            }
            visibilityObserver = nil
        }
    }
}
