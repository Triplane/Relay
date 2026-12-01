import XCTest

final class RelayUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testImportCurlValidatesPreviewsAndCreatesDraft() throws {
        let app = XCUIApplication.skippingOnboarding()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))

        app.openImportMenuItem("cURL Command…")

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("curl")

        let error = app.descendants(matching: .any)["curl-import-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["Import"].isEnabled)

        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("curl -L https://example.com/items")

        // `-L` produces a warning, so an enabled Import button verifies that
        // the valid preview state remains actionable despite that warning.
        let importButton = app.buttons["Import"]
        XCTAssertTrue(importButton.isEnabled)
        importButton.click()

        XCTAssertFalse(editor.waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["example.com/items"].waitForExistence(timeout: 3))
    }

    /// Checks parsing and the preview, then cancels so the test doesn't add a workspace to the
    /// user's data.
    @MainActor
    func testImportOpenAPIFromPastePreviewsSpec() throws {
        let app = XCUIApplication.skippingOnboarding()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))

        app.openImportMenuItem("OpenAPI Spec…")

        let pasteTab = app.sheets.firstMatch.buttons["Paste"]
        XCTAssertTrue(pasteTab.waitForExistence(timeout: 3))
        pasteTab.click()

        let editor = app.descendants(matching: .any)["openapi-import-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(#"{"swagger": "2.0", "paths": {}}"#)

        let error = app.descendants(matching: .any)["openapi-import-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["openapi-import-confirm"].isEnabled)

        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(#"{"openapi": "3.0.0", "info": {"title": "UI Test API", "version": "1"}, "paths": {"/items": {"get": {"summary": "List items"}}}}"#)

        XCTAssertTrue(app.staticTexts["UI Test API"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["List items"].exists)
        XCTAssertTrue(app.buttons["openapi-import-confirm"].isEnabled)

        app.buttons["openapi-import-cancel"].click()
        XCTAssertFalse(editor.waitForExistence(timeout: 2))
    }

    /// The Postman importer previews a collection. Cancels so no workspace is added.
    @MainActor
    func testImportPostmanFromPastePreviewsCollection() throws {
        let app = XCUIApplication.skippingOnboarding()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))

        app.openImportMenuItem("Postman Collection…")

        let pasteTab = app.sheets.firstMatch.buttons["Paste"]
        XCTAssertTrue(pasteTab.waitForExistence(timeout: 3))
        pasteTab.click()

        let editor = app.descendants(matching: .any)["openapi-import-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(#"{"info": {"name": "UI Test Collection", "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"}, "item": [{"name": "Orders", "item": [{"name": "List orders", "request": {"method": "GET", "url": "https://example.com/orders"}}]}]}"#)

        XCTAssertTrue(app.staticTexts["UI Test Collection"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["List orders"].exists)
        XCTAssertTrue(app.buttons["openapi-import-confirm"].isEnabled)

        app.buttons["openapi-import-cancel"].click()
        XCTAssertFalse(editor.waitForExistence(timeout: 2))
    }
}

private extension XCUIApplication {
    /// Relay with first-launch onboarding marked as done, so its sheet doesn't cover the window.
    static func skippingOnboarding() -> XCUIApplication {
        let app = XCUIApplication()
        // `-RelayUITesting` keeps the app in a temporary folder with in-memory keys.
        app.launchArguments += ["-hasCompletedOnboarding", "YES", "-RelayUITesting"]
        return app
    }

    /// Chooses an item from File → Import.
    @MainActor
    func openImportMenuItem(_ title: String) {
        menuBars.menuBarItems["File"].click()
        let importMenu = menuBars.menuItems["Import"]
        XCTAssertTrue(importMenu.waitForExistence(timeout: 3))
        importMenu.hover()
        let item = importMenu.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.click()
    }
}
