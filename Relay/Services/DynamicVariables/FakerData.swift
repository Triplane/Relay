import Foundation

/// The word lists and tables dynamic variables draw from: faker 5.5.3's English definitions and
/// Postman's own constants, extracted by `ThirdParty/DynamicVariableData/build.sh` into
/// `relay-dynamic-data-en.json`. Loaded on first use, the first time a value is generated.
nonisolated struct FakerData: Decodable, Sendable {
    struct Source: Decodable, Sendable {
        var faker = ""
        var postmanCollection = ""
    }

    struct Postman: Decodable, Sendable {
        /// Every dynamic variable Postman defines, as tokens name them (`$guid`).
        var variables: [String] = []
        var locales: [String] = []
        var directoryPaths: [String] = []
    }

    struct Name: Decodable, Sendable {
        var firstName: [String] = []
        var maleFirstName: [String] = []
        var femaleFirstName: [String] = []
        var lastName: [String] = []
        var prefix: [String] = []
        var suffix: [String] = []
        var jobDescriptor: [String] = []
        var jobArea: [String] = []
        var jobType: [String] = []
    }

    struct Address: Decodable, Sendable {
        var cityPrefix: [String] = []
        var citySuffix: [String] = []
        var cityName: [String] = []
        var streetSuffix: [String] = []
        var county: [String] = []
        var country: [String] = []
        var countryCode: [String] = []
        var state: [String] = []
    }

    struct Phone: Decodable, Sendable {
        var format = ""
    }

    struct Company: Decodable, Sendable {
        var suffix: [String] = []
        var adjective: [String] = []
        var descriptor: [String] = []
        var noun: [String] = []
        var bsVerb: [String] = []
        var bsAdjective: [String] = []
        var bsNoun: [String] = []
    }

    struct Commerce: Decodable, Sendable {
        var color: [String] = []
        var department: [String] = []
        var productAdjective: [String] = []
        var productMaterial: [String] = []
        var product: [String] = []
    }

    struct Database: Decodable, Sendable {
        var column: [String] = []
        var type: [String] = []
        var collation: [String] = []
        var engine: [String] = []
    }

    struct DateNames: Decodable, Sendable {
        var month: [String] = []
        var weekday: [String] = []
    }

    struct Finance: Decodable, Sendable {
        struct Currency: Decodable, Sendable {
            var name: String
            var code: String
            /// Empty for most currencies.
            var symbol: String
        }

        var accountType: [String] = []
        var transactionType: [String] = []
        var currencies: [Currency] = []
    }

    struct Hacker: Decodable, Sendable {
        var abbreviation: [String] = []
        var adjective: [String] = []
        var noun: [String] = []
        var verb: [String] = []
        var ingverb: [String] = []
        /// Templates with `{{verb}}`, `{{noun}}` and the like.
        var phrase: [String] = []
    }

    struct Internet: Decodable, Sendable {
        var freeEmail: [String] = []
        var exampleEmail: [String] = []
        var domainSuffix: [String] = []
    }

    struct Lorem: Decodable, Sendable {
        var words: [String] = []
    }

    struct System: Decodable, Sendable {
        var mimeTypes: [String] = []
        /// Each MIME type's top-level type, once each, in table order.
        var fileTypes: [String] = []
        /// Every extension in the MIME table, once each, in table order.
        var fileExtensions: [String] = []
        var commonFileTypes: [String] = []
        var commonMimeTypes: [String] = []
        var commonExtensions: [String: [String]] = [:]
    }

    struct IBAN: Decodable, Sendable {
        struct Format: Decodable, Sendable {
            struct Part: Decodable, Sendable {
                /// `a` letters, `c` letters or digits, `n` digits.
                var type: String
                var count: Int
            }

            var country: String
            var bban: [Part]
        }

        var formats: [Format] = []
        var alpha: [String] = []
        var pattern10: [String] = []
        var pattern100: [String] = []
        var iso3166: [String] = []
    }

    var source = Source()
    var postman = Postman()
    var name = Name()
    var address = Address()
    var phone = Phone()
    var company = Company()
    var commerce = Commerce()
    var database = Database()
    var date = DateNames()
    var finance = Finance()
    var hacker = Hacker()
    var internet = Internet()
    var lorem = Lorem()
    var system = System()
    var iban = IBAN()

    static let resourceName = "relay-dynamic-data-en"

    static let shared: FakerData = load(from: .main) ?? {
        assertionFailure("\(resourceName).json is missing from the app bundle or doesn't decode")
        return FakerData()
    }()

    static func load(from bundle: Bundle) -> FakerData? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FakerData.self, from: data)
    }
}
