import Foundation

/// How requests are sent: their timeout, redirect handling, certificate verification and proxy.
/// A request, folder, collection or workspace sets any of them for the requests it holds; each
/// field is nil while it inherits, and the innermost level that sets one decides
/// (`[RequestSettingsLevel].resolved`), falling back to Settings → Network
/// (`NetworkPreferences`). Drafts skip folders and collections, as they do for auth.
///
/// Only the fields that are set are written, and an owner leaves the whole value out while it's
/// empty, so files only change for items that use it. Older builds drop it if they save the item
/// again.
nonisolated struct RequestSettings: Codable, Hashable, Sendable {
    /// How long the request may wait for the server before it fails, in seconds. Clamped to
    /// `RequestPreferences.validTimeouts`.
    var timeout: TimeInterval?
    var followsRedirects: Bool?
    /// The most redirects followed before the send fails. Clamped to `validMaximumRedirects`.
    var maximumRedirects: Int?
    /// Whether a 301 or 302 repeats the original method and body instead of becoming a GET.
    var followsOriginalMethod: Bool?
    /// Whether `Authorization` is kept on a redirect to another origin.
    var keepsAuthorizationAcrossOrigins: Bool?
    /// Whether the server's TLS certificate is verified ("SSL verification").
    var verifiesCertificates: Bool?
    /// Whether the proxy in Settings → Network is used, or the request connects directly.
    var usesProxy: Bool?

    static let validMaximumRedirects = 1...50

    init(
        timeout: TimeInterval? = nil,
        followsRedirects: Bool? = nil,
        maximumRedirects: Int? = nil,
        followsOriginalMethod: Bool? = nil,
        keepsAuthorizationAcrossOrigins: Bool? = nil,
        verifiesCertificates: Bool? = nil,
        usesProxy: Bool? = nil
    ) {
        self.timeout = timeout.map(Self.clampedTimeout)
        self.followsRedirects = followsRedirects
        self.maximumRedirects = maximumRedirects.map(Self.clampedMaximumRedirects)
        self.followsOriginalMethod = followsOriginalMethod
        self.keepsAuthorizationAcrossOrigins = keepsAuthorizationAcrossOrigins
        self.verifiesCertificates = verifiesCertificates
        self.usesProxy = usesProxy
    }

    var isEmpty: Bool { self == RequestSettings() }

    /// These settings with every field `other` sets taken from it.
    func overriding(with other: RequestSettings) -> RequestSettings {
        RequestSettings(
            timeout: other.timeout ?? timeout,
            followsRedirects: other.followsRedirects ?? followsRedirects,
            maximumRedirects: other.maximumRedirects ?? maximumRedirects,
            followsOriginalMethod: other.followsOriginalMethod ?? followsOriginalMethod,
            keepsAuthorizationAcrossOrigins: other.keepsAuthorizationAcrossOrigins ?? keepsAuthorizationAcrossOrigins,
            verifiesCertificates: other.verifiesCertificates ?? verifiesCertificates,
            usesProxy: other.usesProxy ?? usesProxy
        )
    }

    /// How many fields are set, for the editor's tab badge.
    var overrideCount: Int {
        [timeout != nil, followsRedirects != nil, maximumRedirects != nil, followsOriginalMethod != nil,
         keepsAuthorizationAcrossOrigins != nil, verifiesCertificates != nil, usesProxy != nil].count { $0 }
    }

    static func clampedTimeout(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return RequestPreferences.fallbackTimeout }
        return min(max(value, RequestPreferences.validTimeouts.lowerBound), RequestPreferences.validTimeouts.upperBound)
    }

    static func clampedMaximumRedirects(_ value: Int) -> Int {
        min(max(value, validMaximumRedirects.lowerBound), validMaximumRedirects.upperBound)
    }

    private enum CodingKeys: String, CodingKey {
        case timeout, followsRedirects, maximumRedirects, followsOriginalMethod, keepsAuthorizationAcrossOrigins, verifiesCertificates, usesProxy
    }

    /// Each field is read on its own, so one a newer build wrote differently inherits instead of
    /// failing the file.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? nil
        }
        self.init(
            timeout: value(.timeout),
            followsRedirects: value(.followsRedirects),
            maximumRedirects: value(.maximumRedirects),
            followsOriginalMethod: value(.followsOriginalMethod),
            keepsAuthorizationAcrossOrigins: value(.keepsAuthorizationAcrossOrigins),
            verifiesCertificates: value(.verifiesCertificates),
            usesProxy: value(.usesProxy)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(timeout, forKey: .timeout)
        try container.encodeIfPresent(followsRedirects, forKey: .followsRedirects)
        try container.encodeIfPresent(maximumRedirects, forKey: .maximumRedirects)
        try container.encodeIfPresent(followsOriginalMethod, forKey: .followsOriginalMethod)
        try container.encodeIfPresent(keepsAuthorizationAcrossOrigins, forKey: .keepsAuthorizationAcrossOrigins)
        try container.encodeIfPresent(verifiesCertificates, forKey: .verifiesCertificates)
        try container.encodeIfPresent(usesProxy, forKey: .usesProxy)
    }
}

