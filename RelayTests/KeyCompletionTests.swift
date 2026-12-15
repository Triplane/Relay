import AppKit
import Testing
@testable import Relay

@MainActor
struct KeyCompletionConfigurationTests {
    private let configuration = KeyCompletionConfiguration.commonRequestHeaders

    @Test func emptyQueryReturnsAlphabetizedCatalogMinusUsedKeys() {
        let suggestions = configuration.suggestions(
            for: "",
            excluding: ["authorization", "CONTENT-TYPE"]
        )

        #expect(suggestions.first == "Accept")
        #expect(!suggestions.contains("Authorization"))
        #expect(!suggestions.contains("Content-Type"))
        #expect(suggestions == suggestions.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        })
    }

    @Test func matchingIsCaseInsensitiveAndRanksPrefixesBeforeSubstrings() {
        let configuration = KeyCompletionConfiguration(
            candidates: ["X-Request-ID", "Request-ID", "Request-Context"]
        )

        #expect(configuration.suggestions(for: "REQUEST", excluding: []) == [
            "Request-Context",
            "Request-ID",
            "X-Request-ID"
        ])
    }

    @Test func substringMatchingFindsHeaderNamesBeyondTheirPrefix() {
        #expect(configuration.suggestions(for: "agent", excluding: []) == ["User-Agent"])
    }

    @Test func canonicalExactMatchIsSuppressedButDifferentCasingIsOffered() {
        #expect(configuration.suggestions(for: "Content-Type", excluding: []).isEmpty)
        #expect(configuration.suggestions(for: "content-type", excluding: []) == ["Content-Type"])
    }

    @Test func usedKeysAreExcludedCaseInsensitively() {
        let suggestions = configuration.suggestions(
            for: "x-",
            excluding: ["x-api-key", "X-REQUEST-ID"]
        )

        #expect(!suggestions.contains("X-API-Key"))
        #expect(!suggestions.contains("X-Request-ID"))
        #expect(suggestions.contains("X-Correlation-ID"))
    }
}

@MainActor
struct HeaderValueCompletionConfigurationTests {
    private let configuration = HeaderValueCompletionConfiguration.commonHeaderValues

    private func insertionTexts(_ suggestions: [KeyCompletionSuggestion]) -> [String] {
        suggestions.map(\.insertionText)
    }

    @Test func emptyQueryReturnsCuratedOrderMostCommonFirst() {
        let suggestions = configuration.suggestions(forHeaderKey: "Content-Type", query: "")

        #expect(suggestions.first?.insertionText == "application/json")
        #expect(insertionTexts(suggestions) == [
            "application/json",
            "application/x-www-form-urlencoded",
            "multipart/form-data",
            "text/plain",
            "text/html",
            "application/xml",
            "text/xml",
            "application/octet-stream"
        ])
        #expect(suggestions.allSatisfy { $0.displayText == $0.insertionText })
    }

    @Test func headerKeyLookupIsCaseInsensitive() {
        #expect(
            configuration.suggestions(forHeaderKey: "content-type", query: "")
                == configuration.suggestions(forHeaderKey: "Content-Type", query: "")
        )
    }

    @Test func prefixFilteringPreservesCuratedOrder() {
        #expect(insertionTexts(configuration.suggestions(forHeaderKey: "Content-Type", query: "appl")) == [
            "application/json",
            "application/x-www-form-urlencoded",
            "application/xml",
            "application/octet-stream"
        ])
    }

    @Test func prefixMatchesRankAheadOfSubstringMatches() {
        #expect(insertionTexts(configuration.suggestions(forHeaderKey: "Accept", query: "text")) == [
            "text/plain",
            "text/html"
        ])
    }

    @Test func unknownHeaderKeyReturnsNoSuggestions() {
        #expect(configuration.suggestions(forHeaderKey: "X-Custom", query: "").isEmpty)
        #expect(configuration.suggestions(forHeaderKey: "X-Custom", query: "app").isEmpty)
    }

    @Test func exactMatchQueryIsSuppressed() {
        let suggestions = configuration.suggestions(
            forHeaderKey: "Content-Type",
            query: "application/json"
        )

        #expect(!suggestions.contains { $0.insertionText == "application/json" })
    }

    @Test func acceptCharsetReturnsCompactCuratedCatalog() {
        #expect(insertionTexts(configuration.suggestions(forHeaderKey: "Accept-Charset", query: "")) == [
            "utf-8",
            "iso-8859-1",
            "us-ascii",
            "*"
        ])
    }

    @Test func acceptLanguageReturnsCommonCuratedCatalog() {
        #expect(insertionTexts(configuration.suggestions(forHeaderKey: "Accept-Language", query: "")) == [
            "en-US,en;q=0.9",
            "en-GB,en;q=0.9",
            "en",
            "es-ES,es;q=0.9",
            "fr-FR,fr;q=0.9",
            "de-DE,de;q=0.9",
            "ja-JP,ja;q=0.9",
            "zh-CN,zh;q=0.9"
        ])
    }

    @Test func userAgentCatalogHasReadableLabelsAndFullInsertionValues() {
        let suggestions = configuration.suggestions(forHeaderKey: "User-Agent", query: "")

        #expect(suggestions == [
            KeyCompletionSuggestion(
                displayText: "Chrome — macOS",
                insertionText: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
            ),
            KeyCompletionSuggestion(
                displayText: "Chrome — Windows",
                insertionText: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
            ),
            KeyCompletionSuggestion(
                displayText: "Safari — macOS",
                insertionText: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
            ),
            KeyCompletionSuggestion(
                displayText: "Edge — Windows",
                insertionText: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36 Edg/152.0.0.0"
            ),
            KeyCompletionSuggestion(
                displayText: "Firefox — macOS",
                insertionText: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:154.0) Gecko/20100101 Firefox/154.0"
            ),
            KeyCompletionSuggestion(
                displayText: "Firefox — Windows",
                insertionText: "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:154.0) Gecko/20100101 Firefox/154.0"
            ),
            KeyCompletionSuggestion(displayText: "curl", insertionText: "curl/8.22.0"),
            KeyCompletionSuggestion(displayText: "Postman", insertionText: "PostmanRuntime/7.56.1"),
            KeyCompletionSuggestion(
                displayText: "Googlebot",
                insertionText: "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
            )
        ])
    }

    @Test func userAgentFilteringMatchesDisplayLabelsAndRawValues() {
        let edgeMatches = configuration.suggestions(forHeaderKey: "User-Agent", query: "edge")
        let postmanMatches = configuration.suggestions(forHeaderKey: "User-Agent", query: "PostmanRuntime")

        #expect(edgeMatches.map(\.displayText) == ["Edge — Windows"])
        #expect(edgeMatches.first?.insertionText.contains("Edg/152.0.0.0") == true)
        #expect(postmanMatches.map(\.displayText) == ["Postman"])
    }
}

