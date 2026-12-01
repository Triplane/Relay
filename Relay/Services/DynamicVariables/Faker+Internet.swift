import Foundation

// faker's internet module, including its vendored user agent generator.
nonisolated extension Faker {
    mutating func email() -> String {
        let provider = element(data.internet.freeEmail)
        return Self.slugify(userName()) + "@" + provider
    }

    mutating func exampleEmail() -> String {
        let provider = element(data.internet.exampleEmail)
        return Self.slugify(userName()) + "@" + provider
    }

    mutating func userName() -> String {
        let first = firstName()
        let last = lastName()
        let name = switch number(2) {
        case 0: "\(first)\(number(99))"
        case 1: "\(first)\(element([".", "_"]))\(last)"
        default: "\(first)\(element([".", "_"]))\(last)\(number(99))"
        }
        return name.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: " ", with: "")
    }

    mutating func internetProtocol() -> String {
        element(["http", "https"])
    }

    mutating func url() -> String {
        "\(internetProtocol())://\(domainName())"
    }

    mutating func domainName() -> String {
        "\(domainWord()).\(domainSuffix())"
    }

    mutating func domainSuffix() -> String {
        element(data.internet.domainSuffix)
    }

    /// A first name in lowercase, without characters a host name can't have.
    mutating func domainWord() -> String {
        String(firstName().filter { !#"\~#&*{}/:<>?|"'"#.contains($0) }).lowercased()
    }

    mutating func ipv4() -> String {
        (0..<4).map { _ in String(number(255)) }.joined(separator: ".")
    }

    mutating func ipv6() -> String {
        (0..<8).map { _ in
            String((0..<4).map { _ in Self.hexDigits[number(15)] })
        }.joined(separator: ":")
    }

    private static let hexDigits = Array("0123456789abcdef")

    mutating func macAddress() -> String {
        var mac = ""
        for index in 0..<12 {
            mac += String(number(15), radix: 16)
            if index % 2 == 1, index != 11 { mac += ":" }
        }
        return mac
    }

    /// faker's `internet.color()` mixed with black, as Postman calls it: each channel is half of a
    /// number from 0 to 256.
    mutating func hexColor() -> String {
        "#" + (0..<3).map { _ in
            let channel = String(number(256) / 2, radix: 16)
            return channel.count == 1 ? "0" + channel : channel
        }.joined()
    }

    /// faker's `internet.password()`: 15 characters, each a printable ASCII character drawn until
    /// it matches `\w`.
    mutating func password() -> String {
        var password = ""
        while password.count < 15 {
            let code = UInt8(number(94) + 33)
            switch code {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F:
                password.append(Character(Unicode.Scalar(code)))
            default:
                continue
            }
        }
        return password
    }

    // MARK: - User agent

    /// faker's vendored `user-agent.js`: a browser by its share at the time, then an OS by that
    /// browser's share, then version numbers in plausible ranges.
    mutating func userAgent() -> String {
        let browser = weighted([
            ("chrome", 0.45132810566),
            ("iexplorer", 0.27477061836),
            ("firefox", 0.19384170608),
            ("safari", 0.06186781118),
            ("opera", 0.01574236955)
        ])
        let arch = switch browser {
        case "chrome": weighted([("win", 0.89), ("mac", 0.09), ("lin", 0.02)])
        case "firefox": weighted([("win", 0.83), ("mac", 0.16), ("lin", 0.01)])
        case "opera": weighted([("win", 0.91), ("mac", 0.03), ("lin", 0.06)])
        case "safari": weighted([("win", 0.04), ("mac", 0.96)])
        default: "win"
        }
        switch browser {
        case "firefox": return firefoxUserAgent(arch)
        case "iexplorer": return internetExplorerUserAgent()
        case "opera": return operaUserAgent(arch)
        case "safari": return safariUserAgent(arch)
        default: return chromeUserAgent(arch)
        }
    }

    /// `rnd(object)`: a key, weighted by the probabilities, compared with a draw of 0 to 100 / 100.
    private mutating func weighted(_ weights: [(String, Double)]) -> String {
        let draw = Double(number(100)) / 100
        var lower = 0.0
        var chosen = ""
        for (key, weight) in weights {
            let upper = weight + lower
            chosen = key
            if draw >= lower, draw <= upper { break }
            lower += weight
        }
        return chosen
    }

    private mutating func userAgentLanguage() -> String {
        element(Self.userAgentLanguages)
    }

    private static let userAgentLanguages = [
        "AB", "AF", "AN", "AR", "AS", "AZ", "BE", "BG", "BN", "BO", "BR", "BS", "CA", "CE", "CO", "CS",
        "CU", "CY", "DA", "DE", "EL", "EN", "EO", "ES", "ET", "EU", "FA", "FI", "FJ", "FO", "FR", "FY",
        "GA", "GD", "GL", "GV", "HE", "HI", "HR", "HT", "HU", "HY", "ID", "IS", "IT", "JA", "JV", "KA",
        "KG", "KO", "KU", "KW", "KY", "LA", "LB", "LI", "LN", "LT", "LV", "MG", "MK", "MN", "MO", "MS",
        "MT", "MY", "NB", "NE", "NL", "NN", "NO", "OC", "PL", "PT", "RM", "RO", "RU", "SC", "SE", "SK",
        "SL", "SO", "SQ", "SR", "SV", "SW", "TK", "TR", "TY", "UK", "UR", "UZ", "VI", "VO", "YI", "ZH"
    ]

    private mutating func userAgentProcessor(_ arch: String) -> String {
        switch arch {
        case "lin": element(["i686", "x86_64"])
        case "mac": weighted([("Intel", 0.48), ("PPC", 0.01), ("U; Intel", 0.48), ("U; PPC", 0.01)])
        default: element(["", "WOW64", "Win64; x64"])
        }
    }

    private mutating func revision(_ dots: Int) -> String {
        (0..<dots).map { _ in ".\(number(9))" }.joined()
    }

    private mutating func netVersion() -> String {
        [number(min: 1, max: 4), number(9), number(min: 10000, max: 99999), number(9)].map(String.init).joined(separator: ".")
    }

    private mutating func ntVersion() -> String {
        "\(number(min: 5, max: 6)).\(number(3))"
    }

    private mutating func tridentVersion() -> String {
        "\(number(min: 3, max: 7)).\(number(1))"
    }

    private mutating func osxVersion(_ delimiter: String = ".") -> String {
        ["10", String(number(min: 5, max: 10)), String(number(9))].joined(separator: delimiter)
    }

    private mutating func chromeVersion() -> String {
        "\(number(min: 13, max: 39)).0.\(number(min: 800, max: 899)).0"
    }

    private mutating func prestoVersion() -> String {
        "2.9.\(number(min: 160, max: 190))"
    }

    private mutating func presto2Version() -> String {
        "\(number(min: 10, max: 12)).00"
    }

    private mutating func safariVersion() -> String {
        "\(number(min: 531, max: 538)).\(number(2)).\(number(2))"
    }

    private mutating func firefoxUserAgent(_ arch: String) -> String {
        let version = "\(number(min: 5, max: 15))\(revision(2))"
        let gecko = "Gecko/20100101 Firefox/" + version
        let processor = userAgentProcessor(arch)
        let os = switch arch {
        case "win": "(Windows NT \(ntVersion())" + (processor.isEmpty ? "" : "; " + processor)
        case "mac": "(Macintosh; \(processor) Mac OS X \(osxVersion())"
        default: "(X11; Linux \(processor)"
        }
        return "Mozilla/5.0 \(os); rv:\(version.dropLast(2))) \(gecko)"
    }

    private mutating func internetExplorerUserAgent() -> String {
        let version = number(min: 7, max: 11)
        if version >= 11 {
            return "Mozilla/5.0 (Windows NT 6.\(number(min: 1, max: 3)); Trident/7.0; \(element(["Touch; ", ""]))rv:11.0) like Gecko"
        }
        let net = number(1) == 1 ? "; .NET CLR " + netVersion() : ""
        return "Mozilla/5.0 (compatible; MSIE \(version).0; Windows NT \(ntVersion()); Trident/\(tridentVersion())\(net))"
    }

    private mutating func operaUserAgent(_ arch: String) -> String {
        let presto = " Presto/\(prestoVersion()) Version/\(presto2Version()))"
        let os = switch arch {
        case "win": "(Windows NT \(ntVersion()); U; \(userAgentLanguage())\(presto)"
        case "lin": "(X11; Linux \(userAgentProcessor(arch)); U; \(userAgentLanguage())\(presto)"
        default: "(Macintosh; Intel Mac OS X \(osxVersion()) U; \(userAgentLanguage()) Presto/\(prestoVersion()) Version/\(presto2Version()))"
        }
        return "Opera/\(number(min: 9, max: 14)).\(number(99)) \(os)"
    }

    private mutating func safariUserAgent(_ arch: String) -> String {
        let safari = safariVersion()
        let version = "\(number(min: 4, max: 7)).\(number(1)).\(number(10))"
        let os = arch == "mac"
            ? "(Macintosh; \(userAgentProcessor("mac")) Mac OS X \(osxVersion("_")) rv:\(number(min: 2, max: 6)).0; \(userAgentLanguage())) "
            : "(Windows; U; Windows NT \(ntVersion()))"
        return "Mozilla/5.0 \(os)AppleWebKit/\(safari) (KHTML, like Gecko) Version/\(version) Safari/\(safari)"
    }

    private mutating func chromeUserAgent(_ arch: String) -> String {
        let safari = safariVersion()
        let os = switch arch {
        case "mac": "(Macintosh; \(userAgentProcessor("mac")) Mac OS X \(osxVersion("_"))) "
        case "win": "(Windows; U; Windows NT \(ntVersion()))"
        default: "(X11; Linux \(userAgentProcessor(arch))"
        }
        return "Mozilla/5.0 \(os) AppleWebKit/\(safari) (KHTML, like Gecko) Chrome/\(chromeVersion()) Safari/\(safari)"
    }
}
