import Foundation

/// Reads an OpenCollection kept as a folder, the way Bruno saves one:
///
/// ```
/// opencollection.yml          the collection: info, config, request defaults, docs
/// environments/<name>.yml     one environment each
/// <folder>/folder.yml         a folder's info, request defaults and docs
/// <folder>/<request>.yml      one request each
/// ```
///
/// It assembles them into the tree a bundled (single-file) collection has, with `items` nested by
/// directory and the environments in `config.environments`, so `OpenCollectionImporter` reads both
/// the same way. The directory a file is in decides its parent.
nonisolated enum OpenCollectionFolderReader {
    static let rootFile = "opencollection.yml"
    static let folderFiles: Set<String> = ["folder.yml", "folder.yaml"]
    static let environmentsDirectory = "environments"
    static let maxFiles = 5_000
    static let maxTotalBytes = 50 * 1024 * 1024
    static let maxDepth = 32
    /// Directories Bruno never reads, besides hidden ones and the collection's own ignore list.
    static let ignoredDirectories: Set<String> = ["node_modules"]

    static let bruFormatMessage = "Relay imports Bruno collections saved as YAML. Convert this collection to YAML in Bruno, then import it."
    static let notACollectionMessage = "This folder isn't a Bruno collection. Choose the folder that holds opencollection.yml."

    /// Whether `url` is a directory holding an OpenCollection.
    static func isCollectionFolder(_ url: URL) -> Bool {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        return FileManager.default.fileExists(atPath: url.appending(path: rootFile).path)
    }

    /// Whether `url` is a directory at all.
    static func isDirectory(_ url: URL) -> Bool {
        url.isFileURL && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Reads the folder at `url` and assembles its tree. Blocks while it reads and parses, so call
    /// it off the main actor.
    static func read(_ url: URL) throws -> (root: DocumentValue, warnings: [ConversionWarning]) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let fileManager = FileManager.default
        let rootURL = url.appending(path: rootFile)
        guard fileManager.fileExists(atPath: rootURL.path) else {
            throw ImportError.invalid(missingRootMessage(in: url))
        }
        let rootText = try readText(rootURL)
        let ignored = ignoreList(rootText)

        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw ImportError.invalid("Couldn't read the folder \(url.lastPathComponent).")
        }

        let baseComponents = url.standardizedFileURL.pathComponents.count
        var files: [File] = [File(path: rootFile, text: rootText)]
        var directories: [String] = []
        var totalBytes = rootText.utf8.count
        var unreadable: [String] = []

        for case let item as URL in enumerator {
            let components = Array(item.standardizedFileURL.pathComponents.dropFirst(baseComponents))
            guard !components.isEmpty else { continue }
            let path = components.joined(separator: "/")
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])

            if values?.isDirectory == true {
                if ignoredDirectories.contains(item.lastPathComponent) || isIgnored(path, by: ignored) {
                    enumerator.skipDescendants()
                    continue
                }
                guard components.count <= maxDepth else {
                    throw ImportError.invalid("The collection's folders are nested too deeply to import.")
                }
                directories.append(path)
                continue
            }

            guard isYAML(item), path != rootFile, !isIgnored(path, by: ignored) else { continue }
            guard files.count < maxFiles else {
                throw ImportError.invalid("The collection has more than \(maxFiles.formatted()) files.")
            }
            totalBytes += values?.fileSize ?? 0
            guard totalBytes <= maxTotalBytes else {
                throw ImportError.invalid("The collection is larger than 50 MB.")
            }
            do {
                files.append(File(path: path, text: try readText(item)))
            } catch {
                unreadable.append(path)
            }
        }

        return try assemble(files: files, directories: directories, unreadable: unreadable)
    }

    /// One file of the folder: its path relative to the collection, with `/` separators.
    struct File: Hashable, Sendable {
        var path: String
        var text: String
    }

    /// Builds the bundled tree from the folder's YAML files (`opencollection.yml` among them) and
    /// its directories, which become folders even when they hold no `folder.yml`. `unreadable`
    /// names files the caller couldn't read, for the same warning as files that don't parse. Pure.
    static func assemble(files: [File], directories: [String] = [], unreadable: [String] = []) throws -> (root: DocumentValue, warnings: [ConversionWarning]) {
        guard let rootFile = files.first(where: { $0.path == Self.rootFile }) else {
            throw ImportError.invalid(notACollectionMessage)
        }
        let rootValue: DocumentValue
        do {
            rootValue = try DocumentValue.parse(rootFile.text).value
        } catch {
            throw ImportError.invalid("Couldn't read opencollection.yml: \(error.localizedDescription)")
        }
        guard var root = rootValue.objectValue else {
            throw ImportError.invalid("opencollection.yml isn't an OpenCollection.")
        }
        let ignored = ignoreList(root: rootValue)

        var unreadable = unreadable
        var environments: [DocumentValue] = []
        var folderDocuments: [String: DocumentObject] = [:]
        var itemsByDirectory: [String: [DocumentValue]] = [:]
        var knownDirectories: Set<String> = [""]

        func addDirectory(_ path: String) {
            var path = path
            while !path.isEmpty, knownDirectories.insert(path).inserted {
                path = parent(of: path)
            }
        }

        for directory in directories where !isIgnored(directory, by: ignored) && directory != environmentsDirectory {
            addDirectory(directory)
        }

        for file in files where file.path != Self.rootFile && !isIgnored(file.path, by: ignored) {
            let directory = parent(of: file.path)
            let name = (file.path as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension

            if directory == environmentsDirectory {
                guard var environment = parse(file, into: &unreadable)?.objectValue else { continue }
                if (environment["name"]?.scalarText ?? "").isEmpty { environment["name"] = .string(stem) }
                environments.append(.object(environment))
                continue
            }
            // Only the top level's environments directory is special.
            if directory.hasPrefix(environmentsDirectory + "/") { continue }

            if folderFiles.contains(name.lowercased()) {
                guard let document = parse(file, into: &unreadable)?.objectValue else { continue }
                folderDocuments[directory] = document
                addDirectory(directory)
                continue
            }

            guard var item = parse(file, into: &unreadable)?.objectValue else { continue }
            if item["info"]?.objectValue != nil, (item["info"]?["name"]?.scalarText ?? "").isEmpty {
                var info = item["info"]?.objectValue ?? DocumentObject()
                info["name"] = .string(stem)
                item["info"] = .object(info)
            }
            itemsByDirectory[directory, default: []].append(.object(item))
            addDirectory(directory)
        }

        // Builds each directory's folder, deepest first, so children exist before their parent.
        var folders: [String: DocumentValue] = [:]
        for directory in knownDirectories.sorted(by: { depth(of: $0) > depth(of: $1) }) where !directory.isEmpty {
            var folder = folderDocuments[directory] ?? DocumentObject()
            var info = folder["info"]?.objectValue ?? DocumentObject()
            if (info["name"]?.scalarText ?? "").isEmpty {
                info["name"] = .string((directory as NSString).lastPathComponent)
            }
            if info["type"] == nil { info["type"] = .string("folder") }
            folder["info"] = .object(info)
            if folderDocuments[directory] == nil {
                // Bruno reads a folder without folder.yml as having no settings of its own, so its
                // requests take the auth of the levels above. (A folder.yml without auth turns auth off.)
                folder["request"] = .object(DocumentObject([("auth", .string("inherit"))]))
            }
            folder["items"] = .array(children(of: directory, items: itemsByDirectory, folders: folders, known: knownDirectories))
            folders[directory] = .object(folder)
        }

        root["items"] = .array(children(of: "", items: itemsByDirectory, folders: folders, known: knownDirectories))
        if !environments.isEmpty {
            var config = root["config"]?.objectValue ?? DocumentObject()
            config["environments"] = .array((config["environments"]?.arrayValue ?? []) + environments)
            root["config"] = .object(config)
        }

        return (.object(root), unreadable.isEmpty ? [] : [.unreadableFiles(unreadable)])
    }

    // MARK: Helpers

    private static func children(
        of directory: String,
        items: [String: [DocumentValue]],
        folders: [String: DocumentValue],
        known: Set<String>
    ) -> [DocumentValue] {
        let subfolders = known
            .filter { !$0.isEmpty && parent(of: $0) == directory }
            .sorted()
            .compactMap { folders[$0] }
        return (items[directory] ?? []) + subfolders
    }

    private static func parse(_ file: File, into unreadable: inout [String]) -> DocumentValue? {
        guard let value = try? DocumentValue.parse(file.text).value, value.objectValue != nil else {
            unreadable.append(file.path)
            return nil
        }
        return value
    }

    private static func readText(_ url: URL) throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ImportError.invalid("Couldn't read \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return try ImportLoader.decode(data)
    }

    private static func missingRootMessage(in url: URL) -> String {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.appending(path: WorkspaceFileLayout.workspaceFile).path) {
            return "This is a Relay workspace folder. Open it with File → Open Workspace…"
        }
        if fileManager.fileExists(atPath: url.appending(path: WorkspaceFileLayout.collectionFile).path) {
            return "This is a Relay collection. Use File → Import → Relay Collection… instead."
        }
        let names = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
        if names.contains("bruno.json") || names.contains(where: { $0.lowercased().hasSuffix(".bru") }) {
            return bruFormatMessage
        }
        return notACollectionMessage
    }

    private static func isYAML(_ url: URL) -> Bool {
        ["yml", "yaml"].contains(url.pathExtension.lowercased())
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private static func depth(of path: String) -> Int {
        path.isEmpty ? 0 : path.split(separator: "/").count
    }

    /// The collection's `extensions.bruno.ignore` paths, relative to the collection.
    private static func ignoreList(_ rootText: String) -> [String] {
        guard let root = try? DocumentValue.parse(rootText).value else { return [] }
        return ignoreList(root: root)
    }

    private static func ignoreList(root: DocumentValue) -> [String] {
        (root["extensions"]?["bruno"]?["ignore"]?.arrayValue ?? []).compactMap { value in
            let path = (value.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            return path.isEmpty ? nil : path
        }
    }

    private static func isIgnored(_ path: String, by ignored: [String]) -> Bool {
        ignored.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
