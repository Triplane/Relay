import Foundation

/// A non-fatal problem found while converting a document: importing a collection, an environment
/// or a cURL command, or exporting a collection. Each case is one meaning, with its variable parts
/// as associated values; `message` renders all of them, so the wording lives only here and tests
/// match cases rather than text.
nonisolated enum ConversionWarning: Hashable, Sendable {
    /// The app a document is written for, where a warning names it.
    enum App: String, Hashable, Sendable {
        case postman = "Postman"
        case bruno = "Bruno"
    }

    /// What doesn't define the variables requests use, which decides the advice given.
    enum UndefinedVariablesContext: Hashable, Sendable {
        /// An imported Postman collection, whose variables may come from a Postman environment.
        case postmanCollection
        /// Another imported collection.
        case collection
        /// An exported collection or folder.
        case export
    }

    // MARK: Parsing

    /// JSON that fell back to `JSONSerialization` lost its key order.
    case unorderedJSONKeys
    /// Files in an OpenCollection folder that couldn't be read or parsed, by path.
    case unreadableFiles([String])

    // MARK: Variables

    /// Collection or folder variables renamed, with their references.
    case renamedVariables([ImportPlan.VariableRename])
    /// Environment variables renamed; requests elsewhere still use the old names.
    case renamedEnvironmentVariables([ImportPlan.VariableRename])
    /// Names defined more than once at one level, the first value kept.
    case duplicateVariables([String])
    /// Secret variables that arrived without values.
    case emptySecretValues(count: Int)
    /// A Postman environment without variables.
    case emptyEnvironment
    case undefinedVariables([String], context: UndefinedVariablesContext)
    /// Bruno's `process.env.…` variables, which Relay doesn't read.
    case processEnvironmentVariables([String])

    // MARK: Collection imports (Postman and OpenCollection)

    /// Methods Relay can't send; their requests were skipped.
    case skippedMethods([String])
    /// Requests using an auth type Relay doesn't have, imported without auth.
    case unsupportedAuth(name: String, count: Int)
    case droppedOAuth2Tokens
    case apiKeyWithoutName
    /// GET, HEAD or TRACE requests whose body was left out.
    case droppedBodies(count: Int)
    case pathVariablesWithoutValues(count: Int)
    case droppedFileFields
    case droppedBinaryBodies
    /// Imported scripts, which wait for Allow.
    case scriptsNeedApproval(itemCount: Int)
    case droppedExamples(count: Int)
    /// Source setting keys Relay has no request setting for.
    case unmappedSettings([String])
    case droppedProxyAndCertificateSettings
    case droppedDescriptions
    case largeCollection(requestCount: Int)

    // MARK: OpenCollection imports

    case extendedEnvironments(count: Int)
    case droppedDotEnvFiles
    case droppedExternalSecrets
    case skippedGRPCRequests(count: Int)
    case droppedScriptFiles(count: Int)
    case droppedBrunoApps(count: Int)
    case skippedUnknownItems(count: Int)
    case droppedAWSProfiles
    case droppedOAuth2ExtraParameters
    case copiedInheritedHeaders
    case droppedBodyVariants
    case binaryMessagesAsText(count: Int)
    /// Assertions and request or post-response variables became script code.
    case convertedBrunoFeatures
    case droppedHookScripts
    case droppedWebSocketPostResponseScripts
    case unknownAssertionOperators([String])

    // MARK: OpenAPI imports

    case newerOpenAPIVersion(String)
    case noServer
    case circularReference(String)
    case externalReference(String)
    case nonPointerReference(String)
    case missingReference(String)
    /// An OAS 3.2 additional operation whose method Relay can't send.
    case skippedOperationMethod(String)
    case operationServers
    case serverVariablesWithoutDefaults(url: String)
    case relativeServerURL(String)
    case binaryUploadBodies
    case externalExamples
    case droppedOperationBodies(count: Int)
    case pathParametersWithoutExamples(count: Int)
    case droppedWebhooks
    case largeSpec(operationCount: Int)
    case unsupportedSecuritySchemes([String])
    case alternativeSecuritySchemes
    case conflictingAuthorizationSchemes
    /// OAuth 2 implicit or password flows, imported as a bearer token in `variable`.
    case implicitOrPasswordFlowAsBearer(variable: String)
    /// OpenID Connect, imported as OAuth 2 without endpoints; `discovery` is where to find them.
    case openIDConnectWithoutEndpoints(discovery: String)
    /// The spec's URL has a user name, password or secret-looking query parameter, so the
    /// collection isn't linked to it (`SpecURLPolicy`).
    case specURLHoldsCredentials

    // MARK: OpenAPI updates (`OpenAPISync`)

    /// The spec's server URL differs from the collection's `baseUrl`, which an update leaves alone.
    case changedServerURL(String)
    /// The spec's root security differs from what the collection was imported with; the
    /// collection's auth was left alone.
    case changedRootSecurity
    /// Operations whose normalized path appears more than once in the spec; their new requests got
    /// random ids.
    case duplicateOperations([String])

    // MARK: cURL imports

    case shellVariables
    /// An option that only changes how cURL runs.
    case ignoredCurlOption(String)
    case droppedProxyOption(String)
    case droppedCertificateOption(String)
    case unsupportedPost303
    case importedTimeout(option: String)
    case passwordPrompt
    case anyAuthAsBasic
    case droppedNegotiateAuth
    case droppedWebSocketMethod(String)
    case droppedWebSocketBody

    // MARK: Exports

    /// WebSocket requests, which a Postman collection can't hold.
    case droppedWebSocketRequests(count: Int)
    /// Requests of kinds the export format can't hold.
    case droppedUnsupportedRequests(count: Int)
    /// Auth the export format has no form for, by type, and how many items used it.
    case droppedAuth(name: String, itemCount: Int)
    /// Postman keeps only the selected body.
    case droppedInactiveBodies
    /// Inactive bodies OpenCollection can't keep as alternatives.
    case droppedAlternativeBodies
    case exportedFileFieldsWithoutFiles(App)
    case droppedGraphQLOperationNames
    case droppedDocumentationFields(includingTags: Bool)
    case droppedMaximumMessageSizes
    case droppedDisabledScripts(count: Int)
    /// Scripts using APIs the target app doesn't have.
    case foreignScriptAPIs(App)
    /// Settings the target app doesn't have.
    case droppedSettings([String], App)
    /// A folder export gained the scripts of its collection and enclosing folders.
    case mergedInheritedScripts
    /// Folder variables an exported environment also defines, which win over them.
    case environmentsOverrideVariables([String])
    case emptiedSecretValues(count: Int)
    case unavailableSecretValues(count: Int)
    case droppedNewerAuth
    case droppedAWSExpiry
    case droppedJWTTimeClaims
    case droppedOAuth2TokenParameterNames
    case oauth2IDTokenSentAsAccessToken
    case droppedOAuth2AutoFetch
    /// Requests' `origin` and the collection's `source`, which only Relay reads.
    case droppedSpecLinks

    /// The warning in English, as the import and export sheets and MCP show it.
    var message: String {
        switch self {
        // Parsing
        case .unorderedJSONKeys:
            "The JSON was read without its original key order, so requests may appear in a different order than in the file."
        case .unreadableFiles(let paths):
            "\(Self.counted(paths.count, "file couldn't be read and was", "files couldn't be read and were")) skipped: \(ListText.listed(paths))."

        // Variables
        case .renamedVariables(let renames):
            "Variable names Relay can't use were renamed: \(Self.renameList(renames))."
        case .renamedEnvironmentVariables(let renames):
            "Variable names Relay can't use were renamed: \(Self.renameList(renames)). Requests that use the old names need updating."
        case .duplicateVariables(let names):
            "Variables defined more than once kept their first value: \(names.joined(separator: ", "))."
        case .emptySecretValues(let count):
            "\(Self.counted(count, "secret value is", "secret values are")) empty. Fill \(Self.choose(count, "it", "them")) in after importing."
        case .emptyEnvironment:
            "The environment has no variables."
        case .undefinedVariables(let names, .postmanCollection):
            "Requests use variables the collection doesn't define (\(ListText.listed(names))). They may come from a Postman environment; import it, or add them to an environment in Relay."
        case .undefinedVariables(let names, .collection):
            "Requests use variables the collection doesn't define (\(ListText.listed(names))). Add them to an environment in Relay."
        case .undefinedVariables(let names, .export):
            "Requests use variables the export doesn't define (\(ListText.listed(names)))."
        case .processEnvironmentVariables(let names):
            "Requests use process.env variables (\(ListText.listed(names))), which Relay doesn't read. Add them to an environment instead."

        // Collection imports
        case .skippedMethods(let methods):
            "Requests using \(ListText.listed(methods)) were skipped because Relay can't send \(Self.choose(methods.count, "that method", "those methods"))."
        case .unsupportedAuth(let name, let count):
            "\(Self.counted(count, "request uses", "requests use")) \(name) auth, which Relay doesn't support. \(Self.choose(count, "It was", "They were")) imported without auth."
        case .droppedOAuth2Tokens:
            "OAuth 2.0 access tokens saved in the collection weren't imported. Get new tokens in the Auth tab."
        case .apiKeyWithoutName:
            "API key auth without a key name was left out."
        case .droppedBodies(let count):
            "\(count) GET, HEAD or TRACE \(Self.choose(count, "request has", "requests have")) a body, which Relay can't send. The body was left out."
        case .pathVariablesWithoutValues(let count):
            "\(Self.counted(count, "request has", "requests have")) path variables without values. Replace the {{…}} placeholders in the URL before sending."
        case .droppedFileFields:
            "File fields in multipart bodies weren't imported. Add the files in Relay."
        case .droppedBinaryBodies:
            "Binary file bodies weren't imported. Choose the file again in Relay."
        case .scriptsNeedApproval(let itemCount):
            "Scripts were imported for \(Self.counted(itemCount, "item", "items")) but won't run until you allow them. Review them in the Scripts tab, then click Allow."
        case .droppedExamples(let count):
            "\(Self.counted(count, "saved example response wasn't", "saved example responses weren't")) imported."
        case .unmappedSettings(let keys):
            "Request settings Relay doesn't have weren't imported: \(keys.joined(separator: ", "))."
        case .droppedProxyAndCertificateSettings:
            "Proxy and certificate settings weren't imported."
        case .droppedDescriptions:
            "Collection and folder descriptions weren't imported."
        case .largeCollection(let requestCount):
            "This collection has \(requestCount) requests. Large collections can make saving slower."

        // OpenCollection imports
        case .extendedEnvironments(let count):
            "\(Self.counted(count, "environment extends", "environments extend")) another, which Relay doesn't support. Only their own variables were imported."
        case .droppedDotEnvFiles:
            "Environment .env files weren't read. Add their values to the environment."
        case .droppedExternalSecrets:
            "External secret providers weren't imported. Add the secret values to the environment."
        case .skippedGRPCRequests(let count):
            "\(count) gRPC \(Self.choose(count, "request was", "requests were")) skipped. Relay doesn't support gRPC."
        case .droppedScriptFiles(let count):
            "\(count) shared script \(Self.choose(count, "file wasn't", "files weren't")) imported."
        case .droppedBrunoApps(let count):
            "\(count) Bruno \(Self.choose(count, "app wasn't", "apps weren't")) imported."
        case .skippedUnknownItems(let count):
            "\(Self.counted(count, "item of a type Relay doesn't know was", "items of types Relay doesn't know were")) skipped."
        case .droppedAWSProfiles:
            "AWS credential profiles weren't imported. Enter the access keys in the Auth tab."
        case .droppedOAuth2ExtraParameters:
            "OAuth 2.0 parameters sent in headers or with refresh requests weren't imported."
        case .copiedInheritedHeaders:
            "Collection and folder headers were copied into each request."
        case .droppedBodyVariants:
            "Requests with several bodies of the same type kept only the selected one."
        case .binaryMessagesAsText(let count):
            "\(count) binary WebSocket \(Self.choose(count, "message isn't", "messages aren't")) base64, so \(Self.choose(count, "it was", "they were")) imported as text."
        case .convertedBrunoFeatures:
            "Bruno assertions, request variables and post-response variables were converted into scripts."
        case .droppedHookScripts:
            "Hook scripts weren't imported."
        case .droppedWebSocketPostResponseScripts:
            "Post-response scripts on WebSocket requests weren't imported."
        case .unknownAssertionOperators(let operators):
            "Assertions using operators Relay doesn't know were left out: \(operators.joined(separator: ", "))."

        // OpenAPI imports
        case .newerOpenAPIVersion(let version):
            "OpenAPI \(version) is newer than Relay supports; it was imported as OpenAPI 3.1."
        case .noServer:
            "The spec doesn't list a server. Set the baseUrl variable before sending requests."
        case .circularReference(let reference):
            "A circular reference (\(reference)) was skipped."
        case .externalReference(let reference):
            "External reference \(reference) isn't supported and was left empty."
        case .nonPointerReference(let reference):
            "Reference \(reference) isn't a JSON pointer and was left empty."
        case .missingReference(let reference):
            "Reference \(reference) couldn't be found and was left empty."
        case .skippedOperationMethod(let method):
            "“\(method)” operations were skipped because Relay can't send that method."
        case .operationServers:
            "Some operations use their own server, so their URLs use that server instead of {{baseUrl}}."
        case .serverVariablesWithoutDefaults(let url):
            "The server URL \(url) has variables without default values. Check the baseUrl variable."
        case .relativeServerURL(let url):
            "The server URL \(url.isEmpty ? "/" : url) is relative. Set the baseUrl variable to the API's full address."
        case .binaryUploadBodies:
            "Some request bodies are binary uploads, which were imported as empty raw bodies."
        case .externalExamples:
            "External examples aren't downloaded; their bodies were generated from the schema instead."
        case .droppedOperationBodies(let count):
            "\(count) GET, HEAD or TRACE \(Self.choose(count, "operation defines", "operations define")) a request body, which Relay can't send. The body was left out."
        case .pathParametersWithoutExamples(let count):
            "\(Self.counted(count, "request has", "requests have")) path parameters without example values. Replace the {{…}} placeholders in the URL before sending."
        case .droppedWebhooks:
            "Webhooks describe requests the API sends to you, so they weren't imported."
        case .largeSpec(let operationCount):
            "This spec has \(operationCount) operations. Large collections can make saving slower."
        case .unsupportedSecuritySchemes(let names):
            "Security scheme \(names.joined(separator: ", ")) isn't supported by Relay, so it wasn't applied."
        case .alternativeSecuritySchemes:
            "Some operations accept alternative security schemes; Relay used the first supported one."
        case .conflictingAuthorizationSchemes:
            "Some operations combine security schemes that both use the Authorization header; only the first was applied."
        case .implicitOrPasswordFlowAsBearer(let variable):
            "OAuth 2 implicit and password flows were imported as bearer tokens. Put an access token in the {{\(variable)}} variable."
        case .openIDConnectWithoutEndpoints(let discovery):
            "OpenID Connect was imported as OAuth 2.0 without endpoints. Fill in the authorization and token URLs from \(discovery)."
        case .specURLHoldsCredentials:
            "The spec's URL holds credentials, so the collection won't update from it."

        // OpenAPI updates
        case .changedServerURL(let url):
            "The spec's server is now \(url). The collection's baseUrl wasn't changed."
        case .changedRootSecurity:
            "The spec's security scheme changed. The collection's auth wasn't changed."
        case .duplicateOperations(let operations):
            "\(ListText.listed(operations)) \(operations.count == 1 ? "appears" : "appear") more than once in the spec."

        // cURL imports
        case .shellVariables:
            "Shell variables are preserved literally; Relay does not expand them."
        case .ignoredCurlOption(let option):
            "\(option) controls cURL execution and is ignored by Relay."
        case .droppedProxyOption(let option):
            "\(option) was left out. Relay's proxy is set in Settings → Network."
        case .droppedCertificateOption(let option):
            "\(option) was left out. Add client certificates in the Workspace Manager's Certificates tab."
        case .unsupportedPost303:
            "--post303 isn't supported: a 303 always becomes a GET."
        case .importedTimeout(let option):
            "\(option) was imported as the request timeout."
        case .passwordPrompt:
            "cURL would prompt for a password; Relay imported an empty password."
        case .anyAuthAsBasic:
            "--anyauth lets cURL pick the scheme from the server's challenge; Relay imported Basic auth. Choose another type in the Auth tab if the server needs it."
        case .droppedNegotiateAuth:
            "Negotiate (Kerberos) auth isn't supported and was left out."
        case .droppedWebSocketMethod(let method):
            "A WebSocket opens with a GET handshake, so the \(method) method was dropped."
        case .droppedWebSocketBody:
            "A WebSocket request has no body, so the command's data was dropped. Add it as a message instead."

        // Exports
        case .droppedWebSocketRequests(let count):
            "\(Self.counted(count, "WebSocket request was", "WebSocket requests were")) left out. Postman collections can't hold them."
        case .droppedUnsupportedRequests(let count):
            "\(Self.counted(count, "request of a type this format can't hold was", "requests of types this format can't hold were")) left out."
        case .droppedAuth(let name, let itemCount):
            "\(name) auth was left out of \(Self.counted(itemCount, "item", "items")). OpenCollection has no form for it."
        case .droppedInactiveBodies:
            "Only each request's selected body was exported."
        case .droppedAlternativeBodies:
            "Bodies that can't be kept as alternatives were left out."
        case .exportedFileFieldsWithoutFiles(let app):
            "Multipart file fields were exported without their files. Choose the files again in \(app.rawValue)."
        case .droppedGraphQLOperationNames:
            "GraphQL operation names were left out."
        case .droppedDocumentationFields(let includingTags):
            includingTags
                ? "Operation IDs, tags, deprecation and external docs were left out."
                : "Operation IDs, deprecation and external docs were left out."
        case .droppedMaximumMessageSizes:
            "WebSocket maximum message sizes were left out."
        case .droppedDisabledScripts(let count):
            "\(Self.counted(count, "script that's switched off was", "scripts that are switched off were")) left out."
        case .foreignScriptAPIs(let app):
            "Some scripts use Relay or \(app == .postman ? App.bruno.rawValue : App.postman.rawValue) APIs that \(app.rawValue) doesn't have."
        case .droppedSettings(let names, .postman):
            "Request \(names.joined(separator: " and ")) were left out. Postman doesn't have them."
        case .droppedSettings(let names, .bruno):
            "These settings were left out: \(names.joined(separator: ", "))."
        case .mergedInheritedScripts:
            "Scripts from the collection and enclosing folders were added to the exported folder's scripts."
        case .environmentsOverrideVariables(let names):
            "Environments also define \(ListText.listed(names)), and their values will take precedence over the folder's."
        case .emptiedSecretValues(let count):
            "\(Self.counted(count, "secret value was", "secret values were")) left empty."
        case .unavailableSecretValues(let count):
            "\(Self.counted(count, "secret value isn't", "secret values aren't")) on this Mac and \(Self.choose(count, "was", "were")) left empty."
        case .droppedNewerAuth:
            "Auth from a newer version of Relay was left out."
        case .droppedAWSExpiry:
            "AWS Signature expiry times were left out. Postman doesn't have them."
        case .droppedJWTTimeClaims:
            "JWT issued-at and expiry claims were left out. Add them to the payload in Postman."
        case .droppedOAuth2TokenParameterNames:
            "OAuth 2.0 token parameter names were left out. Postman sends the token as access_token."
        case .oauth2IDTokenSentAsAccessToken:
            "OAuth 2.0 auth set to send the ID token will send the access token in Postman."
        case .droppedOAuth2AutoFetch:
            "OAuth 2.0 automatic fetch and refresh settings were left out."
        case .droppedSpecLinks:
            "Links to the OpenAPI spec the requests came from were left out."
        }
    }

    // MARK: Helpers

    /// `singular` for one, else `plural`.
    private static func choose(_ count: Int, _ singular: String, _ plural: String) -> String {
        count == 1 ? singular : plural
    }

    /// The count before the noun phrase that fits it: "1 request uses", "3 requests use".
    private static func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count) \(choose(count, singular, plural))"
    }

    /// "a-b → a_b, c d → c_d".
    private static func renameList(_ renames: [ImportPlan.VariableRename]) -> String {
        renames.map { "\($0.from) → \($0.to)" }.joined(separator: ", ")
    }
}

/// Warnings in the order they were first raised, each at most once.
nonisolated struct ConversionWarnings: Sendable {
    private(set) var warnings: [ImportWarning] = []
    private var seen: Set<ConversionWarning> = []

    mutating func warn(_ warning: ConversionWarning) {
        guard seen.insert(warning).inserted else { return }
        warnings.append(ImportWarning(warning))
    }
}
