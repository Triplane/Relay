import Foundation

/// Where a test, log line or error came from.
nonisolated struct ScriptOrigin: Codable, Hashable, Sendable {
    var phase: ScriptPhase
    var owner: ScriptOwner
    var ownerName: String

    /// "pre-request · Folder “Users”".
    var label: String {
        let name = ownerName.isEmpty ? owner.kindLabel : "\(owner.kindLabel) “\(ownerName)”"
        return "\(phase.label) · \(name)"
    }
}

/// A `test()` block or a top-level `assert` call.
nonisolated struct ScriptTestResult: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Hashable, Sendable {
        case test
        case assertion

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .test
        }
    }

    enum Status: String, Codable, Hashable, Sendable {
        case passed
        case failed
        case skipped

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Status(rawValue: raw) ?? .failed
        }
    }

    var id: UUID
    var kind: Kind
    var name: String
    var status: Status
    var message: String?
    var duration: TimeInterval?
    var origin: ScriptOrigin
    var line: Int?

    init(
        id: UUID = UUID(),
        kind: Kind,
        name: String,
        status: Status,
        message: String? = nil,
        duration: TimeInterval? = nil,
        origin: ScriptOrigin,
        line: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.status = status
        self.message = message
        self.duration = duration
        self.origin = origin
        self.line = line
    }
}

/// A `console` call.
nonisolated struct ScriptLogEntry: Codable, Hashable, Sendable, Identifiable {
    enum Level: String, Codable, Hashable, Sendable {
        case log
        case info
        case warn
        case error
        case debug

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Level(rawValue: raw) ?? .log
        }
    }

    var id: UUID
    var level: Level
    var message: String
    var origin: ScriptOrigin
    var line: Int?

    init(id: UUID = UUID(), level: Level, message: String, origin: ScriptOrigin, line: Int? = nil) {
        self.id = id
        self.level = level
        self.message = message
        self.origin = origin
        self.line = line
    }
}

/// An exception, timeout or paused script that stopped a level.
nonisolated struct ScriptErrorEntry: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Hashable, Sendable {
        case exception
        case timeout
        case poisoned
        case unavailable

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .exception
        }
    }

    var id: UUID
    var kind: Kind
    var name: String
    var message: String
    var origin: ScriptOrigin
    var line: Int?
    var column: Int?

    init(
        id: UUID = UUID(),
        kind: Kind = .exception,
        name: String = "Error",
        message: String,
        origin: ScriptOrigin,
        line: Int? = nil,
        column: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.message = message
        self.origin = origin
        self.line = line
        self.column = column
    }

    /// "TypeError: x is undefined (Folder “Users”, line 4)".
    var summary: String {
        var text = name.isEmpty || kind != .exception ? message : "\(name): \(message)"
        let ownerName = origin.ownerName.isEmpty ? origin.owner.kindLabel : "\(origin.owner.kindLabel) “\(origin.ownerName)”"
        if let line {
            text += " (\(ownerName), line \(line))"
        } else {
            text += " (\(ownerName))"
        }
        return text
    }
}

/// Everything a send's scripts produced: tests, assertions, console output and errors. It's stored
/// on the response, so history keeps it.
nonisolated struct ScriptReport: Codable, Hashable, Sendable {
    static let maximumLogEntries = 500
    static let maximumTests = 1000
    static let maximumMessageLength = 10_000

    var tests: [ScriptTestResult]
    var logs: [ScriptLogEntry]
    var errors: [ScriptErrorEntry]
    /// Things the user should know that aren't script output, such as truncated output.
    var notices: [String]
    /// What `pm.execution.setNextRequest` asked for, kept for a collection runner.
    var nextRequest: String?
    var skippedRequest: Bool

    init(
        tests: [ScriptTestResult] = [],
        logs: [ScriptLogEntry] = [],
        errors: [ScriptErrorEntry] = [],
        notices: [String] = [],
        nextRequest: String? = nil,
        skippedRequest: Bool = false
    ) {
        self.tests = tests
        self.logs = logs
        self.errors = errors
        self.notices = notices
        self.nextRequest = nextRequest
        self.skippedRequest = skippedRequest
    }

    var isEmpty: Bool {
        tests.isEmpty && logs.isEmpty && errors.isEmpty && notices.isEmpty && nextRequest == nil && !skippedRequest
    }

    var hasFailures: Bool {
        !errors.isEmpty || tests.contains { $0.status == .failed }
    }

    var passedCount: Int { tests.filter { $0.status == .passed }.count }

    /// Tests and assertions that ran (skipped ones are excluded).
    var countedTotal: Int { tests.filter { $0.status != .skipped }.count }

    /// Appends another report's rows, keeping the caps.
    mutating func merge(_ other: ScriptReport) {
        tests.append(contentsOf: other.tests)
        logs.append(contentsOf: other.logs)
        errors.append(contentsOf: other.errors)
        for notice in other.notices where !notices.contains(notice) {
            notices.append(notice)
        }
        if other.nextRequest != nil { nextRequest = other.nextRequest }
        skippedRequest = skippedRequest || other.skippedRequest
        enforceLimits()
    }

    mutating func enforceLimits() {
        if logs.count > Self.maximumLogEntries {
            logs.removeLast(logs.count - Self.maximumLogEntries)
            appendNotice("Console output was truncated to \(Self.maximumLogEntries) lines.")
        }
        if tests.count > Self.maximumTests {
            tests.removeLast(tests.count - Self.maximumTests)
            appendNotice("Results were truncated to \(Self.maximumTests) tests.")
        }
    }

    mutating func appendNotice(_ notice: String) {
        if !notices.contains(notice) { notices.append(notice) }
    }

    /// The same report with every free-text value transformed, for sealing history. Test names
    /// are authored like documentation and stay as they are.
    func mapTexts(_ transform: (String) -> String) -> ScriptReport {
        var copy = self
        copy.tests = tests.map { test in
            var test = test
            test.message = test.message.map(transform)
            return test
        }
        copy.logs = logs.map { log in
            var log = log
            log.message = transform(log.message)
            return log
        }
        copy.errors = errors.map { error in
            var error = error
            error.message = transform(error.message)
            return error
        }
        return copy
    }

    static func clamp(_ message: String) -> String {
        guard message.count > maximumMessageLength else { return message }
        return String(message.prefix(maximumMessageLength)) + "… (truncated)"
    }

    // Lists decode leniently so a report from another build never stops history from loading.

    private enum CodingKeys: String, CodingKey {
        case tests, logs, errors, notices, nextRequest, skippedRequest
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tests = (try? container.decodeIfPresent([ScriptTestResult].self, forKey: .tests)) ?? []
        logs = (try? container.decodeIfPresent([ScriptLogEntry].self, forKey: .logs)) ?? []
        errors = (try? container.decodeIfPresent([ScriptErrorEntry].self, forKey: .errors)) ?? []
        notices = (try? container.decodeIfPresent([String].self, forKey: .notices)) ?? []
        nextRequest = try? container.decodeIfPresent(String.self, forKey: .nextRequest)
        skippedRequest = (try? container.decodeIfPresent(Bool.self, forKey: .skippedRequest)) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !tests.isEmpty { try container.encode(tests, forKey: .tests) }
        if !logs.isEmpty { try container.encode(logs, forKey: .logs) }
        if !errors.isEmpty { try container.encode(errors, forKey: .errors) }
        if !notices.isEmpty { try container.encode(notices, forKey: .notices) }
        try container.encodeIfPresent(nextRequest, forKey: .nextRequest)
        if skippedRequest { try container.encode(true, forKey: .skippedRequest) }
    }
}
