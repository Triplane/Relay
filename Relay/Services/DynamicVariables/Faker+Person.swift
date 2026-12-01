import Foundation

// faker's name, address and phone modules.
nonisolated extension Faker {
    // MARK: - Name

    mutating func firstName() -> String {
        element(data.name.firstName)
    }

    /// 0 for male, 1 for female: the English data's gendered lists, as `findName` uses them.
    mutating func firstName(gender: Int) -> String {
        element(gender == 0 ? data.name.maleFirstName : data.name.femaleFirstName)
    }

    mutating func lastName() -> String {
        element(data.name.lastName)
    }

    mutating func namePrefix() -> String {
        element(data.name.prefix)
    }

    mutating func nameSuffix() -> String {
        element(data.name.suffix)
    }

    /// faker's `name.findName`: one in nine names has a prefix, one in nine a suffix.
    mutating func fullName() -> String {
        let format = number(8)
        let gender = number(1)
        let first = firstName(gender: gender)
        let last = lastName()
        if format == 0 {
            let prefix = namePrefix()
            if !prefix.isEmpty { return "\(prefix) \(first) \(last)" }
        }
        if format <= 1 {
            let suffix = nameSuffix()
            if !suffix.isEmpty { return "\(first) \(last) \(suffix)" }
        }
        return "\(first) \(last)"
    }

    mutating func jobDescriptor() -> String {
        element(data.name.jobDescriptor)
    }

    mutating func jobArea() -> String {
        element(data.name.jobArea)
    }

    mutating func jobType() -> String {
        element(data.name.jobType)
    }

    mutating func jobTitle() -> String {
        "\(jobDescriptor()) \(jobArea()) \(jobType())"
    }

    // MARK: - Address

    /// faker's `address.city`, with the English data's city names as a fifth format.
    mutating func city() -> String {
        switch number(4) {
        case 0: "\(element(data.address.cityPrefix)) \(firstName())\(element(data.address.citySuffix))"
        case 1: "\(element(data.address.cityPrefix)) \(firstName())"
        case 2: "\(firstName())\(element(data.address.citySuffix))"
        case 3: "\(lastName())\(element(data.address.citySuffix))"
        default: element(data.address.cityName)
        }
    }

    mutating func streetSuffix() -> String {
        element(data.address.streetSuffix)
    }

    mutating func streetName() -> String {
        var suffix = streetSuffix()
        if !suffix.isEmpty { suffix = " " + suffix }
        return (number(1) == 0 ? lastName() : firstName()) + suffix
    }

    mutating func streetAddress() -> String {
        let building = ["#####", "####", "###"][number(2)]
        return "\(replaceSymbolWithNumber(building)) \(streetName())"
    }

    mutating func county() -> String {
        element(data.address.county)
    }

    mutating func country() -> String {
        element(data.address.country)
    }

    mutating func countryCode() -> String {
        element(data.address.countryCode)
    }

    mutating func state() -> String {
        element(data.address.state)
    }

    /// From -90 to 90, to four decimal places.
    mutating func latitude() -> String {
        Self.fixedPoint(number(min: -900_000, max: 900_000), places: 4)
    }

    /// From -180 to 180, to four decimal places.
    mutating func longitude() -> String {
        Self.fixedPoint(number(min: -1_800_000, max: 1_800_000), places: 4)
    }

    // MARK: - Phone

    /// faker's `phone.phoneNumberFormat(0)`: `!##-!##-####` in the English data.
    mutating func phoneNumber() -> String {
        replaceSymbolWithNumber(data.phone.format)
    }
}
