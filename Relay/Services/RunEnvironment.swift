import Foundation

nonisolated enum RunEnvironment {
    /// Whether the app is running as the host for unit tests. The test host is built and signed
    /// differently from the real app, so it must not touch the user's data or Keychain items: a
    /// Keychain item it creates would make the real app prompt for access.
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Whether UI tests launched the app (`-RelayUITesting`). It runs as usual, saving and loading,
    /// but in a temporary folder with in-memory keys, so tests start empty and leave the user's
    /// data and Keychain alone.
    static var isUITesting: Bool {
        ProcessInfo.processInfo.arguments.contains("-RelayUITesting")
    }

    /// Whether to keep away from the user's data, Keychain and network services: unit or UI tests.
    static var isolatesUserData: Bool {
        isRunningTests || isUITesting
    }
}
