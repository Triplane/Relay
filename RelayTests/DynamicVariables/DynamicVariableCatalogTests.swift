import CryptoKit
import Foundation
import Testing
@testable import Relay

struct DynamicVariableCatalogTests {
    private static let date = Date(timeIntervalSince1970: 1_562_757_107.177)

    /// Every variable on Postman's list (learning.postman.com, "Dynamic variables"), in its order.
    private static let postmanNames = [
        "$guid", "$timestamp", "$isoTimestamp", "$randomUUID",
        "$randomAlphaNumeric", "$randomBoolean", "$randomInt", "$randomColor", "$randomHexColor", "$randomAbbreviation",
        "$randomIP", "$randomIPV6", "$randomMACAddress", "$randomPassword", "$randomLocale", "$randomUserAgent", "$randomProtocol", "$randomSemver",
        "$randomFirstName", "$randomLastName", "$randomFullName", "$randomNamePrefix", "$randomNameSuffix",
        "$randomJobArea", "$randomJobDescriptor", "$randomJobTitle", "$randomJobType",
        "$randomPhoneNumber", "$randomPhoneNumberExt", "$randomCity", "$randomStreetName", "$randomStreetAddress", "$randomCountry", "$randomCountryCode", "$randomLatitude", "$randomLongitude",
        "$randomAvatarImage", "$randomImageUrl", "$randomAbstractImage", "$randomAnimalsImage", "$randomBusinessImage", "$randomCatsImage", "$randomCityImage", "$randomFoodImage", "$randomNightlifeImage", "$randomFashionImage", "$randomPeopleImage", "$randomNatureImage", "$randomSportsImage", "$randomTransportImage", "$randomImageDataUri",
        "$randomBankAccount", "$randomBankAccountName", "$randomCreditCardMask", "$randomBankAccountBic", "$randomBankAccountIban", "$randomTransactionType", "$randomCurrencyCode", "$randomCurrencyName", "$randomCurrencySymbol", "$randomBitcoin",
        "$randomCompanyName", "$randomCompanySuffix", "$randomBs", "$randomBsAdjective", "$randomBsBuzz", "$randomBsNoun",
        "$randomCatchPhrase", "$randomCatchPhraseAdjective", "$randomCatchPhraseDescriptor", "$randomCatchPhraseNoun",
        "$randomDatabaseColumn", "$randomDatabaseType", "$randomDatabaseCollation", "$randomDatabaseEngine",
        "$randomDateFuture", "$randomDatePast", "$randomDateRecent", "$randomWeekday", "$randomMonth",
        "$randomDomainName", "$randomDomainSuffix", "$randomDomainWord", "$randomEmail", "$randomExampleEmail", "$randomUserName", "$randomUrl",
        "$randomFileName", "$randomFileType", "$randomFileExt", "$randomCommonFileName", "$randomCommonFileType", "$randomCommonFileExt", "$randomFilePath", "$randomDirectoryPath", "$randomMimeType",
        "$randomPrice", "$randomProduct", "$randomProductAdjective", "$randomProductMaterial", "$randomProductName", "$randomDepartment",
        "$randomNoun", "$randomVerb", "$randomIngverb", "$randomAdjective", "$randomWord", "$randomWords", "$randomPhrase",
        "$randomLoremWord", "$randomLoremWords", "$randomLoremSentence", "$randomLoremSentences", "$randomLoremParagraph", "$randomLoremParagraphs", "$randomLoremText", "$randomLoremSlug", "$randomLoremLines"
    ]

    /// `count` values of one variable from a seeded environment.
    private func samples(_ name: String, count: Int = 200, seed: UInt64 = 7) throws -> [String] {
        let entry = try #require(DynamicVariableCatalog.entry(named: name))
        var faker = Faker(environment: .fixed(Self.date, seed: seed))
        return (0..<count).map { _ in entry.generate(&faker) }
    }

    private func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    // MARK: - Catalog

    @Test func catalogMatchesPostmansListInOrder() {
        #expect(DynamicVariableCatalog.entries.map(\.name) == Self.postmanNames)
    }

    @Test func catalogMatchesTheVariablesPostmanCollectionDefines() {
        #expect(Set(DynamicVariableCatalog.entries.map(\.name)) == Set(FakerData.shared.postman.variables))
    }

