import Foundation

extension AppState {
    /// The Settings values model code depends on, read in one place (`AppState.preferences`) so
    /// models and builders take them as arguments instead of reading `UserDefaults` themselves.
    nonisolated struct Preferences: Sendable, Equatable {
        /// The default `User-Agent` and timeout every built request carries.
        var requestDefaults: RequestBuildDefaults
        /// The method a new HTTP request starts with.
        var defaultMethod: HTTPMethod
        /// How many history entries are kept.
        var maxHistoryEntries: Int

        static func current(in defaults: UserDefaults = .standard) -> Preferences {
            Preferences(
                requestDefaults: .configured(in: defaults),
                defaultMethod: RequestPreferences.configuredDefaultMethod(in: defaults),
                maxHistoryEntries: HistoryPreferences.configuredMaxEntries(in: defaults)
            )
        }
    }

    /// Settings → Requests' and History's values now, or what a test fixed.
    var preferences: Preferences {
        environment.preferences ?? .current()
    }
}