struct KeyCompletionScrollPositionTests {
    @Test func scrollsPastTheBottomEdgeByTheRequestedPadding() {
        let originY = KeyCompletionScrollPosition.originY(
            revealing: CGRect(x: 0, y: 90, width: 200, height: 24),
            within: CGRect(x: 0, y: 0, width: 200, height: 100),
            contentHeight: 200,
            padding: 5
        )

        #expect(originY == 19)
    }

    @Test func scrollsPastTheTopEdgeWithoutExceedingTheContentStart() {
        let originY = KeyCompletionScrollPosition.originY(
            revealing: CGRect(x: 0, y: 5, width: 200, height: 24),
            within: CGRect(x: 0, y: 20, width: 200, height: 100),
            contentHeight: 200,
            padding: 5
        )

        #expect(originY == 0)
    }

    @Test func leavesComfortablyVisibleRowsInPlace() {
        let originY = KeyCompletionScrollPosition.originY(
            revealing: CGRect(x: 0, y: 30, width: 200, height: 24),
            within: CGRect(x: 0, y: 10, width: 200, height: 100),
            contentHeight: 200,
            padding: 5
        )

        #expect(originY == 10)
    }
}

struct KeyCompletionPanelPlacementTests {
    @Test func placesThePanelFlushWithTheLeadingEdgeAndEightPointsBelow() {
        let anchor = CGRect(x: 100, y: 400, width: 220, height: 30)
        let panelSize = CGSize(width: 240, height: 200)

        let origin = KeyCompletionPanelPlacement.origin(
            for: panelSize,
            relativeTo: anchor,
            within: CGRect(x: 0, y: 0, width: 1000, height: 800),
            gap: 8
        )

        #expect(origin.x == anchor.minX)
        #expect(origin.y == anchor.minY - panelSize.height - 8)
    }

    @Test func placesThePanelEightPointsAboveWhenThereIsNoRoomBelow() {
        let anchor = CGRect(x: 100, y: 50, width: 220, height: 30)

        let origin = KeyCompletionPanelPlacement.origin(
            for: CGSize(width: 240, height: 200),
            relativeTo: anchor,
            within: CGRect(x: 0, y: 0, width: 1000, height: 800),
            gap: 8
        )

        #expect(origin.x == anchor.minX)
        #expect(origin.y == anchor.maxY + 8)
    }

