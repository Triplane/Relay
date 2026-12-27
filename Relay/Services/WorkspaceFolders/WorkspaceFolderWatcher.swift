import CoreServices
import Foundation

/// Watches workspace folders for changes made outside Relay: one FSEvents stream per folder, with
/// file-level events. Hidden paths (`.git`, editors' and atomic writes' temporary files) and files
/// other than `.json` are ignored. Each folder's events are debounced, then `onChange` is called on
/// the main queue with its workspace id; the caller checks whether anything really changed, since
/// Relay's own writes are reported too.
///
/// Given a file name (`watch(_:root:file:)`), a stream watches only that file in `root`: linked
/// OpenAPI spec files (`SpecFileWatcher`).
final class WorkspaceFolderWatcher {
    private final class Stream {
        let workspaceId: UUID
        let root: URL
        /// The one file in `root` that counts, or nil for every `.json` file under it.
        let file: String?
        weak var watcher: WorkspaceFolderWatcher?
        var stream: FSEventStreamRef?
        var pending: DispatchWorkItem?

        init(workspaceId: UUID, root: URL, file: String?, watcher: WorkspaceFolderWatcher) {
            self.workspaceId = workspaceId
            self.root = root
            self.file = file
            self.watcher = watcher
        }
    }

    private var streams: [UUID: Stream] = [:]
    private let onChange: (UUID) -> Void
    private let latency: CFTimeInterval
    private let debounce: TimeInterval

    init(latency: CFTimeInterval = 0.3, debounce: TimeInterval = 0.2, onChange: @escaping (UUID) -> Void) {
        self.latency = latency
        self.debounce = debounce
        self.onChange = onChange
    }

    /// The streams hold their entries unretained, so they must stop before the entries go: an
    /// event delivered after would read freed memory.
    isolated deinit {
        unwatchAll()
    }

    var watchedIds: Set<UUID> { Set(streams.keys) }

    func root(of id: UUID) -> URL? { streams[id]?.root }

    /// Watches `root` for `workspaceId`, replacing any folder it watched before. With `file`, only
    /// changes to that file in `root` count.
    func watch(_ workspaceId: UUID, root: URL, file: String? = nil) {
        if let existing = streams[workspaceId] {
            guard existing.root.standardizedFileURL != root.standardizedFileURL || existing.file != file else { return }
            unwatch(workspaceId)
        }
        let entry = Stream(workspaceId: workspaceId, root: root, file: file, watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(entry).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        // Events are delivered on the main queue (`FSEventStreamSetDispatchQueue`).
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            MainActor.assumeIsolated {
                let entry = Unmanaged<Stream>.fromOpaque(info).takeUnretainedValue()
                guard paths.prefix(count).contains(where: { path in
                    if let file = entry.file { return URL(fileURLWithPath: path).lastPathComponent == file }
                    return WorkspaceFolderWatcher.isRelevant(path, in: entry.root)
                }) else { return }
                entry.watcher?.schedule(entry)
            }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [root.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        entry.stream = stream
        streams[workspaceId] = entry
    }

    func unwatch(_ workspaceId: UUID) {
        guard let entry = streams.removeValue(forKey: workspaceId) else { return }
        entry.pending?.cancel()
        if let stream = entry.stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    func unwatchAll() {
        for id in Array(streams.keys) { unwatch(id) }
    }

    private func schedule(_ entry: Stream) {
        entry.pending?.cancel()
        let workspaceId = entry.workspaceId
        let item = DispatchWorkItem { [weak self] in self?.onChange(workspaceId) }
        entry.pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    /// A `.json` file under the root that isn't hidden or inside a hidden directory. A directory
    /// event (a folder renamed or removed) counts too.
    nonisolated static func isRelevant(_ path: String, in root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        guard resolved == rootPath || resolved.hasPrefix(rootPath + "/") else {
            // FSEvents can report `/private/var/…` for `/var/…`, so a path that doesn't resolve
            // under the root still counts if it's a `.json` file; a reload checks what changed.
            return path.hasSuffix(".json")
        }
        let relative = resolved.dropFirst(rootPath.count).split(separator: "/")
        guard !relative.contains(where: { $0.hasPrefix(".") }) else { return false }
        guard let last = relative.last else { return true }
        return last.hasSuffix(".json") || !last.contains(".")
    }
}
