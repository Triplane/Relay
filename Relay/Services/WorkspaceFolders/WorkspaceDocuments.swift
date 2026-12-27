import Foundation

/// A file in a workspace folder that couldn't be read. While a workspace has any, it's read-only.
nonisolated struct WorkspaceFileIssue: Hashable, Sendable, Identifiable {
    /// Relative to the workspace folder; a directory's ends with `/`.
    var path: String
    var message: String

    var id: String { path + "\n" + message }
}

/// Why a workspace can't be shown at all.
nonisolated enum WorkspaceUnavailability: Error, Hashable, Sendable {
    /// The folder (or its bookmark) can't be found.
    case folderMissing(path: String?)
    /// There's no readable `relay-workspace.json`.
    case notAWorkspace(String)
    case newerFormat
    /// The folder now holds a different workspace than the one Relay knew there.
    case differentWorkspace
    /// There's no readable `collection.json` at the top of a folder chosen as a collection.
    case notACollection(String)

    var message: String {
        switch self {
        case .folderMissing(let path):
            if let path { "The folder at \(path) can't be found." } else { "The workspace's folder can't be found." }
        case .notAWorkspace(let reason): reason
        case .newerFormat: "This workspace was saved by a newer version of Relay."
        case .differentWorkspace: "The folder now holds a different workspace."
        case .notACollection(let reason): reason
        }
    }
}

extension CodingUserInfoKey {
    /// Set on the coders `WorkspaceDocuments` uses, so models leave out what a folder's files don't
    /// keep (a request's workspace id and timestamps).
    nonisolated static let workspaceDocument = CodingUserInfoKey(rawValue: "co.triplane.relay.workspaceDocument")!
}

nonisolated extension Encoder {
    var isWorkspaceDocument: Bool { userInfo[.workspaceDocument] as? Bool == true }
}

nonisolated extension Decoder {
    var isWorkspaceDocument: Bool { userInfo[.workspaceDocument] as? Bool == true }
}

