import CormorantCore
import CormorantTestSupport
import Foundation
import Testing
import WebKit
@testable import CormorantBrowser

/// A site asking for a username and password (HTTP Basic auth), through the engine to a real WebKit
/// page and back: what the sign-in sheet is given, and what each answer does to the page.
@Suite("Site sign-in", .timeLimit(.minutes(3)))
@MainActor
struct SiteSignInTests {
    private typealias T = BrowserStoreTests
    private static let page = "<!doctype html><title>Fixture page</title><p>Hello"
    private static let auth = FixtureServer.BasicAuth(paths: ["/secret", "/other-secret", "/pic.png"],
                                                       username: "cormorant", password: "letmein", realm: "Test realm")

    @Test func signingInLoadsThePageAndTheSiteDoesntAskAgain() async throws {
        let server = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "secret"), in: store)
        let prompt = try #require(session.signIns.shown)
        #expect(prompt.host == "127.0.0.1")
        #expect(prompt.port == Int(server.port))
        #expect(prompt.realm == "Test realm")
        #expect(prompt.sendsPasswordInClear)
        // The page being loaded is the one asking, though the tab was blank when it asked.
        #expect(!prompt.isAnotherSite)
        #expect(!prompt.failed)

        session.signIns.answer(prompt.id, with: .signIn(username: "cormorant", password: "letmein"))
        try await T.until("the page to load") { Self.loaded(session, title: "Fixture page") }
        #expect(session.signIns.shown == nil)

        // Kept for the session: the same site's other page doesn't ask.
        store.submit(server.url.appending(path: "other-secret").absoluteString)
        try await T.until("the other page to load") { Self.loaded(session, path: "/other-secret", title: "Fixture page") }
        #expect(session.signIns.shown == nil)
        withExtendedLifetime(server) {}
    }

    @Test func aRefusedLoginAsksAgainWithItsUsernameAndCancelShowsTheSitesRefusal() async throws {
        let server = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "secret"), in: store)
        let first = try #require(session.signIns.shown)
        session.signIns.answer(first.id, with: .signIn(username: "cormorant", password: "wrong"))
        try await T.until("it to ask again") { session.signIns.shown.map { $0.id != first.id } ?? false }
        let second = try #require(session.signIns.shown)
        #expect(second.failed)
        #expect(second.username == "cormorant")

        session.signIns.answer(second.id, with: .cancel)
        try await T.until("the site's refusal") { Self.loaded(session, title: FixtureServer.BasicAuth.refusedTitle) }
        #expect(session.signIns.shown == nil)
        withExtendedLifetime(server) {}
    }

    @Test func aTabsRequestWaitsWhileAnotherTabIsOnScreen() async throws {
        let server = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()
        let asking = try await Self.ask(server.url.appending(path: "secret"), in: store)

        store.submit(server.url.appending(path: "page").absoluteString, inNewTab: true)
        try await T.until("the other tab on screen") { store.activeSession.map { $0 !== asking } ?? false }
        #expect(asking.signIns.shown == nil)

        store.activate(asking.tabID)
        try await T.until("the request back") { asking.signIns.shown != nil }
        let prompt = try #require(asking.signIns.shown)
        asking.signIns.answer(prompt.id, with: .signIn(username: "cormorant", password: "letmein"))
        try await T.until("the page to load") { Self.loaded(asking, title: "Fixture page") }
        withExtendedLifetime(server) {}
    }

    @Test func aFrameFromAnotherSiteSaysWhichPageItsOn() async throws {
        let other = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        // localhost and 127.0.0.1: two sites, one machine.
        let frame = "http://localhost:\(other.port)/secret"
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><iframe src=\"\(frame)\"></iframe>")
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "page"), in: store)
        let prompt = try #require(session.signIns.shown)
        #expect(prompt.host == "localhost")
        #expect(prompt.pageHost == "127.0.0.1")
        #expect(prompt.isAnotherSite)

        session.signIns.answer(prompt.id, with: .cancel)
        try await T.until("the page to finish") { Self.loaded(session, title: "Fixture page") }
        #expect(session.signIns.shown == nil)
        withExtendedLifetime((server, other)) {}
    }

    /// A different site's image never asks: WebKit refuses it without asking (`CannotAskClientForCrossOriginCredentials`).
    @Test func thePagesOwnImagesAskOnceAndCancelIsntAskedAgain() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><img src=\"/pic.png\"><img src=\"/other-secret\">",
                                       basicAuth: Self.auth)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "page"), in: store)
        let prompt = try #require(session.signIns.shown)
        #expect(!prompt.isAnotherSite)
        session.signIns.answer(prompt.id, with: .cancel)
        try await T.until("both images refused") {
            server.requestCount(for: "/pic.png") >= 1 && server.requestCount(for: "/other-secret") >= 1
                && Self.loaded(session, title: "Fixture page")
        }
        #expect(session.signIns.shown == nil)
        withExtendedLifetime(server) {}
    }

    /// Going to another of the site's pages while its sheet is up: the next page gets the sheet too,
    /// whichever WebKit reports first (the new page starting, or the site asking again), and its
    /// answer signs it in.
    @Test func goingElsewhereOnTheSiteWhileTheSheetIsUpStillAsks() async throws {
        let server = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "secret"), in: store)
        store.submit(server.url.appending(path: "other-secret").absoluteString)
        try await T.until("the next page to be asked for") { server.requestCount(for: "/other-secret") >= 1 }
        try await T.until("a sheet up") { session.signIns.shown != nil }
        let prompt = try #require(session.signIns.shown)
        session.signIns.answer(prompt.id, with: .signIn(username: "cormorant", password: "letmein"))
        try await T.until("the next page to load") { Self.loaded(session, path: "/other-secret", title: "Fixture page") }
        withExtendedLifetime(server) {}
    }

    /// Going to another site while a sheet is up takes the sheet down.
    @Test func goingToAnotherSiteWhileTheSheetIsUpCancelsIt() async throws {
        let server = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let other = try FixtureServer(html: Self.page)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "secret"), in: store)
        store.submit("http://localhost:\(other.port)/page")
        try await T.until("the other site's page to load") { Self.loaded(session, path: "/page", title: "Fixture page") }
        #expect(session.signIns.shown == nil)
        withExtendedLifetime((server, other)) {}
    }

    /// After the user cancels one, other sites on the page stop asking: a page can't keep putting up
    /// prompts from new places.
    @Test func afterACancelOtherSitesOnThePageDontAsk() async throws {
        let one = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let two = try FixtureServer(html: Self.page, basicAuth: Self.auth)
        let frames = [one, two].map { "<iframe src=\"http://localhost:\($0.port)/secret\"></iframe>" }.joined()
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title>" + frames)
        let (store, _, files) = try T.makeStore()
        defer { T.end(store, files: files) }
        await store.launch()

        let session = try await Self.ask(server.url.appending(path: "page"), in: store)
        let prompt = try #require(session.signIns.shown)
        session.signIns.answer(prompt.id, with: .cancel)
        try await T.until("both frames refused") {
            one.requestCount(for: "/secret") >= 1 && two.requestCount(for: "/secret") >= 1
                && Self.loaded(session, title: "Fixture page")
        }
        #expect(session.signIns.shown == nil)
        withExtendedLifetime((server, one, two)) {}
    }

    /// Types `url` into a new tab and waits for the site to ask.
    private static func ask(_ url: URL, in store: BrowserStore) async throws -> TabSession {
        store.submit(url.absoluteString, inNewTab: true)
        try await T.until("the site to ask for a login") { store.activeSession?.signIns.shown != nil }
        return try #require(store.activeSession)
    }

    private static func loaded(_ session: TabSession, path: String? = nil, title: String) -> Bool {
        !session.webView.isLoading && session.webView.title == title
            && path.map { session.webView.url?.path() == $0 } != false
    }
}
