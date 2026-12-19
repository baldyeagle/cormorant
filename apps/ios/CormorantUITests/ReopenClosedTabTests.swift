import CormorantTestSupport
import XCTest

/// ⌘⇧T on a hardware keyboard reopens the tab just closed. What comes back (the same tab, its
/// history, a relaunch between) is CormorantTests' ReopenClosedTabTests.
@MainActor
final class ReopenClosedTabTests: UITestCase {
    private static let page = """
        <!doctype html>
        <meta name="viewport" content="width=device-width">
        <title>Mail</title>
        <h1 id="path">Path</h1>
        <script>document.getElementById('path').textContent = 'Path ' + location.pathname</script>
        """

    func testCommandShiftTReopensTheTabClosedInTheSwitcher() throws {
        let server = try FixtureServer(html: Self.page)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingOpen", server.url.appending(path: "mail").absoluteString]
        app.launch()
        XCTAssertTrue(app.webViews.staticTexts["Path /mail"].firstMatch.appears(within: Ceiling.load), "the page didn't load")

        // XCTest attaches a new keyboard for each `typeKey` and types a few milliseconds later, before
        // the system has a route from that keyboard to the app (backboardd logs the key with "no
        // destinations" and the app never sees it). A keyboard someone plugged in has been there far
        // longer. So the keyboard is introduced first, with nothing closed for the shortcut to reopen,
        // and the press that counts is made again if the tab isn't back.
        app.typeKey("t", modifierFlags: [.command, .shift])

        // Closed from its card's menu in the switcher.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tabs, '")).firstMatch.tapWhenSettled()
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'TabCard' AND label == 'Mail'")).firstMatch
        XCTAssertTrue(card.appears(within: Ceiling.ui), "no card for the tab")
        app.typeKey("t", modifierFlags: [.command, .shift])
        let frame = card.settledFrame()
        let center = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        let close = app.buttons["Close Tab"]
        var opened = false
        for _ in 1...3 where !opened {
            center.press(forDuration: 1.2)
            opened = close.appears(within: Ceiling.ui)
        }
        XCTAssertTrue(opened, "the card's menu didn't open")
        close.tapWhenSettled()
        XCTAssertTrue(card.disappears(within: Ceiling.ui), "the tab didn't close")

        var reopened = false
        for _ in 1...3 where !reopened {
            app.typeKey("t", modifierFlags: [.command, .shift])
            reopened = waitUntil(Ceiling.ui, "Waiting for the tab to come back") {
                card.exists || app.webViews.staticTexts["Path /mail"].firstMatch.exists
            }
        }
        XCTAssertTrue(reopened, "⌘⇧T didn't reopen the tab")
        withExtendedLifetime(server) {}
    }
}
