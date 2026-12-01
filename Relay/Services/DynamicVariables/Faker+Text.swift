import Foundation

// faker's lorem, random word, system, date and image modules.
nonisolated extension Faker {
    // MARK: - Lorem

    mutating func loremWord() -> String {
        element(data.lorem.words)
    }

    mutating func loremWords(_ count: Int = 3) -> String {
        (0..<count).map { _ in loremWord() }.joined(separator: " ")
    }

    /// Three to ten words, capitalised, with a full stop.
    mutating func loremSentence() -> String {
        let sentence = loremWords(number(min: 3, max: 10))
        return sentence.prefix(1).uppercased() + sentence.dropFirst() + "."
    }

    mutating func loremSlug() -> String {
        Self.slugify(loremWords())
    }

    mutating func loremSentences(_ count: Int? = nil, separator: String = " ") -> String {
        let count = count ?? number(min: 2, max: 6)
        return (0..<count).map { _ in loremSentence() }.joined(separator: separator)
    }

    /// Three to six sentences.
    mutating func loremParagraph() -> String {
        loremSentences(3 + number(3))
    }

    /// faker's separator, kept as is.
    mutating func loremParagraphs() -> String {
        (0..<3).map { _ in loremParagraph() }.joined(separator: "\n \r")
    }

    /// One of the other lorem generators, picked at random.
    mutating func loremText() -> String {
        switch number(6) {
        case 0: loremWord()
        case 1: loremWords()
        case 2: loremSentence()
        case 3: loremSentences()
        case 4: loremParagraph()
        case 5: loremParagraphs()
        default: loremLines()
        }
    }

    /// One to five sentences, one per line.
    mutating func loremLines() -> String {
        loremSentences(number(min: 1, max: 5), separator: "\n")
    }

    // MARK: - Random words

    /// faker's `random.word()`: one word of what one of 27 word generators returns.
    mutating func word() -> String {
        let text = switch number(26) {
        case 0: department()
        case 1: productName()
        case 2: productAdjective()
        case 3: productMaterial()
        case 4: product()
        case 5: color()
        case 6: catchPhraseAdjective()
        case 7: catchPhraseDescriptor()
        case 8: catchPhraseNoun()
        case 9: bsAdjective()
        case 10: bsBuzz()
        case 11: bsNoun()
        case 12: streetSuffix()
        case 13: county()
        case 14: country()
        case 15: state()
        case 16: bankAccountName()
        case 17: transactionType()
        case 18: currencyName()
        case 19: hackerNoun()
        case 20: hackerVerb()
        case 21: hackerAdjective()
        case 22: hackerIngverb()
        case 23: hackerAbbreviation()
        case 24: jobDescriptor()
        case 25: jobArea()
        default: jobType()
        }
        return element(text.components(separatedBy: " "))
    }

    /// faker's `random.words()`: one to three words.
    mutating func words(_ count: Int? = nil) -> String {
        let count = count ?? number(min: 1, max: 3)
        return (0..<count).map { _ in word() }.joined(separator: " ")
    }

    // MARK: - System

    mutating func fileName() -> String {
        Self.replacingNonWordCharacters(words().lowercased()) + "." + fileExtension()
    }

    mutating func commonFileName() -> String {
        Self.replacingNonWordCharacters(words().lowercased()) + "." + commonFileExtension()
    }

    mutating func mimeType() -> String {
        element(data.system.mimeTypes)
    }

    mutating func fileType() -> String {
        element(data.system.fileTypes)
    }

    mutating func fileExtension() -> String {
        element(data.system.fileExtensions)
    }

    mutating func commonFileType() -> String {
        element(data.system.commonFileTypes)
    }

    /// An extension of one of a few common MIME types.
    mutating func commonFileExtension() -> String {
        let type = element(data.system.commonMimeTypes)
        return element(data.system.commonExtensions[type] ?? [])
    }

    mutating func semver() -> String {
        "\(number(9)).\(number(9)).\(number(9))"
    }

    // MARK: - Date

    private static let millisecondsPerDay = 24 * 3600 * 1000

    /// Up to a year ago.
    mutating func datePast() -> String {
        jsDateString(now.addingTimeInterval(-Double(number(min: 1000, max: 365 * Self.millisecondsPerDay)) / 1000))
    }

    /// Up to a year from now.
    mutating func dateFuture() -> String {
        jsDateString(now.addingTimeInterval(Double(number(min: 1000, max: 365 * Self.millisecondsPerDay)) / 1000))
    }

    /// Up to a day ago.
    mutating func dateRecent() -> String {
        jsDateString(now.addingTimeInterval(-Double(number(min: 1000, max: Self.millisecondsPerDay)) / 1000))
    }

    mutating func month() -> String {
        element(data.date.month)
    }

    mutating func weekday() -> String {
        element(data.date.weekday)
    }

    /// The date as JavaScript's `Date.prototype.toString()` writes it, in the environment's zone:
    /// `Tue Mar 17 2025 13:11:50 GMT+0530 (India Standard Time)`.
    func jsDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE MMM dd yyyy HH:mm:ss 'GMT'xx"
        // JavaScript names UTC "Coordinated Universal Time"; Foundation calls it GMT, and says
        // "Greenwich Mean Time".
        let zoneName = ["UTC", "GMT"].contains(timeZone.identifier)
            ? "Coordinated Universal Time"
            : timeZone.localizedName(for: timeZone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard, locale: Locale(identifier: "en_US")) ?? timeZone.identifier
        return "\(formatter.string(from: date)) (\(zoneName))"
    }

    /// The time in whole milliseconds, as JavaScript's `Date.now()` has it.
    private var nowMilliseconds: Int64 {
        Int64((now.timeIntervalSince1970 * 1000).rounded())
    }

    /// JavaScript's `Date.prototype.toISOString()`, to the millisecond, in UTC.
    func isoTimestamp() -> String {
        let milliseconds = nowMilliseconds
        let seconds = milliseconds.quotientAndRemainder(dividingBy: 1000)
        let wholeSeconds = seconds.remainder < 0 ? seconds.quotient - 1 : seconds.quotient
        let fraction = seconds.remainder < 0 ? seconds.remainder + 1000 : seconds.remainder
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: Double(wholeSeconds)))
        func pad(_ value: Int?, _ width: Int = 2) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        return "\(pad(parts.year, 4))-\(pad(parts.month))-\(pad(parts.day))T\(pad(parts.hour)):\(pad(parts.minute)):\(pad(parts.second)).\(pad(Int(fraction), 3))Z"
    }

    /// The Unix time in seconds, rounded as `Math.round(Date.now() / 1000)` does.
    func timestamp() -> String {
        String(Int64((Double(nowMilliseconds) / 1000).rounded(.toNearestOrAwayFromZero)))
    }

    // MARK: - Images

    // faker 5.5.3's image URLs point at lorempixel.com and placeimg.com, which have both shut
    // down; Relay keeps their 640×480 shape on services that still answer.

    static let imageURL = "https://picsum.photos/640/480"

    static func imageURL(category: String) -> String {
        "https://loremflickr.com/640/480/\(category)"
    }

    /// Postman picks a GitHub avatar or one from a Cloudflare IPFS gateway that has since shut
    /// down; Relay always uses GitHub.
    mutating func avatarImage() -> String {
        "https://avatars.githubusercontent.com/u/\(number(100_000_000))"
    }

    /// faker's `image.dataUri`: a grey SVG labelled with its size. Postman calls it without a size,
    /// which writes `undefined` into the SVG; Relay draws it at 640×480.
    static let imageDataURI: String = {
        let width = 640
        let height = 480
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" version="1.1" baseProfile="full" width="\#(width)" height="\#(height)"><rect width="100%" height="100%" fill="grey"/><text x="\#(width / 2)" y="\#(height / 2)" font-size="20" alignment-baseline="middle" text-anchor="middle" fill="white">\#(width)x\#(height)</text></svg>"#
        return "data:image/svg+xml;charset=UTF-8," + encodeURIComponent(svg)
    }()

    /// JavaScript's `encodeURIComponent`.
    static func encodeURIComponent(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        allowed.insert(charactersIn: "-_.!~*'()")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
