import CormorantTestSupport
import Foundation
import Testing
import UIKit
import WebKit
@testable import Cormorant
@testable import CormorantBrowser

extension AppTests {
    /// A page's `document.execCommand('copy')` works as on a Mac (`CopyCommandScript`): Google
    /// Calendar's Copy link said "Failed to copy to clipboard". `evaluateJavaScript` counts as a tap
    /// for `execCommand`.
    @Suite("Copy command")
    @MainActor
    struct CopyCommandTests {
        /// Copies `text` the way Google's pages do: a copy listener supplies it, nothing is selected.
        private static let page = """
            <!doctype html><title>Copy</title><button>Copy</button>
            <script>
            window.copy = (text) => {
              const supply = (event) => { event.clipboardData.setData('text/plain', text); event.preventDefault() }
              document.addEventListener('copy', supply)
              try { return document.execCommand('copy') } finally { document.removeEventListener('copy', supply) }
            }
            </script>
            """

        /// What `copy` (an expression) gives when run 1.5 seconds after a script that counts as a tap
        /// for `execCommand` (`evaluateJavaScript`), though not for the Clipboard API.
        private static func copyLater(_ copy: String, in browser: TestBrowser) async throws -> Bool? {
            let webView = try #require(browser.store.activeSession?.webView)
            _ = try await browser.evaluate("window.copied = new Promise((resolve) => setTimeout(() => resolve(\(copy)), 1500)), true")
            return try await webView.callAsyncJavaScript("return await window.copied", contentWorld: .page) as? Bool
        }

        @Test func aCopyListenersTextIsCopiedAndThePageToldItWas() async throws {
            let server = try FixtureServer(html: Self.page)
            let browser = try await TestBrowser()
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "page"))

            let text = "listener \(UUID().uuidString)"
            #expect(try await browser.evaluate("copy('\(text)')") == "1")
            #expect(UIPasteboard.general.string == text)
            withExtendedLifetime(server) {}
        }

        /// Past WebKit's second a copy is made through the Clipboard API, but not where that would refuse
        /// it too: the page isn't told it copied. That a late copy after a real tap is made is
        /// CormorantUITests' CopyCommandTests.
        @Test func aLateCopyTheClipboardAPIWouldRefuseSaysItFailed() async throws {
            let server = try FixtureServer(html: Self.page)
            let browser = try await TestBrowser()
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "page"))

            #expect(try await Self.copyLater("copy('too late')", in: browser) == false)
            withExtendedLifetime(server) {}
        }
    }
}
