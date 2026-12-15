import AppKit
import SwiftUI

/// The onboarding sheet, shown on the first main window the first time Relay launches and again
/// from Help → Show Onboarding. `OnboardingSheetPresenter` presents it. It follows Relay's
/// appearance setting, so picking Light or Dark on the Appearance step restyles the sheet at once.
struct OnboardingView: View {
    /// The onboarding screens, in order. Continue moves to the next one and closes the sheet after
    /// the last.
    enum Step {
        case welcome
        case appearance
        case agents
        /// The step `AppExtras.onboardingStep` draws, shown only while `hasOnboardingStep`.
        case extra
        case importing
    }

    /// The steps this build shows, in order. The extra step comes before Import, whose buttons
    /// close the sheet.
    private static let steps: [Step] = [.welcome, .appearance, .agents]
        + (AppExtras.hasOnboardingStep ? [.extra] : [])
        + [.importing]

    static let width: CGFloat = 480
    /// Fixed so the sheet doesn't resize between steps; the buttons sit at the bottom.
    static let height: CGFloat = 580

    /// The heading's top-to-bottom fill in dark mode, #F7FBFF to #A4CDFF, unless the theme gives
    /// its own (`Theme.headingGradient`).
    private static let headingGradient = (
        top: Color(.sRGB, red: 247 / 255, green: 251 / 255, blue: 255 / 255),
        bottom: Color(.sRGB, red: 164 / 255, green: 205 / 255, blue: 255 / 255)
    )

    /// #00CDFF, for the steps' icons unless the theme has an accent of its own.
    private static let iconColor = Color(.sRGB, red: 0, green: 205 / 255, blue: 1)

    /// Closes the sheet after the last step.
    let onFinish: () -> Void
    /// Closes the sheet and opens the importer for a format, from the Import step.
    let onImport: (ImportFormat) -> Void
    @AppStorage(OnboardingPreferences.hasCompletedKey) private var hasCompletedOnboarding = false
    @AppStorage(RelayApp.AppearanceMode.storageKey) private var appearanceMode: String = RelayApp.AppearanceMode.defaultMode.rawValue
    @AppStorage(CodeTheme.storageKey) private var codeTheme: CodeTheme = .defaultTheme
    @AppStorage(Theme.storageKey(for: .light)) private var lightThemeId = Theme.defaultTheme(for: .light).id
    @AppStorage(Theme.storageKey(for: .dark)) private var darkThemeId = Theme.defaultTheme(for: .dark).id
    @Environment(\.colorScheme) private var colorScheme
    @Environment(MCPServerController.self) private var mcpServer
    /// Lives as long as the sheet, so going back to the welcome step doesn't reload its textures.
    @State private var spaceRenderer = OnboardingSpaceRenderer()
    @State private var step: Step = .welcome
    /// The edge the incoming step slides in from: trailing for Continue, leading for Back.
    @State private var pushEdge: Edge = .trailing
    /// Briefly true after the agent instructions are copied, to confirm it on the button.
    @State private var didCopyInstructions = false

    /// The main window's theme for the sheet's appearance, which colors the sheet as it's picked.
    private var selectedTheme: Theme {
        Theme.selected(lightId: lightThemeId, darkId: darkThemeId, for: colorScheme)
    }

    private var stepIconColor: Color {
        selectedTheme.accentOverride.map { Color(nsColor: $0) } ?? Self.iconColor
    }

