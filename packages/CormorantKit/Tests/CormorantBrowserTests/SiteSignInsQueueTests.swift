import CormorantCore
import Foundation
import Testing
@testable import CormorantBrowser

/// The sign-in queue on its own, with WebKit's events in an exact order: which page a request
/// belongs to, what a new page does to what's waiting, and the limit on Cancels.
@Suite("Site sign-in queue", .timeLimit(.minutes(1)))
@MainActor
struct SiteSignInsQueueTests {
    private static let a = URL(string: "http://a.example/")!

    @Test func theLoadingPagesOwnSiteIsntAnotherSiteEvenAfterACancelOnTheLastPage() async throws {
        let signIns = Self.onScreen(at: Self.a)
        let frame = Self.ask(signIns, Self.challenge("frames.example"), page: Self.a)
        let prompt = try await Self.shown(signIns)
        #expect(prompt.isAnotherSite)
        signIns.answer(prompt.id, with: .cancel)
        #expect(try await Self.credential(frame) == nil)

        // A link to frames.example: the page on screen is still a.example while it loads.
        let next = URL(string: "http://frames.example/")!
        signIns.mainFrameWillLoad(next)
        let page = Self.ask(signIns, Self.challenge("frames.example", url: next), page: Self.a)
        let own = try await Self.shown(signIns)
        #expect(!own.isAnotherSite)
        signIns.answer(own.id, with: .signIn(username: "u", password: "p"))
        #expect(try await Self.credential(page)?.user == "u")
    }

    @Test func whileAPageLoadsTheOneItLeavesCantAskAndWhatItAskedGoesAtCommit() async throws {
        let signIns = Self.onScreen(at: Self.a)
        let image = Self.ask(signIns, Self.challenge("a.example", url: Self.a.appending(path: "img")), page: Self.a)
        _ = try await Self.shown(signIns)

        // A download or a 204: the page and what it asked stay.
        signIns.mainFrameWillLoad(Self.a.appending(path: "file.zip"))
        let during = Self.ask(signIns, Self.challenge("a.example", url: Self.a.appending(path: "img2")), page: Self.a)
        #expect(try await Self.credential(during) == nil)
        signIns.loadDidFail()
        #expect(signIns.shown != nil)

        // Another of the site's pages loads without asking: the old request goes.
        signIns.mainFrameWillLoad(Self.a.appending(path: "public"))
        signIns.pageDidCommit()
        #expect(signIns.shown == nil)
        #expect(try await Self.credential(image) == nil)

        // That wasn't the user's Cancel: the site may still ask on the new page.
        let again = Self.ask(signIns, Self.challenge("a.example", url: Self.a.appending(path: "img")), page: Self.a)
        let prompt = try await Self.shown(signIns)
        signIns.answer(prompt.id, with: .signIn(username: "u", password: "p"))
        #expect(try await Self.credential(again) != nil)
    }

    @Test func theLoadingPageAsksFirstAndItsLoginAnswersThePageItLeavesToo() async throws {
        let signIns = Self.onScreen(at: Self.a)
        let old = Self.ask(signIns, Self.challenge("a.example", url: Self.a.appending(path: "img")), page: Self.a)
        let first = try await Self.shown(signIns)
        let secret = Self.a.appending(path: "secret")
        signIns.mainFrameWillLoad(secret)
        let new = Self.ask(signIns, Self.challenge("a.example", url: secret), page: secret)
        await Self.settle()
        let shown = try #require(signIns.shown)
        #expect(shown.id != first.id)

        signIns.answer(shown.id, with: .signIn(username: "u", password: "p"))
        #expect(try await Self.credential(new)?.user == "u")
        #expect(try await Self.credential(old)?.user == "u")
        #expect(signIns.shown == nil)
    }

    @Test func aCancelHoldsForThePageAndThreeCancelOutTheTabUntilTheUserGoesSomewhere() async throws {
        let signIns = Self.onScreen(at: Self.a)
        let image = Self.a.appending(path: "img")
        func cancelOne() async throws {
            let asked = Self.ask(signIns, Self.challenge("a.example", url: image), page: Self.a)
            let prompt = try await Self.shown(signIns)
            signIns.answer(prompt.id, with: .cancel)
            #expect(try await Self.credential(asked) == nil)
        }
        /// Answered at once, with no sheet.
        func isRefused() async -> Bool {
            let asked = Self.ask(signIns, Self.challenge("a.example", url: image), page: Self.a)
            await Self.settle()
            if let shown = signIns.shown { signIns.answer(shown.id, with: .signIn(username: "u", password: "p")) }
            return (try? await Self.credential(asked)) == .some(nil)
        }

        try await cancelOne()
        #expect(await isRefused(), "asked again on the same page")
        // A load that never commits (a 204) doesn't make it a new page.
        signIns.mainFrameWillLoad(Self.a.appending(path: "nocontent"))
        signIns.loadDidFail()
        #expect(await isRefused(), "asked again after a load that didn't commit")

        signIns.mainFrameWillLoad(Self.a)
        signIns.pageDidCommit()
        try await cancelOne()
        signIns.mainFrameWillLoad(Self.a)
        signIns.pageDidCommit()
        try await cancelOne()
        // A page reloading itself to ask again gets nowhere.
        signIns.mainFrameWillLoad(Self.a)
        signIns.pageDidCommit()
        #expect(await isRefused(), "asked a fourth time")

        signIns.userDidNavigate()
        let asked = Self.ask(signIns, Self.challenge("a.example", url: image), page: Self.a)
        let prompt = try await Self.shown(signIns)
        signIns.answer(prompt.id, with: .signIn(username: "u", password: "p"))
        #expect(try await Self.credential(asked) != nil)
    }

