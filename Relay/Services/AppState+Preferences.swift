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
        /// Settings → Network's Check Linked Specs for Updates.
        var checksSpecsInBackground: Bool = true
        /// The Preview panel's Reveal Variables.
        var resolvesVariablesInCode: Bool = true
        /// The Preview panel's Reveal Credentials.
        var revealsCredentialsInCode: Bool = true

        static func current(in defaults: UserDefaults = .standard) -> Preferences {
            Preferences(
                requestDefaults: .configured(in: defaults),
                defaultMethod: RequestPreferences.configuredDefaultMethod(in: defaults),
                maxHistoryEntries: HistoryPreferences.configuredMaxEntries(in: defaults),
                checksSpecsInBackground: SpecUpdatePreferences.checksInBackground(in: defaults),
                resolvesVariablesInCode: CodeGeneratorPreferences.resolvesVariables(in: defaults),
                revealsCredentialsInCode: CodeGeneratorPreferences.revealsCredentials(in: defaults)
            )
        }
    }

    /// The Settings and Preview panel values now, or what a test fixed.
    var preferences: Preferences {
        environment.preferences ?? .current()
    }
}
