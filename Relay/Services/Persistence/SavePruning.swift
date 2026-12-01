import Foundation

/// What a save may write and delete, given what the load could and couldn't read. A save writes
/// what's in memory and then removes files that no longer belong to anything, so anything the
/// load couldn't read has to be protected: it isn't in memory, and overwriting or deleting it would
/// lose data a newer Relay (or a repair) could still read. Each store is judged on its own, so one
/// bad file only holds back its own store. Workspace folders protect themselves:
/// `WorkspaceFolderStore` only deletes files it read or wrote.
nonisolated struct SavePruning: Equatable, Sendable {
    /// Whether `app-state.json` was read (or didn't exist). It names the folder workspaces, so
    /// until it has been read Relay doesn't know every workspace.
    var appStateLoaded = true
    /// Whether the drafts directory could be listed. Single drafts that can't be decoded are in
    /// `unreadable` instead.
    var draftsLoaded = true
    /// Whether the cookies directory could be listed. Single jars that can't be decoded are in
    /// `unreadable` instead.
    var cookiesLoaded = true
    /// Whether `globals` came from disk. Until it has, a save would replace `globals.json` with
    /// defaults, so globals aren't written.
    var globalsLoaded = false
    var unreadable = StorageService.UnreadableFiles()

    /// The app state holds the draft order, so it waits for both.
    var savesAppState: Bool { appStateLoaded && draftsLoaded }

    /// A workspace missing from memory might only be one the unread app state names.
    var deletesWorkspaces: Bool { appStateLoaded }

    func draftIdsToDelete(onDisk: Set<UUID>, inMemory: Set<UUID>) -> Set<UUID> {
        guard draftsLoaded else { return [] }
        return onDisk.subtracting(inMemory).subtracting(unreadable.draftIds)
    }

    /// Cookie jars are kept for every workspace Relay knows, unavailable ones included, and for
    /// every jar the load couldn't read.
    func keepsCookieJar(forWorkspace id: UUID, inMemory: Set<UUID>) -> Bool {
        !cookiesLoaded || !appStateLoaded || unreadable.cookieJarIds.contains(id) || inMemory.contains(id)
    }

    /// A jar the load couldn't read is never replaced by the (empty) one in memory.
    func writesCookieJar(forWorkspace id: UUID) -> Bool {
        cookiesLoaded && !unreadable.cookieJarIds.contains(id)
    }
}
