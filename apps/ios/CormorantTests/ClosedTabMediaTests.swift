import CormorantCore
import CormorantTestSupport
import Foundation
import Testing
import WebKit
@testable import Cormorant
@testable import CormorantBrowser

extension AppTests {
    /// A closed tab's page stops playing at once, even while something still holds its web view: a
    /// view a moment longer, a pending callback. Left playing, its sound goes on with no tab to find.
    @Suite("Closed tab media")
    @MainActor
    struct ClosedTabMediaTests {
        /// A looping sound (muted, so it may play without a tap); the title says once it's playing.
        private static let page = """
            <!doctype html>
            <meta name="viewport" content="width=device-width">
            <title>Loading</title>
            <audio src="/tone.wav" preload="auto" loop muted autoplay
                   onplaying="document.title = 'Playing'"></audio>
            """

        /// One second of silence: 8 kHz, mono, 8-bit PCM.
        private static let tone: Data = {
            let samples = 8_000
            func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> ($0 * 8)) & 0xFF) } }
            func le16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8((value >> ($0 * 8)) & 0xFF) } }
            var bytes = Array("RIFF".utf8) + le32(36 + samples) + Array("WAVE".utf8)
            bytes += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(8_000) + le32(8_000) + le16(1) + le16(8)
            bytes += Array("data".utf8) + le32(samples) + [UInt8](repeating: 128, count: samples)
            return Data(bytes)
        }()

        @Test func aClosedTabsMediaStopsWhileItsWebViewIsStillHeld() async throws {
            let server = try FixtureServer(html: Self.page,
                                           files: ["/tone.wav": .init(contentType: "audio/wav", body: Self.tone)])
            let browser = try await TestBrowser()
            defer { browser.close() }
            try await browser.open(server.url.appending(path: "home"))
            try await browser.open(server.url.appending(path: "sound"), inNewTab: true)
            let tab = try #require(browser.store.activeTab)
            try await browser.until("the sound to play") { browser.store.activeTab?.title == "Playing" }
            // Held here as a lingering view or callback would hold it.
            let session = try #require(browser.store.existingSession(for: tab.id))
            #expect(await session.webView.requestMediaPlaybackState() == .playing)

            browser.store.close(tab.id)
            #expect(browser.store.existingSession(for: tab.id) == nil)
            #expect(await session.webView.requestMediaPlaybackState() == .suspended,
                    "the closed tab's page can still play")
            withExtendedLifetime(server) {}
        }
    }
}
