import Foundation

/// Postman's dynamic variables (`{{$guid}}`, `{{$randomEmail}}` and the rest): every one Postman
/// defines, in the order and sections of its variables list, with its description and example.
/// Names are case-sensitive and include the `$`. A defined variable of the same name wins, so these
/// are the lowest layer of the variable chain.
nonisolated enum DynamicVariableCatalog {
    enum Section: String, CaseIterable, Sendable {
        case common = "Common"
        case textNumbersColors = "Text, numbers, and colors"
        case internet = "Internet and IP addresses"
        case names = "Names"
        case profession = "Profession"
        case location = "Phone, address, and location"
        case images = "Images"
        case finance = "Finance"
        case business = "Business"
        case catchphrases = "Catchphrases"
        case databases = "Databases"
        case dates = "Dates"
        case domains = "Domains, emails, and usernames"
        case files = "Files and directories"
        case stores = "Stores"
        case grammar = "Grammar"
        case lorem = "Lorem ipsum"
    }

    struct Entry: Sendable {
        /// As tokens write it: `$guid`.
        let name: String
        let section: Section
        let summary: String
        /// A value it could produce, shown where a value can't be generated (tooltips).
        let example: String
        let generate: @Sendable (inout Faker) -> String
    }

    static func entry(named name: String) -> Entry? {
        byName[name]
    }

    static func contains(_ name: String) -> Bool {
        name.hasPrefix("$") && byName[name] != nil
    }

    private static let byName: [String: Entry] = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

    // swiftlint:disable line_length
    static let entries: [Entry] = [
        // Common
        Entry(name: "$guid", section: .common, summary: "A uuid-v4 style GUID.", example: "611c2e81-2ccb-42d8-9ddc-2d0bfa65c1b4") { $0.uuidV4() },
        Entry(name: "$timestamp", section: .common, summary: "The current UNIX timestamp in seconds.", example: "1562757107") { $0.timestamp() },
        Entry(name: "$isoTimestamp", section: .common, summary: "The current ISO timestamp at zero UTC.", example: "2020-06-09T21:10:36.177Z") { $0.isoTimestamp() },
        Entry(name: "$randomUUID", section: .common, summary: "A random 36-character UUID.", example: "6929bb52-3ab2-448a-9796-d6480ecad36b") { $0.uuid() },

        // Text, numbers, and colors
        Entry(name: "$randomAlphaNumeric", section: .textNumbersColors, summary: "A random alpha-numeric character.", example: "y") { $0.alphaNumeric() },
        Entry(name: "$randomBoolean", section: .textNumbersColors, summary: "A random boolean value.", example: "true") { String($0.boolean()) },
        Entry(name: "$randomInt", section: .textNumbersColors, summary: "A random integer between 0 and 1000.", example: "802") { String($0.number(1000)) },
        Entry(name: "$randomColor", section: .textNumbersColors, summary: "A random color.", example: "fuchsia") { $0.color() },
        Entry(name: "$randomHexColor", section: .textNumbersColors, summary: "A random hex value.", example: "#47594a") { $0.hexColor() },
        Entry(name: "$randomAbbreviation", section: .textNumbersColors, summary: "A random abbreviation.", example: "SQL") { $0.hackerAbbreviation() },

        // Internet and IP addresses
        Entry(name: "$randomIP", section: .internet, summary: "A random IPv4 address.", example: "241.102.234.100") { $0.ipv4() },
        Entry(name: "$randomIPV6", section: .internet, summary: "A random IPv6 address.", example: "dbe2:7ae6:119b:c161:1560:6dda:3a9b:90a9") { $0.ipv6() },
        Entry(name: "$randomMACAddress", section: .internet, summary: "A random MAC address.", example: "33:d4:68:5f:b4:c7") { $0.macAddress() },
        Entry(name: "$randomPassword", section: .internet, summary: "A random 15-character alpha-numeric password.", example: "t9iXe7COoDKv8k3") { $0.password() },
        Entry(name: "$randomLocale", section: .internet, summary: "A random two-letter language code (ISO 639-1).", example: "ny") { $0.element($0.data.postman.locales) },
        Entry(name: "$randomUserAgent", section: .internet, summary: "A random user agent.", example: "Mozilla/5.0 (Macintosh; U; Intel Mac OS X 10.9.8; rv:15.6) Gecko/20100101 Firefox/15.6.6") { $0.userAgent() },
        Entry(name: "$randomProtocol", section: .internet, summary: "A random internet protocol.", example: "https") { $0.internetProtocol() },
        Entry(name: "$randomSemver", section: .internet, summary: "A random semantic version number.", example: "7.0.5") { $0.semver() },

        // Names
        Entry(name: "$randomFirstName", section: .names, summary: "A random first name.", example: "Ethan") { $0.firstName() },
        Entry(name: "$randomLastName", section: .names, summary: "A random last name.", example: "Schaden") { $0.lastName() },
        Entry(name: "$randomFullName", section: .names, summary: "A random first and last name.", example: "Connie Runolfsdottir") { $0.fullName() },
        Entry(name: "$randomNamePrefix", section: .names, summary: "A random name prefix.", example: "Dr.") { $0.namePrefix() },
        Entry(name: "$randomNameSuffix", section: .names, summary: "A random name suffix.", example: "MD") { $0.nameSuffix() },

        // Profession
        Entry(name: "$randomJobArea", section: .profession, summary: "A random job area.", example: "Mobility") { $0.jobArea() },
        Entry(name: "$randomJobDescriptor", section: .profession, summary: "A random job descriptor.", example: "Forward") { $0.jobDescriptor() },
        Entry(name: "$randomJobTitle", section: .profession, summary: "A random job title.", example: "International Creative Liaison") { $0.jobTitle() },
        Entry(name: "$randomJobType", section: .profession, summary: "A random job type.", example: "Supervisor") { $0.jobType() },

        // Phone, address, and location
        Entry(name: "$randomPhoneNumber", section: .location, summary: "A random ten-digit phone number.", example: "700-008-5275") { $0.phoneNumber() },
        Entry(name: "$randomPhoneNumberExt", section: .location, summary: "A random phone number with extension (12 digits).", example: "27-199-983-3864") { "\($0.number(min: 1, max: 99))-\($0.phoneNumber())" },
        Entry(name: "$randomCity", section: .location, summary: "A random city name.", example: "Spinkahaven") { $0.city() },
        Entry(name: "$randomStreetName", section: .location, summary: "A random street name.", example: "Kuhic Island") { $0.streetName() },
        Entry(name: "$randomStreetAddress", section: .location, summary: "A random street address.", example: "5742 Harvey Streets") { $0.streetAddress() },
        Entry(name: "$randomCountry", section: .location, summary: "A random country.", example: "Kazakhstan") { $0.country() },
        Entry(name: "$randomCountryCode", section: .location, summary: "A random two-letter country code (ISO 3166-1 alpha-2).", example: "CV") { $0.countryCode() },
        Entry(name: "$randomLatitude", section: .location, summary: "A random latitude coordinate.", example: "55.2099") { $0.latitude() },
        Entry(name: "$randomLongitude", section: .location, summary: "A random longitude coordinate.", example: "40.6609") { $0.longitude() },

        // Images
        Entry(name: "$randomAvatarImage", section: .images, summary: "A random avatar image.", example: "https://avatars.githubusercontent.com/u/30218384") { $0.avatarImage() },
        Entry(name: "$randomImageUrl", section: .images, summary: "A URL of a random image.", example: Faker.imageURL) { _ in Faker.imageURL },
        Entry(name: "$randomAbstractImage", section: .images, summary: "A URL of a random abstract image.", example: Faker.imageURL(category: "abstract")) { _ in Faker.imageURL(category: "abstract") },
        Entry(name: "$randomAnimalsImage", section: .images, summary: "A URL of a random animal image.", example: Faker.imageURL(category: "animals")) { _ in Faker.imageURL(category: "animals") },
        Entry(name: "$randomBusinessImage", section: .images, summary: "A URL of a random stock business image.", example: Faker.imageURL(category: "business")) { _ in Faker.imageURL(category: "business") },
        Entry(name: "$randomCatsImage", section: .images, summary: "A URL of a random cat image.", example: Faker.imageURL(category: "cats")) { _ in Faker.imageURL(category: "cats") },
        Entry(name: "$randomCityImage", section: .images, summary: "A URL of a random city image.", example: Faker.imageURL(category: "city")) { _ in Faker.imageURL(category: "city") },
        Entry(name: "$randomFoodImage", section: .images, summary: "A URL of a random food image.", example: Faker.imageURL(category: "food")) { _ in Faker.imageURL(category: "food") },
        Entry(name: "$randomNightlifeImage", section: .images, summary: "A URL of a random nightlife image.", example: Faker.imageURL(category: "nightlife")) { _ in Faker.imageURL(category: "nightlife") },
        Entry(name: "$randomFashionImage", section: .images, summary: "A URL of a random fashion image.", example: Faker.imageURL(category: "fashion")) { _ in Faker.imageURL(category: "fashion") },
        Entry(name: "$randomPeopleImage", section: .images, summary: "A URL of a random image of a person.", example: Faker.imageURL(category: "people")) { _ in Faker.imageURL(category: "people") },
        Entry(name: "$randomNatureImage", section: .images, summary: "A URL of a random nature image.", example: Faker.imageURL(category: "nature")) { _ in Faker.imageURL(category: "nature") },
        Entry(name: "$randomSportsImage", section: .images, summary: "A URL of a random sports image.", example: Faker.imageURL(category: "sports")) { _ in Faker.imageURL(category: "sports") },
        Entry(name: "$randomTransportImage", section: .images, summary: "A URL of a random transportation image.", example: Faker.imageURL(category: "transport")) { _ in Faker.imageURL(category: "transport") },
        Entry(name: "$randomImageDataUri", section: .images, summary: "A random image data URI.", example: String(Faker.imageDataURI.prefix(72)) + "…") { _ in Faker.imageDataURI },

        // Finance
        Entry(name: "$randomBankAccount", section: .finance, summary: "A random 8-digit bank account number.", example: "09454073") { $0.bankAccount() },
        Entry(name: "$randomBankAccountName", section: .finance, summary: "A random bank account name.", example: "Home Loan Account") { $0.bankAccountName() },
        Entry(name: "$randomCreditCardMask", section: .finance, summary: "A random masked credit card number.", example: "3622") { $0.creditCardMask() },
        Entry(name: "$randomBankAccountBic", section: .finance, summary: "A random BIC (Bank Identifier Code).", example: "EZIAUGJ1") { $0.bic() },
        Entry(name: "$randomBankAccountIban", section: .finance, summary: "A random 15-31 character IBAN (International Bank Account Number).", example: "MU20ZPUN3039684000618086155TKZ") { $0.iban() },
        Entry(name: "$randomTransactionType", section: .finance, summary: "A random transaction type.", example: "invoice") { $0.transactionType() },
        Entry(name: "$randomCurrencyCode", section: .finance, summary: "A random 3-letter currency code (ISO-4217).", example: "CDF") { $0.currencyCode() },
        Entry(name: "$randomCurrencyName", section: .finance, summary: "A random currency name.", example: "CFP Franc") { $0.currencyName() },
        Entry(name: "$randomCurrencySymbol", section: .finance, summary: "A random currency symbol.", example: "£") { $0.currencySymbol() },
        Entry(name: "$randomBitcoin", section: .finance, summary: "A random bitcoin address.", example: "3VB8JGT7Y4Z63U68KGGKDXMLLH5") { $0.bitcoinAddress() },

        // Business
        Entry(name: "$randomCompanyName", section: .business, summary: "A random company name.", example: "Grady LLC") { $0.companyName() },
        Entry(name: "$randomCompanySuffix", section: .business, summary: "A random company suffix.", example: "Inc") { $0.companySuffix() },
        Entry(name: "$randomBs", section: .business, summary: "A random phrase of business-speak.", example: "killer leverage schemas") { $0.bs() },
        Entry(name: "$randomBsAdjective", section: .business, summary: "A random business-speak adjective.", example: "viral") { $0.bsAdjective() },
        Entry(name: "$randomBsBuzz", section: .business, summary: "A random business-speak buzzword.", example: "repurpose") { $0.bsBuzz() },
        Entry(name: "$randomBsNoun", section: .business, summary: "A random business-speak noun.", example: "markets") { $0.bsNoun() },

        // Catchphrases
        Entry(name: "$randomCatchPhrase", section: .catchphrases, summary: "A random catchphrase.", example: "Future-proofed heuristic open architecture") { $0.catchPhrase() },
        Entry(name: "$randomCatchPhraseAdjective", section: .catchphrases, summary: "A random catchphrase adjective.", example: "Self-enabling") { $0.catchPhraseAdjective() },
        Entry(name: "$randomCatchPhraseDescriptor", section: .catchphrases, summary: "A random catchphrase descriptor.", example: "needs-based") { $0.catchPhraseDescriptor() },
        Entry(name: "$randomCatchPhraseNoun", section: .catchphrases, summary: "A random catchphrase noun.", example: "superstructure") { $0.catchPhraseNoun() },

        // Databases
        Entry(name: "$randomDatabaseColumn", section: .databases, summary: "A random database column name.", example: "updatedAt") { $0.databaseColumn() },
        Entry(name: "$randomDatabaseType", section: .databases, summary: "A random database type.", example: "tinyint") { $0.databaseType() },
        Entry(name: "$randomDatabaseCollation", section: .databases, summary: "A random database collation.", example: "utf8_general_ci") { $0.databaseCollation() },
        Entry(name: "$randomDatabaseEngine", section: .databases, summary: "A random database engine.", example: "InnoDB") { $0.databaseEngine() },

        // Dates
        Entry(name: "$randomDateFuture", section: .dates, summary: "A random future datetime.", example: "Tue Mar 17 2025 13:11:50 GMT+0530 (India Standard Time)") { $0.dateFuture() },
        Entry(name: "$randomDatePast", section: .dates, summary: "A random past datetime.", example: "Sat Mar 02 2019 09:09:26 GMT+0530 (India Standard Time)") { $0.datePast() },
        Entry(name: "$randomDateRecent", section: .dates, summary: "A random recent datetime.", example: "Tue Jul 09 2023 23:12:37 GMT+0530 (India Standard Time)") { $0.dateRecent() },
        Entry(name: "$randomWeekday", section: .dates, summary: "A random weekday.", example: "Thursday") { $0.weekday() },
        Entry(name: "$randomMonth", section: .dates, summary: "A random month.", example: "February") { $0.month() },

        // Domains, emails, and usernames
        Entry(name: "$randomDomainName", section: .domains, summary: "A random domain name.", example: "gracie.biz") { $0.domainName() },
        Entry(name: "$randomDomainSuffix", section: .domains, summary: "A random domain suffix.", example: "org") { $0.domainSuffix() },
        Entry(name: "$randomDomainWord", section: .domains, summary: "A random unqualified domain name.", example: "gwen") { $0.domainWord() },
        Entry(name: "$randomEmail", section: .domains, summary: "A random email address.", example: "Pablo62@gmail.com") { $0.email() },
        Entry(name: "$randomExampleEmail", section: .domains, summary: "A random email address from an “example” domain.", example: "Talon28@example.com") { $0.exampleEmail() },
        Entry(name: "$randomUserName", section: .domains, summary: "A random username.", example: "Jarrell.Gutkowski") { $0.userName() },
        Entry(name: "$randomUrl", section: .domains, summary: "A random URL.", example: "https://anais.net") { $0.url() },

        // Files and directories
        Entry(name: "$randomFileName", section: .files, summary: "A random file name (includes uncommon extensions).", example: "neural_sri_lanka_rupee_gloves.gdoc") { $0.fileName() },
        Entry(name: "$randomFileType", section: .files, summary: "A random file type (includes uncommon file types).", example: "model") { $0.fileType() },
        Entry(name: "$randomFileExt", section: .files, summary: "A random file extension (includes uncommon extensions).", example: "war") { $0.fileExtension() },
        Entry(name: "$randomCommonFileName", section: .files, summary: "A random file name.", example: "well_modulated.mpg4") { $0.commonFileName() },
        Entry(name: "$randomCommonFileType", section: .files, summary: "A random, common file type.", example: "application") { $0.commonFileType() },
        Entry(name: "$randomCommonFileExt", section: .files, summary: "A random, common file extension.", example: "m2v") { $0.commonFileExtension() },
        Entry(name: "$randomFilePath", section: .files, summary: "A random file path.", example: "/home/programming_chicken.cpio") { "\($0.element($0.data.postman.directoryPaths))/\($0.fileName())" },
        Entry(name: "$randomDirectoryPath", section: .files, summary: "A random directory path.", example: "/usr/bin") { $0.element($0.data.postman.directoryPaths) },
        Entry(name: "$randomMimeType", section: .files, summary: "A random MIME type.", example: "audio/vnd.vmx.cvsd") { $0.mimeType() },

        // Stores
        Entry(name: "$randomPrice", section: .stores, summary: "A random price between 0.00 and 1000.00.", example: "531.55") { $0.price() },
        Entry(name: "$randomProduct", section: .stores, summary: "A random product.", example: "Towels") { $0.product() },
        Entry(name: "$randomProductAdjective", section: .stores, summary: "A random product adjective.", example: "Unbranded") { $0.productAdjective() },
        Entry(name: "$randomProductMaterial", section: .stores, summary: "A random product material.", example: "Steel") { $0.productMaterial() },
        Entry(name: "$randomProductName", section: .stores, summary: "A random product name.", example: "Handmade Concrete Tuna") { $0.productName() },
        Entry(name: "$randomDepartment", section: .stores, summary: "A random commerce category.", example: "Tools") { $0.department() },

        // Grammar
        Entry(name: "$randomNoun", section: .grammar, summary: "A random noun.", example: "matrix") { $0.hackerNoun() },
        Entry(name: "$randomVerb", section: .grammar, summary: "A random verb.", example: "parse") { $0.hackerVerb() },
        Entry(name: "$randomIngverb", section: .grammar, summary: "A random verb ending in “-ing”.", example: "synthesizing") { $0.hackerIngverb() },
        Entry(name: "$randomAdjective", section: .grammar, summary: "A random adjective.", example: "auxiliary") { $0.hackerAdjective() },
        Entry(name: "$randomWord", section: .grammar, summary: "A random word.", example: "withdrawal") { $0.word() },
        Entry(name: "$randomWords", section: .grammar, summary: "Some random words.", example: "Samoa Synergistic sticky copying Grocery") { $0.words($0.number(min: 2, max: 5)) },
        Entry(name: "$randomPhrase", section: .grammar, summary: "A random phrase.", example: "You can't program the monitor without navigating the mobile XML program!") { $0.hackerPhrase() },

        // Lorem ipsum
        Entry(name: "$randomLoremWord", section: .lorem, summary: "A random word of lorem ipsum text.", example: "est") { $0.loremWord() },
        Entry(name: "$randomLoremWords", section: .lorem, summary: "Some random words of lorem ipsum text.", example: "vel repellat nobis") { $0.loremWords() },
        Entry(name: "$randomLoremSentence", section: .lorem, summary: "A random sentence of lorem ipsum text.", example: "Molestias consequuntur nisi non quod.") { $0.loremSentence() },
        Entry(name: "$randomLoremSentences", section: .lorem, summary: "A random 2 to 6 sentences of lorem ipsum text.", example: "Et sint voluptas similique iure amet perspiciatis vero sequi atque. Ut porro sit et hic. Neque aspernatur vitae fugiat ut dolore et veritatis.") { $0.loremSentences() },
        Entry(name: "$randomLoremParagraph", section: .lorem, summary: "A random paragraph of lorem ipsum text.", example: "Ab aliquid odio iste quo voluptas voluptatem dignissimos velit. Recusandae facilis qui commodi ea magnam enim nostrum quia quis. Nihil est suscipit assumenda ut voluptatem sed.") { $0.loremParagraph() },
        Entry(name: "$randomLoremParagraphs", section: .lorem, summary: "3 random paragraphs of lorem ipsum text.", example: "Voluptatem rem magnam aliquam ab id aut quaerat. Placeat provident possimus voluptatibus dicta velit non aut quasi. Mollitia et aliquam expedita sunt dolores nam consequuntur.…") { $0.loremParagraphs() },
        Entry(name: "$randomLoremText", section: .lorem, summary: "A random amount of lorem ipsum text.", example: "Quisquam asperiores exercitationem ut ipsum. Aut eius nesciunt. Et reiciendis aut alias eaque.") { $0.loremText() },
        Entry(name: "$randomLoremSlug", section: .lorem, summary: "A random lorem ipsum URL slug.", example: "eos-aperiam-accusamus") { $0.loremSlug() },
        Entry(name: "$randomLoremLines", section: .lorem, summary: "1 to 5 random lines of lorem ipsum.", example: "Ducimus in ut mollitia.\nA itaque non.\nHarum temporibus nihil voluptas.") { $0.loremLines() }
    ]
    // swiftlint:enable line_length
}
