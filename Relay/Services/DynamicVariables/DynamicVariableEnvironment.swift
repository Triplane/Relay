import Foundation

/// The clock, randomness and time zone dynamic variables are generated with, so tests can fix
/// them.
nonisolated struct DynamicVariableEnvironment: Sendable {
    var now: @Sendable () -> Date
    /// A seed for repeatable values; nil uses the system's random source.
    var seed: UInt64?
    /// The zone `$randomDatePast` and the other dates are written in; nil uses the current one.
    var timeZone: TimeZone?

    static let system = DynamicVariableEnvironment(now: { Date() }, seed: nil, timeZone: nil)

    /// A fixed time, seeded randomness and UTC dates. Every resolution starts the same sequence.
    static func fixed(_ date: Date, seed: UInt64 = 1, timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> DynamicVariableEnvironment {
        DynamicVariableEnvironment(now: { date }, seed: seed, timeZone: timeZone)
    }
}

/// The random source for one resolution: the system's, or SplitMix64 from a seed.
nonisolated struct DynamicVariableRandom: RandomNumberGenerator {
    private var state: UInt64?
    private var system = SystemRandomNumberGenerator()

    init(seed: UInt64?) {
        state = seed
    }

    mutating func next() -> UInt64 {
        guard var state else { return system.next() }
        state &+= 0x9E37_79B9_7F4A_7C15
        self.state = state
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
