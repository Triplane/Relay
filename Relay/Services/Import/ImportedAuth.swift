import Foundation

/// An imported `auth` block as Relay can represent it, whatever format it came from.
/// `PostmanAuth.decode` and `OpenCollectionAuth.decode` produce it; `ImportBuilderSupport` turns it
/// into the auth of a collection, folder or request.
nonisolated enum ImportedAuth: Hashable, Sendable {
    /// Use the parent folder's or collection's auth.
    case inherit
    /// No auth.
    case none
    case config(AuthConfig)
    /// An auth type Relay doesn't support, by display name.
    case unsupported(String)
    /// An API key auth with no key name.
    case incompleteAPIKey
}

/// The auth an imported request inherits from its folders and collection, on top of Relay's own
/// inheritance.
nonisolated enum InheritedAuth: Hashable, Sendable {
    /// Relay's inheritance gives it the right auth, through `.inherit`.
    case inherit
    /// Auth Relay doesn't support, set on a level above: each request that inherits it is imported
    /// without auth and counted.
    case unsupported(String)
}
