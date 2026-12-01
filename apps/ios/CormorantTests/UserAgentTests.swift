import CormorantCore
import CormorantTestSupport
import Foundation
import Testing
import WebKit
@testable import Cormorant
@testable import CormorantBrowser

extension AppTests {
    /// Pages see Safari's user agent, not an embedded web view's: sites that check for Safari by its
    /// version (Google Meet) turn the bare one away.
    @Suite("User agent")
    @MainActor
    struct UserAgentTests {
        @Test func aPageSeesMobileSafarisAndDesktopSafarisWhenTheDesktopSiteIsAskedFor() async throws {
            let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
            let browser = try await TestBrowser()
            defer { browser.close() }
            let system = ProcessInfo.processInfo.operatingSystemVersion
            let version = "\(system.majorVersion).\(system.minorVersion)" + (system.patchVersion > 0 ? ".\(system.patchVersion)" : "")

            try await browser.open(server.url.appending(path: "page"))
            let mobile = try #require(try await browser.evaluate("navigator.userAgent"))
            #expect(mobile.contains("(iPhone; "), "\(mobile)")
            #expect(mobile.hasSuffix(" (KHTML, like Gecko) Version/\(version) Mobile/15E148 Safari/604.1"), "\(mobile)")

            let session = try #require(browser.store.activeSession)
            session.toggleDesktopSite()
            try await browser.until("the desktop site") { session.isDesktopSite && !session.webView.isLoading }
            let desktop = try #require(try await browser.evaluate("navigator.userAgent"))
            #expect(desktop.contains("(Macintosh; "), "\(desktop)")
            #expect(desktop.hasSuffix(" (KHTML, like Gecko) Version/\(version) Safari/605.1.15"), "\(desktop)")

            session.toggleDesktopSite()
            try await browser.until("the mobile site") { !session.isDesktopSite && !session.webView.isLoading }
            #expect(try await browser.evaluate("navigator.userAgent") == mobile)
            withExtendedLifetime(server) {}
        }
    }
}
