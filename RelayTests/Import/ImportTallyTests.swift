import Foundation
import Testing
@testable import Relay

struct ImportTallyTests {
    @Test func summaryFollowsLossOrderWhateverTheRecordingOrder() {
        var tally = ImportTally()
        tally.count(.droppedDescriptions)
        tally.count(.droppedBodies, by: 2)
        tally.note("PROPFIND", as: .skippedMethods)
        tally.note(ImportPlan.VariableRename(from: "a b", to: "a_b"))

        #expect(tally.summaryWarnings() == [
            .renamedVariables([ImportPlan.VariableRename(from: "a b", to: "a_b")]),
            .skippedMethods(["PROPFIND"]),
            .droppedBodies(count: 2),
            .droppedDescriptions,
        ])
    }

    @Test func notesCountEveryTimeButNameOnce() {
        var tally = ImportTally()
        tally.note("PROPFIND", as: .skippedMethods)
        tally.note("PROPFIND", as: .skippedMethods)
        tally.note("LINK", as: .skippedMethods)
        tally.count(.skippedGRPCRequests)

        #expect(tally[.skippedMethods] == 3)
        #expect(tally.skippedRequestCount == 4)
        #expect(tally.summaryWarnings() == [.skippedMethods(["PROPFIND", "LINK"]), .skippedGRPCRequests(count: 1)])
    }

    @Test func unsupportedAuthIsCountedPerNameInTheOrderMet() {
        var tally = ImportTally()
        tally.noteUnsupportedAuth("ASAP")
        tally.noteUnsupportedAuth("Akamai EdgeGrid")
        tally.noteUnsupportedAuth("ASAP")

        #expect(tally.summaryWarnings() == [
            .unsupportedAuth(name: "ASAP", count: 2),
            .unsupportedAuth(name: "Akamai EdgeGrid", count: 1),
        ])
    }

    @Test func recordedWarningsBecomeTheirLossOrFollowTheLosses() {
        var tally = ImportTally()
        tally.record([.noServer, .droppedOAuth2Tokens, .droppedOAuth2Tokens])
        tally.count(.droppedExamples, by: 3)

        #expect(tally[.droppedOAuth2Tokens] == 2)
        #expect(tally.summaryWarnings() == [.droppedOAuth2Tokens, .droppedExamples(count: 3), .noServer])
    }

    @Test func nothingCountedMeansNoWarnings() {
        var tally = ImportTally()
        tally.count(.droppedBodyVariants, by: 0)
        tally.count(.droppedHookScripts, by: -1)

        #expect(tally.summaryWarnings().isEmpty)
        #expect(tally.skippedRequestCount == 0)
    }

    @Test func everyLossHasItsWarning() {
        var tally = ImportTally()
        for loss in ImportTally.Loss.allCases {
            switch loss {
            case .renamedVariables: tally.note(ImportPlan.VariableRename(from: "a b", to: "a_b"))
            case .duplicateVariables, .skippedMethods, .unknownAssertionOperators, .unmappedSettings: tally.note("x", as: loss)
            case .unsupportedAuth: tally.noteUnsupportedAuth("ASAP")
            default: tally.count(loss)
            }
        }
        #expect(tally.summaryWarnings().count == ImportTally.Loss.allCases.count)
    }
}
