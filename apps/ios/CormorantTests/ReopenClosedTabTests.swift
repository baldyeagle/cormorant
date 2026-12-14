import CormorantCore
import CormorantTestSupport
import Foundation
import Testing
import WebKit
@testable import Cormorant
@testable import CormorantBrowser

extension AppTests {
    /// Reopen Closed Tab (⌘⇧T, on the Mac and an iPhone or iPad with a keyboard): the tab comes back
    /// as it was, its ID and back/forward history included, a relaunch between too. Which tab, and
    /// where it goes, is CormorantCore's ClosedTabsTests.
    @Suite("Reopen closed tab")
    @MainActor
    struct ReopenClosedTabTests {
        /// Every path serves this page; its heading names the path, and it links to `/next`.
        private static let page = """
            <!doctype html>
            <meta name="viewport" content="width=device-width">
            <title>Fixture</title>
            <h1 id="path">Path</h1>
            <a id="next" href="/next">Next</a>
            <script>document.title = 'Page ' + location.pathname</script>
            """

        @Test func aTabComesBackOnItsPageWithItsHistory() async throws {
            let server = try FixtureServer(html: Self.page)
            let browser = try await TestBrowser()
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "home"))
            let home = try #require(browser.store.activeTab)
            try await browser.open(server.url.appending(path: "first"), inNewTab: true)
            let closed = try #require(browser.store.activeTab)
            _ = try await browser.evaluate("document.getElementById('next').click(), 1")
            try await browser.waitForPage("/next")
            #expect(!browser.store.canReopenClosedTab)

            browser.store.close(closed.id)
            #expect(browser.store.activeTab?.id == home.id)
            #expect(browser.store.canReopenClosedTab)
            browser.store.reopenClosedTab()
            #expect(browser.store.activeTab?.id == closed.id, "not the same tab")
            try await browser.waitForPage("/next")
            let session = try #require(browser.store.activeSession)
            #expect(session.canGoBack, "its back/forward history didn't come back")
            session.goBack()
            try await browser.waitForPage("/first")
            #expect(!browser.store.canReopenClosedTab)
            withExtendedLifetime(server) {}
        }

        /// Closed, its history is kept on disk, so a relaunch can still bring it back; reopened or
        /// forgotten by Clear History, it isn't.
        @Test func aTabClosedBeforeARelaunchComesBackWithItsHistory() async throws {
            let server = try FixtureServer(html: Self.page)
            let browser = try await TestBrowser()
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "home"))
            try await browser.open(server.url.appending(path: "first"), inNewTab: true)
            let closed = try #require(browser.store.activeTab)
            _ = try await browser.evaluate("document.getElementById('next').click(), 1")
            try await browser.waitForPage("/next")
            let historyFile = browser.directory.appending(path: "History/\(closed.id.uuidString).history")

            browser.store.close(closed.id)
            try await browser.waitForSaves()
            #expect(FileManager.default.fileExists(atPath: historyFile.path(percentEncoded: false)),
                    "the closed tab's history wasn't kept")
            try await browser.relaunch()
            #expect(browser.store.canReopenClosedTab)
            browser.store.reopenClosedTab()
            #expect(browser.store.activeTab?.id == closed.id)
            try await browser.waitForPage("/next")
            #expect(browser.store.activeSession?.canGoBack == true, "its history didn't survive the relaunch")

            // Closed again, then Clear History: nothing to reopen, and its history goes from disk.
            browser.store.close(closed.id)
            try await browser.waitForSaves()
            browser.store.clearHistory(since: nil)
            #expect(!browser.store.canReopenClosedTab)
            try await browser.waitForSaves()
            #expect(!FileManager.default.fileExists(atPath: historyFile.path(percentEncoded: false)),
                    "Clear History left the closed tab's history on disk")
            withExtendedLifetime(server) {}
        }

        /// Its Space deleted since, the tab comes back in Home, which is on another profile: on its page
        /// alone, as its back/forward history was made in the other profile's website data. That
        /// history goes from disk too (what's saved then is the new one, of its page alone).
        @Test func aTabBackOnAnotherProfileComesBackWithoutItsHistory() async throws {
            let server = try FixtureServer(html: Self.page)
            var state = BrowserState.empty
            let vialumi = state.addProfile(name: "Vialumi", color: .indigo)
            let work = state.addSpace(name: "Work", icon: .briefcase, color: .indigo, profileID: vialumi.id)
            _ = state.openTab(url: server.url.appending(path: "home"), inSpace: Space.defaultID, activate: false)
            _ = state.openTab(url: server.url.appending(path: "work"), inSpace: work.id, activate: false)
            state.switchToSpace(work.id)
            let browser = try await TestBrowser(state: state)
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "first"), inNewTab: true)
            let closed = try #require(browser.store.activeTab)
            _ = try await browser.evaluate("document.getElementById('next').click(), 1")
            try await browser.waitForPage("/next")
            let historyFile = browser.directory.appending(path: "History/\(closed.id.uuidString).history")
            browser.store.close(closed.id)
            try await browser.waitForSaves()
            let workHistory = try Data(contentsOf: historyFile)

            browser.store.deleteSpace(work.id)
            browser.store.reopenClosedTab()
            let reopened = try #require(browser.store.activeTab)
            #expect(reopened.id == closed.id && reopened.spaceID == Space.defaultID)
            try await browser.waitForPage("/next")
            #expect(browser.store.activeSession?.profileID == Profile.defaultID)
            #expect(browser.store.activeSession?.canGoBack == false, "Work's history came back in Home")
            try await browser.waitForSaves()
            #expect((try? Data(contentsOf: historyFile)) != workHistory, "Work's history stayed on disk")
            withExtendedLifetime(server) {}
        }

        /// A pin closed goes back to its pinned page, and ⌘⇧T leaves it be: it reopens the tab closed
        /// before it.
        @Test func aClosedPinIsNeverReopened() async throws {
            let server = try FixtureServer(html: Self.page)
            let browser = try await TestBrowser()
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "home"))
            try await browser.open(server.url.appending(path: "other"), inNewTab: true)
            let other = try #require(browser.store.activeTab)
            browser.store.close(other.id)
            try await browser.open(server.url.appending(path: "mail"), inNewTab: true)
            let pin = try #require(browser.store.activeTab)
            browser.store.pin(pin.id)
            browser.store.close(pin.id)

            browser.store.reopenClosedTab()
            #expect(browser.store.activeTab?.id == other.id)
            #expect(browser.store.pinnedTabs.count == 1)
            #expect(!browser.store.canReopenClosedTab)
            withExtendedLifetime(server) {}
        }
    }
}
