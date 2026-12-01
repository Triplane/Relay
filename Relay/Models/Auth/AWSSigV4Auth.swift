import Foundation

/// AWS Signature Version 4: each request is signed with an access key for a region and service.
nonisolated struct AWSSigV4Auth: AuthPayload {
    enum Placement: String, CaseIterable, Hashable, Sendable {
        /// An `Authorization` header (the usual way).
        case header
        /// A presigned URL: the signature and its inputs go in the query string.
        case query
    }

    static let typeKey = "awsSigV4"

    var config: AuthConfig { .awsSigV4(self) }

    var accessKeyId = ""
    var secretAccessKey = ""
    /// For temporary credentials, sent as `X-Amz-Security-Token`.
    var sessionToken = ""
    var region = ""
    /// The service's signing name, such as `s3`, `execute-api` or `sts`.
    var service = ""
    var placement: Placement = .header
    /// For a presigned URL, how many seconds it stays valid.
    var expiresIn = "3600"

    init() {}

    func mapFields(_ transform: (AuthField, String) throws -> String) rethrows -> AWSSigV4Auth {
        var copy = self
        copy.accessKeyId = try transform(.text("accessKeyId"), accessKeyId)
        copy.secretAccessKey = try transform(.secret("secretAccessKey"), secretAccessKey)
        copy.sessionToken = try transform(.secret("sessionToken"), sessionToken)
        copy.region = try transform(.text("region"), region)
        copy.service = try transform(.text("service"), service)
        copy.expiresIn = try transform(.text("expiresIn"), expiresIn)
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AuthCodingKey.self)
        accessKeyId = try container.value("accessKeyId", default: "")
        secretAccessKey = try container.value("secretAccessKey", default: "")
        sessionToken = try container.value("sessionToken", default: "")
        region = try container.value("region", default: "")
        service = try container.value("service", default: "")
        placement = try container.option("in", default: .header)
        expiresIn = try container.value("expiresIn", default: "3600")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AuthCodingKey.self)
        try container.encode(accessKeyId, forKey: "accessKeyId")
        try container.encode(secretAccessKey, forKey: "secretAccessKey")
        try container.encode(sessionToken, forKey: "sessionToken")
        try container.encode(region, forKey: "region")
        try container.encode(service, forKey: "service")
        try container.encode(placement.rawValue, forKey: "in")
        try container.encode(expiresIn, forKey: "expiresIn")
    }
}