    @Test func everyEntryHasASummaryAndExampleAndGeneratesAValue() throws {
        for entry in DynamicVariableCatalog.entries {
            #expect(!entry.summary.isEmpty && entry.summary.hasSuffix("."), "\(entry.name)")
            #expect(!entry.example.isEmpty, "\(entry.name)")
            for value in try samples(entry.name, count: 50) {
                #expect(!value.isEmpty, "\(entry.name) generated an empty value")
                #expect(!value.contains("{{"), "\(entry.name) generated \(value)")
            }
        }
    }

    @Test func namesAreCaseSensitiveAndNeedTheDollar() {
        #expect(DynamicVariableCatalog.contains("$guid"))
        #expect(!DynamicVariableCatalog.contains("$GUID"))
        #expect(!DynamicVariableCatalog.contains("guid"))
        #expect(!DynamicVariableCatalog.contains("$nope"))
    }

    @Test func aSeededEnvironmentRepeatsItsValues() throws {
        #expect(try samples("$randomFullName", count: 20) == samples("$randomFullName", count: 20))
        #expect(try samples("$randomFullName", count: 20) != samples("$randomFullName", count: 20, seed: 8))
    }

    // MARK: - Data

    @Test func dataDecodesFromTheBundle() throws {
        let data = try #require(FakerData.load(from: .main))
        #expect(data.source.faker == "5.5.3")
        #expect(data.name.firstName.count > 1000)
        #expect(data.phone.format == "!##-!##-####")
        #expect(data.iban.formats.count > 50)
        #expect(data.system.commonMimeTypes.allSatisfy { data.system.commonExtensions[$0]?.isEmpty == false })
    }

