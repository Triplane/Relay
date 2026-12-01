import Foundation

/// What a collection import left out or changed, counted as the importer meets it and reported once
/// at the end as one summary warning per kind of loss.
nonisolated struct ImportTally: Sendable {
    /// A kind of loss. The order of the cases is the order of the summary warnings.
    enum Loss: Hashable, Sendable, CaseIterable {
        // Variables and environments
        case renamedVariables
        case duplicateVariables
        case extendedEnvironments
        case droppedDotEnvFiles
        case droppedExternalSecrets
        case emptySecretValues
        // Items
        case skippedMethods
        case skippedGRPCRequests
        case droppedScriptFiles
        case droppedBrunoApps
        case skippedUnknownItems
        // Auth
        case unsupportedAuth
        case droppedOAuth2Tokens
        case apiKeyWithoutName
        case droppedAWSProfiles
        case droppedOAuth2ExtraParameters
        // Requests
        case copiedInheritedHeaders
        case droppedBodies
        case pathVariablesWithoutValues
        case droppedFileFields
        case droppedBinaryBodies
        case droppedBodyVariants
        case binaryMessagesAsText
        // Scripts
        case convertedBrunoFeatures
        case scriptsNeedApproval
        case droppedHookScripts
        case droppedWebSocketPostResponseScripts
        case unknownAssertionOperators
        // Everything else
        case droppedExamples
        case unmappedSettings
        case droppedProxyAndCertificateSettings
        case droppedDescriptions

        /// The loss a warning raised elsewhere (by an auth decoder, say) stands for, if it's one
        /// counted here without a name.
        init?(_ warning: ConversionWarning) {
            switch warning {
            case .droppedOAuth2Tokens: self = .droppedOAuth2Tokens
            case .apiKeyWithoutName: self = .apiKeyWithoutName
            case .droppedAWSProfiles: self = .droppedAWSProfiles
            case .droppedOAuth2ExtraParameters: self = .droppedOAuth2ExtraParameters
            case .copiedInheritedHeaders: self = .copiedInheritedHeaders
            case .droppedFileFields: self = .droppedFileFields
            case .droppedBinaryBodies: self = .droppedBinaryBodies
            case .droppedBodyVariants: self = .droppedBodyVariants
            case .convertedBrunoFeatures: self = .convertedBrunoFeatures
            case .droppedHookScripts: self = .droppedHookScripts
            case .droppedWebSocketPostResponseScripts: self = .droppedWebSocketPostResponseScripts
            case .droppedProxyAndCertificateSettings: self = .droppedProxyAndCertificateSettings
            case .droppedDescriptions: self = .droppedDescriptions
            case .droppedDotEnvFiles: self = .droppedDotEnvFiles
            case .droppedExternalSecrets: self = .droppedExternalSecrets
            default: return nil
            }
        }
    }

    private var counts: [Loss: Int] = [:]
    /// The names a loss is reported with (methods, setting keys, operators, variables), each once,
    /// in the order first met.
    private var names: [Loss: [String]] = [:]
    private var renames: [ImportPlan.VariableRename] = []
    private var unsupportedAuth: [(name: String, count: Int)] = []
    /// Warnings recorded that no loss stands for, reported after the losses.
    private var others = ConversionWarnings()

    /// How many times `loss` was met.
    subscript(_ loss: Loss) -> Int {
        counts[loss, default: 0]
    }

    /// Requests that weren't imported: those using a method Relay can't send, and gRPC requests.
    var skippedRequestCount: Int {
        self[.skippedMethods] + self[.skippedGRPCRequests]
    }

    mutating func count(_ loss: Loss, by amount: Int = 1) {
        guard amount > 0 else { return }
        counts[loss, default: 0] += amount
    }

    /// Counts `loss` and keeps `name` for its warning, once.
    mutating func note(_ name: String, as loss: Loss) {
        count(loss)
        if !names[loss, default: []].contains(name) { names[loss, default: []].append(name) }
    }

    /// Notes a variable renamed so Relay can use it, once.
    mutating func note(_ rename: ImportPlan.VariableRename) {
        count(.renamedVariables)
        if !renames.contains(rename) { renames.append(rename) }
    }

    /// Counts a request imported without auth because Relay doesn't support `name`.
    mutating func noteUnsupportedAuth(_ name: String) {
        count(.unsupportedAuth)
        if let index = unsupportedAuth.firstIndex(where: { $0.name == name }) {
            unsupportedAuth[index].count += 1
        } else {
            unsupportedAuth.append((name, 1))
        }
    }

    /// Records a warning raised elsewhere: as its loss when it has one, else as it is.
    mutating func record(_ warning: ConversionWarning) {
        if let loss = Loss(warning) {
            count(loss)
        } else {
            others.warn(warning)
        }
    }

    mutating func record(_ warnings: [ConversionWarning]) {
        for warning in warnings { record(warning) }
    }

    /// One warning per loss met, in `Loss` order, then the other warnings recorded.
    func summaryWarnings() -> [ConversionWarning] {
        Loss.allCases.flatMap { loss -> [ConversionWarning] in
            let count = self[loss]
            guard count > 0 else { return [] }
            let names = names[loss, default: []]
            switch loss {
            case .renamedVariables: return [.renamedVariables(renames)]
            case .duplicateVariables: return [.duplicateVariables(names)]
            case .extendedEnvironments: return [.extendedEnvironments(count: count)]
            case .droppedDotEnvFiles: return [.droppedDotEnvFiles]
            case .droppedExternalSecrets: return [.droppedExternalSecrets]
            case .emptySecretValues: return [.emptySecretValues(count: count)]
            case .skippedMethods: return [.skippedMethods(names)]
            case .skippedGRPCRequests: return [.skippedGRPCRequests(count: count)]
            case .droppedScriptFiles: return [.droppedScriptFiles(count: count)]
            case .droppedBrunoApps: return [.droppedBrunoApps(count: count)]
            case .skippedUnknownItems: return [.skippedUnknownItems(count: count)]
            case .unsupportedAuth: return unsupportedAuth.map { .unsupportedAuth(name: $0.name, count: $0.count) }
            case .droppedOAuth2Tokens: return [.droppedOAuth2Tokens]
            case .apiKeyWithoutName: return [.apiKeyWithoutName]
            case .droppedAWSProfiles: return [.droppedAWSProfiles]
            case .droppedOAuth2ExtraParameters: return [.droppedOAuth2ExtraParameters]
            case .copiedInheritedHeaders: return [.copiedInheritedHeaders]
            case .droppedBodies: return [.droppedBodies(count: count)]
            case .pathVariablesWithoutValues: return [.pathVariablesWithoutValues(count: count)]
            case .droppedFileFields: return [.droppedFileFields]
            case .droppedBinaryBodies: return [.droppedBinaryBodies]
            case .droppedBodyVariants: return [.droppedBodyVariants]
            case .binaryMessagesAsText: return [.binaryMessagesAsText(count: count)]
            case .convertedBrunoFeatures: return [.convertedBrunoFeatures]
            case .scriptsNeedApproval: return [.scriptsNeedApproval(itemCount: count)]
            case .droppedHookScripts: return [.droppedHookScripts]
            case .droppedWebSocketPostResponseScripts: return [.droppedWebSocketPostResponseScripts]
            case .unknownAssertionOperators: return [.unknownAssertionOperators(names)]
            case .droppedExamples: return [.droppedExamples(count: count)]
            case .unmappedSettings: return [.unmappedSettings(names)]
            case .droppedProxyAndCertificateSettings: return [.droppedProxyAndCertificateSettings]
            case .droppedDescriptions: return [.droppedDescriptions]
            }
        } + others.warnings.map(\.kind)
    }
}