/// Turns a workspace into the files of its folder and back. Pure: `WorkspaceFolderStore` does the
/// reading and writing.
///
/// Each document carries an `id` and, except the workspace's own, an `order` among its siblings;
/// folders and requests are numbered together. A directory's documents decide what's in it, so
/// nothing stores lists of children. Secrets are split out (`WorkspaceSecrets`).
nonisolated enum WorkspaceDocuments {
    static let formatVersion = 1
    /// The timestamps a request loaded from a folder gets; folder files don't keep them.
    static let undatedTimestamp = Date(timeIntervalSinceReferenceDate: 0)

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.userInfo[.workspaceDocument] = true
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.userInfo[.workspaceDocument] = true
        return decoder
    }

    /// The bytes of a document: pretty-printed with sorted keys, ending with a newline.
    static func encode<T: Encodable>(_ value: T, with encoder: JSONEncoder) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    // MARK: - Projection

    struct Projection: Sendable {
        /// Every file of the folder, by relative path.
        var files: [String: Data]
        /// Values for the local secret store.
        var secrets: [String: String]
        /// What each entity was written as, for the next projection.
        var records: [UUID: WorkspaceFileLayout.Record]
    }

    /// The folder's files for `workspace`, whose requests are looked up in `requests`. Entities keep
    /// the file names and orders in `previous` where they can.
    static func project(
        workspace: Workspace,
        requests: [UUID: HTTPRequestModel],
        previous: [UUID: WorkspaceFileLayout.Record] = [:]
    ) throws -> Projection {
        var projector = Projector(requests: requests, previous: previous)
        try projector.project(workspace)
        return Projection(files: projector.files, secrets: projector.secrets, records: projector.records)
    }

    private struct Projector {
        let requests: [UUID: HTTPRequestModel]
        let previous: [UUID: WorkspaceFileLayout.Record]
        let encoder = WorkspaceDocuments.makeEncoder()
        var files: [String: Data] = [:]
        var secrets: [String: String] = [:]
        var records: [UUID: WorkspaceFileLayout.Record] = [:]

        init(requests: [UUID: HTTPRequestModel], previous: [UUID: WorkspaceFileLayout.Record]) {
            self.requests = requests
            self.previous = previous
        }

        mutating func project(_ workspace: Workspace) throws {
            let document = WorkspaceDocument(
                formatVersion: WorkspaceDocuments.formatVersion,
                id: workspace.id,
                name: workspace.name,
                variables: WorkspaceSecrets.strippingVariables(workspace.variables, owner: .workspace, into: &secrets),
                auth: WorkspaceSecrets.strippingAuth(workspace.auth, owner: .workspace(workspace.id), into: &secrets),
                settings: workspace.settings,
                trustedCertificates: workspace.certificates.trustedCertificates
            )
            files[WorkspaceFileLayout.workspaceFile] = try encode(document, with: encoder)
            WorkspaceSecrets.storingCertificates(workspace.certificates.clientCertificates, into: &secrets, encoder: encoder)

            let environmentNames = WorkspaceFileLayout.names(
                for: workspace.environments.map { .init(id: $0.id, name: $0.name, fallback: "environment") },
                previous: previous
            )
            let environmentOrders = orders(for: workspace.environments.map(\.id))
            for (index, environment) in workspace.environments.enumerated() {
                let component = environmentNames[environment.id]!
                let document = EnvironmentDocument(
                    id: environment.id,
                    order: environmentOrders[index],
                    name: environment.name,
                    variables: WorkspaceSecrets.strippingVariables(environment.variables, owner: .environment(environment.id), into: &secrets)
                )
                files[WorkspaceFileLayout.file(component, in: WorkspaceFileLayout.environmentsDirectory)] = try encode(document, with: encoder)
                records[environment.id] = .init(component: component, name: environment.name, order: environmentOrders[index])
            }

            let collectionNames = WorkspaceFileLayout.names(
                for: workspace.collections.map { .init(id: $0.id, name: $0.name, fallback: "collection") },
                previous: previous
            )
            let collectionOrders = orders(for: workspace.collections.map(\.id))
            for (index, collection) in workspace.collections.enumerated() {
                let component = collectionNames[collection.id]!
                let directory = WorkspaceFileLayout.join(WorkspaceFileLayout.collectionsDirectory, component)
                let document = CollectionDocument(
                    id: collection.id,
                    order: collectionOrders[index],
                    name: collection.name,
                    colorName: collection.colorName,
                    iconName: collection.iconName,
                    variables: WorkspaceSecrets.strippingVariables(collection.variables, owner: .collection(collection.id), into: &secrets),
                    auth: WorkspaceSecrets.strippingAuth(collection.auth, owner: .collection(collection.id), into: &secrets),
                    scripts: collection.scripts,
                    settings: collection.settings,
                    source: collection.source
                )
                files[WorkspaceFileLayout.join(directory, WorkspaceFileLayout.collectionFile)] = try encode(document, with: encoder)
                records[collection.id] = .init(component: component, name: collection.name, order: collectionOrders[index])
                try project(collection.items, in: directory)
            }
        }

        private mutating func project(_ items: [CollectionItem], in directory: String) throws {
            // Requests that no longer exist would be dropped by a save anyway.
            let items = items.filter { item in
                if case .request(let id) = item { return requests[id] != nil }
                return true
            }
            let folders = items.compactMap(\.folder)
            let requestModels = items.compactMap { item -> HTTPRequestModel? in
                if case .request(let id) = item { return requests[id] }
                return nil
            }
            let folderNames = WorkspaceFileLayout.names(
                for: folders.map { .init(id: $0.id, name: $0.name, fallback: "folder") },
                previous: previous
            )
            let requestNames = WorkspaceFileLayout.names(
                for: requestModels.map { .init(id: $0.id, name: $0.name, fallback: "request") },
                previous: previous,
                reserved: WorkspaceFileLayout.reservedRequestStems
            )
            let itemOrders = orders(for: items.map(\.id))

            for (index, item) in items.enumerated() {
                let order = itemOrders[index]
                switch item {
                case .request(let id):
                    let request = requests[id]!
                    let component = requestNames[id]!
                    var stored = request
                    stored.auth = WorkspaceSecrets.strippingAuth(request.auth, owner: .request(id), into: &secrets)
                    files[WorkspaceFileLayout.file(component, in: directory)] = try encode(RequestDocument(order: order, request: stored), with: encoder)
                    records[id] = .init(component: component, name: request.name, order: order)
                case .folder(let folder):
                    let component = folderNames[folder.id]!
                    let folderDirectory = WorkspaceFileLayout.join(directory, component)
                    let document = FolderDocument(
                        id: folder.id,
                        order: order,
                        name: folder.name,
                        variables: WorkspaceSecrets.strippingVariables(folder.variables, owner: .folder(folder.id), into: &secrets),
                        auth: WorkspaceSecrets.strippingAuth(folder.auth, owner: .folder(folder.id), into: &secrets),
                        scripts: folder.scripts,
                        settings: folder.settings
                    )
                    files[WorkspaceFileLayout.join(folderDirectory, WorkspaceFileLayout.folderFile)] = try encode(document, with: encoder)
                    records[folder.id] = .init(component: component, name: folder.name, order: order)
                    try project(folder.children, in: folderDirectory)
                }
            }
        }

        private func orders(for ids: [UUID]) -> [Int] {
            WorkspaceFileLayout.orders(previous: ids.map { previous[$0]?.order })
        }
    }

    // MARK: - Assembly

    enum Assembly: Sendable {
        case workspace(AssembledWorkspace)
        case unavailable(WorkspaceUnavailability)
    }

    struct AssembledWorkspace: Sendable {
        var workspace: Workspace
        var requests: [HTTPRequestModel]
        var issues: [WorkspaceFileIssue]
        var records: [UUID: WorkspaceFileLayout.Record]
        /// The paths that are the workspace's documents, readable or not. Only these are ever
        /// rewritten or deleted; anything else in the folder is left alone.
        var documentPaths: Set<String>
        /// The document each entity was read from.
        var paths: [UUID: String] = [:]

        /// Every id an entity of the workspace carries: environments, collections, folders and
        /// requests.
        var entityIds: Set<UUID> {
            Set(paths.keys).subtracting([workspace.id])
        }

        /// The workspace without the entities in `ids` (and whatever's inside them), each reported
        /// as an issue: for ids another workspace or a draft already uses, which would otherwise
        /// belong to two places.
        func removing(_ ids: Set<UUID>, reason: String) -> AssembledWorkspace {
            let conflicting = ids.intersection(entityIds)
            guard !conflicting.isEmpty else { return self }
            var result = self
            result.workspace.environments.removeAll { conflicting.contains($0.id) }
            result.workspace.collections.removeAll { conflicting.contains($0.id) }
            for index in result.workspace.collections.indices {
                result.workspace.collections[index].items = Self.removing(conflicting, from: result.workspace.collections[index].items)
            }
            let kept = Set(result.workspace.collections.flatMap { $0.items.requestIds() })
            result.requests.removeAll { !kept.contains($0.id) }
            for id in conflicting {
                result.issues.append(WorkspaceFileIssue(path: paths[id] ?? "", message: reason))
            }
            result.issues.sort { ($0.path, $0.message) < ($1.path, $1.message) }
            return result
        }

        private static func removing(_ ids: Set<UUID>, from items: [CollectionItem]) -> [CollectionItem] {
            items.compactMap { item in
                guard !ids.contains(item.id) else { return nil }
                guard case .folder(var folder) = item else { return item }
                folder.children = removing(ids, from: folder.children)
                return .folder(folder)
            }
        }
    }

    /// Reads the workspace document alone: what Open Workspace… checks before anything else.
    static func readWorkspaceDocument(_ data: Data?) -> Result<WorkspaceDocumentHeader, WorkspaceUnavailability> {
        guard let data else {
            return .failure(.notAWorkspace("This folder isn't a Relay workspace."))
        }
        let decoder = makeDecoder()
        let header: WorkspaceDocumentHeader
        do {
            header = try decoder.decode(WorkspaceDocumentHeader.self, from: data)
        } catch {
            return .failure(.notAWorkspace("\(WorkspaceFileLayout.workspaceFile) \(describe(error, in: data))."))
        }
        guard header.formatVersion <= formatVersion else { return .failure(.newerFormat) }
        return .success(header)
    }

    /// The workspace in `files` (by relative path), with secrets filled in from `secrets`.
    static func assemble(files: [String: Data], secrets: [String: String] = [:]) -> Assembly {
        var assembler = Assembler(files: files, secrets: secrets)
        return assembler.assemble()
    }

    enum CollectionAssembly: Sendable {
        case collection(AssembledCollection)
        case unavailable(WorkspaceUnavailability)
    }

    /// A collection's directory as read: the collection, its requests (with no workspace) and the
    /// files it couldn't read.
    struct AssembledCollection: Sendable {
        var collection: Collection
        var requests: [HTTPRequestModel]
        var issues: [WorkspaceFileIssue]
    }

    /// The collection in `files`, by path relative to its directory (`collection.json` at the top,
    /// as in a workspace's `collections/<slug>/`), with secrets filled in from `secrets`. Every
    /// `.json` file is one of its documents.
    static func assembleCollection(files: [String: Data], secrets: [String: String] = [:]) -> CollectionAssembly {
        var assembler = Assembler(files: files, secrets: secrets)
        return assembler.assembleCollection()
    }

    private struct Assembler {
        let files: [String: Data]
        let secrets: [String: String]
        let decoder = WorkspaceDocuments.makeDecoder()
        var issues: [WorkspaceFileIssue] = []
        var records: [UUID: WorkspaceFileLayout.Record] = [:]
        var documentPaths: Set<String> = []
        var paths: [UUID: String] = [:]
        var requests: [HTTPRequestModel] = []
        /// The first path each id was read from, to report duplicates.
        var idPaths: [UUID: String] = [:]

        init(files: [String: Data], secrets: [String: String]) {
            self.files = files
            self.secrets = secrets
        }

        mutating func assemble() -> Assembly {
            let header: WorkspaceDocumentHeader
            switch readWorkspaceDocument(files[WorkspaceFileLayout.workspaceFile]) {
            case .success(let value): header = value
            case .failure(let reason): return .unavailable(reason)
            }
            guard let document = try? decoder.decode(WorkspaceDocument.self, from: files[WorkspaceFileLayout.workspaceFile]!) else {
                return .unavailable(.notAWorkspace("\(WorkspaceFileLayout.workspaceFile) can't be read."))
            }
            documentPaths.insert(WorkspaceFileLayout.workspaceFile)
            idPaths[header.id] = WorkspaceFileLayout.workspaceFile
            paths[header.id] = WorkspaceFileLayout.workspaceFile

            var workspace = Workspace(
                id: document.id,
                name: document.name,
                variables: WorkspaceSecrets.fillingVariables(document.variables, owner: .workspace, from: secrets),
                auth: WorkspaceSecrets.fillingAuth(document.auth, owner: .workspace(document.id), from: secrets),
                settings: document.settings,
                certificates: CertificateSettings(
                    clientCertificates: WorkspaceSecrets.certificates(from: secrets, decoder: decoder),
                    trustedCertificates: document.trustedCertificates
                )
            )

            let tree = DirectoryTree(paths: files.keys)
            workspace.environments = environments(in: tree)
            workspace.collections = collections(in: tree)
            for index in requests.indices { requests[index].workspaceId = workspace.id }

            return .workspace(AssembledWorkspace(
                workspace: workspace,
                requests: requests,
                issues: issues.sorted { ($0.path, $0.message) < ($1.path, $1.message) },
                records: records,
                documentPaths: documentPaths,
                paths: paths
            ))
        }

        // MARK: Environments

        private mutating func environments(in tree: DirectoryTree) -> [WorkspaceEnvironment] {
            var loaded: [(environment: WorkspaceEnvironment, order: Int?)] = []
            for name in tree.files(in: WorkspaceFileLayout.environmentsDirectory) {
                let path = WorkspaceFileLayout.join(WorkspaceFileLayout.environmentsDirectory, name)
                guard let document: EnvironmentDocument = decode(path) else { continue }
                let environment = WorkspaceEnvironment(
                    id: document.id,
                    name: document.name,
                    variables: WorkspaceSecrets.fillingVariables(document.variables, owner: .environment(document.id), from: secrets)
                )
                records[document.id] = .init(component: stem(of: name), name: document.name, order: document.order)
                loaded.append((environment, document.order))
            }
            return sorted(loaded, name: \.environment.name, id: \.environment.id, order: \.order).map(\.environment)
        }

        // MARK: Collections

        private mutating func collections(in tree: DirectoryTree) -> [Collection] {
            var loaded: [(collection: Collection, order: Int?)] = []
            for name in tree.directories(in: WorkspaceFileLayout.collectionsDirectory) {
                let directory = WorkspaceFileLayout.join(WorkspaceFileLayout.collectionsDirectory, name)
                let path = WorkspaceFileLayout.join(directory, WorkspaceFileLayout.collectionFile)
                guard files[path] != nil else {
                    issues.append(WorkspaceFileIssue(path: directory + "/", message: "has no \(WorkspaceFileLayout.collectionFile)"))
                    continue
                }
                guard let document: CollectionDocument = decode(path) else { continue }
                let collection = collection(document, in: directory, tree: tree)
                records[document.id] = .init(component: name, name: document.name, order: document.order)
                loaded.append((collection, document.order))
            }
            return sorted(loaded, name: \.collection.name, id: \.collection.id, order: \.order).map(\.collection)
        }

        /// A collection from its document and the folders and requests in its directory.
        private mutating func collection(_ document: CollectionDocument, in directory: String, tree: DirectoryTree) -> Collection {
            Collection(
                id: document.id,
                name: document.name,
                items: items(in: directory, tree: tree),
                colorName: document.colorName,
                iconName: document.iconName,
                variables: WorkspaceSecrets.fillingVariables(document.variables, owner: .collection(document.id), from: secrets),
                auth: WorkspaceSecrets.fillingAuth(document.auth, owner: .collection(document.id), from: secrets),
                scripts: document.scripts,
                settings: document.settings,
                source: document.source
            )
        }

        /// One collection's directory on its own, `collection.json` at its top: Import → Relay
        /// Collection….
        mutating func assembleCollection() -> CollectionAssembly {
            let path = WorkspaceFileLayout.collectionFile
            guard files[path] != nil else {
                return .unavailable(.notACollection("This folder isn't a Relay collection."))
            }
            guard let document: CollectionDocument = decode(path) else {
                let reason = issues.first.map { "\($0.path) \($0.message)." } ?? "\(path) can't be read."
                return .unavailable(.notACollection(reason))
            }
            let collection = collection(document, in: "", tree: DirectoryTree(paths: files.keys))
            return .collection(AssembledCollection(
                collection: collection,
                requests: requests,
                issues: issues.sorted { ($0.path, $0.message) < ($1.path, $1.message) }
            ))
        }

        /// The folders and requests in a collection's or folder's directory.
        private mutating func items(in directory: String, tree: DirectoryTree) -> [CollectionItem] {
            var loaded: [(item: CollectionItem, name: String, order: Int?)] = []
            for name in tree.directories(in: directory) {
                let folderDirectory = WorkspaceFileLayout.join(directory, name)
                let path = WorkspaceFileLayout.join(folderDirectory, WorkspaceFileLayout.folderFile)
                guard files[path] != nil else {
                    issues.append(WorkspaceFileIssue(path: folderDirectory + "/", message: "has no \(WorkspaceFileLayout.folderFile)"))
                    continue
                }
                guard let document: FolderDocument = decode(path) else { continue }
                let folder = CollectionFolder(
                    id: document.id,
                    name: document.name,
                    children: items(in: folderDirectory, tree: tree),
                    variables: WorkspaceSecrets.fillingVariables(document.variables, owner: .folder(document.id), from: secrets),
                    auth: WorkspaceSecrets.fillingAuth(document.auth, owner: .folder(document.id), from: secrets),
                    scripts: document.scripts,
                    settings: document.settings
                )
                records[document.id] = .init(component: name, name: document.name, order: document.order)
                loaded.append((.folder(folder), document.name, document.order))
            }
            for name in tree.files(in: directory) {
                let stem = stem(of: name)
                // A collection's or folder's own document, or one in the wrong place.
                guard !WorkspaceFileLayout.reservedRequestStems.contains(stem) else { continue }
                let path = WorkspaceFileLayout.join(directory, name)
                guard let document: RequestDocument = decode(path) else { continue }
                var request = document.request
                request.auth = WorkspaceSecrets.fillingAuth(request.auth, owner: .request(request.id), from: secrets)
                requests.append(request)
                records[request.id] = .init(component: stem, name: request.name, order: document.order)
                loaded.append((.request(id: request.id), request.name, document.order))
            }
            return sorted(loaded, name: \.name, id: \.item.id, order: \.order).map(\.item)
        }

        // MARK: Decoding

        /// Decodes a document, noting an issue (and returning nil) for one that can't be read, has
        /// no id, or repeats another's id.
        private mutating func decode<T: IdentifiedDocument>(_ path: String) -> T? {
            documentPaths.insert(path)
            guard let data = files[path] else { return nil }
            let document: T
            do {
                document = try decoder.decode(T.self, from: data)
            } catch {
                issues.append(WorkspaceFileIssue(path: path, message: describe(error, in: data)))
                return nil
            }
            if let first = idPaths[document.id] {
                issues.append(WorkspaceFileIssue(path: path, message: "has the same id as \(first)"))
                return nil
            }
            idPaths[document.id] = path
            paths[document.id] = path
            return document
        }

        private func stem(of name: String) -> String {
            String(name.dropLast(WorkspaceFileLayout.fileExtension.count + 1))
        }

        private func sorted<Element>(_ elements: [Element], name: KeyPath<Element, String>, id: KeyPath<Element, UUID>, order: KeyPath<Element, Int?>) -> [Element] {
            WorkspaceDocuments.sorted(elements) { ($0[keyPath: order], $0[keyPath: name], $0[keyPath: id]) }
        }
    }

    /// Siblings in their saved order: by `order`, those without one after those with one, ties by
    /// name and then id.
    static func sorted<Element>(_ elements: [Element], by key: (Element) -> (order: Int?, name: String, id: UUID)) -> [Element] {
        elements.sorted { lhs, rhs in
            let left = key(lhs), right = key(rhs)
            switch (left.order, right.order) {
            case (let l?, let r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                if left.name != right.name { return left.name < right.name }
                return left.id.uuidString < right.id.uuidString
            }
        }
    }

    /// Why a document couldn't be read, in a few words.
    static func describe(_ error: Error, in data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        if text.split(separator: "\n", omittingEmptySubsequences: false).contains(where: { $0.hasPrefix("<<<<<<< ") }) {
            return "has unresolved merge conflicts"
        }
        switch error {
        case DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty:
            return "isn't valid JSON"
        case DecodingError.keyNotFound(let key, let context):
            let location = (context.codingPath + [key]).map(\.stringValue).joined(separator: ".")
            return key.stringValue == "id" && context.codingPath.isEmpty ? "is missing `id`" : "is missing `\(location)`"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context), DecodingError.dataCorrupted(let context):
            let location = context.codingPath.map(\.stringValue).joined(separator: ".")
            return location.isEmpty ? "can't be read: \(context.debugDescription)" : "has an invalid `\(location)`"
        default:
            return "can't be read: \(error.localizedDescription)"
        }
    }
}

// MARK: - Directory Tree

/// The directories and `.json` files under a set of relative paths.
private nonisolated struct DirectoryTree {
    private var filesByDirectory: [String: [String]] = [:]
    private var directoriesByDirectory: [String: Set<String>] = [:]

    init(paths: some Sequence<String>) {
        for path in paths {
            var components = path.split(separator: "/").map(String.init)
            guard let file = components.popLast() else { continue }
            filesByDirectory[components.joined(separator: "/"), default: []].append(file)
            for depth in components.indices {
                let parent = components[..<depth].joined(separator: "/")
                directoriesByDirectory[parent, default: []].insert(components[depth])
            }
        }
    }

    /// The `.json` files directly in `directory`, sorted.
    func files(in directory: String) -> [String] {
        (filesByDirectory[directory] ?? []).filter { $0.hasSuffix(".\(WorkspaceFileLayout.fileExtension)") }.sorted()
    }

    func directories(in directory: String) -> [String] {
        (directoriesByDirectory[directory] ?? []).sorted()
    }
}
