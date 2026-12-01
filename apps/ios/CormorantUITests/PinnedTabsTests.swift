import CormorantTestSupport
import XCTest

/// Pinned tabs end to end: the caret sheet's Pin tile pins the tab on screen with a toast, the
/// switcher shows it as a tile above the cards, and the tile's menu unpins it back into a card.
/// What pins do (closing one, Back to Pinned Page, a relaunch, a new tab's tiles) is CormorantTests'
/// PinsTests.
@MainActor
final class PinnedTabsTests: UITestCase {
    private static let page = """
        <!doctype html>
        <meta name="viewport" content="width=device-width">
        <title>Mail</title>
        <h1 id="path">Path</h1>
        <script>document.getElementById('path').textContent = 'Path ' + location.pathname</script>
        """

    func testPinFromCaretSheetThenUnpinFromTheSwitcher() throws {
        let server = try FixtureServer(html: Self.page)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingOpen", server.url.appending(path: "mail").absoluteString]
        app.launch()
        XCTAssertTrue(app.webViews.staticTexts["Path /mail"].firstMatch.appears(within: Ceiling.load), "the page didn't load")

        app.buttons["Page actions"].tapWhenSettled()
        let pin = app.buttons["PinTile"]
        XCTAssertTrue(pin.appears(within: Ceiling.ui), "no Pin tile in the caret sheet")
        XCTAssertEqual(pin.label, "Pin")
        pin.tapWhenSettled()
        let toast = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Pinned'")).firstMatch
        XCTAssertTrue(toast.appears(within: Ceiling.ui), "no toast after pinning")

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tabs, '")).firstMatch.tapWhenSettled()
        let tile = app.buttons.matching(identifier: "PinnedTab").firstMatch
        XCTAssertTrue(tile.appears(within: Ceiling.ui), "no pinned tile in the switcher")
        XCTAssertEqual(tile.label, "Mail")
        XCTAssertFalse(app.buttons["Close Mail"].exists, "the pinned tab is a card too")

        // Its menu: pressed open, then Unpin pressed and lifted on (a synthesized tap doesn't choose a
        // menu item on the iOS 27 simulator). A context menu up never reports its animations finished,
        // as the link menu's doesn't: XCTest's animation wait is off until it has closed.
        app.waitsForAnimations = false
        let unpin = app.buttons["Unpin"]
        // Asked while the menu is still coming up, before Unpin has a place on screen, `isHittable`
        // fails the test ("Activation point invalid") instead of answering false: ask only once it has a
        // frame inside the window.
        func unpinIsReady() -> Bool {
            guard unpin.exists else { return false }
            let frame = unpin.frame
            return !frame.isEmpty && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) && unpin.isHittable
        }
        func openMenu() -> Bool {
            // Not under the toast pinning left: it can take the long press.
            _ = toast.disappears(within: Ceiling.ui)
            for _ in 1...3 {
                tile.settledFrame()
                tile.press(forDuration: 1.2)
                guard unpin.appears(within: Ceiling.ui) else { continue }
                if waitUntil(Ceiling.ui, "Waiting for Unpin to be on screen", unpinIsReady) { return true }
            }
            return false
        }
        XCTAssertTrue(openMenu(), "the tile's menu didn't open")
        XCTAssertTrue(app.buttons["Rename…"].exists, "no Rename in the tile's menu")
        // The simulator now and then drops the synthesized press on a menu item (the menu stays up, or
        // closes with nothing chosen): the touch is tried again, never what the app does with it.
        var unpinned = false
        for attempt in 1...3 where !unpinned {
            // Named, so a run that needed another press says so in its results.
            XCTContext.runActivity(named: "Choose Unpin, try \(attempt)") { _ in
                if attempt > 1, !unpinIsReady() { XCTAssertTrue(openMenu(), "the tile's menu didn't open again") }
                unpin.settledFrame()
                unpin.press(forDuration: 0.3, thenDragTo: unpin)
                unpinned = tile.disappears(within: Ceiling.ui)
            }
        }
        XCTAssertTrue(unpinned, "the tile stayed after Unpin")
        app.waitsForAnimations = true
        let toastAfter = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Unpinned'")).firstMatch
        XCTAssertTrue(toastAfter.appears(within: Ceiling.ui), "no toast after unpinning")
        withExtendedLifetime(server) {}
    }
}
