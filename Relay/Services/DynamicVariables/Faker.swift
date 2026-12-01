import Foundation

/// Swift ports of the faker 5.5.3 generators Postman's dynamic variables use, drawing from
/// `FakerData`. One value per call; a `Faker` lives for one resolution. The ports keep faker's
/// algorithms (ranges, formats, quirks) so values look like Postman's, though the sequence of random
/// numbers differs.
///
/// `number(_:)` is faker's `datatype.number(max)`: an integer from 0 to `max`, both included.
nonisolated struct Faker {
    let data: FakerData
    let now: Date
    let timeZone: TimeZone
    private var random: DynamicVariableRandom

    init(environment: DynamicVariableEnvironment, data: FakerData = .shared) {
        self.data = data
        now = environment.now()
        timeZone = environment.timeZone ?? .current
        random = DynamicVariableRandom(seed: environment.seed)
    }

    // MARK: - Datatype

    mutating func number(_ max: Int) -> Int {
        number(min: 0, max: max)
    }

    mutating func number(min: Int, max: Int) -> Int {
        Int.random(in: min...Swift.max(min, max), using: &random)
    }

    mutating func boolean() -> Bool {
        number(1) == 1
    }

    /// faker's `random.arrayElement`; empty only if the data failed to load.
    mutating func element(_ array: [String]) -> String {
        array.isEmpty ? "" : array[number(array.count - 1)]
    }

    mutating func element<Element>(_ array: [Element]) -> Element? {
        array.isEmpty ? nil : array[number(array.count - 1)]
    }

    /// faker's `datatype.uuid`: a v4 template filled one hex digit at a time.
    mutating func uuid() -> String {
        var result = ""
        for character in "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx" {
            switch character {
            case "x": result += String(number(15), radix: 16)
            case "y": result += String(number(15) & 0x3 | 0x8, radix: 16)
            default: result.append(character)
            }
        }
        return result
    }

    /// A random (version 4) UUID in lowercase, like the `uuid` package's `v4()`.
    mutating func uuidV4() -> String {
        var bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &random) }
        bytes[6] = bytes[6] & 0x0F | 0x40
        bytes[8] = bytes[8] & 0x3F | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return uuid.uuidString.lowercased()
    }

    /// faker's `random.alphaNumeric(count)`: lowercase letters and digits.
    mutating func alphaNumeric(_ count: Int = 1) -> String {
        String((0..<count).map { _ in Self.alphaNumericCharacters[number(Self.alphaNumericCharacters.count - 1)] })
    }

    private static let alphaNumericCharacters = Array("0123456789abcdefghijklmnopqrstuvwxyz")
    private static let upperLetters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    // MARK: - Helpers

    /// faker's `helpers.replaceSymbolWithNumber`: each `#` becomes a digit and each `!` a digit
    /// from 2 to 9.
    mutating func replaceSymbolWithNumber(_ format: String) -> String {
        var result = ""
        for character in format {
            switch character {
            case "#": result += String(number(9))
            case "!": result += String(number(min: 2, max: 9))
            default: result.append(character)
            }
        }
        return result
    }

    /// faker's `helpers.replaceSymbols`: `#` becomes a digit, `?` an uppercase letter and `*`
    /// either.
    mutating func replaceSymbols(_ format: String) -> String {
        var result = ""
        for character in format {
            switch character {
            case "#": result += String(number(9))
            case "?": result.append(Self.upperLetters[number(Self.upperLetters.count - 1)])
            case "*":
                if boolean() {
                    result.append(Self.upperLetters[number(Self.upperLetters.count - 1)])
                } else {
                    result += String(number(9))
                }
            default: result.append(character)
            }
        }
        return result
    }

    /// faker's `helpers.slugify`: spaces become hyphens, then everything but word characters,
    /// dots, hyphens and a few CJK ranges is dropped.
    static func slugify(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: " ", with: "-").unicodeScalars where isSlugScalar(scalar) {
            result.append(scalar)
        }
        return String(result)
    }

    private static func isSlugScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2E, 0x2D: true
        case 0x4E00...0x9FA0, 0x3041...0x3094, 0x30A1...0x30F4, 0x30FC: true
        default: false
        }
    }

    /// JavaScript's `.replace(/\W/g, "_")`: every UTF-16 unit that isn't `[A-Za-z0-9_]` becomes an
    /// underscore.
    static func replacingNonWordCharacters(_ text: String) -> String {
        String(text.utf16.map { unit -> Character in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: Character(Unicode.Scalar(UInt8(unit)))
            default: "_"
            }
        })
    }

    /// faker's `helpers.mustache` over a template whose `{{key}}`s each take a fresh value.
    mutating func fill(_ template: String, _ value: (inout Faker, String) -> String?) -> String {
        var result = ""
        var rest = template[...]
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            let key = String(rest[open.upperBound..<close.lowerBound])
            result += rest[..<open.lowerBound]
            if let filled = value(&self, key) {
                result += filled
            } else {
                result += rest[open.lowerBound..<close.upperBound]
            }
            rest = rest[close.upperBound...]
        }
        return result + rest
    }

    /// `units` as a fixed-point decimal with `places` digits after the point, like JavaScript's
    /// `(units / 10 ** places).toFixed(places)`.
    static func fixedPoint(_ units: Int, places: Int) -> String {
        var divisor = 1
        for _ in 0..<places { divisor *= 10 }
        let magnitude = units.magnitude
        let whole = magnitude / UInt(divisor)
        let fraction = String(magnitude % UInt(divisor))
        let padded = String(repeating: "0", count: places - fraction.count) + fraction
        return (units < 0 ? "-" : "") + "\(whole).\(padded)"
    }
}