    private var headingFill: LinearGradient {
        let colors = selectedTheme.headingGradient.map { [Color(nsColor: $0.top), Color(nsColor: $0.bottom)] }
            ?? [Self.headingGradient.top, Self.headingGradient.bottom]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    private var isFirstStep: Bool {
        step == Self.steps.first
    }

    private var isLastStep: Bool {
        step == Self.steps.last
    }

    private var stepStyle: OnboardingStepStyle {
        OnboardingStepStyle(
            iconColor: stepIconColor,
            headingStyle: colorScheme == .dark ? AnyShapeStyle(headingFill) : AnyShapeStyle(.primary)
        )
    }

    var body: some View {
        // A ZStack overlaps the outgoing and incoming steps while they slide, where a VStack would
        // stack them. Each step fills the sheet, as the welcome step's background needs to, and the
        // buttons stay put over them.
        ZStack(alignment: .topLeading) {
            // Behind the steps, and not part of the welcome step's slide: the stars stay put and fade
            // to the sheet's background.
            if isFirstStep {
                OnboardingSpaceBackdrop(renderer: spaceRenderer)
                    .transition(.opacity)
                    .zIndex(-1)
            }

            switch step {
            case .welcome:
                welcome
                    .transition(Self.welcomeTransition)
            case .appearance:
                stepContent(appearance)
                    .transition(.push(from: pushEdge))
            case .agents:
                stepContent(agents)
                    .transition(.push(from: pushEdge))
            case .extra:
                stepContent(AppExtras.onboardingStep(style: stepStyle))
                    .transition(.push(from: pushEdge))
            case .importing:
                stepContent(importing)
                    .transition(.push(from: pushEdge))
            }
        }
        .frame(width: Self.width, height: Self.height)
        .overlay(alignment: .bottom) {
            HStack {
                if isFirstStep {
                    skipButton
                } else {
                    backButton
                }
                Spacer()
                continueButton
            }
            .padding(20)
            // The welcome step is always dark, whatever the sheet's appearance.
            .environment(\.colorScheme, isFirstStep ? .dark : colorScheme)
        }
        // The theme's window color. Set on the content rather than as the window's
        // `backgroundColor`, as the main window's is, since a sheet covers its window background
        // with the sheet material and only a hint of the color would show through.
        .background {
            if let color = selectedTheme.windowBackground {
                Color(nsColor: color)
            }
        }
        // Keeps the outgoing step from sliding over the sheet's edge.
        .clipped()
        // The main window's accent: the override of the theme chosen for the sheet's appearance,
        // so picking a theme on the Appearance step recolors the sheet at once.
        .tint(selectedTheme.accentOverride.map { Color(nsColor: $0) })
        // The sheet is an AppKit window outside the app's scenes, so `preferredColorScheme`
        // doesn't reach it; set the window's appearance directly, which also covers its corners
        // and border.
        .background(WindowAppearance(appearance: RelayApp.AppearanceMode(rawValue: appearanceMode)?.nsAppearance))
        .accessibilityIdentifier("onboarding-sheet")
    }

    /// Insets a step's content from the sheet's edges.
    private func stepContent(_ content: some View) -> some View {
        content
            .padding(.top, 34)
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The welcome step is always the leftmost, so it leaves and returns on the left. Like the other
    /// steps' push, it fades as it moves, but by the sheet's width whatever the planet's overhang.
    private static let welcomeTransition = AnyTransition.offset(x: -width).combined(with: .opacity)

    /// The website's hero turned upside down: the planet hangs from the top of the sheet, under which
    /// the title sits on the sky. It's dark in either appearance.
    private var welcome: some View {
        Color.clear
            .overlay {
                OnboardingPlanetView(renderer: spaceRenderer)
            }
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Text("Welcome to Relay")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(LinearGradient(
                            colors: [Self.headingGradient.top, Self.headingGradient.bottom],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        // The glow of the website's headline.
                        .shadow(color: Color(.sRGB, red: 150 / 255, green: 185 / 255, blue: 1, opacity: 0.4), radius: 16)
                        .accessibilityAddTraits(.isHeader)

                    Text("Send requests, record responses and prototype APIs all from a single interface.")
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        // Semi-transparent like the website's hero subtitle.
                        .foregroundStyle(Color.primary.opacity(0.8))
                        // The welcome step is always dark, whatever the sheet's appearance.
                        .environment(\.colorScheme, .dark)
                        // Narrower than the sheet's margins, so the two lines come out about even.
                        .frame(maxWidth: 340)
                        .padding(.top, 14)
                }
                .padding(.top, 346)
                .padding(.horizontal, 40)
            }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 44))
                .foregroundStyle(stepIconColor)
                .accessibilityHidden(true)

            heading("Appearance")
                .padding(.top, 16)

            // Shorter than the sample, like Xcode's; it scrolls for the rest.
            CodeThemePreview()
                .selectedTheme()
                .frame(height: 120)
                .padding(.top, 16)
                .accessibilityIdentifier("onboarding-codeThemePreview")

            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    Text("Appearance")
                    Spacer()
                    AppearancePicker(selection: $appearanceMode, accessibilityIdentifier: "onboarding-appearance")
                }
                .padding(.vertical, 10)

                Divider()

