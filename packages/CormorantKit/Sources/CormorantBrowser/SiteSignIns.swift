import CormorantCore
import Foundation
import Observation
import WebKit

/// How the user answered a sign-in sheet.
public enum SignInAnswer: Equatable, Sendable {
    case signIn(username: String, password: String)
    /// The page gets the site's own refusal (its 401 page), as if nothing had been asked.
    case cancel
}

/// One tab's sites asking for a username and password (HTTP Basic or Digest auth). WebKit waits on
/// each request until it's answered; the app shows `shown` as a sheet and answers it with
/// `answer(_:with:)`. Requests from a tab that isn't on screen wait until it is.
///
/// A login is handed to WebKit for the session (`.forSession`): kept in memory until the app quits,
/// so the same site's other pages and images don't each ask again. Cormorant stores nothing;
/// Passwords keeps logins and AutoFill fills the sheet.
@Observable
public final class SiteSignIns {
    /// The request to show now: the oldest waiting, while the tab is on screen.
    public private(set) var shown: SignInPrompt?

    @ObservationIgnored private var waiting: [Waiting] = []
    /// What the user cancelled on the page on screen, and on the main-frame load not yet committed.
    @ObservationIgnored private var page = Declines()
    @ObservationIgnored private var load = Declines()
    /// When the user said Cancel on this tab lately. After `maxCancels` within `cancelWindow`, nothing
    /// asks until the window passes or the user goes somewhere (`userDidNavigate`), however the page
    /// reloads or navigates, so a page can't trap the user in prompts (the iPhone's sheet covers the
    /// bar).
    @ObservationIgnored private var recentCancels: [ContinuousClock.Instant] = []
    /// The main frame's load not yet committed. Told before its request goes out (its policy
    /// decision, redirects included), so it's known before its site can ask, which WebKit reports
    /// from another process.
    @ObservationIgnored private var loadingURL: URL?
    /// Main-frame loads begun, and the one the page on screen came from.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var pageLoad = 0
    @ObservationIgnored private var isTabActive = false
    /// The tab is gone: anything asked from now on is refused at once.
    @ObservationIgnored private var isDetached = false

    static let maxCancels = 3
    static let cancelWindow = Duration.seconds(60)

    /// One prompt, answered for every request from the same protection space for the same page that
    /// came in while it waited (a page and its images, say).
    private struct Waiting {
        let prompt: SignInPrompt
        let space: Space
        var replies: [CheckedContinuation<SignInAnswer, Never>]
        /// The main-frame load it's for: `pageLoad` for the page on screen, `loads` for the one loading.
        let load: Int
    }

    /// What the user cancelled on one page: those spaces aren't asked again there, and once anything
    /// was, other sites aren't either.
    private struct Declines {
        var spaces: Set<Space> = []
        var hasCancelled = false
    }

    /// What WebKit keeps a login for: the same site, port, scheme, method and realm.
    private struct Space: Hashable {
        let host: String
        let port: Int
        let scheme: String
        let method: String
        let realm: String?

        init(_ space: URLProtectionSpace) {
            host = space.host.lowercased()
            port = space.port
            scheme = space.protocol?.lowercased() ?? ""
            method = space.authenticationMethod
            realm = space.realm
        }
    }

    init() {}

    /// The username and password challenges this asks the user about; WebKit handles the rest
    /// (certificates, proxies, Kerberos) as it would with no delegate.
    static func asks(about challenge: URLAuthenticationChallenge) -> Bool {
        let space = challenge.protectionSpace
        return !space.isProxy()
            && [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod)
    }

