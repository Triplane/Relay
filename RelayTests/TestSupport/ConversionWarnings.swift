import Foundation
@testable import Relay

extension Array where Element == ImportWarning {
    /// The warnings' cases, for asserting on what was warned about rather than its wording.
    var kinds: [ConversionWarning] { map(\.kind) }
}

extension Array where Element == ConversionWarning {
    /// Every name the `.undefinedVariables` warnings list.
    var undefinedVariableNames: [String] {
        flatMap { warning -> [String] in
            if case .undefinedVariables(let names, _) = warning { names } else { [] }
        }
    }
}