                // Like Settings, only the theme for the sheet's appearance is offered.
                HStack(alignment: .top) {
                    Text("Theme")
                    Spacer()
                    switch Theme.Appearance(colorScheme) {
                    case .light:
                        ThemePicker(
                            appearance: .light,
                            selection: pairingCodeTheme($lightThemeId, for: .light),
                            accessibilityIdentifier: "onboarding-lightTheme",
                            spacing: 4,
                            omittedIds: Self.omittedThemeIds
                        )
                    case .dark:
                        ThemePicker(
                            appearance: .dark,
                            selection: pairingCodeTheme($darkThemeId, for: .dark),
                            accessibilityIdentifier: "onboarding-darkTheme",
                            spacing: 4,
                            omittedIds: Self.omittedThemeIds
                        )
                    }
                }
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 12)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.top, 12)
        }
        .onChange(of: colorScheme) {
            pairCodeThemeWithAppearance()
        }
    }

    /// Themes onboarding leaves out to keep the row short; Settings offers every theme.
    private static let omittedThemeIds: Set<String> = [Theme.darkForest.id, Theme.caldera.id]

    /// Onboarding doesn't offer syntax highlighting: picking a theme also picks its paired syntax
    /// theme, which Settings can change later.
    private func pairingCodeTheme(_ themeId: Binding<String>, for appearance: Theme.Appearance) -> Binding<String> {
        Binding(
            get: { themeId.wrappedValue },
            set: { id in
                themeId.wrappedValue = id
                codeTheme = Theme.theme(id: id, for: appearance).pairedCodeTheme
            }
        )
    }

    /// Keeps the syntax theme paired with the theme on show when the appearance changes, so it
    /// always matches the theme the picker shows as selected.
    private func pairCodeThemeWithAppearance() {
        let appearance = Theme.Appearance(colorScheme)
        let themeId = appearance == .dark ? darkThemeId : lightThemeId
        codeTheme = Theme.theme(id: themeId, for: appearance).pairedCodeTheme
    }

    private var agents: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The MCP pane's icon in Settings, sized and coloured like the Appearance step's.
            Image(systemName: SettingsView.Pane.mcp.icon)
                .font(.system(size: 44))
                .foregroundStyle(stepIconColor)
                .accessibilityHidden(true)

            heading("Agents")
                .padding(.top, 16)

            Text("Let Claude Code, Codex or other coding agents drive Relay through a local MCP server.")
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable MCP Server")
                        mcpStatus
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("Enable MCP Server", isOn: Binding(
                        get: { mcpServer.isEnabled },
                        set: { mcpServer.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.large)
                    .accessibilityIdentifier("onboarding-mcp-toggle")
                }
                .padding(.vertical, 10)

            }
            .padding(.horizontal, 12)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.top, 20)
            
            Text("Copy setup instructions and paste them into your agent to get started.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 32)
            HStack {
                Spacer()
                Button(action: copyAgentInstructions) {
                    // Both labels are always laid out, so the button keeps the larger one's size
                    // and nothing moves when "Copied" replaces "Copy Instructions".
                    ZStack {
                        Label("Copy Prompt", systemImage: "doc.on.doc")
                            .opacity(didCopyInstructions ? 0 : 1)
                        Label("Copied", systemImage: "checkmark")
                            .opacity(didCopyInstructions ? 1 : 0)
                    }
                }
                .secondaryButtonTint()
                .accessibilityLabel(didCopyInstructions ? "Copied" : "Copy Prompt Instructions")
                .disabled(!mcpServer.isEnabled)
                .accessibilityIdentifier("onboarding-mcp-copyInstructions")
                Spacer()
            }
            .padding(.vertical, 16)

        }
    }

    private var importing: some View {
        VStack(alignment: .leading, spacing: 0) {
            // File → Import's icon, sized and coloured like the other steps'.
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 44))
                .foregroundStyle(stepIconColor)
                .accessibilityHidden(true)

            heading("Import")
                .padding(.top, 16)

            Text("Bring your existing APIs into Relay from Postman collection, Bruno or an OpenAPI spec.")
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            VStack(spacing: 12) {
                importButton("Import from Postman", logo: "ImportPostman", format: .postman)
                    .accessibilityIdentifier("onboarding-import-postman")
                importButton("Import from OpenCollection", logo: "ImportOpenCollection", format: .openCollection)
                    .accessibilityIdentifier("onboarding-import-opencollection")
                importButton("Import from OpenAPI", logo: "ImportOpenAPI", format: .openAPI)
                    .accessibilityIdentifier("onboarding-import-openapi")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 32)

            Text("You can import later from File → Import, or by dropping a file on the window.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        }
    }

    /// Finishes onboarding and opens the importer for `format`. `logo` is a template image in the
    /// asset catalog, drawn in the button's text color.
    private func importButton(_ title: String, logo: String, format: ImportFormat) -> some View {
        Button {
            hasCompletedOnboarding = true
            onImport(format)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
                // The full width of the step's content, inside the sheet's side padding.
                .frame(maxWidth: .infinity)
        }
        .controlSize(.extraLarge)
        .secondaryButtonTint()
    }

    /// The server's state under the toggle, so a port clash shows before the instructions are used.
    private var mcpStatus: Text {
        switch mcpServer.status {
        case .stopped:
            Text("Off")
        case .starting:
            Text("Starting…")
        case .running(let port):
            Text("Running on 127.0.0.1:\(String(port))")
        case .failed(let message):
            Text(message)
                .foregroundStyle(.red)
        }
    }

    private func copyAgentInstructions() {
        mcpServer.ensureToken()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(mcpServer.agentInstructions, forType: .string)
        didCopyInstructions = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopyInstructions = false
        }
    }

    /// A step's title: the heading gradient in dark mode, which is too pale for a light background,
    /// and primary text in light mode.
    private func heading(_ title: String) -> some View {
        stepStyle.heading(title)
    }

    private var continueButton: some View {
        Button(action: advance) {
            Text(isLastStep ? "Done" : isFirstStep ? "Get Started" : "Continue")
                .fontWeight(.semibold)
                .frame(minWidth: 64)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.extraLarge)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("onboarding-continue")
    }

    /// Finishes onboarding from any step, as if the last one had been completed.
    private var skipButton: some View {
        Button(action: finish) {
            Text("Skip")
                .frame(minWidth: 64)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.extraLarge)
        .secondaryButtonTint()
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("onboarding-skip")
    }

    /// Returns to the previous step. Shown in place of Skip after the first step.
    private var backButton: some View {
        Button(action: goBack) {
            Text("Back")
                .frame(minWidth: 64)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.extraLarge)
        .secondaryButtonTint()
        .accessibilityIdentifier("onboarding-back")
    }

    private func advance() {
        let steps = Self.steps
        if let index = steps.firstIndex(of: step), index + 1 < steps.count {
            show(steps[index + 1], from: .trailing)
        } else {
            finish()
        }
    }

    private func goBack() {
        let steps = Self.steps
        if let index = steps.firstIndex(of: step), index > 0 {
            show(steps[index - 1], from: .leading)
        }
    }

    private func show(_ newStep: Step, from edge: Edge) {
        guard edge != pushEdge else {
            withAnimation(.smooth) {
                step = newStep
            }
            return
        }
        // The outgoing step leaves with the transition it was last drawn with, so draw it once
        // with the new edge before switching; otherwise it slides the wrong way.
        pushEdge = edge
        DispatchQueue.main.async {
            withAnimation(.smooth) {
                step = newStep
            }
        }
    }

    private func finish() {
        hasCompletedOnboarding = true
        onFinish()
    }
}

