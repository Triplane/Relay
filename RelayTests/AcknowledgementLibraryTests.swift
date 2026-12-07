import CryptoKit
import Foundation
import Testing
@testable import Relay

/// The hand-maintained acknowledgements have to keep up with the project's dependencies, and the
/// parser has to understand every heading the generated license files write.
struct AcknowledgementLibraryTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    private static let rule = String(repeating: "=", count: 78)

    private func library() throws -> AcknowledgementLibrary {
        try #require(AcknowledgementLibrary.bundled)
    }

    private func document(_ headings: [String]...) -> String {
        headings.enumerated().map { index, heading in
            ([Self.rule] + heading + [Self.rule, "", "Text \(index)", ""]).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    @Test func parsesEveryHeadingForm() {
        let entries = AcknowledgementLibrary.parse(
            "Preamble\n\n" + document(
                ["@faker-js/faker 5.5.3 (MIT)", "Bundled in: relay-vendor-faker.js"],
                ["mime-db 1.21.0 (MIT), as bundled in @faker-js/faker 5.5.3 (lib/mimeTypes.js)"],
                ["User agent generator, as bundled in @faker-js/faker 5.5.3 (vendor/user-agent.js)"],
                ["postman-collection 5.3.1 (Apache-2.0): the variable list, LOCALES", "from lib/dynamic.js"],
                ["Kimbie (CC BY-SA 4.0)", "Note: Code theme"],
                ["Trademarks"]
            ),
            idPrefix: "test"
        )

        #expect(entries.map(\.name) == [
            "@faker-js/faker", "mime-db", "User agent generator", "postman-collection", "Kimbie", "Trademarks",
        ])
        #expect(entries.map(\.version) == ["5.5.3", "1.21.0", nil, "5.3.1", nil, nil])
        #expect(entries.map(\.license) == ["MIT", "MIT", nil, "Apache-2.0", "CC BY-SA 4.0", nil])
        #expect(entries.map(\.note) == [nil, nil, nil, nil, "Code theme", nil])
        #expect(entries.map(\.text) == (0..<6).map { "Text \($0)" })
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test func keepsARuleInsideALicenseAsText() {
        let text = [Self.rule, "Name (MIT)", Self.rule, "", "Before", "", Self.rule, "", "", "", "After"]
            .joined(separator: "\n")
        let entries = AcknowledgementLibrary.parse(text, idPrefix: "test")
        #expect(entries.count == 1)
        #expect(entries.first?.text.contains("After") == true)
    }

    @Test func everyBundledEntryHasText() throws {
        let library = try library()
        #expect(library.sections.count == 4)
        for section in library.sections {
            #expect(!section.entries.isEmpty, "\(section.title) is empty")
        }
        for entry in library.entries {
            #expect(!entry.name.isEmpty)
            #expect(!entry.text.isEmpty, "\(entry.name) has no text")
        }
        #expect(Set(library.entries.map(\.id)).count == library.entries.count)
    }

    /// A new package in `Package.resolved` fails here until it's credited.
    @Test func everySwiftPackageIsCredited() throws {
        struct Resolved: Decodable {
            struct Pin: Decodable {
                struct State: Decodable { let version: String? }
                let identity: String
                let state: State
            }
            let pins: [Pin]
        }

        let url = Self.repository
            .appendingPathComponent("Relay.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let resolved = try JSONDecoder().decode(Resolved.self, from: Data(contentsOf: url))
        let namesByPackage = ["sparkle": "Sparkle", "yams": "Yams"]
        let library = try library()

        for pin in resolved.pins {
            let name = try #require(namesByPackage[pin.identity], "Credit \(pin.identity) in the acknowledgements")
            let entry = try #require(library.entries.first { $0.name == name }, "\(name) isn't credited")
            if let version = pin.state.version {
                #expect(entry.version == version, "\(name) is credited at the wrong version")
            }
        }
    }

    @Test func vendoredHighlighterIsCreditedAtItsVersion() throws {
        let vendor = try String(
            contentsOf: Self.repository.appendingPathComponent("ThirdParty/HighlighterSwift/VENDOR.md"),
            encoding: .utf8
        )
        let library = try library()
        let highlighter = try #require(library.entries.first { $0.name == "HighlighterSwift" })
        let version = try #require(highlighter.version)
        #expect(vendor.contains("HighlighterSwift](https://github.com/smittytone/HighlighterSwift) \(version)"))

        let engine = try String(
            contentsOf: Self.repository
                .appendingPathComponent("ThirdParty/HighlighterSwift/Sources/Assets/highlight.min.js"),
            encoding: .utf8
        )
        let highlightJS = try #require(library.entries.first { $0.name == "highlight.js" })
        #expect(engine.prefix(200).contains("Highlight.js v\(try #require(highlightJS.version)) "))
    }

    /// The credit names the commit `VENDOR.md` records, and the vendored files are the ones it lists.
    @Test func vendoredBorderBeamKitIsCredited() throws {
        let directory = Self.repository.appendingPathComponent("ThirdParty/BorderBeamKit")
        let vendor = try String(contentsOf: directory.appendingPathComponent("VENDOR.md"), encoding: .utf8)
        let commit = try #require(vendor.firstMatch(of: /Libraries\.dev\]\([^)]*\)\s+at\s+`([0-9a-f]{40})`/)?.output.1)

        let entry = try #require(try library().entries.first { $0.name == "BorderBeamKit" })
        #expect(entry.note == "Vendored from Libraries.dev at \(commit.prefix(7))")
        let license = try String(contentsOf: directory.appendingPathComponent("LICENSE"), encoding: .utf8)
        #expect(entry.text.contains("Copyright (c) 2026 Jakub Antalik"))
        #expect(license.contains("Copyright (c) 2026 Jakub Antalik"))

        let listed = vendor.matches(of: /(?m)^([0-9a-f]{64})  (\S.*)$/).map { (path: String($0.output.2), hash: String($0.output.1)) }
        #expect(!listed.isEmpty)
        for file in listed {
            let data = try Data(contentsOf: directory.appendingPathComponent(file.path))
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(hash == file.hash, "\(file.path) differs from VENDOR.md; record the change there")
        }
    }

    @Test func bundledScriptLibrariesAreListed() throws {
        let names = Set(try library().entries.map(\.name))
        for name in ["chai", "lodash", "crypto-js", "moment", "uuid", "ajv", "xml2js", "cheerio", "@faker-js/faker"] {
            #expect(names.contains(name), "\(name) is missing")
        }
    }

    /// Every code theme with attribution terms of its own is credited by name.
    @Test func shareAlikeCodeThemesAreCredited() throws {
        let styles = Self.repository.appendingPathComponent("ThirdParty/HighlighterSwift/Sources/Assets/styles")
        let shareAlike = try FileManager.default.contentsOfDirectory(at: styles, includingPropertiesForKeys: nil)
            .filter { url in
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                return text.range(of: "creative ?commons", options: [.regularExpression, .caseInsensitive]) != nil
            }
            .map { $0.deletingPathExtension().lastPathComponent }

        let credited = try library().entries.map { $0.name.lowercased() }
        for style in shareAlike {
            let family = String(style.split(separator: "-").first ?? "")
            #expect(credited.contains(family), "\(style) needs an entry under Artwork and Themes")
        }
    }
}