    /// The data must match the hash recorded when it was built.
    @Test func dataMatchesVendorManifest() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try String(contentsOf: repository.appendingPathComponent("ThirdParty/DynamicVariableData/VENDOR.md"), encoding: .utf8)
        let url = try #require(Bundle.main.url(forResource: FakerData.resourceName, withExtension: "json"))
        let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        #expect(manifest.contains(digest), "\(FakerData.resourceName).json doesn't match VENDOR.md; rebuild with ThirdParty/DynamicVariableData/build.sh")
    }

    // MARK: - Formats

    @Test func commonVariables() throws {
        let uuid = "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
        #expect(try samples("$guid").allSatisfy { matches($0, uuid) })
        #expect(try samples("$randomUUID").allSatisfy { matches($0, uuid) })
        #expect(try Set(samples("$guid")).count == 200)
        #expect(try samples("$timestamp", count: 1) == ["1562757107"])
        #expect(try samples("$isoTimestamp", count: 1) == ["2019-07-10T11:11:47.177Z"])
    }

    @Test func textNumbersAndColors() throws {
        #expect(try samples("$randomAlphaNumeric").allSatisfy { matches($0, "[0-9a-z]") })
        #expect(try Set(samples("$randomBoolean")) == ["true", "false"])
        let ints = try samples("$randomInt", count: 2000).compactMap(Int.init)
        #expect(ints.count == 2000 && ints.allSatisfy { (0...1000).contains($0) })
        #expect(ints.contains { $0 > 900 } && ints.contains { $0 < 100 })
        // Each channel is half of 0…256, as faker mixes with black.
        for color in try samples("$randomHexColor") {
            #expect(matches(color, "#[0-9a-f]{6}"))
            for offset in [1, 3, 5] {
                let start = color.index(color.startIndex, offsetBy: offset)
                #expect(Int(color[start..<color.index(start, offsetBy: 2)], radix: 16)! <= 0x80)
            }
        }
    }

    @Test func internetVariables() throws {
        let octet = "(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])"
        #expect(try samples("$randomIP").allSatisfy { matches($0, "\(octet)(\\.\(octet)){3}") })
        #expect(try samples("$randomIPV6").allSatisfy { matches($0, "[0-9a-f]{4}(:[0-9a-f]{4}){7}") })
        #expect(try samples("$randomMACAddress").allSatisfy { matches($0, "[0-9a-f]{2}(:[0-9a-f]{2}){5}") })
        #expect(try samples("$randomPassword").allSatisfy { matches($0, "\\w{15}") })
        #expect(try samples("$randomLocale").allSatisfy { FakerData.shared.postman.locales.contains($0) })
        #expect(try samples("$randomProtocol").allSatisfy { $0 == "http" || $0 == "https" })
        #expect(try samples("$randomSemver").allSatisfy { matches($0, "[0-9]\\.[0-9]\\.[0-9]") })
        for agent in try samples("$randomUserAgent", count: 500) {
            #expect(agent.hasPrefix("Mozilla/5.0 (") || agent.hasPrefix("Opera/"), "\(agent)")
        }
    }

    @Test func namesAndProfessions() throws {
        let data = FakerData.shared
        #expect(try samples("$randomFirstName").allSatisfy { data.name.firstName.contains($0) })
        #expect(try samples("$randomNamePrefix").allSatisfy { data.name.prefix.contains($0) })
        for name in try samples("$randomFullName", count: 500) {
            let parts = name.components(separatedBy: " ")
            #expect((2...4).contains(parts.count), "\(name)")
        }
        #expect(try samples("$randomJobTitle").allSatisfy { $0.components(separatedBy: " ").count >= 3 })
    }

    @Test func phoneAddressAndLocation() throws {
        #expect(try samples("$randomPhoneNumber").allSatisfy { matches($0, "[2-9][0-9]{2}-[2-9][0-9]{2}-[0-9]{4}") })
        #expect(try samples("$randomPhoneNumberExt").allSatisfy { matches($0, "([1-9]|[1-9][0-9])-[2-9][0-9]{2}-[2-9][0-9]{2}-[0-9]{4}") })
        #expect(try samples("$randomStreetAddress").allSatisfy { matches($0, "[0-9]{3,5} .+") })
        #expect(try samples("$randomCountryCode").allSatisfy { matches($0, "[A-Z]{2}") })
        for latitude in try samples("$randomLatitude") {
            #expect(matches(latitude, "-?[0-9]{1,2}\\.[0-9]{4}") && abs(Double(latitude)!) <= 90)
        }
        for longitude in try samples("$randomLongitude") {
            #expect(matches(longitude, "-?[0-9]{1,3}\\.[0-9]{4}") && abs(Double(longitude)!) <= 180)
        }
    }

    @Test func imagesUseServicesThatStillAnswer() throws {
        #expect(try samples("$randomImageUrl", count: 1) == ["https://picsum.photos/640/480"])
        #expect(try samples("$randomCatsImage", count: 1) == ["https://loremflickr.com/640/480/cats"])
        #expect(try samples("$randomTransportImage", count: 1) == ["https://loremflickr.com/640/480/transport"])
        #expect(try samples("$randomAvatarImage").allSatisfy { matches($0, "https://avatars\\.githubusercontent\\.com/u/[0-9]+") })
        let uri = try samples("$randomImageDataUri", count: 1)[0]
        #expect(uri.hasPrefix("data:image/svg+xml;charset=UTF-8,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22"))
        #expect(uri.removingPercentEncoding?.contains(#"width="640" height="480""#) == true)
    }

    @Test func financeVariables() throws {
        #expect(try samples("$randomBankAccount").allSatisfy { matches($0, "[0-9]{8}") })
        #expect(try samples("$randomBankAccountName").allSatisfy { $0.hasSuffix(" Account") })
        #expect(try samples("$randomCreditCardMask").allSatisfy { matches($0, "[0-9]{4}") })
        for price in try samples("$randomPrice") {
            #expect(matches(price, "[0-9]{1,4}\\.[0-9]{2}") && Double(price)! <= 1000)
        }
        #expect(try samples("$randomCurrencyCode").allSatisfy { matches($0, "[A-Z]{3}") })
        #expect(try samples("$randomCurrencySymbol").allSatisfy { !$0.isEmpty })
        #expect(try samples("$randomBitcoin").allSatisfy { matches($0, "[13][1-9a-km-zA-HJ-NP-Z]{24,33}") })
        #expect(try samples("$randomBankAccountBic").allSatisfy { matches($0, "[A-Z]{3}[AEIOU][A-Z]{2}[A-Z]1([A-Z][AEIOU][A-Z]|[0-9]{3})?") })
        for iban in try samples("$randomBankAccountIban", count: 500) {
            #expect(matches(iban, "[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}"), "\(iban)")
            // Moving the country and check digits to the end leaves a number that's 1 mod 97.
            let rearranged = String(iban.dropFirst(4)) + String(iban.prefix(4))
            #expect(Faker.mod97(Faker.ibanDigits(rearranged)) == 1, "\(iban)")
        }
    }

    @Test func datesLookLikeJavaScriptsDateToString() throws {
        let shape = "(Sun|Mon|Tue|Wed|Thu|Fri|Sat) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) [0-9]{2} [0-9]{4} [0-9]{2}:[0-9]{2}:[0-9]{2} GMT\\+0000 \\(Coordinated Universal Time\\)"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM dd yyyy HH:mm:ss"
        func date(_ text: String) -> Date { formatter.date(from: String(text.prefix(24)))! }

        for past in try samples("$randomDatePast") {
            #expect(matches(past, shape))
            #expect(date(past) < Self.date && date(past) >= Self.date.addingTimeInterval(-366 * 86400))
        }
        for future in try samples("$randomDateFuture") {
            #expect(date(future) > Self.date && date(future) <= Self.date.addingTimeInterval(366 * 86400))
        }
        for recent in try samples("$randomDateRecent") {
            #expect(date(recent) < Self.date && date(recent) >= Self.date.addingTimeInterval(-86401))
        }
        #expect(try Set(samples("$randomWeekday", count: 500)).count == 7)
        #expect(try Set(samples("$randomMonth", count: 500)).count == 12)

        let kolkata = Faker(environment: DynamicVariableEnvironment(now: { Self.date }, seed: 1, timeZone: TimeZone(identifier: "Asia/Kolkata")))
        #expect(kolkata.jsDateString(Self.date) == "Wed Jul 10 2019 16:41:47 GMT+0530 (India Standard Time)")
    }

    @Test func domainsEmailsAndUsernames() throws {
        let data = FakerData.shared
        #expect(try samples("$randomEmail").allSatisfy { email in
            data.internet.freeEmail.contains { email.hasSuffix("@" + $0) } && matches(email, "[A-Za-z0-9_.\\-]+@[a-z.]+")
        })
        #expect(try samples("$randomExampleEmail").allSatisfy { email in data.internet.exampleEmail.contains { email.hasSuffix("@" + $0) } })
        #expect(try samples("$randomUserName").allSatisfy { !$0.contains(" ") && !$0.contains("'") })
        #expect(try samples("$randomDomainWord").allSatisfy { $0 == $0.lowercased() && !$0.contains("'") })
        #expect(try samples("$randomUrl").allSatisfy { matches($0, "https?://[^./]+\\.(com|biz|info|name|net|org)") })
    }

    @Test func filesAndDirectories() throws {
        let data = FakerData.shared
        #expect(try samples("$randomFileName").allSatisfy { matches($0, "\\w+\\.[A-Za-z0-9.+_\\-]+") })
        #expect(try samples("$randomCommonFileName").allSatisfy { name in
            data.system.commonExtensions.values.contains { $0.contains { name.hasSuffix("." + $0) } }
        })
        #expect(try samples("$randomCommonFileType").allSatisfy { data.system.commonFileTypes.contains($0) })
        #expect(try samples("$randomMimeType").allSatisfy { data.system.mimeTypes.contains($0) })
        #expect(try samples("$randomDirectoryPath").allSatisfy { data.postman.directoryPaths.contains($0) })
        #expect(try samples("$randomFilePath").allSatisfy { path in
            data.postman.directoryPaths.contains { path.hasPrefix($0 + "/") }
        })
    }

    @Test func grammarAndLorem() throws {
        #expect(try samples("$randomWords").allSatisfy { (2...5).contains($0.components(separatedBy: " ").count) })
        #expect(try samples("$randomPhrase").allSatisfy { !$0.contains("{{") && $0.hasSuffix("!") })
        #expect(try samples("$randomLoremWords").allSatisfy { $0.components(separatedBy: " ").count == 3 })
        #expect(try samples("$randomLoremSentence").allSatisfy { matches($0, "[A-Z][a-z]*( [a-z]+){2,9}\\.") })
        for sentences in try samples("$randomLoremSentences") {
            #expect((2...6).contains(sentences.components(separatedBy: ". ").count))
        }
        #expect(try samples("$randomLoremParagraphs").allSatisfy { $0.components(separatedBy: "\n \r").count == 3 })
        #expect(try samples("$randomLoremLines").allSatisfy { (1...5).contains($0.components(separatedBy: "\n").count) })
        #expect(try samples("$randomLoremSlug").allSatisfy { matches($0, "[a-z]+-[a-z]+-[a-z]+") })
    }
}