private extension View {
    /// Keeps a button neutral under the sheet's theme tint, which would otherwise fill its glass
    /// like Continue's.
    func secondaryButtonTint() -> some View {
        tint(nil)
    }
}

/// How a step colors its icon and draws its heading, for a step drawn outside `OnboardingView`
/// (`AppExtras.onboardingStep`), so it matches the others.
struct OnboardingStepStyle {
    /// The steps' icon color: the theme's accent, or #00CDFF.
    let iconColor: Color
    /// The heading's fill: the heading gradient in dark mode, which is too pale for a light
    /// background, and primary text in light mode.
    let headingStyle: AnyShapeStyle

    /// A step's title.
    func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 32, weight: .bold))
            .foregroundStyle(headingStyle)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Sets the appearance of the window it's in; nil follows the system.
private struct WindowAppearance: NSViewRepresentable {
    let appearance: NSAppearance?

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.appearance = appearance
    }
}

/// Decides which main window, if any, shows onboarding when Relay launches.
enum OnboardingLaunch {
    private static var hasDecided = false

    /// Whether the asking window should present onboarding: true only for the first main window of
    /// a launch, and only while onboarding hasn't been completed. Windows opened later, including
    /// after Reset Onboarding, wait for the next launch.
    static func shouldPresent(defaults: UserDefaults = .standard) -> Bool {
        guard !hasDecided else { return false }
        hasDecided = true
        return !RunEnvironment.isRunningTests && !defaults.bool(forKey: OnboardingPreferences.hasCompletedKey)
    }
}
