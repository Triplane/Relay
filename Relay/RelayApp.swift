import SwiftUI

@main
struct RelayApp: App {
    enum AppearanceMode: String, CaseIterable, Identifiable {
        case automatic
        case light
        case dark

        static let storageKey = "appearanceMode"
        /// Used until the user picks an appearance in onboarding or Settings.
        static let defaultMode: AppearanceMode = .dark

        var id: Self { self }

        var label: String {
            switch self {
            case .automatic:
                return "Auto"
            case .light:
                return "Light"
            case .dark:
                return "Dark"
            }
        }

        /// The window appearance for this mode; nil follows the system.
        var nsAppearance: NSAppearance? {
            switch self {
            case .automatic:
                return nil
            case .light:
                return NSAppearance(named: .aqua)
            case .dark:
                return NSAppearance(named: .darkAqua)
            }
        }

        /// The stored mode, or the default if none has been picked.
        static func current(defaults: UserDefaults = .standard) -> AppearanceMode {
            defaults.string(forKey: storageKey).flatMap(AppearanceMode.init(rawValue:)) ?? defaultMode
        }

        var colorScheme: ColorScheme? {
            switch self {
            case .automatic:
                return nil
            case .light:
                return .light
            case .dark:
                return .dark
            }
        }
    }

    @NSApplicationDelegateAdaptor(RelayAppDelegate.self) private var appDelegate
    @State private var appState: AppState
    @State private var mcpServer: MCPServerController
    @State private var intelligence: IntelligenceController
    @State private var agent: AgentController
    @State private var workspaceManagerNavigation = WorkspaceManagerNavigation()
    @State private var itemVariablesNavigation = CollectionSettingsNavigation()
    @State private var helpNavigation = HelpNavigation()
    @State private var settingsNavigation = SettingsNavigation()
    /// Tooling Relay's own builds add (see `AppExtras`).
    @State private var extras = AppExtras()
    @AppStorage(AppearanceMode.storageKey) private var appearanceMode: String = AppearanceMode.defaultMode.rawValue
    @AppStorage(DeveloperPreferences.showsMenuKey) private var showsDeveloperMenu = false

    init() {
        // The unit-test host gets an empty, non-persisting app state (see `RunEnvironment`).
        let appState = AppState(persistsChanges: !RunEnvironment.isRunningTests)
        _appState = State(initialValue: appState)
        _mcpServer = State(initialValue: MCPServerController(toolHost: MCPToolHost(appState: appState)))
        // Tests mustn't create Keychain items (see `RunEnvironment`).
        let intelligence = RunEnvironment.isolatesUserData
            ? IntelligenceController(
                keyStore: InMemorySecretStore(),
                defaults: UserDefaults(suiteName: "RelayTestHost.intelligence") ?? .standard,
                modelCache: InMemoryIntelligenceModelCache()
            )
            : IntelligenceController()
        _intelligence = State(initialValue: intelligence)
        _agent = State(initialValue: AgentController(appState: appState, intelligence: intelligence, store: appState.storage))
        #if RELAY_DIRECT
        // The downloaded version's updater (RelayDirect/), started at launch.
        _ = UpdateController.shared
        #endif
    }

    /// The AI providers main windows use: the app's, unless `extras` stands in its own.
    private var windowIntelligence: IntelligenceController {
        extras.intelligence ?? intelligence
    }

    /// The Agent main windows use: the app's, unless `extras` stands in its own.
    private var windowAgent: AgentController {
        extras.agent ?? agent
    }

    private var selectedColorScheme: ColorScheme? {
        AppearanceMode(rawValue: appearanceMode)?.colorScheme
    }

    /// Starts the highlight.js engine off the main thread, so the first code editor to appear
    /// doesn't wait for it.
    private func warmUpSyntaxHighlighter() {
        let theme = CodeTheme.current
        let appearance = selectedColorScheme.map { CodeAppearance($0, theme: theme) }
            ?? CodeAppearance(NSApp.effectiveAppearance, theme: theme)
        Task.detached(priority: .utility) {
            SyntaxHighlighter.shared.warmUp(appearance: appearance)
        }
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environment(appState)
                .environment(mcpServer)
                .environment(windowIntelligence)
                .environment(windowAgent)
                .environment(settingsNavigation)
                .environment(workspaceManagerNavigation)
                .environment(itemVariablesNavigation)
                .preferredColorScheme(selectedColorScheme)
                .windowTheme()
                .modifier(HelpMenuSearchRegistration(appDelegate: appDelegate, navigation: helpNavigation))
                .onAppear {
                    appDelegate.appState = appState
                    appDelegate.agent = agent
                    if !RunEnvironment.isRunningTests {
                        appState.loadFromDisk()
                    }
                    mcpServer.startIfEnabled()
                    warmUpSyntaxHighlighter()
                    extras.attach(appState: appState, agent: agent)
                }
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            RelayCommands(appState: appState, workspaceManagerNavigation: workspaceManagerNavigation)
            #if RELAY_DIRECT
            UpdateCommands(updates: .shared)
            #endif
            if showsDeveloperMenu {
                DeveloperCommands(appState: appState, agent: agent, intelligence: intelligence, mcpServer: mcpServer)
            }
            extras.commands
        }

        Window("Relay Help", id: "help") {
            HelpView()
                .environment(helpNavigation)
                .preferredColorScheme(selectedColorScheme)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1000, height: 720)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Acknowledgements", id: "acknowledgements") {
            AcknowledgementsView()
                .preferredColorScheme(selectedColorScheme)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 880, height: 620)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Workspaces", id: "workspace-manager") {
            WorkspaceManagerView()
                .environment(appState)
                .environment(workspaceManagerNavigation)
                .preferredColorScheme(selectedColorScheme)
        }
        .defaultSize(width: 900, height: 560)

        Window("Collection Settings", id: "item-variables") {
            CollectionSettingsView()
                .environment(appState)
                .environment(itemVariablesNavigation)
                .environment(workspaceManagerNavigation)
                .preferredColorScheme(selectedColorScheme)
        }
        .defaultSize(width: 760, height: 480)

        // A `Settings` scene forces the tall "preference" toolbar (centred title above centred
        // items) and a non-resizable window, neither of which can be overridden. A regular window
        // gives the Xcode-style layout; `RelayCommands` supplies the Settings… menu item.
        Window("Settings", id: "settings") {
            SettingsView()
                .environment(appState)
                .environment(mcpServer)
                .environment(intelligence)
                .environment(settingsNavigation)
                .preferredColorScheme(selectedColorScheme)
        }
        .windowToolbarStyle(.unified)
        // The content's frame fixes the width and leaves the height free, as in Xcode.
        .windowResizability(.contentSize)
        .defaultSize(width: SettingsView.windowWidth, height: SettingsView.windowHeight)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }
}
