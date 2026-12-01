import Foundation
import Testing
@testable import Relay

/// The English for a few warnings, so the wording stays covered once tests elsewhere match cases.
struct ConversionWarningTests {
    @Test func countsPickSingularOrPlural() {
        #expect(ConversionWarning.unsupportedAuth(name: "WSSE", count: 1).message
            == "1 request uses WSSE auth, which Relay doesn't support. It was imported without auth.")
        #expect(ConversionWarning.unsupportedAuth(name: "ASAP", count: 2).message
            == "2 requests use ASAP auth, which Relay doesn't support. They were imported without auth.")
        #expect(ConversionWarning.emptySecretValues(count: 1).message == "1 secret value is empty. Fill it in after importing.")
        #expect(ConversionWarning.emptySecretValues(count: 3).message == "3 secret values are empty. Fill them in after importing.")
        #expect(ConversionWarning.unavailableSecretValues(count: 1).message == "1 secret value isn't on this Mac and was left empty.")
        #expect(ConversionWarning.unavailableSecretValues(count: 2).message == "2 secret values aren't on this Mac and were left empty.")
        #expect(ConversionWarning.droppedBodies(count: 1).message
            == "1 GET, HEAD or TRACE request has a body, which Relay can't send. The body was left out.")
    }

    @Test func listsJoinNamesAndCapTheirLength() {
        #expect(ConversionWarning.skippedMethods(["BAD METHOD"]).message
            == "Requests using BAD METHOD were skipped because Relay can't send that method.")
        #expect(ConversionWarning.skippedMethods(["BAD METHOD", "CONNECT"]).message
            == "Requests using BAD METHOD and CONNECT were skipped because Relay can't send those methods.")
        #expect(ConversionWarning.undefinedVariables(["a", "b", "c", "d", "e", "f", "g"], context: .export).message
            == "Requests use variables the export doesn't define (a, b, c, d, e and 2 more).")
        #expect(ConversionWarning.unreadableFiles(["broken.yml", "users/also-broken.yml"]).message
            == "2 files couldn't be read and were skipped: broken.yml and users/also-broken.yml.")
        #expect(ConversionWarning.renamedVariables([
            ImportPlan.VariableRename(from: "my host", to: "my_host"),
            ImportPlan.VariableRename(from: "my token", to: "my_token"),
        ]).message == "Variable names Relay can't use were renamed: my host → my_host, my token → my_token.")
    }

    @Test func formatSpecificPartsNameTheApp() {
        #expect(ConversionWarning.foreignScriptAPIs(.postman).message == "Some scripts use Relay or Bruno APIs that Postman doesn't have.")
        #expect(ConversionWarning.foreignScriptAPIs(.bruno).message == "Some scripts use Relay or Postman APIs that Bruno doesn't have.")
        #expect(ConversionWarning.droppedSettings(["timeouts", "proxy settings"], .postman).message
            == "Request timeouts and proxy settings were left out. Postman doesn't have them.")
        #expect(ConversionWarning.droppedSettings(["certificate verification", "proxy settings"], .bruno).message
            == "These settings were left out: certificate verification, proxy settings.")
        #expect(ConversionWarning.undefinedVariables(["token"], context: .postmanCollection).message
            == "Requests use variables the collection doesn't define (token). They may come from a Postman environment; import it, or add them to an environment in Relay.")
    }

    @Test func eachWarningIsKeptOnceInTheOrderRaised() {
        var warnings = ConversionWarnings()
        warnings.warn(.ignoredCurlOption("-s"))
        warnings.warn(.shellVariables)
        warnings.warn(.ignoredCurlOption("-s"))
        warnings.warn(.ignoredCurlOption("-S"))

        #expect(warnings.warnings.kinds == [.ignoredCurlOption("-s"), .shellVariables, .ignoredCurlOption("-S")])
        #expect(warnings.warnings[0].message == "-s controls cURL execution and is ignored by Relay.")
        #expect(warnings.warnings[0].description == warnings.warnings[0].message)
    }
}