    @Test func aPanelPreferringAboveGoesBelowOnlyWithoutRoomAbove() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 240, height: 200)

        let roomAbove = CGRect(x: 100, y: 400, width: 0, height: 30)
        let above = KeyCompletionPanelPlacement.origin(for: size, relativeTo: roomAbove, within: screen, gap: 2, preferringAbove: true)
        #expect(above.y == roomAbove.maxY + 2)

        let nearTop = CGRect(x: 100, y: 700, width: 0, height: 30)
        let below = KeyCompletionPanelPlacement.origin(for: size, relativeTo: nearTop, within: screen, gap: 2, preferringAbove: true)
        #expect(below.y == nearTop.minY - size.height - 2)
    }
}

@MainActor
struct KeyCompletionPanelTests {
    @Test func verticalPaddingIsPartOfTheScrollableTableContent() {
        let panel = KeyCompletionPanel()
        let tableView = NSTableView()
        panel.update(suggestions: ["Accept", "Authorization"].map(KeyCompletionSuggestion.init))

        #expect(panel.numberOfRows(in: tableView) == 4)
        #expect(!panel.tableView(tableView, shouldSelectRow: 0))
        #expect(panel.tableView(tableView, shouldSelectRow: 1))
        #expect(!panel.tableView(tableView, shouldSelectRow: 3))
        #expect(panel.tableView(tableView, heightOfRow: 0) < panel.tableView(tableView, heightOfRow: 1))
        #expect(panel.tableView(tableView, heightOfRow: 0) == panel.tableView(tableView, heightOfRow: 3))
    }

    @Test func panelTracksTheOwningWindowAppearance() throws {
        let panel = KeyCompletionPanel()
        let lightAppearance = try #require(NSAppearance(named: .aqua))
        let darkAppearance = try #require(NSAppearance(named: .darkAqua))

        panel.follow(lightAppearance)
        #expect(panel.appearance?.bestMatch(from: [.aqua, .darkAqua]) == .aqua)

        panel.follow(darkAppearance)
        #expect(panel.appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }

    @Test func panelDoesNotTakeKeyboardFocusFromTheTextField() {
        let panel = KeyCompletionPanel()

        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey)
    }

    /// As a child window it moves with its window; attaching resets a child's level, so the panel
    /// sets its own again.
    @Test func panelShowsAsAChildWindowAtThePopUpMenuLevel() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let panel = KeyCompletionPanel()
        panel.update(suggestions: ["Accept", "Authorization"].map(KeyCompletionSuggestion.init))
        panel.show(
            anchoredTo: CGRect(x: 250, y: 400, width: 0, height: 16),
            in: window,
            appearance: try #require(NSAppearance(named: .aqua)),
            width: 240,
            gap: 2
        )

        #expect(panel.parent === window)
        #expect(panel.level == .popUpMenu)
        #expect(panel.frame.maxY == 398)

        panel.dismiss()
        #expect(panel.parent == nil)
        #expect(window.childWindows?.isEmpty ?? true)
    }

    @Test func updatingSuggestionsSelectsTheFirstWithoutMutatingInput() {
        let panel = KeyCompletionPanel()
        panel.update(suggestions: ["Content-Length", "Content-Type"].map(KeyCompletionSuggestion.init))

        #expect(panel.selectedSuggestion?.insertionText == "Content-Length")
    }

    @Test func panelDisplaysTheLabelWhileRetainingTheInsertionText() throws {
        let panel = KeyCompletionPanel()
        let tableView = NSTableView()
        let suggestion = KeyCompletionSuggestion(
            displayText: "Edge — Windows",
            insertionText: "Mozilla/5.0 Edg/152.0.0.0"
        )
        panel.update(suggestions: [suggestion])

        let cell = try #require(panel.tableView(tableView, viewFor: nil, row: 1) as? NSTableCellView)
        #expect(cell.textField?.stringValue == "Edge — Windows")
        #expect(panel.selectedSuggestion?.insertionText == "Mozilla/5.0 Edg/152.0.0.0")
    }

    @Test func keyboardSelectionMovesWithinBounds() {
        let panel = KeyCompletionPanel()
        panel.update(
            suggestions: ["Accept", "Authorization", "Cache-Control"].map(KeyCompletionSuggestion.init)
        )

        panel.selectNext()
        #expect(panel.selectedSuggestion?.insertionText == "Authorization")
        panel.selectNext()
        panel.selectNext()
        #expect(panel.selectedSuggestion?.insertionText == "Cache-Control")

        panel.selectPrevious()
        #expect(panel.selectedSuggestion?.insertionText == "Authorization")
        panel.selectPrevious()
        panel.selectPrevious()
        #expect(panel.selectedSuggestion?.insertionText == "Accept")
    }

    @Test func emptySuggestionsHaveNoSelection() {
        let panel = KeyCompletionPanel()
        panel.update(suggestions: [KeyCompletionSuggestion("Accept")])
        panel.update(suggestions: [])

        #expect(panel.selectedSuggestion == nil)
    }
}
