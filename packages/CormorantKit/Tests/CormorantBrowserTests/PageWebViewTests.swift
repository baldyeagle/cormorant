#if os(macOS)
import AppKit
import Testing
import WebKit
@testable import CormorantBrowser

/// A key the page reads but doesn't claim (YouTube's arrow keys with the page focused rather than the
/// player) comes back from WebKit unhandled and would go on up to the window, which beeps.
@Suite("Page web view keys", .serialized)
@MainActor
struct PageWebViewTests {
    /// An arrow is offered to the window as a shortcut first, and WebKit takes it for the page there.
    @Test func anArrowThePageDoesNotClaimStopsAtThePage() async throws {
        try await expectStopsAtThePage(.rightArrow)
    }

    /// A letter goes straight to the web view.
    @Test func aLetterThePageDoesNotClaimStopsAtThePage() async throws {
        try await expectStopsAtThePage("x")
    }

    @Test func aKeyThePageClaimsStopsAtThePage() async throws {
        let page = try await Self.page(claimsKeys: true)
        defer { page.window.close() }
        page.press(.rightArrow)
        page.press(.rightArrow)
        try await Self.until("the page to read the keys") { await page.keysRead == 2 }
        #expect(page.container.keysReceived == 0)
    }

    /// The app's menus still see a shortcut the page doesn't take, as they did before.
    @Test func aCommandKeyThePageDoesNotClaimGoesOn() async throws {
        let page = try await Self.page(claimsKeys: false)
        defer { page.window.close() }
        page.press("j", modifiers: .command)
        try await Self.until("the key to come back from the page") { page.container.keysReceived == 1 }
    }

    private func expectStopsAtThePage(_ key: Key, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let page = try await Self.page(claimsKeys: false)
        defer { page.window.close() }
        page.press(key)
        try await Self.until("the page to read the key") { await page.keysRead == 1 }
        // WebKit hands the page a key only once it's answered the one before, and sends back an
        // unclaimed key as it gets that answer, so a second key read means the first is back.
        page.press(key)
        try await Self.until("the page to read the second key") { await page.keysRead == 2 }
        #expect(page.container.keysReceived == 0, sourceLocation: sourceLocation)
    }

    // MARK: -

    static func until(_ what: String, _ check: @MainActor () async -> Bool,
                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while await !check() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor final class Container: NSView {
        var keysReceived = 0
        override func keyDown(with event: NSEvent) { keysReceived += 1 }
    }

    @MainActor struct Page {
        let window: NSWindow
        let webView: PageWebView
        let container: Container

        var keysRead: Int {
            get async { (try? await webView.evaluateJavaScript("window.keysRead") as? Int) ?? 0 }
        }

        func press(_ key: Key, modifiers: NSEvent.ModifierFlags = []) {
            let characters = key.characters
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.keyCode)!
                // As AppKit does in an active app: an arrow, function key or Control or Command key is
                // offered to the window as a shortcut first. (This test process is never the active
                // app, so `sendEvent` alone would skip that.)
                if type == .keyDown, key.isOfferedAsShortcut(modifiers), window.performKeyEquivalent(with: event) { continue }
                NSApp.sendEvent(event)
            }
        }
    }

    enum Key: ExpressibleByStringLiteral {
        case rightArrow
        case letter(String)

        init(stringLiteral value: String) { self = .letter(value) }

        var characters: String {
            switch self {
            case .rightArrow: String(UnicodeScalar(NSRightArrowFunctionKey)!)
            case .letter(let letter): letter
            }
        }

        var keyCode: UInt16 {
            switch self {
            case .rightArrow: 124
            case .letter("j"): 38
            case .letter: 7 // x
            }
        }

        func isOfferedAsShortcut(_ modifiers: NSEvent.ModifierFlags) -> Bool {
            if case .rightArrow = self { return true }
            return !modifiers.isDisjoint(with: [.command, .control])
        }
    }

    /// A short page in a window, its web view the window's first responder, counting the key downs it reads.
    static func page(claimsKeys: Bool) async throws -> Page {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = Container(frame: window.contentLayoutRect)
        window.contentView = container
        let webView = PageWebView(frame: container.bounds, configuration: WKWebViewConfiguration())
        container.addSubview(webView)
        let html = """
            <p>Short page</p>
            <script>
            window.keysRead = 0;
            addEventListener("keydown", event => {
                window.keysRead += 1;
                \(claimsKeys ? "event.preventDefault();" : "")
            });
            </script>
            """
        webView.loadHTMLString(html, baseURL: nil)
        try await Self.until("the page to load") { !webView.isLoading }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)
        let page = Page(window: window, webView: webView, container: container)
        try await Self.until("the page's script") { (try? await webView.evaluateJavaScript("window.keysRead") as? Int) == 0 }
        return page
    }
}
#endif
