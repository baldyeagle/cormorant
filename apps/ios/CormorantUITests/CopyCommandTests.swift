import CormorantTestSupport
import XCTest

/// End to end: a page copying 1.5 seconds after a real tap, as Google Calendar's Copy link does once
/// it has fetched the link. WebKit's `execCommand('copy')` refuses after a second; Cormorant makes the
/// copy through the Clipboard API, which takes a tap as recent for a few seconds (`CopyCommandScript`).
/// Only a real tap counts as one for that, so this can't be an in-process test. What was copied is
/// checked by pasting it: Paste and Go in a new tab loads the copied address. The other cases are
/// CormorantTests' CopyCommandTests.
@MainActor
final class CopyCommandTests: UITestCase {
    /// Copies its own address with "/pasted" for a path, 1.5 seconds after Copy link is tapped.
    private static let page = """
        <!doctype html>
        <meta name="viewport" content="width=device-width">
        <title>Copy page</title>
        <style>body { padding-top: 60px } button { font-size: 24px; padding: 16px }</style>
        <h1 id="path">Path</h1>
        <button>Copy link</button>
        <p id="result">Not copied yet</p>
        <script>
        document.getElementById('path').textContent = 'Path ' + location.pathname
        document.querySelector('button').addEventListener('click', () => {
          setTimeout(() => {
            const supply = (event) => { event.clipboardData.setData('text/plain', location.origin + '/pasted'); event.preventDefault() }
            document.addEventListener('copy', supply)
            const copied = document.execCommand('copy')
            document.removeEventListener('copy', supply)
            document.getElementById('result').textContent = copied ? 'Link copied' : 'Failed to copy'
          }, 1500)
        })
        </script>
        """

    func testACopyAfterTheLinkIsFetchedSucceeds() throws {
        let server = try FixtureServer(html: Self.page)
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingOpen", server.url.appending(path: "page").absoluteString]
        app.launch()
        let button = app.webViews.buttons["Copy link"]
        XCTAssertTrue(button.appears(within: Ceiling.load), "fixture page didn't load")

        button.tapWhenSettled()
        XCTAssertTrue(app.webViews.staticTexts["Link copied"].appears(within: Ceiling.ui),
                      "the page wasn't told it copied: \(app.webViews.staticTexts.allElementsBoundByIndex.map(\.label))")

        app.buttons["New Tab"].tapWhenSettled()
        let field = app.textFields["Search or enter address"]
        XCTAssertTrue(field.appears(within: Ceiling.ui), "no search panel")
        XCTAssertTrue(waitUntil(Ceiling.ui) { field.value(forKey: "hasKeyboardFocus") as? Bool == true }, "field not focused")
        field.press(forDuration: 1)
        let pasteAndGo = app.menuItems["Paste and Go"]
        XCTAssertTrue(pasteAndGo.appears(within: Ceiling.ui), "nothing to paste: the copy didn't reach the clipboard")
        pasteAndGo.tapWhenSettled()
        XCTAssertTrue(app.webViews.staticTexts["Path /pasted"].firstMatch.appears(within: Ceiling.load),
                      "the clipboard didn't hold the page's link")
        withExtendedLifetime(server) {}
    }
}
