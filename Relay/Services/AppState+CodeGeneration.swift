import Foundation

extension AppState {
    /// `request` as `generator`'s code, revealing what the Preview panel's options say to, so it
    /// matches what the panel shows. Throws a `CodeGeneratorError` when there's no code to give.
    func generatedCode(for request: HTTPRequestModel, with generator: CodeGenerator) async throws -> String {
        let preferences = preferences
        guard let export = exportRequest(
            for: request,
            resolvingVariables: preferences.resolvesVariablesInCode,
            revealingCredentials: preferences.revealsCredentialsInCode,
            defaultUserAgent: preferences.requestDefaults.userAgent
        ) else {
            throw CodeGeneratorError.invalidRequest
        }
        return try await codeGenerators.generate(generator, for: export).text
    }
}