/// Settings with every field decided, as a send uses them.
nonisolated struct ResolvedRequestSettings: Hashable, Sendable {
    var timeout: TimeInterval
    var followsRedirects: Bool
    var maximumRedirects: Int
    var followsOriginalMethod: Bool
    var keepsAuthorizationAcrossOrigins: Bool
    var verifiesCertificates: Bool
    var usesProxy: Bool

    /// Settings → Network's defaults, with Settings → Requests' timeout.
    static func defaults(in defaults: UserDefaults = .standard) -> ResolvedRequestSettings {
        ResolvedRequestSettings(
            timeout: RequestPreferences.configuredTimeout(in: defaults),
            followsRedirects: NetworkPreferences.configuredFollowsRedirects(in: defaults),
            maximumRedirects: NetworkPreferences.configuredMaximumRedirects(in: defaults),
            followsOriginalMethod: NetworkPreferences.configuredFollowsOriginalMethod(in: defaults),
            keepsAuthorizationAcrossOrigins: NetworkPreferences.configuredKeepsAuthorizationAcrossOrigins(in: defaults),
            verifiesCertificates: NetworkPreferences.configuredVerifiesCertificates(in: defaults),
            usesProxy: true
        )
    }

    /// These settings with the fields `settings` sets replaced. Values are clamped again, since an
    /// editor writes them unclamped while they're typed.
    func applying(_ settings: RequestSettings) -> ResolvedRequestSettings {
        var resolved = self
        if let value = settings.timeout { resolved.timeout = RequestSettings.clampedTimeout(value) }
        if let value = settings.followsRedirects { resolved.followsRedirects = value }
        if let value = settings.maximumRedirects { resolved.maximumRedirects = RequestSettings.clampedMaximumRedirects(value) }
        if let value = settings.followsOriginalMethod { resolved.followsOriginalMethod = value }
        if let value = settings.keepsAuthorizationAcrossOrigins { resolved.keepsAuthorizationAcrossOrigins = value }
        if let value = settings.verifiesCertificates { resolved.verifiesCertificates = value }
        if let value = settings.usesProxy { resolved.usesProxy = value }
        return resolved
    }

    var redirectPolicy: RedirectPolicy {
        RedirectPolicy(
            follows: followsRedirects,
            maximum: maximumRedirects,
            followsOriginalMethod: followsOriginalMethod,
            keepsAuthorizationAcrossOrigins: keepsAuthorizationAcrossOrigins
        )
    }
}

/// One level a request inherits settings through.
nonisolated struct RequestSettingsLevel: Hashable, Sendable {
    var owner: Level
    var name: String
    var settings: RequestSettings
}

nonisolated extension Array where Element == RequestSettingsLevel {
    /// The levels' settings (outermost first) applied over `defaults`.
    nonisolated func resolved(over defaults: ResolvedRequestSettings) -> ResolvedRequestSettings {
        reduce(defaults) { $0.applying($1.settings) }
    }

    /// The innermost level that sets a field, or nil when it comes from the defaults.
    nonisolated func source<Value>(of field: KeyPath<RequestSettings, Value?>) -> RequestSettingsLevel? {
        last { $0.settings[keyPath: field] != nil }
    }
}
