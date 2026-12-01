import Foundation

// faker's company, commerce, hacker, database and finance modules.
nonisolated extension Faker {
    // MARK: - Company

    mutating func companyName() -> String {
        switch number(2) {
        case 0: "\(lastName()) \(companySuffix())"
        case 1: "\(lastName()) - \(lastName())"
        default: "\(lastName()), \(lastName()) and \(lastName())"
        }
    }

    mutating func companySuffix() -> String {
        element(data.company.suffix)
    }

    mutating func catchPhraseAdjective() -> String {
        element(data.company.adjective)
    }

    mutating func catchPhraseDescriptor() -> String {
        element(data.company.descriptor)
    }

    mutating func catchPhraseNoun() -> String {
        element(data.company.noun)
    }

    mutating func catchPhrase() -> String {
        "\(catchPhraseAdjective()) \(catchPhraseDescriptor()) \(catchPhraseNoun())"
    }

    mutating func bsAdjective() -> String {
        element(data.company.bsAdjective)
    }

    mutating func bsBuzz() -> String {
        element(data.company.bsVerb)
    }

    mutating func bsNoun() -> String {
        element(data.company.bsNoun)
    }

    mutating func bs() -> String {
        "\(bsBuzz()) \(bsAdjective()) \(bsNoun())"
    }

    // MARK: - Commerce

    mutating func color() -> String {
        element(data.commerce.color)
    }

    mutating func department() -> String {
        element(data.commerce.department)
    }

    mutating func productAdjective() -> String {
        element(data.commerce.productAdjective)
    }

    mutating func productMaterial() -> String {
        element(data.commerce.productMaterial)
    }

    mutating func product() -> String {
        element(data.commerce.product)
    }

    mutating func productName() -> String {
        "\(productAdjective()) \(productMaterial()) \(product())"
    }

    // MARK: - Hacker

    mutating func hackerAbbreviation() -> String {
        element(data.hacker.abbreviation)
    }

    mutating func hackerAdjective() -> String {
        element(data.hacker.adjective)
    }

    mutating func hackerNoun() -> String {
        element(data.hacker.noun)
    }

    mutating func hackerVerb() -> String {
        element(data.hacker.verb)
    }

    mutating func hackerIngverb() -> String {
        element(data.hacker.ingverb)
    }

    /// A phrase template with each `{{noun}}` and the rest filled with a fresh word.
    mutating func hackerPhrase() -> String {
        fill(element(data.hacker.phrase)) { faker, key in
            switch key {
            case "abbreviation": faker.hackerAbbreviation()
            case "adjective": faker.hackerAdjective()
            case "ingverb": faker.hackerIngverb()
            case "noun": faker.hackerNoun()
            case "verb": faker.hackerVerb()
            default: nil
            }
        }
    }

    // MARK: - Database

    mutating func databaseColumn() -> String {
        element(data.database.column)
    }

    mutating func databaseType() -> String {
        element(data.database.type)
    }

    mutating func databaseCollation() -> String {
        element(data.database.collation)
    }

    mutating func databaseEngine() -> String {
        element(data.database.engine)
    }

    // MARK: - Finance

    /// Eight digits.
    mutating func bankAccount() -> String {
        replaceSymbolWithNumber("########")
    }

    mutating func bankAccountName() -> String {
        "\(element(data.finance.accountType)) Account"
    }

    /// faker's `finance.mask()`: four digits.
    mutating func creditCardMask() -> String {
        replaceSymbolWithNumber("####")
    }

    /// faker's `finance.amount()`: from 0.00 to 1000.00.
    mutating func price() -> String {
        Self.fixedPoint(number(min: 0, max: 100_000), places: 2)
    }

    mutating func transactionType() -> String {
        element(data.finance.transactionType)
    }

    mutating func currencyCode() -> String {
        element(data.finance.currencies)?.code ?? ""
    }

    mutating func currencyName() -> String {
        element(data.finance.currencies)?.name ?? ""
    }

    /// faker draws until it finds a currency with a symbol, which is a uniform pick among those.
    mutating func currencySymbol() -> String {
        element(data.finance.currencies.filter { !$0.symbol.isEmpty })?.symbol ?? ""
    }

    /// faker 5.5.3's shape: `1` or `3`, then 24 to 33 base58 characters.
    mutating func bitcoinAddress() -> String {
        let length = number(min: 25, max: 34)
        var address = element(["1", "3"])
        for _ in 0..<(length - 1) {
            address.append(Self.base58[number(Self.base58.count - 1)])
        }
        return address
    }

    private static let base58 = Array("123456789abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ")

    /// faker's `finance.iban()`: a random country's format with a valid check number.
    mutating func iban() -> String {
        guard let format = element(data.iban.formats) else { return "" }
        var bban = ""
        var count = 0
        for part in format.bban {
            var remaining = part.count
            count += part.count
            while remaining > 0 {
                switch part.type {
                case "a":
                    bban += element(data.iban.alpha)
                case "c":
                    bban += number(100) < 80 ? String(number(9)) : element(data.iban.alpha)
                default:
                    if remaining >= 3, number(100) < 30 {
                        if boolean() {
                            bban += element(data.iban.pattern100)
                            remaining -= 2
                        } else {
                            bban += element(data.iban.pattern10)
                            remaining -= 1
                        }
                    } else {
                        bban += String(number(9))
                    }
                }
                remaining -= 1
            }
            bban = String(bban.prefix(count))
        }
        let checksum = 98 - Self.mod97(Self.ibanDigits(bban + format.country + "00"))
        return format.country + (checksum < 10 ? "0" : "") + String(checksum) + bban
    }

    /// Letters as their IBAN numbers (A is 10).
    static func ibanDigits(_ text: String) -> String {
        var digits = ""
        for scalar in text.uppercased().unicodeScalars {
            if (0x41...0x5A).contains(scalar.value) {
                digits += String(scalar.value - 55)
            } else {
                digits.unicodeScalars.append(scalar)
            }
        }
        return digits
    }

    static func mod97(_ digits: String) -> Int {
        var remainder = 0
        for character in digits {
            remainder = (remainder * 10 + (character.wholeNumberValue ?? 0)) % 97
        }
        return remainder
    }

    /// faker's `finance.bic()`: bank, country, location and an optional branch code.
    mutating func bic() -> String {
        let vowels = ["A", "E", "I", "O", "U"]
        let probability = number(100)
        var bic = replaceSymbols("???") + element(vowels) + element(data.iban.iso3166) + replaceSymbols("?") + "1"
        if probability < 10 {
            bic += replaceSymbols("?" + element(vowels) + "?")
        } else if probability < 40 {
            bic += replaceSymbols("###")
        }
        return bic
    }
}
