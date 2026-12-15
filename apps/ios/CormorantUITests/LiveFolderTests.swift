import CormorantTestSupport
import XCTest

/// Live folders end to end, against the pretend GitHub (`-liveFoldersDemo`): the Pull Requests tile
/// in the switcher's pin row opens its panel of pull requests, and its ⋯ menu's Live Folder Settings
/// opens Settings › Live Folders. What the rows and Settings say is CormorantKit's
/// LiveFolderWordingTests; refreshing, hiding and signing in are its LiveFolderServiceTests.
@MainActor
final class LiveFolderTests: UITestCase {
    private static let page = """
        <!doctype html>
        <meta name="viewport" content="width=device-width">
        <title>Start</title>
        <h1>Start</h1>
        """

    func testTileOpensPanelThenSettings() throws {
        let server = try FixtureServer(html: Self.page)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-liveFoldersDemo", "-uiTestingOpen", server.url.appending(path: "start").absoluteString]
        app.launch()
        XCTAssertTrue(app.webViews.staticTexts["Start"].firstMatch.appears(within: Ceiling.load), "the page didn't load")

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tabs, '")).firstMatch.tapWhenSettled()
        let tile = app.buttons["LiveFolderTile"].firstMatch
        XCTAssertTrue(tile.appears(within: Ceiling.ui), "no live folder tile in the pin row")
        XCTAssertEqual(tile.label, "Pull Requests")
        tile.tapWhenSettled()

        let panel = app.descendants(matching: .any).matching(identifier: "LiveFolderPanel").firstMatch
        XCTAssertTrue(panel.appears(within: Ceiling.ui), "the tile didn't open its panel")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'LiveFolderRow' AND label == 'Shall: fee tiers'")).firstMatch
        XCTAssertTrue(row.appears(within: Ceiling.ui), "no pull request row in the panel")
        XCTAssertEqual(row.value as? String, "Open pull request, octo-org/shall #645, Waiting on your review, Checks passed")

        // A menu's items: pressed and dragged onto, which the iOS 27 simulator takes where a tap isn't
        // (see CLAUDE.md). XCTest's animation wait is off while the menu is up.
        app.buttons["LiveFolderPanelMenu"].tapWhenSettled()
        let settings = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Live Folder Settings'"))
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d",
                                  XCUIElement.ElementType.cell.rawValue, XCUIElement.ElementType.button.rawValue))
            .firstMatch
        app.waitsForAnimations = false
        XCTAssertTrue(settings.appears(within: Ceiling.ui), "no Live Folder Settings in the ⋯ menu")
        XCTAssertTrue(waitUntil(Ceiling.ui) { settings.isHittable }, "Live Folder Settings isn't hittable")
        settings.settledFrame()
        settings.press(forDuration: 0.3, thenDragTo: settings)
        app.waitsForAnimations = true

        XCTAssertTrue(app.navigationBars["Live Folders"].appears(within: Ceiling.ui), "Settings › Live Folders didn't open")
        let level = app.buttons["SettingLevelPicker"].firstMatch
        XCTAssertTrue(level.appears(within: Ceiling.ui), "no level pill in the nav bar")
        XCTAssertEqual(level.value as? String, "Everywhere")
        withExtendedLifetime(server) {}
    }

    /// The demo's stack (two of its pull requests in the folder) is one group: a tap on its header
    /// closes it, another opens it. What it holds and says is CormorantKit's LiveFolderStacksTests.
    func testStackGroupClosesAndOpens() throws {
        let server = try FixtureServer(html: Self.page)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-liveFoldersDemo", "-uiTestingOpen", server.url.appending(path: "start").absoluteString]
        app.launch()
        XCTAssertTrue(app.webViews.staticTexts["Start"].firstMatch.appears(within: Ceiling.load), "the page didn't load")

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tabs, '")).firstMatch.tapWhenSettled()
        app.buttons["LiveFolderTile"].firstMatch.tapWhenSettled()
        let header = app.descendants(matching: .any).matching(identifier: "LiveFolderStack").firstMatch
        XCTAssertTrue(header.appears(within: Ceiling.ui), "no stack group in the panel")
        XCTAssertEqual(header.label, "Live folders")
        let member = app.buttons.matching(NSPredicate(format: "identifier == 'LiveFolderRow' AND label == 'Live folders: GitHub search'"))
            .firstMatch
        XCTAssertTrue(member.appears(within: Ceiling.ui), "the stack's pull request isn't under its header")

        header.tapWhenSettled()
        XCTAssertTrue(member.disappears(within: Ceiling.ui), "a tap on the header didn't close the stack")
        XCTAssertTrue((header.value as? String)?.hasSuffix("Collapsed") == true)

        header.tapWhenSettled()
        XCTAssertTrue(member.appears(within: Ceiling.ui), "a second tap didn't open it again")
        withExtendedLifetime(server) {}
    }
}
