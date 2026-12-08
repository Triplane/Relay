import Foundation
import Testing

/// The Relay Direct target (the version downloaded from the website) is the App Store target plus
/// Sparkle, so its Info.plist and entitlements must carry everything the App Store target's do,
/// and only Sparkle's additions beyond them.
struct DirectTargetTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    private func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repository.appendingPathComponent(path))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func infoPlistMatchesTheAppStoreTarget() throws {
        let appStore = try plist("Relay/Info.plist")
        let direct = try plist("RelayDirect/Info.plist")
        for (key, value) in appStore {
            let directValue = try #require(direct[key], "RelayDirect/Info.plist is missing \(key)")
            #expect(NSDictionary(dictionary: [key: value]).isEqual(to: [key: directValue]), "\(key) differs")
        }
        let added = Set(direct.keys).subtracting(appStore.keys)
        #expect(added == ["SUFeedURL", "SUPublicEDKey", "SUEnableInstallerLauncherService", "SUEnableSystemProfiling"])
        #expect(direct["SUFeedURL"] as? String == "$(RELAY_UPDATE_FEED_URL)")
        #expect(direct["SUPublicEDKey"] as? String == "$(RELAY_UPDATE_PUBLIC_KEY)")
        #expect(direct["SUEnableSystemProfiling"] as? Bool == false)
    }

    /// The target's product is Relay Direct.app, so its generated `CFBundleName` is "Relay Direct".
    /// The localized name, which the menu bar, About and Quit use, puts back "Relay".
    @Test func bundleNameIsLocalizedAsRelay() throws {
        let strings = try String(
            contentsOf: Self.repository.appendingPathComponent("RelayDirect/en.lproj/InfoPlist.strings"),
            encoding: .utf8
        )
        let table = try #require(strings.propertyListFromStringsFileFormat())
        #expect(table == ["CFBundleName": "Relay"])
    }

    @Test func entitlementsAddOnlySparklesInstallerServices() throws {
        let appStore = try plist("Relay/Relay.entitlements")
        var direct = try plist("RelayDirect/RelayDirect.entitlements")
        let services = direct.removeValue(forKey: "com.apple.security.temporary-exception.mach-lookup.global-name") as? [String]
        #expect(services == ["$(PRODUCT_BUNDLE_IDENTIFIER)-spks", "$(PRODUCT_BUNDLE_IDENTIFIER)-spki"])
        #expect(NSDictionary(dictionary: direct).isEqual(to: appStore))
    }
}
