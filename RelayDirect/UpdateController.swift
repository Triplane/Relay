import Foundation
import Observation
import Sparkle

/// Sparkle's updater, in the version of Relay downloaded from the website (the Relay Direct
/// target; the App Store version has none of this). One per app, created at launch.
///
/// It runs only when the build has a feed and a public key (`SUFeedURL` and `SUPublicEDKey`, from
/// `RELAY_UPDATE_FEED_URL` and `RELAY_UPDATE_PUBLIC_KEY` in `Config/Distribution.xcconfig`), never
/// in a test host, and in a Debug build only while `UpdateFeedURLOverride` names a feed. RelayOSS
/// builds have no feed, so they never replace themselves with Triplane's signed build.
@MainActor
@Observable
final class UpdateController {
    static let shared = UpdateController()

    /// Whether this build updates itself. Without it, the menu item and settings are hidden.
    let isAvailable: Bool

    /// Whether Check for Updates… can start a check now (not while one is under way).
    private(set) var canCheckForUpdates = false

    /// Sparkle's own setting. Until it's set, Sparkle asks on the second launch.
    var automaticallyChecksForUpdates = false {
        didSet {
            guard let updater, updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates else { return }
            updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    /// Sparkle's own setting: download and install updates found by automatic checks.
    var automaticallyDownloadsUpdates = false {
        didSet {
            guard let updater, updater.automaticallyDownloadsUpdates != automaticallyDownloadsUpdates else { return }
            updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        }
    }

    /// Whether updates can be installed without asking (false when Relay can't write to where
    /// it's installed).
    private(set) var allowsAutomaticUpdates = false

    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    /// Sparkle holds its delegate weakly.
    @ObservationIgnored private let delegate: UpdaterDelegate
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    private var updater: SPUUpdater? { controller?.updater }

    private init(bundle: Bundle = .main) {
        let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        #if DEBUG
        // A Debug build would replace itself with the latest release, so it checks only a feed it
        // was pointed at.
        let checksInThisBuild = UserDefaults.standard.string(forKey: UpdaterDelegate.feedURLOverrideKey) != nil
        #else
        let checksInThisBuild = true
        #endif
        isAvailable = !feed.isEmpty && !key.isEmpty && checksInThisBuild && !RunEnvironment.isolatesUserData
        delegate = UpdaterDelegate()
        guard isAvailable else {
            controller = nil
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
        observeUpdater()
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    /// Mirrors the updater's state, which Sparkle changes itself (its permission prompt, a check
    /// starting or ending), always on the main thread.
    private func observeUpdater() {
        guard let updater else { return }
        observations = [
            updater.observe(\.canCheckForUpdates) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            },
            updater.observe(\.automaticallyChecksForUpdates) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            },
            updater.observe(\.automaticallyDownloadsUpdates) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            },
        ]
        refresh()
    }

    private func refresh() {
        guard let updater else { return }
        // Only changed values are written, so a write here doesn't call back into Sparkle.
        if canCheckForUpdates != updater.canCheckForUpdates {
            canCheckForUpdates = updater.canCheckForUpdates
        }
        if automaticallyChecksForUpdates != updater.automaticallyChecksForUpdates {
            automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        }
        if automaticallyDownloadsUpdates != updater.automaticallyDownloadsUpdates {
            automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        }
        if allowsAutomaticUpdates != updater.allowsAutomaticUpdates {
            allowsAutomaticUpdates = updater.allowsAutomaticUpdates
        }
    }
}

/// Lets a build check a test feed: `defaults write <bundle id> UpdateFeedURLOverride <url>`.
/// Sparkle still requires the update to be signed with the build's key.
private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    static let feedURLOverrideKey = "UpdateFeedURLOverride"

    func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.string(forKey: Self.feedURLOverrideKey)
    }
}
