import Foundation
import UniformTypeIdentifiers

nonisolated enum ImportSource: Hashable, Sendable {
    case text(String)
    case file(URL)
    case remote(URL)
    /// A collection kept as a folder of files: an OpenCollection (Bruno).
    case directory(URL)

    /// A user-chosen or dropped file or folder.
    static func local(_ url: URL) -> ImportSource {
        OpenCollectionFolderReader.isDirectory(url) ? .directory(url) : .file(url)
    }
}

/// Reads an OpenAPI spec, Postman collection, Postman environment or OpenCollection from text, a
/// user-chosen file or folder or a URL, then imports it off the main actor.
nonisolated enum ImportLoader {
    static let maxBytes = 20 * 1024 * 1024

    static let supportedTypes: [UTType] = [.json, .yaml] + [UTType(filenameExtension: "yml")].compactMap { $0 }

    /// The file types to offer for one format: OpenAPI specs are JSON or YAML, Postman collections
    /// JSON, and an OpenCollection is a folder or a YAML file.
    static func supportedTypes(for format: ImportFormat?) -> [UTType] {
        switch format {
        case .postman: [.json]
        case .openCollection: supportedTypes + [.folder]
        case .openAPI, nil: supportedTypes
        }
    }

    /// Whether `url` can be imported as `format`, or as any format when it's nil. A folder is only
    /// ever an OpenCollection: any folder while one is expected, since the importer explains what a
    /// folder lacks, otherwise only one that holds `opencollection.yml`.
    static func isSupportedFile(_ url: URL, for format: ImportFormat? = nil) -> Bool {
        guard url.isFileURL else { return false }
        if OpenCollectionFolderReader.isDirectory(url) {
            switch format {
            case .openCollection: return true
            case nil: return OpenCollectionFolderReader.isCollectionFolder(url)
            case .openAPI, .postman: return false
            }
        }
        let extensions = format == .postman ? ["json"] : ["json", "yaml", "yml"]
        if extensions.contains(url.pathExtension.lowercased()) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return supportedTypes(for: format).contains { type.conforms(to: $0) }
    }

    /// Loads a document, detects its format and imports it. Parsing blocks, so it runs on a
    /// detached task. `expecting` rejects documents of any other format.
    static func importDocument(_ source: ImportSource, expecting: ImportFormat? = nil) async throws -> ImportedDocument {
        if case .directory(let url) = source {
            if let expecting, expecting != .openCollection, OpenCollectionFolderReader.isCollectionFolder(url) {
                throw ImportError.formatMismatch(found: .openCollection, expected: expecting)
            }
            return .collection(try await Task.detached(priority: .userInitiated) {
                let (root, warnings) = try OpenCollectionFolderReader.read(url)
                return try OpenCollectionImporter.importCollection(root: root, parseWarnings: warnings)
            }.value)
        }
        let (text, baseURL) = try await load(source)
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            try ImportFormatDetector.importDocument(text, sourceURL: baseURL, expecting: expecting)
        }.value
    }

    static func load(_ source: ImportSource) async throws -> (text: String, baseURL: URL?) {
        switch source {
        case .text(let text):
            return (text, nil)
        case .file(let url):
            return (try await Task.detached { try readFile(url) }.value, url)
        case .remote(let url):
            return (try await fetch(url), url)
        case .directory(let url):
            throw ImportError.invalid("\(url.lastPathComponent) is a folder. Choose a file.")
        }
    }

    static func readFile(_ url: URL) throws -> String {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else {
            throw ImportError.invalid("The file is larger than 20 MB.")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ImportError.invalid("Couldn't read \(url.lastPathComponent): \(error.localizedDescription)")
        }
        guard data.count <= maxBytes else {
            throw ImportError.invalid("The file is larger than 20 MB.")
        }
        return try decode(data)
    }

    private static func fetch(_ url: URL) async throws -> String {
        try await fetchSpec(url).text ?? ""
    }

    /// What `fetchSpec` got: the text, or nil when the server said it hadn't changed (304), with
    /// the validators to send next time.
    nonisolated struct FetchedText: Hashable, Sendable {
        var text: String?
        var etag: String?
        var lastModified: String?
    }

    /// Downloads a document over http or https through Settings → Network's proxy. With `etag` or
    /// `lastModified` it's a conditional GET, and a 304 comes back without text.
    static func fetchSpec(_ url: URL, etag: String? = nil, lastModified: String? = nil) async throws -> FetchedText {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            throw ImportError.invalid("Enter an http or https URL.")
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/json, application/yaml, text/yaml, */*;q=0.8", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        // Validators are what decide; a cache would answer for the server.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Through Settings → Network's proxy, as requests go.
        let proxy = ProxyPreferences.route(usesProxy: true, password: { KeychainProxyPasswordStore().load() })
        if case .misconfigured(let message) = proxy {
            throw ImportError.invalid(message)
        }
        let session = URLSession(configuration: TransportOptions(proxy: proxy).sessionConfiguration())
        defer { session.finishTasksAndInvalidate() }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ImportError.invalid("Couldn't download the file: \(error.localizedDescription)")
        }

        var result = FetchedText()
        if let http = response as? HTTPURLResponse {
            result.etag = http.value(forHTTPHeaderField: "ETag")
            result.lastModified = http.value(forHTTPHeaderField: "Last-Modified")
            if http.statusCode == 304, etag != nil || lastModified != nil {
                return result
            }
            guard (200..<300).contains(http.statusCode) else {
                throw ImportError.invalid("The server responded with HTTP \(http.statusCode).")
            }
            if http.mimeType?.lowercased() == "text/html" {
                throw ImportError.invalid("The URL returned a web page, not a spec or collection. Use the address of the JSON or YAML file.")
            }
        }
        if response.expectedContentLength > Int64(maxBytes) {
            throw ImportError.invalid("The file is larger than 20 MB.")
        }

        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    throw ImportError.invalid("The file is larger than 20 MB.")
                }
            }
        } catch let error as ImportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ImportError.invalid("Couldn't download the file: \(error.localizedDescription)")
        }
        result.text = try decode(data)
        return result
    }

    /// UTF-8 (with or without a BOM), or UTF-16 with a BOM.
    static func decode(_ data: Data) throws -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            if let text = String(data: data.dropFirst(3), encoding: .utf8) { return text }
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return String(text.trimmingPrefix("\u{FEFF}")) }
        } else if let text = String(data: data, encoding: .utf8) {
            return text
        }
        throw ImportError.invalid("The file isn't UTF-8 or UTF-16 text.")
    }
}