    /// Waits for the user's answer to `challenge`. `pageURL` is the page on screen, to tell a
    /// different site asking from the page's own. A request for the main frame's load not yet
    /// committed is that page's; one from the page it's leaving is refused.
    func ask(_ challenge: URLAuthenticationChallenge, pageURL: URL?) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = Space(challenge.protectionSpace)
        let isForLoad = loadingURL.map { loading in
            challenge.failureResponse?.url.map { Self.isSameResource($0, loading) }
                ?? SignInPrompt.isSameSite(loading.host() ?? "", space.host)
        } ?? false
        let declines = isForLoad ? load : page
        let pageHost = isForLoad ? loadingURL?.host() : pageURL?.host()
        let isAnotherSite = pageHost.map { !SignInPrompt.isSameSite($0, space.host) } ?? false
        if isDetached || isCancelledOut() || (loadingURL != nil && !isForLoad)
            || declines.spaces.contains(space) || (declines.hasCancelled && isAnotherSite) {
            return Self.reply(to: .cancel)
        }
        let forLoad = isForLoad ? loads : pageLoad
        let answer = await withCheckedContinuation { reply in
            if let index = waiting.firstIndex(where: { $0.space == space && $0.load == forLoad }) {
                waiting[index].replies.append(reply)
                return
            }
            let protectionSpace = challenge.protectionSpace
            let prompt = SignInPrompt(
                host: protectionSpace.host,
                port: protectionSpace.port,
                isSecure: space.scheme == "https",
                realm: protectionSpace.realm,
                sendsPasswordInClear: !protectionSpace.receivesCredentialSecurely,
                pageHost: pageHost,
                failed: challenge.previousFailureCount > 0,
                username: challenge.proposedCredential?.user)
            waiting.append(Waiting(prompt: prompt, space: space, replies: [reply], load: forLoad))
            update()
        }
        return Self.reply(to: answer)
    }

    /// Answers the request `id` (`shown`'s) and every other that came in for the same site and realm.
    /// Does nothing for one no longer waiting.
    public func answer(_ id: UUID, with answer: SignInAnswer) {
        guard let index = waiting.firstIndex(where: { $0.prompt.id == id }) else { return }
        let done = waiting.remove(at: index)
        let answered: (Waiting) -> Bool
        switch answer {
        case .signIn:
            // The login is the site's, whichever page asked.
            answered = { $0.space == done.space }
        case .cancel:
            recentCancels.append(.now)
            if loadingURL != nil, done.load == loads {
                load.spaces.insert(done.space)
                load.hasCancelled = true
            } else if done.load == pageLoad {
                page.spaces.insert(done.space)
                page.hasCancelled = true
            }
            // Nor is what's waiting behind it on the same page that would no longer be asked.
            let isOut = isCancelledOut()
            answered = { isOut || ($0.load == done.load && $0.prompt.isAnotherSite) }
        }
        let alsoAnswered = waiting.filter(answered)
        waiting.removeAll(where: answered)
        update()
        for reply in done.replies + alsoAnswered.flatMap(\.replies) { reply.resume(returning: answer) }
    }

    func tabDidBecomeActive() {
        isTabActive = true
        update()
    }

    func tabDidResignActive() {
        isTabActive = false
        update()
    }

    /// The user went somewhere (typed an address, picked one): the tab's limit on Cancels starts over.
    func userDidNavigate() {
        recentCancels = []
    }

    /// The main frame is about to load `url` (its navigation, or a redirect of it, was allowed).
    func mainFrameWillLoad(_ url: URL?) {
        if loadingURL == nil {
            loads += 1
            load = Declines()
        }
        loadingURL = url
    }

    /// The main frame has a new page: the load's cancels are now the page's, and what the page before
    /// asked is cancelled.
    func pageDidCommit() {
        loadingURL = nil
        page = load
        load = Declines()
        pageLoad = loads
        cancel { $0.load < pageLoad }
    }

    /// The main frame's load failed or became a download or a 204: the page on screen stays, and what
    /// the load asked is cancelled.
    func loadDidFail() {
        guard loadingURL != nil else { return }
        loadingURL = nil
        load = Declines()
        cancel { $0.load == loads && $0.load != pageLoad }
    }

    /// The tab is going away: everything waiting is cancelled, and anything asked later refused.
    func detach() {
        isDetached = true
        cancel { _ in true }
    }

    /// Answers what's waiting that `matches` with Cancel, which isn't the user's: nothing is declined.
    private func cancel(where matches: (Waiting) -> Bool) {
        let done = waiting.filter(matches)
        guard !done.isEmpty else { return }
        waiting.removeAll(where: matches)
        update()
        for reply in done.flatMap(\.replies) { reply.resume(returning: .cancel) }
    }

    /// The same URL but for its fragment: what WebKit loads for a navigation, and for its request
    /// that a site refused.
    static func isSameResource(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String? {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.fragment = nil
            parts.scheme = parts.scheme?.lowercased()
            parts.host = parts.host?.lowercased()
            if parts.path.isEmpty { parts.path = "/" }
            if parts.port == (parts.scheme == "https" ? 443 : parts.scheme == "http" ? 80 : nil) { parts.port = nil }
            return parts.string
        }
        return key(a) != nil && key(a) == key(b)
    }

    /// The user cancelled `maxCancels` times within `cancelWindow`. Forgets older Cancels.
    private func isCancelledOut() -> Bool {
        let since = ContinuousClock.now - Self.cancelWindow
        recentCancels.removeAll { $0 < since }
        return recentCancels.count >= Self.maxCancels
    }

    /// The loading page's requests come before the page on screen's, which they're about to replace.
    private func update() {
        let newest = waiting.map(\.load).max()
        let next = isTabActive ? waiting.first { $0.load == newest }?.prompt : nil
        if shown != next { shown = next }
    }

    private static func reply(to answer: SignInAnswer) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch answer {
        case .signIn(let username, let password):
            (.useCredential, URLCredential(user: username, password: password, persistence: .forSession))
        case .cancel:
            // Goes on without a login: the page shows the site's refusal, as Safari's Cancel does.
            (.useCredential, nil)
        }
    }
}