    @Test func afterACancelAnotherSitesWaitingRequestIsRefusedToo() async throws {
        let signIns = Self.onScreen(at: Self.a)
        let own = Self.ask(signIns, Self.challenge("a.example", url: Self.a.appending(path: "img")), page: Self.a)
        let prompt = try await Self.shown(signIns)
        let other = Self.ask(signIns, Self.challenge("frames.example"), page: Self.a)
        await Self.settle()
        signIns.answer(prompt.id, with: .cancel)
        #expect(try await Self.credential(own) == nil)
        #expect(try await Self.credential(other) == nil)
        #expect(signIns.shown == nil)
    }

    @Test func aTabThatsGoneRefusesAtOnce() async throws {
        let signIns = Self.onScreen(at: Self.a)
        let asked = Self.ask(signIns, Self.challenge("a.example"), page: Self.a)
        _ = try await Self.shown(signIns)
        signIns.detach()
        #expect(try await Self.credential(asked) == nil)
        #expect(try await Self.credential(Self.ask(signIns, Self.challenge("a.example"), page: Self.a)) == nil)
    }

    @Test func theSameResourceIgnoresTheFragmentAndADefaultPort() {
        let url = { (s: String) in URL(string: s)! }
        #expect(SiteSignIns.isSameResource(url("http://a.example"), url("http://a.example/")))
        #expect(SiteSignIns.isSameResource(url("http://A.example:80/x?q=1#top"), url("http://a.example/x?q=1")))
        #expect(!SiteSignIns.isSameResource(url("http://a.example/x?q=1"), url("http://a.example/x?q=2")))
        #expect(!SiteSignIns.isSameResource(url("http://a.example:8080/"), url("http://a.example/")))
    }

    // MARK: Helpers

    /// A tab on screen with `url` loaded.
    private static func onScreen(at url: URL) -> SiteSignIns {
        let signIns = SiteSignIns()
        signIns.tabDidBecomeActive()
        signIns.mainFrameWillLoad(url)
        signIns.pageDidCommit()
        return signIns
    }

    /// `host` refusing `url` (by default its home page) without a login.
    private static func challenge(_ host: String, realm: String = "Realm", url: URL? = nil) -> URLAuthenticationChallenge {
        let space = URLProtectionSpace(host: host, port: 80, protocol: NSURLProtectionSpaceHTTP, realm: realm,
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let refused = HTTPURLResponse(url: url ?? URL(string: "http://\(host)/")!, statusCode: 401, httpVersion: "HTTP/1.1",
                                      headerFields: ["WWW-Authenticate": "Basic realm=\"\(realm)\""])
        return URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                                          failureResponse: refused, error: nil, sender: Sender())
    }

    /// A request put to `signIns`, and its answer once it has one.
    private final class Asked {
        var answer: (URLSession.AuthChallengeDisposition, URLCredential?)?
    }

    private static func ask(_ signIns: SiteSignIns, _ challenge: URLAuthenticationChallenge, page: URL?) -> Asked {
        let asked = Asked()
        Task { asked.answer = await signIns.ask(challenge, pageURL: page) }
        return asked
    }

    /// The login the request was answered with (nil for Cancel). Fails rather than waits for one that
    /// isn't answered: nothing else would end the wait.
    private static func credential(_ asked: Asked) async throws -> URLCredential? {
        for _ in 0..<500 {
            if let answer = asked.answer { return answer.1 }
            await Task.yield()
        }
        Issue.record("the request was never answered")
        throw Unanswered()
    }

    private struct Unanswered: Error {}

    /// Lets the tasks started so far run up to where they wait.
    private static func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private static func shown(_ signIns: SiteSignIns) async throws -> SignInPrompt {
        await settle()
        return try #require(signIns.shown)
    }

    private final class Sender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }
}
