import CormorantAI
import CormorantCore
import CormorantLiveFolders
import Foundation
import Synchronization
import Testing
@testable import CormorantBrowser

/// Answers GitHub's endpoints from a script; keeps what was asked.
private final class ScriptedGitHub: HTTPTransport {
    /// What GraphQL answers next: a body (200), or a status with headers.
    enum Answer {
        case body(String), status(Int, [String: String])
        /// A 200 with a body and headers.
        case headers(String, [String: String])

        /// `answer`'s body, with headers.
        static func withHeaders(_ answer: Answer, _ headers: [String: String]) -> Answer {
            guard case .body(let body) = answer else { preconditionFailure("headers go with a body") }
            return .headers(body, headers)
        }
    }
    private let state = Mutex<(graphQL: [Answer], stacks: [String: [Answer]], requests: [URLRequest])>(([], [:], []))
    /// Runs while a GraphQL request is out, before its answer comes back: something happening meanwhile.
    let meanwhile = Mutex<(@Sendable () async -> Void)?>(nil)

    func answerGraphQL(_ answers: Answer...) { state.withLock { $0.graphQL += answers } }
    /// What `repository`'s stacks list answers next, in turn; past these, an empty list.
    func answerStacks(_ repository: String, _ answers: Answer...) {
        state.withLock { $0.stacks["/repos/\(repository)/stacks", default: []] += answers }
    }
    var stacksRequests: [URL] { state.withLock { $0.requests.compactMap(\.url).filter { $0.path().hasSuffix("/stacks") } } }
    func whileWaiting(_ action: @escaping @Sendable () async -> Void) { meanwhile.withLock { $0 = action } }
    var graphQLRequests: Int { state.withLock { $0.requests.filter { $0.url == GitHubClient.endpoint }.count } }
    /// The pull request IDs the last GraphQL request followed (`ids`).
    var lastFollowed: [String] {
        let request = state.withLock { $0.requests.last { $0.url == GitHubClient.endpoint } }
        let body = request?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return (body?["variables"] as? [String: Any])?["ids"] as? [String] ?? []
    }
    /// The pull request numbers the last GraphQL request looked up, in order.
    var lastLookups: [Int] {
        let request = state.withLock { $0.requests.last { $0.url == GitHubClient.endpoint } }
        let body = request?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let variables = body?["variables"] as? [String: Any] ?? [:]
        return variables.filter { $0.key.hasPrefix("p") }.sorted { Int($0.key.dropFirst())! < Int($1.key.dropFirst())! }
            .compactMap { $0.value as? Int }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let answer: Answer = state.withLock {
            $0.requests.append(request)
            switch url {
            case GitHubClient.endpoint: return $0.graphQL.isEmpty ? .status(502, [:]) : $0.graphQL.removeFirst()
            case let url where url.path().hasSuffix("/stacks"):
                return $0.stacks[url.path()]?.isEmpty == false ? $0.stacks[url.path()]!.removeFirst() : .body("[]")
            case GitHubClient.userURL: return .body(#"{"login":"octocat"}"#)
            case GitHubClient.installationsURL:
                return .body(#"{"installations":[{"account":{"login":"octocat","type":"User"}},{"account":{"login":"octo-org","type":"Organization"}}]}"#)
            case GitHubDeviceFlow.codeURL:
                return .body(#"{"device_code":"dev","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#)
            default:
                return .body(#"{"access_token":"ghu_new"}"#)
            }
        }
        if url == GitHubClient.endpoint, let action = meanwhile.withLock({ value -> (@Sendable () async -> Void)? in
            defer { value = nil }
            return value
        }) {
            await action()
        }
        switch answer {
        case .body(let body):
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        case .status(let status, let headers):
            return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        case .headers(let body, let headers):
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
        }
    }
}

private func pullRequest(_ id: String, head: String = "sha1", checks: String = "SUCCESS", title: String = "Fix",
                         number: Int = 1, updated: String = "2026-12-01T10:00:00Z", merged: String? = nil,
                         repository: String = "octo/app") -> String {
    let state = merged.map { #""state":"MERGED","mergedAt":"\#($0)","# } ?? ""
    return """
    {"__typename":"PullRequest","id":"\(id)","number":\(number),"title":"\(title)","url":"https://github.com/octo/app/pull/\(number)",\
    \(state)"isDraft":false,"updatedAt":"\(updated)","reviewDecision":null,"headRefOid":"\(head)",\
    "repository":{"nameWithOwner":"\(repository)"},"author":{"__typename":"User","login":"octocat"},\
    "statusCheckRollup":{"state":"\(checks)"},"reviews":{"nodes":[]}}
    """
}

/// The default folder's answer: created by me (`mine`), then waiting on my review (`review`); and the
/// lookups for tabs' pull requests, by alias (`c0`, …): a state, "none" for no checks, nil for not found.
/// `known`: what GitHub says of the pull requests followed by ID, as JSON (`[{"id":…,"state":…}]`).
private func answer(mine: [String], review: [String] = [], remaining: Int = 4000, lookups: [String?] = [],
                    known: String? = nil) -> ScriptedGitHub.Answer {
    let lookups = lookups.enumerated().map { index, state in
        let value = switch state {
        case nil: "null"
        case "none": #"{"pullRequest":{"statusCheckRollup":null}}"#
        case "merged": #"{"pullRequest":{"state":"MERGED","statusCheckRollup":{"state":"SUCCESS"}}}"#
        case let state?: #"{"pullRequest":{"statusCheckRollup":{"state":"\#(state)"}}}"#
        }
        return #""c\#(index)":\#(value),"#
    }.joined()
    return .body("""
        {"data":{"viewer":{"login":"octocat"},"rateLimit":{"remaining":\(remaining),"resetAt":"2026-12-01T20:00:00Z"},\(lookups)\
        \(known.map { #""known":\#($0),"# } ?? "")\
        "s0":{"issueCount":\(mine.count),"nodes":[\(mine.joined(separator: ","))]},\
        "s1":{"issueCount":\(review.count),"nodes":[\(review.joined(separator: ","))]}}}
        """)
}

@Suite("Live folders")
@MainActor
struct LiveFolderServiceTests {
    private final class Clock: Sendable {
        private let date = Mutex(Date(timeIntervalSince1970: 1_796_150_000))
        var now: Date { date.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
    }

    @MainActor
    private final class Rig {
        let store: BrowserStore
        let github = ScriptedGitHub()
        let tokens: MemoryGitHubTokenStore
        let directory: URL
        let suite: String
        let clock = Clock()
        var folders: LiveFolders!

        init(store: BrowserStore, tokens: MemoryGitHubTokenStore, directory: URL, suite: String) {
            self.store = store
            self.tokens = tokens
            self.directory = directory
            self.suite = suite
            folders = make()
        }

        func make(policy: LiveFolderRefreshPolicy = .mac, stackNamer: (any StackNamer)? = nil) -> LiveFolders {
            LiveFolders(store: store, tokens: tokens, transport: github, cacheURL: directory.appending(path: "live.json"),
                        policy: policy, stackNamer: stackNamer, now: { [clock] in clock.now }, sleep: { _ in })
        }

        func advance(_ seconds: TimeInterval) { clock.advance(seconds) }
    }

    private func rig(signedIn: Bool = true) async throws -> Rig {
        let directory = URL.temporaryDirectory.appending(path: "cormorant-live-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suite = "dev.baldyeagle.cormorant.live-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = BrowserStore(
            stateStore: JSONBrowserStateStore(fileURL: directory.appending(path: "state.json")),
            historyStore: TabHistoryStore(directory: directory.appending(path: "History", directoryHint: .isDirectory)),
            blocking: BlockingService(usesFilterLists: false, cacheDirectory: directory.appending(path: "Blocking"), defaults: defaults),
            settings: AppSettings(defaults: defaults),
            favicons: FaviconStore(directory: directory.appending(path: "Favicons", directoryHint: .isDirectory)),
            browsingHistory: nil, searchSuggestions: nil,
            focusFilter: FocusFilterSettings(defaults: defaults, systemFilterSpace: nil),
            inbox: nil, spacesSummary: nil,
            downloads: DownloadCenter(directory: directory.appending(path: "Downloads"), handoffs: []),
            platform: TestPlatform()
        )
        await store.launch()
        return Rig(store: store, tokens: MemoryGitHubTokenStore(signedIn ? GitHubToken(accessToken: "ghu_old") : nil),
                   directory: directory, suite: suite)
    }

    private func end(_ rig: Rig) {
        rig.store.terminateForTesting()
        UserDefaults.standard.removePersistentDomain(forName: rig.suite)
        try? FileManager.default.removeItem(at: rig.directory)
    }

    @Test func aRefreshFillsTheFolderAndAFailedOneKeepsItsList() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")], review: [#"{"id":"PR_a"}"#]),
                                 .status(502, [:]))

        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.rows(folder).map(\.id) == ["PR_a"])
        #expect(rig.folders.rows(folder).first?.isWaitingOnMyReview == true)
        #expect(rig.folders.login == "octocat")
        #expect(rig.folders.status(folder.id).problem == nil)

        rig.advance(120)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.rows(folder).map(\.id) == ["PR_a"], "the last list stays")
        #expect(rig.folders.status(folder.id).problem == .gitHubDown)
        #expect(!rig.folders.isOld(folder.id))
        rig.advance(16 * 60)
        #expect(rig.folders.isOld(folder.id))
    }

    @Test func aFreshListIsntFetchedAgainUnlessAsked() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: []), answer(mine: []))
        await rig.folders.refresh(folder.id, force: false)
        rig.advance(30)
        await rig.folders.refresh(folder.id, force: false)
        #expect(rig.github.graphQLRequests == 1)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.graphQLRequests == 2)
    }

    @Test func nearlyOutOfRequestsItWaitsForTheReset() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [], remaining: 100), answer(mine: []))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.graphQLRequests == 1)
    }

    @Test func aHiddenPullRequestComesBackWhenItChangesAndItsHideGoesWithIt() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a"), pullRequest("PR_b")]),
                                 answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", head: "sha2")]))
        await rig.folders.refresh(folder.id, force: true)
        let rows = rig.folders.rows(try #require(rig.store.state.liveFolder(folder.id)))
        rig.folders.hide(rows[0], in: folder.id, for: .untilItChanges)
        rig.folders.hide(rows[1], in: folder.id, for: .untilItChanges)
        var current = try #require(rig.store.state.liveFolder(folder.id))
        #expect(rig.folders.rows(current).isEmpty)
        #expect(Set(rig.folders.hiddenRows(current).map(\.hidden.id)) == ["PR_a", "PR_b"])

        rig.advance(120)
        await rig.folders.refresh(folder.id, force: true)
        current = try #require(rig.store.state.liveFolder(folder.id))
        #expect(rig.folders.rows(current).map(\.id) == ["PR_b"], "new commits")
        #expect(current.hidden.map(\.id) == ["PR_a"], "a hide that ended is let go")

        rig.folders.unhide("PR_a", in: folder.id)
        #expect(rig.folders.rows(try #require(rig.store.state.liveFolder(folder.id))).count == 2)
    }

    @Test func aHideForAPullRequestThatsGoneIsLetGoOnlyAfterACompleteRefresh() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        rig.folders.hide(try #require(rig.folders.status(folder.id).pullRequests.first), in: folder.id, for: .oneWeek)

        // The second search failed: PR_a may only be missing from it.
        rig.github.answerGraphQL(.body(#"{"data":{"s0":{"issueCount":0,"nodes":[]},"s1":null}}"#))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.hidden.count == 1)

        rig.github.answerGraphQL(answer(mine: []), answer(mine: []))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.hidden.count == 1, "one miss can be GitHub's search")
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.hidden.isEmpty == true, "merged or closed")
    }

    @Test func withEveryFilterOffNoHideIsLetGo() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        rig.folders.hide(try #require(rig.folders.status(folder.id).pullRequests.first), in: folder.id, for: .oneWeek)

        rig.store.setGitHubFilters(folder.id, GitHubPullRequestFilters())
        for _ in 0..<2 {
            rig.github.answerGraphQL(.body(#"{"data":{"s0":{"issueCount":3},"s1":{"issueCount":1}}}"#))
            await rig.folders.refresh(folder.id, force: true)
        }
        #expect(rig.store.state.liveFolder(folder.id)?.hidden.count == 1)
    }

    @Test func signingOutWhileARefreshIsOutKeepsNothingOfItsAnswer() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let folders = rig.folders!
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        rig.github.whileWaiting { await MainActor.run { folders.signOut() } }
        await folders.refresh(folder.id, force: true)
        #expect(!folders.isSignedIn)
        #expect(folders.status(folder.id).pullRequests.isEmpty)
    }

    @Test func filtersChangedWhileARefreshIsOutAreFetchedForAtOnce() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let store = rig.store
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_old")]), answer(mine: [pullRequest("PR_new")]))
        rig.github.whileWaiting {
            await MainActor.run { store.setGitHubFilters(folder.id, GitHubPullRequestFilters(createdByMe: true, reviewRequestedOfMe: true,
                                                                                               repositories: ["octo/app"])) }
        }
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.graphQLRequests == 2)
        #expect(rig.folders.status(folder.id).pullRequests.map(\.id) == ["PR_new"])
    }

    @Test func theGitHubSwitchAtItsLevelsTurnsTheFolderOff() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        #expect(rig.folders.isEnabled(folder))
        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .everywhere)
        #expect(!rig.folders.isEnabled(folder))
        rig.store.set(Settings.gitHubLiveFolders, to: true, at: .device)
        #expect(rig.folders.isEnabled(folder))
        #expect(rig.store.resolved(Settings.gitHubLiveFolders).level == .device)
        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .space(Space.defaultID))
        #expect(rig.store.resolved(Settings.gitHubLiveFolders).level == .device, "not a Space's setting")
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .device)
        #expect(!rig.folders.isEnabled(folder))

        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.graphQLRequests == 0)
    }

    @Test func signingInSavesTheTokenAndLearnsWhereTheAppIs() async throws {
        let rig = try await rig(signedIn: false)
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        #expect(!rig.folders.isSignedIn)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.status(folder.id).problem == .signedOut)

        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        rig.folders.startSignIn()
        try await until { rig.folders.status(folder.id).pullRequests.count == 1 }
        #expect(try rig.tokens.token() == GitHubToken(accessToken: "ghu_new"))
        #expect(rig.folders.signIn == nil)
        #expect(rig.folders.installations.map(\.login) == ["octocat", "octo-org"])
        #expect(rig.folders.login == "octocat")
        #expect(rig.folders.status(folder.id).counts[.owner(GitHubOwner(login: "octo-org", isOrganization: true))] == nil,
                "not counted until installations were known; next refresh counts it")

        rig.folders.signOut()
        #expect(try rig.tokens.token() == nil)
        #expect(!rig.folders.isSignedIn)
        #expect(rig.folders.rows(try #require(rig.store.state.liveFolder(folder.id))).isEmpty)
    }

    @Test func aSignInFromAnotherDeviceLearnsItsLoginWithNoFolderToRefresh() async throws {
        let rig = try await rig()
        defer { end(rig) }
        #expect(rig.folders.login == "", "a token, no login known")
        await rig.folders.refreshInstallations()
        #expect(rig.folders.login == "octocat")
        #expect(rig.github.graphQLRequests == 0)
    }

    @Test func aFolderThatTurnsUpIsFetchedForAtOnce() async throws {
        let rig = try await rig()
        defer { end(rig) }
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        try await until { rig.folders.status(folder.id).pullRequests.count == 1 }
        #expect(rig.github.graphQLRequests == 1)
    }

    @Test func aRowOpensInItsOwnTabWhichIsListedOnlyWhileItsRowIsntShownHere() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        let url = URL(string: "https://github.com/octo/app/pull/1")!

        let first = try #require(rig.store.openLiveFolderItem(url, item: "PR_a", inLiveFolder: folder.id))
        let again = rig.store.openLiveFolderItem(url, item: "PR_a", inLiveFolder: folder.id)
        #expect(again == first, "the row's tab, not another")
        #expect(rig.store.state.activeTabID == first)
        #expect(!rig.store.listedTabs.contains { $0.id == first }, "shown as its row")

        // Hidden here while it's in front: kept in the folder, drawn as its row, never listed.
        let current = { try #require(rig.store.state.liveFolder(folder.id)) }
        let pr = try #require(rig.folders.status(folder.id).pullRequests.first)
        rig.folders.hide(pr, in: folder.id, for: .oneHour)
        #expect(rig.store.state.tab(first)?.keptInLiveFolder == true)
        #expect(try rig.folders.rows(current()).map(\.id) == ["PR_a"])
        #expect(!rig.store.listedTabs.contains { $0.id == first })
        // Back: the row's tab again, kept no more.
        rig.folders.unhide(pr.id, in: folder.id)
        #expect(rig.store.state.tab(first)?.keptInLiveFolder == false)
        #expect(!rig.store.listedTabs.contains { $0.id == first })

        // The GitHub switch off on this device: no rows here, every tab listed.
        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .device)
        #expect(rig.store.listedTabs.contains { $0.id == first })
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .device)

        // Gone from the answers while in front: kept at once (so no other device closes it), drawn as it
        // last looked, never listed.
        rig.github.answerGraphQL(answer(mine: []))
        rig.advance(120)
        await rig.folders.refresh(folder.id, force: true)
        #expect(try rig.folders.rows(current()).map(\.id) == ["PR_a"])
        #expect(!rig.store.listedTabs.contains { $0.id == first })
        #expect(rig.store.state.tab(first)?.keptInLiveFolder == true)

        // Signed out: listed.
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.tab(first)?.keptInLiveFolder == false)
        #expect(!rig.store.listedTabs.contains { $0.id == first })
        rig.folders.signOut()
        #expect(rig.store.listedTabs.contains { $0.id == first })
    }

    @Test func aRowHiddenElsewhereOrBeforeThisBuildClosesItsTabOnlyAfterTheGrace() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", number: 2)]))
        await rig.folders.refresh(folder.id, force: true)
        let tabB = try #require(rig.store.openLiveFolderItem(URL(string: "https://github.com/octo/app/pull/2")!,
                                                             item: "PR_b", inLiveFolder: folder.id))
        _ = try #require(rig.store.openLiveFolderItem(URL(string: "https://github.com/octo/app/pull/1")!,
                                                      item: "PR_a", inLiveFolder: folder.id))
        // Hidden a while ago, as the state says (another device, or a build that left its tab listed):
        // its hiddenAt alone would be past the grace.
        let rowB = try #require(rig.folders.status(folder.id).pullRequests.first { $0.id == "PR_b" })
        rig.store.hide(HiddenPullRequest(id: "PR_b", until: nil, headCommit: rowB.headCommit, lastReviewAt: nil,
                                         wasWaitingOnMyReview: false, hiddenAt: rig.clock.now.addingTimeInterval(-LiveFolders.goneRowGrace)),
                       inLiveFolder: folder.id)

        rig.advance(120)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", number: 2)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.tab(tabB) != nil, "timed from now, not from when it was hidden")
        #expect(!rig.store.listedTabs.contains { $0.id == tabB }, "drawn as its row meanwhile")
        rig.advance(LiveFolders.goneRowGrace)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", number: 2)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.tab(tabB) == nil)
    }

    @Test func aTabLeftHereCountsAsLastViewedHere() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let first = try #require(rig.store.openLink(URL(string: "https://example.com/1")!, inBackground: false,
                                                    inSpace: nil, from: nil, handoff: nil))
        _ = try #require(rig.store.openLink(URL(string: "https://example.com/2")!, inBackground: false,
                                            inSpace: nil, from: nil, handoff: nil))
        rig.store.activate(first)
        let second = try #require(rig.store.state.tabs.first { $0.url?.path() == "/2" })
        #expect(rig.store.lastViewedHere[second.id] == second.lastViewedAt, "stamped on leaving, here")
        #expect(rig.store.lastViewedHere[first] == rig.store.state.tab(first)?.lastViewedAt)
    }

    @Test func withSyncOnATabViewedOnAnotherDeviceClosesOnlyOnceUnviewedAWhile() {
        let now = Date(timeIntervalSince1970: 1_796_150_000)
        let viewed = now.addingTimeInterval(-60)
        #expect(LiveFolders.mayClose(lastViewedAt: viewed, viewedHere: nil, syncing: false, now: now), "no sync: no other device")
        #expect(LiveFolders.mayClose(lastViewedAt: viewed, viewedHere: viewed, syncing: true, now: now), "last viewed here")
        #expect(!LiveFolders.mayClose(lastViewedAt: viewed, viewedHere: viewed.addingTimeInterval(-600), syncing: true, now: now),
                "viewed elsewhere since: maybe in front there")
        #expect(!LiveFolders.mayClose(lastViewedAt: viewed, viewedHere: nil, syncing: true, now: now))
        #expect(LiveFolders.mayClose(lastViewedAt: viewed, viewedHere: nil, syncing: true,
                                     now: viewed.addingTimeInterval(LiveFolders.viewedElsewhereGuard)))
    }

    @Test func aGoneRowsTabClosesAfterAWhileButTheOneInFrontIsKeptUntilItsClosed() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let current = { try #require(rig.store.state.liveFolder(folder.id)) }
        let all = [pullRequest("PR_a"), pullRequest("PR_b", number: 2), pullRequest("PR_c", number: 3),
                   pullRequest("PR_d", number: 4)]
        rig.github.answerGraphQL(answer(mine: all))
        await rig.folders.refresh(folder.id, force: true)
        let page = { (number: Int) in URL(string: "https://github.com/octo/app/pull/\(number)")! }
        let tabB = try #require(rig.store.openLiveFolderItem(page(2), item: "PR_b", inLiveFolder: folder.id))
        let tabC = try #require(rig.store.openLiveFolderItem(page(3), item: "PR_c", inLiveFolder: folder.id))
        let tabD = try #require(rig.store.openLiveFolderItem(page(4), item: "PR_d", inLiveFolder: folder.id))
        let tabA = try #require(rig.store.openLiveFolderItem(page(1), item: "PR_a", inLiveFolder: folder.id))
        #expect(rig.store.state.activeTabID == tabA)
        let reopenable = rig.store.state.closedTabs.count
        let listed = { Set(rig.store.listedTabs.map(\.id)).intersection([tabA, tabB, tabC, tabD]) }

        // Answers that miss some of the filters' pull requests close nothing, however long; the rows
        // they left out stay drawn, for their tabs.
        let incomplete = ScriptedGitHub.Answer.body("""
            {"data":{"viewer":{"login":"octocat"},"rateLimit":{"remaining":4000,"resetAt":"2026-12-01T20:00:00Z"},\
            "s0":{"issueCount":1,"nodes":[]},"s1":{"issueCount":0,"nodes":[]}}}
            """)
        for _ in 0..<2 {
            rig.advance(LiveFolders.goneRowGrace)
            rig.github.answerGraphQL(incomplete)
            await rig.folders.refresh(folder.id, force: true)
        }
        #expect([tabA, tabB, tabC, tabD].allSatisfy { rig.store.state.tab($0) != nil })
        #expect(try rig.folders.rows(current()).count == 4)
        #expect(listed().isEmpty)

        // Complete answers with only D: the others are timed from now. C comes back meanwhile (a miss).
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_d", number: 4)]))
        await rig.folders.refresh(folder.id, force: true)
        rig.advance(LiveFolders.goneRowGrace / 2)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_c", number: 3), pullRequest("PR_d", number: 4)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect([tabA, tabB, tabC, tabD].allSatisfy { rig.store.state.tab($0) != nil })
        #expect(listed().isEmpty)

        // Past the grace: B's tab closes (archived, not one to reopen); A's, in front, is kept. C was
        // gone only since the last answer: it stays a while yet.
        rig.advance(LiveFolders.goneRowGrace / 2)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_d", number: 4)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.tab(tabB) == nil)
        #expect(rig.store.state.archived.contains { $0.url == page(2) })
        #expect(rig.store.state.closedTabs.count == reopenable)
        #expect(rig.store.state.tab(tabA)?.keptInLiveFolder == true)
        #expect(rig.store.state.tab(tabC) != nil)
        #expect(try rig.folders.rows(current()).map(\.id).sorted() == ["PR_a", "PR_c", "PR_d"])
        #expect(listed().isEmpty)

        // Another tab in front now: A, kept, stays (as it would where it's in front on another device);
        // C's time is up.
        let other = try #require(rig.store.openLink(URL(string: "https://example.com/")!, inBackground: false,
                                                    inSpace: nil, from: nil, handoff: nil))
        #expect(rig.store.state.activeTabID == other)
        rig.advance(LiveFolders.goneRowGrace)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_d", number: 4)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.tab(tabC) == nil)
        #expect(rig.store.state.tab(tabA) != nil)
        #expect(try rig.folders.rows(current()).map(\.id).sorted() == ["PR_a", "PR_d"])

        // A kept row is drawn after a relaunch, from the folder's cache.
        await rig.folders.cacheWritten()
        rig.folders = rig.make()
        #expect(try rig.folders.rows(current()).map(\.id).sorted() == ["PR_a", "PR_d"])
        #expect(listed().isEmpty)

        // Hiding D here, not in front, closes its tab at once. Closing A's takes its row away.
        let rowD = try #require(rig.folders.rows(current()).first { $0.id == "PR_d" })
        rig.folders.hide(rowD, in: folder.id, for: .oneHour)
        #expect(rig.store.state.tab(tabD) == nil)
        rig.store.close(tabA)
        #expect(try rig.folders.rows(current()).isEmpty)
    }

    @Test func aNewTabListsTheSpacesLiveFolderAndNotItsRowsTabsAgain() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        let rowTab = try #require(rig.store.openLiveFolderItem(URL(string: "https://github.com/octo/app/pull/1")!,
                                                               item: "PR_a", inLiveFolder: folder.id))
        let other = try #require(rig.store.openLink(URL(string: "https://example.com/")!, inBackground: false, inSpace: nil,
                                                    from: nil, handoff: nil))

        rig.store.newTab()
        var shown = AddressPanel.shown(for: nil, lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(shown.liveFolders.map(\.id) == [folder.id])
        #expect(!shown.openTabs.contains { $0.id == rowTab }, "its row is in the folder")
        #expect(shown.openTabs.contains { $0.id == other })
        #expect(AddressPanel.shown(for: nil, lookup: .init(), in: rig.store).liveFolders.isEmpty, "no live folders asked for")

        // The GitHub switch off here: no folder, and its row's tab is an ordinary tab again.
        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .device)
        shown = AddressPanel.shown(for: nil, lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(shown.liveFolders.isEmpty)
        #expect(shown.openTabs.contains { $0.id == rowTab })
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .device)

        // Only a new tab's panel: not editing this tab's address.
        rig.store.cancelComposing()
        #expect(AddressPanel.shown(for: nil, lookup: .init(), in: rig.store, liveFolders: rig.folders).liveFolders.isEmpty)
    }

    @Test func aNewTabListsPinnedFoldersAndNotTheirTabsAgain() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let open = { (path: String) in
            rig.store.openLink(URL(string: "https://example.com/\(path)")!, inBackground: false, inSpace: nil, from: nil, handoff: nil)
        }
        let pin = try #require(open("pin"))
        let inFolder = try #require(open("folder"))
        let loose = try #require(open("loose"))
        rig.store.pin(pin)
        rig.store.pin(inFolder, place: .list)
        let folderID = try #require(rig.store.newFolder(with: inFolder, name: "Research"))

        rig.store.newTab()
        let shown = AddressPanel.shown(for: nil, lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(shown.pinItems.map(\.id) == [pin, folderID])
        #expect(shown.pins.map(\.id) == [pin])
        #expect(!shown.openTabs.contains { $0.id == inFolder }, "its folder's tile has it")
        #expect(shown.openTabs.contains { $0.id == loose })
    }

    @Test func typingFindsALiveFoldersPullRequestsByTitleRepositoryAuthorOrNumber() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", title: "Shall: fee tiers", number: 645)]))
        await rig.folders.refresh(folder.id, force: true)
        rig.store.newTab()
        func found(_ query: String) -> [String] {
            AddressPanel.shown(for: query, lookup: .init(), in: rig.store, liveFolders: rig.folders).pullRequests.map(\.pullRequest.id)
        }
        #expect(found("fee") == ["PR_b"])
        #expect(found("#645") == ["PR_b"])
        #expect(found("octo/app fix") == ["PR_a"])
        #expect(Set(found("octocat")) == ["PR_a", "PR_b"], "the author")
        #expect(found("nothing like it").isEmpty)
        #expect(found("#64").isEmpty, "a number is matched whole")
        #expect(AddressPanel.matches("#1", try #require(rig.folders.rows(folder).first { $0.id == "PR_a" })))
        #expect(AddressPanel.shown(for: "fee", lookup: .init(), in: rig.store).pullRequests.isEmpty, "no live folders asked for")

        // Hidden, switched off or signed out: not found.
        let hidden = try #require(rig.folders.rows(folder).first { $0.id == "PR_b" })
        rig.folders.hide(hidden, in: folder.id, for: .oneHour)
        #expect(found("fee").isEmpty)
        rig.folders.unhide(hidden.id, in: folder.id)
        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .device)
        #expect(found("fee").isEmpty)
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .device)
        rig.folders.signOut()
        #expect(found("fee").isEmpty)
    }

    @Test func typingFindsTheSpacesFoldersByName() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let live = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let pin = try #require(rig.store.openLink(URL(string: "https://example.com/pin")!, inBackground: false, inSpace: nil,
                                                  from: nil, handoff: nil))
        let inFolder = try #require(rig.store.openLink(URL(string: "https://example.com/paper")!, inBackground: false,
                                                       inSpace: nil, from: nil, handoff: nil))
        rig.store.pin(pin)
        rig.store.pin(inFolder, place: .list)
        let research = try #require(rig.store.newFolder(with: inFolder, name: "Research"))
        rig.store.newTab()
        func found(_ query: String, liveFolders: Bool = true) -> [UUID] {
            let shown = AddressPanel.shown(for: query, lookup: .init(), in: rig.store, liveFolders: liveFolders ? rig.folders : nil)
            return shown.pinItems.map(\.id) + shown.liveFolders.map(\.id)
        }
        #expect(found("pull requests") == [live.id])
        #expect(found("PULL") == [live.id], "ignoring case")
        #expect(found("github") == [live.id], "its source")
        #expect(found("req") == [live.id])
        #expect(found("res") == [research])
        #expect(found("e").isEmpty, "from the start of a word")
        #expect(found("example").isEmpty, "a pin is found as an open tab, not here")
        #expect(found("pull folders").isEmpty, "every word")
        #expect(found("pull", liveFolders: false).isEmpty, "no live folders asked for")

        // An open folder's tabs aren't listed again as open tabs.
        let shown = AddressPanel.shown(for: "res", lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(AddressPanel.tabsInOpenFolder(research, shown: shown, in: rig.store, liveFolders: rig.folders) == [inFolder])
        #expect(AddressPanel.tabsInOpenFolder(nil, shown: shown, in: rig.store, liveFolders: rig.folders).isEmpty)

        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .device)
        #expect(found("pull").isEmpty, "switched off")
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .device)

        // Editing a tab's address finds no folders.
        rig.store.cancelComposing()
        #expect(found("pull").isEmpty)
    }

    @Test func aPullRequestWhoseTabIsListedIsFoundAsThatTab() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        rig.store.newTab()
        var shown = AddressPanel.shown(for: "octo/app", lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(shown.pullRequests.map(\.pullRequest.id) == ["PR_a"], "no tab on it yet")

        let rowTab = try #require(rig.store.openLiveFolderItem(URL(string: "https://github.com/octo/app/pull/1")!,
                                                               item: "PR_a", inLiveFolder: folder.id))
        _ = rig.store.openLink(URL(string: "https://example.com/")!, inBackground: false, inSpace: nil, from: nil, handoff: nil)
        rig.store.newTab()
        shown = AddressPanel.shown(for: "octo/app", lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(shown.openTabs.map(\.id) == [rowTab])
        #expect(shown.pullRequests.isEmpty, "listed once, as its tab")
    }

    @Test func aMergedPullRequestStaysInItsPlaceMarkedMergedForAnHour() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let iso = { (date: Date) in ISO8601DateFormatter().string(from: date) }
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", updated: "2026-12-01T10:00:00Z", merged: nil),
                                               pullRequest("PR_b", number: 2, updated: "2026-12-01T09:00:00Z"),
                                               pullRequest("PR_c", number: 3, updated: "2026-12-01T08:00:00Z")]))
        await rig.folders.refresh(folder.id, force: true)

        // PR_b merged and left the search; PR_c was closed. Both are asked after by ID.
        let mergedAt = rig.clock.now
        rig.advance(120)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")],
                                        known: #"[{"id":"PR_a","state":"OPEN","mergedAt":null},{"id":"PR_b","state":"MERGED","mergedAt":"\#(iso(mergedAt))"},{"id":"PR_c","state":"CLOSED","mergedAt":null}]"#))
        await rig.folders.refresh(folder.id, force: true)
        #expect(Set(rig.github.lastFollowed) == ["PR_a", "PR_b", "PR_c"])
        #expect(rig.folders.rows(folder).map(\.id) == ["PR_a", "PR_b"], "where it was")
        #expect(rig.folders.rows(folder).map(\.isMerged) == [false, true])

        // Asked after again; an answer that doesn't say (unread) leaves it merged.
        rig.advance(120)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")], known: "[null,null]"))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastFollowed.contains("PR_b"))
        #expect(rig.folders.rows(folder).map(\.id) == ["PR_a", "PR_b"])

        // An hour after it merged it's gone, refreshed or not.
        rig.advance(LiveFolders.mergedRowLifetime)
        #expect(rig.folders.rows(folder).map(\.id) == ["PR_a"])
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.status(folder.id).pullRequests.map(\.id) == ["PR_a"])
        #expect(!rig.github.lastFollowed.contains("PR_c"), "a closed one is forgotten")
    }

    @Test func aTabOnAPullRequestMergedWhileItsChecksRanIsLookedUpNotLeftRunning() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", checks: "PENDING", number: 2)]))
        await rig.folders.refresh(folder.id, force: true)
        let url = URL(string: "https://github.com/octo/app/pull/2")!
        _ = try #require(rig.store.openLiveFolderItem(url, item: "PR_b", inLiveFolder: folder.id))
        #expect(rig.folders.checks(forTabAt: url) == .pending)

        let mergedAt = ISO8601DateFormatter().string(from: rig.clock.now)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")],
                                        known: #"[{"id":"PR_b","state":"MERGED","mergedAt":"\#(mergedAt)"}]"#))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.rows(folder).first { $0.id == "PR_b" }?.isMerged == true)
        #expect(rig.folders.checks(forTabAt: url) == nil, "not its checks from before it merged")
        #expect(rig.folders.tabMark(forTabAt: url) == .merged)

        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")], lookups: ["SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups == [2])
        #expect(rig.folders.checks(forTabAt: url) == .success)
        #expect(rig.folders.tabMark(forTabAt: url) == .merged, "merged, whatever its checks did")

        // Past its hour, before the refresh that drops the row, it still says merged.
        rig.advance(LiveFolders.mergedRowLifetime - 5 * 60)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")], lookups: ["SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.rows(folder).contains { $0.id == "PR_b" }, "just inside its hour")
        rig.advance(10 * 60)
        #expect(rig.folders.tabMark(forTabAt: url) == .merged, "the row's hour is up, not refreshed away yet")

        // Its row gone after the hour, a lookup says it merged.
        rig.advance(LiveFolders.mergedRowLifetime)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")], lookups: ["merged"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups == [2])
        #expect(rig.folders.tabMark(forTabAt: url) == .merged)
        #expect(LiveFolderWording.ChecksMark.merged.label == "Merged")
        // Known merged, it isn't asked about again.
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups.isEmpty)
        #expect(rig.folders.tabMark(forTabAt: url) == .merged)
    }

    @Test func aTabOnAMergedPullRequestNoFolderHoldsIsMarkedMerged() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let url = URL(string: "https://github.com/octo/app/pull/9")!
        _ = openTab(url.absoluteString, in: rig, viewed: 0)
        rig.github.answerGraphQL(answer(mine: [], lookups: ["merged"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: url) == .success)
        #expect(rig.folders.tabMark(forTabAt: url) == .merged)
        // A merge is for good: not asked about again, still merged.
        rig.github.answerGraphQL(answer(mine: []))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups.isEmpty)
        #expect(rig.folders.tabMark(forTabAt: url) == .merged)
        // A relaunch shows it at once.
        await rig.folders.cacheWritten()
        let relaunched = rig.make()
        #expect(relaunched.tabMark(forTabAt: url) == .merged)
    }

    @Test func anAnswerLostToTheFollowedIDsIsAskedAgainWithoutThem() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        rig.github.answerGraphQL(.body(#"{"data":null,"errors":[{"message":"Too many IDs"}]}"#),
                                 answer(mine: [pullRequest("PR_a"), pullRequest("PR_b", number: 2)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.status(folder.id).problem == nil)
        #expect(rig.folders.rows(folder).map(\.id).sorted() == ["PR_a", "PR_b"])
        #expect(rig.github.lastFollowed.isEmpty, "asked again without them")
    }

    @Test func aMergedRowLeavesWithTheFilterThatFoundIt() {
        var held = GitHubPullRequest(id: "PR_b", number: 2, title: "Fix", url: URL(string: "https://github.com/octo/app/pull/2")!,
                                     repository: "octo/app", author: "octocat", updatedAt: .now, matched: [.createdByMe])
        let now = Date.now
        var results = GitHubPullRequestResults()
        results.mergedAt = ["PR_b": now]
        #expect(LiveFolders.rows(after: results, before: [held], filters: [.createdByMe], now: now).map(\.id) == ["PR_b"])
        #expect(LiveFolders.rows(after: results, before: [held], filters: [.reviewRequestedOfMe], now: now).isEmpty,
                "the filters changed: it isn't this folder's any more")
        held.mergedAt = now.addingTimeInterval(-LiveFolders.mergedRowLifetime)
        #expect(LiveFolders.rows(after: GitHubPullRequestResults(), before: [held], filters: [.createdByMe], now: now).isEmpty)
    }

    @Test func oneSearchStillFindsAfterItMergedShowsMergedInItsPlace() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", updated: "2026-12-01T10:00:00Z"),
                                               pullRequest("PR_b", number: 2, updated: "2026-12-01T09:00:00Z")]))
        await rig.folders.refresh(folder.id, force: true)
        // Merging moved its updatedAt; search's index hasn't caught up with its state.
        let mergedAt = ISO8601DateFormatter().string(from: rig.clock.now)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", updated: "2026-12-01T10:00:00Z"),
                                               pullRequest("PR_b", number: 2, updated: "2026-12-01T11:00:00Z", merged: mergedAt)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.rows(folder).map(\.id) == ["PR_a", "PR_b"], "where it was, not moved up")
        #expect(rig.folders.rows(folder).last?.isMerged == true)
        #expect(LiveFolderWording.checksMark(try #require(rig.folders.rows(folder).last)) == nil, "no checks once merged")
    }

    @Test func aRelaunchShowsTheLastListAtOnce() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.cacheWritten()

        let relaunched = rig.make()
        #expect(relaunched.rows(folder).map(\.id) == ["PR_a"])
        #expect(relaunched.login == "octocat")
    }

    @Test func stacksComeFromEachRepositorysListAndSurviveAMissedAnswer() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let prs = [pullRequest("PR_a", number: 7), pullRequest("PR_b", number: 8, updated: "2026-12-01T09:00:00Z"),
                   pullRequest("PR_c", number: 3, updated: "2026-12-01T08:00:00Z", repository: "octo/site")]
        // Each row's place, "2/2", or "-" for none.
        let stacks = { (folders: LiveFolders) in
            Dictionary(uniqueKeysWithValues: folders.rows(folder).map { ($0.id, $0.stack.map { "\($0.position)/\($0.size)" } ?? "-") })
        }
        let asked = { rig.github.stacksRequests.count }

        rig.github.answerGraphQL(answer(mine: prs), answer(mine: prs), answer(mine: prs))
        rig.github.answerStacks("octo/app", .body(#"[{"number":2,"open":true,"pull_requests":[{"number":6},{"number":7}]},{"number":1,"open":false,"pull_requests":[{"number":8},{"number":9}]}]"#))
        await rig.folders.refresh(folder.id, force: true)
        #expect(Set(rig.github.stacksRequests.map { $0.path() }) == ["/repos/octo/app/stacks", "/repos/octo/site/stacks"])
        #expect(stacks(rig.folders) == ["PR_a": "2/2", "PR_b": "-", "PR_c": "-"],
                "only open stacks; a repository with none has none")

        // Moments later (another folder, or Refresh): the same answers, not asked for again.
        await rig.folders.refresh(folder.id, force: true)
        #expect(asked() == 2)
        #expect(stacks(rig.folders)["PR_a"] == "2/2")

        // A minute on, octo/app's list fails and octo/site's comes: each keeps or takes its place.
        rig.clock.advance(60)
        rig.github.answerStacks("octo/app", .status(502, [:]))
        rig.github.answerStacks("octo/site", .body(#"[{"number":4,"open":true,"pull_requests":[{"number":3},{"number":10}]}]"#))
        await rig.folders.refresh(folder.id, force: true)
        #expect(asked() == 4)
        #expect(stacks(rig.folders) == ["PR_a": "2/2", "PR_b": "-", "PR_c": "1/2"])

        // After a relaunch, with octo/app's list failing: its pull requests keep the places they were
        // shown with; one new since has none.
        await rig.folders.cacheWritten()
        let relaunched = rig.make()
        let more = prs + [pullRequest("PR_d", number: 11, updated: "2026-12-01T07:00:00Z")]
        rig.github.answerGraphQL(answer(mine: more), answer(mine: more), answer(mine: more))
        rig.github.answerStacks("octo/app", .status(502, [:]))
        await relaunched.refresh(folder.id, force: true)
        #expect(stacks(relaunched) == ["PR_a": "2/2", "PR_b": "-", "PR_c": "-", "PR_d": "-"])

        // A failed list isn't asked for again a minute on, only after a while.
        let before = asked()
        rig.clock.advance(60)
        await relaunched.refresh(folder.id, force: true)
        #expect(asked() == before + 1, "octo/site's only")

        // Its list answers again, without that stack: the mark goes.
        rig.clock.advance(LiveFolders.stacksRetryAfter)
        await relaunched.refresh(folder.id, force: true)
        #expect(stacks(relaunched) == ["PR_a": "-", "PR_b": "-", "PR_c": "-", "PR_d": "-"])
    }

    @Test func aStacksPageTabIsShownByItsHeaderNotListedAgain() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let prs = [pullRequest("PR_a", number: 7), pullRequest("PR_b", number: 8, updated: "2026-12-01T09:00:00Z")]
        rig.github.answerGraphQL(answer(mine: prs))
        rig.github.answerStacks("octo/app", .body(#"[{"number":2,"open":true,"pull_requests":[{"number":7},{"number":8}]}]"#))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.items(folder).map(\.id) == ["stack:octo/app#2"])
        let stack = try #require(rig.folders.items(folder).first.flatMap { if case .stack(let stack) = $0 { stack } else { nil } })
        let url = try #require(stack.url)
        let pageTab = try #require(rig.store.openLiveFolderItem(url, item: stack.id, inLiveFolder: folder.id))
        #expect(rig.folders.tabsShownAsRows.contains(pageTab))
        rig.store.newTab()
        let shown = AddressPanel.shown(for: "pull", lookup: .init(), in: rig.store, liveFolders: rig.folders)
        #expect(AddressPanel.tabsInOpenFolder(folder.id, shown: shown, in: rig.store, liveFolders: rig.folders).contains(pageTab))
    }

    @Test func aRateLimitedStacksListIsntAskedForUntilItResets() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let reset = Int(rig.clock.now.timeIntervalSince1970) + 600
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]), answer(mine: [pullRequest("PR_a")]),
                                 answer(mine: [pullRequest("PR_a")]))
        rig.github.answerStacks("octo/app", .status(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(reset)"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.status(folder.id).problem == nil, "the folder's rows still come")
        rig.clock.advance(60)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.stacksRequests.count == 1)
        rig.clock.advance(600)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.stacksRequests.count == 2)
    }

    @Test func theDemoGitHubShowsOneOfEachStatus() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let demo = LiveFolders.demo(store: rig.store, policy: .mac)
        await demo.refreshInstallations()
        await demo.refresh(folder.id, force: true)
        let rows = demo.rows(folder)
        #expect(rows.map(\.number) == [645, 69, 66, 12, 68])
        #expect(rows.first?.isWaitingOnMyReview == true)
        #expect(rows.contains { $0.stack?.position == 2 && $0.stack?.size == 3 && $0.checks == .pending })
        #expect(demo.items(folder).map(\.id) == ["PR_demo645", "stack:octocat/cormorant#70", "PR_demo12", "PR_demo68"])
        #expect(demo.installations.count == 2)

        rig.store.setGitHubFilters(folder.id, GitHubPullRequestFilters(owners: [GitHubOwner(login: "octocat", isOrganization: false)]))
        await demo.refresh(folder.id, force: true)
        #expect(demo.rows(try #require(rig.store.state.liveFolder(folder.id))).contains { $0.authorIsBot && $0.reviewDecision == .approved })
    }

    // MARK: Pull request tabs' checks

    private func openTab(_ url: String, in rig: Rig, viewed: TimeInterval) -> Tab {
        var tab: Tab!
        rig.store.changeState {
            tab = $0.openTab(url: URL(string: url), activate: false, now: rig.clock.now.addingTimeInterval(viewed))
        }
        return tab
    }

    @Test func aPullRequestTabShowsItsRowsChecksOrALookupsFromTheFoldersOwnRequest() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let inFolder = URL(string: "https://github.com/octo/app/pull/1/files")!
        let other = URL(string: "https://github.com/octo/app/pull/2")!
        _ = openTab(inFolder.absoluteString, in: rig, viewed: 0)
        let otherTab = openTab(other.absoluteString, in: rig, viewed: 10)
        _ = openTab("https://github.com/octo/app/pull/2/checks", in: rig, viewed: 5)
        #expect(rig.folders.checks(forTabAt: other) == nil, "nothing until a refresh")

        // Before the folder holds anything, every pull request tab is looked up, the last viewed first.
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", checks: "FAILURE")], lookups: ["PENDING", "SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.graphQLRequests == 1)
        #expect(rig.github.lastLookups == [2, 1])
        #expect(rig.folders.checks(forTabAt: other) == .pending)
        #expect(rig.folders.checks(forTabAt: inFolder) == .failure, "the folder's row, not the lookup")
        #expect(rig.folders.checks(forTabAt: URL(string: "https://github.com/octo/app/pull/3")) == nil)
        #expect(rig.folders.checks(forTabAt: URL(string: "https://example.com/")) == nil)

        // The folder holds #1 now: only #2 is looked up. Answered with no checks: no dot.
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", checks: "SUCCESS")], lookups: ["none"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups == [2])
        #expect(rig.folders.checks(forTabAt: other) == nil)
        #expect(rig.folders.checks(forTabAt: inFolder) == .success)

        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")], lookups: ["ERROR"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: other) == .error)

        // A refresh that fails keeps every dot, until the news is over 15 minutes old.
        rig.github.answerGraphQL(.status(502, [:]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: other) == .error)
        rig.advance(16 * 60)
        #expect(rig.folders.checks(forTabAt: other) == nil, "old news")
        #expect(rig.folders.checks(forTabAt: inFolder) == nil)
        rig.advance(-16 * 60)

        // Closed: no longer looked up, nor shown.
        for tab in rig.store.state.tabs where tab.url?.host() == "github.com" {
            rig.store.changeState { $0.close(tabID: tab.id) }
        }
        #expect(!rig.store.state.tabs.contains { $0.id == otherTab.id })
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups.isEmpty)
        #expect(rig.folders.tabChecks.isEmpty)
        #expect(rig.github.graphQLRequests == 5, "one request per refresh, never one of its own")
    }

    @Test func aLookupGitHubDoesntAnswerLosesItsDotAndIsntAskedAgainUntilTheSignInChanges() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let gone = URL(string: "https://github.com/octo/app/pull/2")!
        _ = openTab(gone.absoluteString, in: rig, viewed: 10)
        _ = openTab("https://github.com/octo/app/pull/3", in: rig, viewed: 0)
        rig.github.answerGraphQL(answer(mine: [], lookups: ["FAILURE", "SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: gone) == .failure)

        // Not found (deleted, or no longer readable by this account).
        rig.github.answerGraphQL(answer(mine: [], lookups: [nil, "SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: gone) == nil)
        rig.github.answerGraphQL(answer(mine: []))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups == [3])

        // Signed out elsewhere (iCloud Keychain): the dots go; signed in again: it's asked about again.
        try rig.tokens.delete(ifStill: nil)
        rig.folders.appDidBecomeActive()
        await rig.folders.activation?.value
        rig.folders.appDidResignActive()
        #expect(rig.folders.tabChecks.isEmpty)
        try rig.tokens.save(GitHubToken(accessToken: "ghu_other"))
        rig.github.answerGraphQL(answer(mine: [], lookups: ["PENDING", "SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups == [2, 3])
        #expect(rig.folders.checks(forTabAt: gone) == .pending)
    }

    @Test func aPullRequestThatLeavesTheFolderKeepsItsDotUntilItsLookedUp() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let url = URL(string: "https://github.com/octo/app/pull/1")!
        _ = openTab(url.absoluteString, in: rig, viewed: 0)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", checks: "PENDING")], lookups: ["PENDING"]))
        await rig.folders.refresh(folder.id, force: true)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a", checks: "FAILURE")]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups.isEmpty, "the folder holds it")
        #expect(rig.folders.checks(forTabAt: url) == .failure)

        rig.github.answerGraphQL(answer(mine: []))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: url) == .failure, "its row's last checks")
        rig.github.answerGraphQL(answer(mine: [], lookups: ["SUCCESS"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups == [1])
        #expect(rig.folders.checks(forTabAt: url) == .success)
    }

    @Test func singleSignOnLeavingOutATabsLookupDoesntMarkTheFolder() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        _ = openTab("https://github.com/saml-org/app/pull/5", in: rig, viewed: 0)
        let partial = ScriptedGitHub.Answer.withHeaders(answer(mine: [pullRequest("PR_a")], lookups: [nil]),
                                                    ["X-GitHub-SSO": "partial-results; organizations=1"])
        rig.github.answerGraphQL(partial)
        await rig.folders.refresh(folder.id, force: true)
        #expect(!rig.folders.status(folder.id).hidesSingleSignOnOrganizations, "it may be the lookup's")
        #expect(rig.folders.status(folder.id).pullRequests.map(\.id) == ["PR_a"])

        // Not looked up again; the header now can only be about the folder's searches.
        rig.github.answerGraphQL(.withHeaders(answer(mine: [pullRequest("PR_a")]), ["X-GitHub-SSO": "partial-results; organizations=1"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.lastLookups.isEmpty)
        #expect(rig.folders.status(folder.id).hidesSingleSignOnOrganizations)
    }

    @Test func aCacheFromBeforeTabDotsStillLoads() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.cacheWritten()
        let file = rig.directory.appending(path: "live.json")
        var cache = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(cache.removeValue(forKey: "tabChecks") != nil)
        try JSONSerialization.data(withJSONObject: cache).write(to: file)
        #expect(rig.make().rows(folder).map(\.id) == ["PR_a"])
    }

    @Test func noDotWithoutAnEnabledFolderOrASignIn() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let url = URL(string: "https://github.com/octo/app/pull/2")!
        _ = openTab(url.absoluteString, in: rig, viewed: 0)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerGraphQL(answer(mine: [], lookups: ["FAILURE"]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.checks(forTabAt: url) == .failure)

        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .everywhere)
        #expect(rig.folders.checks(forTabAt: url) == nil, "GitHub's switch off")
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .everywhere)
        #expect(rig.folders.checks(forTabAt: url) == .failure)

        rig.store.deleteLiveFolder(folder.id)
        #expect(rig.folders.checks(forTabAt: url) == nil, "no live folder")
        rig.store.addGitHubLiveFolder(inSpace: Space.defaultID)
        rig.folders.signOut()
        #expect(rig.folders.checks(forTabAt: url) == nil, "signed out")
        #expect(rig.folders.tabChecks.isEmpty)
        #expect(rig.github.graphQLRequests == 1)
    }

    @Test func anIncognitoTabIsNeverLookedUp() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.store.changeState { $0.openIncognitoTab(url: URL(string: "https://github.com/octo/app/pull/2"), activate: false) }
        #expect(rig.store.state.tabs.contains { $0.isIncognito })
        rig.github.answerGraphQL(answer(mine: []))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.github.graphQLRequests == 1)
        #expect(rig.github.lastLookups.isEmpty)
    }

    @Test func aRelaunchShowsTheLastDotsAtOnce() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let url = URL(string: "https://github.com/octo/app/pull/2")!
        _ = openTab(url.absoluteString, in: rig, viewed: 0)
        rig.github.answerGraphQL(answer(mine: [], lookups: ["PENDING"]))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.cacheWritten()
        #expect(rig.make().checks(forTabAt: url) == .pending)
    }

    @Test func theDemoGitHubAnswersTabsLookups() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        for (index, url) in DemoGitHubTransport.tabPullRequests.enumerated() {
            _ = openTab(url.absoluteString, in: rig, viewed: TimeInterval(index))
        }
        let demo = LiveFolders.demo(store: rig.store, policy: .mac)
        await demo.refresh(folder.id, force: true)
        #expect(DemoGitHubTransport.tabPullRequests.map { demo.checks(forTabAt: $0) } == [.pending, .failure, .success])
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            if ContinuousClock.now > deadline { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// A Keychain slow to answer: a read it's told to hold answers with what was there when it began, but
/// only once released (securityd answering, late, a read asked before a sign-out).
private final class SlowKeychain: GitHubTokenStore {
    private let stored = Mutex<GitHubToken?>(GitHubToken(accessToken: "ghu_old"))
    /// Reads to let through before the one held; nil: none held.
    private let passing = Mutex<Int?>(nil)
    /// Whether the held read has begun (or never will), and who waits to know.
    private let began = Mutex<(Bool?, CheckedContinuation<Bool, Never>?)>((nil, nil))
    private let released = DispatchSemaphore(value: 0)

    func hold(readAfter skipped: Int) { passing.withLock { $0 = skipped } }
    /// Returns once the held read has begun: true; or, if `noReadWasHeld` comes first, false.
    func heldReadBegan() async -> Bool {
        await withCheckedContinuation { waiter in
            let answer = began.withLock { began -> Bool? in
                if began.0 == nil { began.1 = waiter }
                return began.0
            }
            if let answer { waiter.resume(returning: answer) }
        }
    }
    /// What was to read the Keychain is done: a read not held by now never will be.
    func noReadWasHeld() { settle(false) }

    private func settle(_ held: Bool) {
        began.withLock { began -> CheckedContinuation<Bool, Never>? in
            guard began.0 == nil else { return nil }
            began.0 = held
            return began.1.take()
        }?.resume(returning: held)
    }
    func release() { released.signal() }

    func token() throws -> GitHubToken? {
        let value = stored.withLock { $0 }
        let holds = passing.withLock { passing -> Bool in
            guard let left = passing else { return false }
            passing = left == 0 ? nil : left - 1
            return left == 0
        }
        if holds {
            settle(true)
            released.wait()
        }
        return value
    }
    func save(_ token: GitHubToken) throws { stored.withLock { $0 = token } }
    func delete(ifStill token: GitHubToken?) throws { stored.withLock { if token == nil || $0 == token { $0 = nil } } }
}

extension LiveFolderServiceTests {
    private func folders(_ rig: Rig, keychain: SlowKeychain) -> LiveFolders {
        LiveFolders(store: rig.store, tokens: keychain, transport: rig.github,
                    cacheURL: rig.directory.appending(path: "slow-keychain.json"), policy: .mac,
                    now: { .now }, sleep: { _ in })
    }

    /// Signed out while a refresh's last Keychain read was out, the old sign-in in its answer: nothing
    /// of the refresh is kept.
    @Test(.timeLimit(.minutes(1))) func signingOutWhileTheKeychainIsReadKeepsNothingOfARefresh() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let keychain = SlowKeychain()
        let folders = folders(rig, keychain: keychain)
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        // After GitHub answers: still signed in (before the stacks), still signed in (after), then the last.
        rig.github.whileWaiting { keychain.hold(readAfter: 2) }
        let refresh = Task {
            await folders.refresh(folder.id, force: true)
            keychain.noReadWasHeld()
        }
        try #require(await keychain.heldReadBegan(), "the refresh read the Keychain fewer times")
        folders.signOut()
        keychain.release()
        await refresh.value
        #expect(!folders.isSignedIn)
        #expect(folders.status(folder.id).pullRequests.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func signingOutWhileTheKeychainIsReadKeepsNoAccount() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let keychain = SlowKeychain()
        let folders = folders(rig, keychain: keychain)
        // The one after asking GitHub who's signed in.
        keychain.hold(readAfter: 1)
        let refresh = Task {
            await folders.refreshInstallations()
            keychain.noReadWasHeld()
        }
        try #require(await keychain.heldReadBegan(), "asking for the installations read the Keychain fewer times")
        folders.signOut()
        keychain.release()
        await refresh.value
        #expect(!folders.isSignedIn)
        #expect(folders.login == nil)
    }
}

/// Names stacks as told, keeping what it was asked; `gated`, each naming waits for `release()`.
private final class FakeStackNamer: StackNamer {
    private let state = Mutex<(names: [String?], asked: [StackNamingRequest], available: Bool, fails: Bool)>(([], [], true, false))
    private let gate: AsyncStream<Void>?
    private let opening: AsyncStream<Void>.Continuation?

    init(gated: Bool = false) {
        if gated {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            gate = stream
            opening = continuation
        } else {
            gate = nil
            opening = nil
        }
    }

    /// What the next namings answer, in turn; past these, "Shall tools".
    func answer(_ names: String?...) { state.withLock { $0.names += names } }
    func setAvailable(_ available: Bool) { state.withLock { $0.available = available } }
    func setFails(_ fails: Bool) { state.withLock { $0.fails = fails } }
    func release() { opening?.yield() }
    var asked: [StackNamingRequest] { state.withLock { $0.asked } }

    var availability: StackNamerAvailability { state.withLock { $0.available } ? .available : .turnedOff }

    func name(_ request: StackNamingRequest) async throws -> String? {
        state.withLock { $0.asked.append(request) }
        if let gate { for await _ in gate { break } }
        if state.withLock({ $0.fails }) { throw CancellationError() }
        return state.withLock { $0.names.isEmpty ? "Shall tools" : $0.names.removeFirst() }
    }
}

extension LiveFolderServiceTests {
    /// Stack #2 in octo/app: #8 at the bottom, #7 on it, #9 on that (not in the folder until `with9`).
    private static let shallStack =
        #"[{"number":2,"open":true,"base":{"ref":"main"},"pull_requests":[{"number":8,"head":{"ref":"t3/tool-workers"}},{"number":7,"head":{"ref":"t3/shall-analyses"}},{"number":9,"head":{"ref":"t3/shall-reports"}}]}]"#

    private static func shallRows(top: String = "feat(shall): analyses and runs", with9: Bool = false) -> [String] {
        [pullRequest("PR_a", title: top, number: 7),
         pullRequest("PR_b", title: "feat: sizing and flight simulator workers", number: 8, updated: "2026-12-01T09:00:00Z")]
            + (with9 ? [pullRequest("PR_c", title: "feat(shall): reports", number: 9, updated: "2026-12-01T11:00:00Z")] : [])
    }

    private static func stack(_ folders: LiveFolders, _ folder: LiveFolder, in store: BrowserStore) throws -> LiveFolderStack {
        let current = try #require(store.state.liveFolder(folder.id))
        let stacks = folders.items(current).compactMap { if case .stack(let stack) = $0 { stack } else { nil } }
        return try #require(stacks.first)
    }

    @Test func aStackIsNamedOnceThenAgainOnlyForANewPullRequestOrAnEditedTitle() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let namer = FakeStackNamer()
        rig.folders = rig.make(stackNamer: namer)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerStacks("octo/app", .body(Self.shallStack))

        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        var stack = try Self.stack(rig.folders, folder, in: rig.store)
        #expect(stack.name == "Shall tools")
        #expect(stack.ruleName == "shall")
        #expect(namer.asked.map { $0.pullRequests.map(\.title) } == [["feat(shall): analyses and runs", "feat: sizing and flight simulator workers"]])
        #expect(namer.asked.first?.pullRequests.map(\.branch) == ["t3/shall-analyses", "t3/tool-workers"])
        #expect(namer.asked.first?.base == "main")
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.id) == ["octo/app#2"])

        // The same stack again: not asked.
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 1)

        // #8 leaves the folder (merged an hour ago, say): the stack is one row, its name kept.
        rig.github.answerGraphQL(answer(mine: [Self.shallRows()[0]]))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 1)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.first?.name == "Shall tools")

        // #8 back: nothing new, so no new name.
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 1)

        // #7's title edited: named again.
        namer.answer("Shall analyses")
        rig.github.answerGraphQL(answer(mine: Self.shallRows(top: "feat(shall): analyses, runs and charts")))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 2)
        stack = try Self.stack(rig.folders, folder, in: rig.store)
        #expect(stack.name == "Shall analyses")

        // #9 joins the folder: named again, from all three.
        namer.answer("Shall analyses and reports")
        rig.github.answerGraphQL(answer(mine: Self.shallRows(top: "feat(shall): analyses, runs and charts", with9: true)))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 3)
        #expect(namer.asked.last?.pullRequests.count == 3)
        stack = try Self.stack(rig.folders, folder, in: rig.store)
        #expect(stack.name == "Shall analyses and reports")
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.first?.madeFrom.count == 3)
    }

    @Test func withNoModelOrNoNameTheRulesNameTheStackAndNothingIsWritten() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let namer = FakeStackNamer()
        namer.setAvailable(false)
        rig.folders = rig.make(stackNamer: namer)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.isEmpty, "Apple Intelligence off, or its model not downloaded")
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "shall")
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames == [])

        // Ready now, but the model has nothing worth showing (a refusal): asked once, not at every
        // refresh. Then it fails as a busy or rate-limited model does: asked again at the next.
        namer.setAvailable(true)
        namer.answer(nil)
        rig.github.answerGraphQL(answer(mine: Self.shallRows()), answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 1)
        namer.setFails(true)
        rig.github.answerGraphQL(answer(mine: Self.shallRows(top: "feat(shall): runs")), answer(mine: Self.shallRows(top: "feat(shall): runs")))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 2)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames == [])
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "shall")
        namer.setFails(false)
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 3)
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "Shall tools")

        // A title edited again, and the model gives no name for it: the name it's outgrown gives way to
        // the rules', as on a device without the model, rather than stand until the next launch.
        namer.answer(nil)
        rig.github.answerGraphQL(answer(mine: Self.shallRows(top: "feat(shall): runs and charts")))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 4)
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "shall")
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.name) == ["Shall tools"], "kept for the other devices")
    }

    @Test func aNamingWaitingWhenTheChoiceChangesIsntAskedOrKept() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let namer = FakeStackNamer(gated: true)
        rig.folders = rig.make(stackNamer: namer)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()), answer(mine: Self.shallRows(top: "feat(shall): runs")))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.refresh(folder.id, force: true)
        try await until { namer.asked.count == 1 }
        #expect(rig.folders.stacksAskedToName == 2, "the second waits for the first")

        // From Titles picked while the first is with the model and the second waits: neither is kept,
        // and the second isn't asked.
        rig.store.set(Settings.stackNames, to: .titles, at: .device)
        namer.release()
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 1)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames == [])
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "shall")
    }

    @Test func fromTitlesOrByNumberTheModelIsntAskedAndSwitchingBackNamesAtOnce() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let namer = FakeStackNamer()
        rig.folders = rig.make(stackNamer: namer)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        #expect(rig.store.resolved(Settings.stackNames).value == .appleIntelligence, "the default")
        rig.store.set(Settings.stackNames, to: .number, at: .device)
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.isEmpty)
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "Stack #2")
        rig.store.set(Settings.stackNames, to: .titles, at: .device)
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "shall")

        // Back to Apple Intelligence (this device's choice reset to everywhere's): named now, not at the next refresh.
        rig.store.set(Settings.stackNames, to: nil, at: .device)
        try await until { namer.asked.count == 1 }
        await rig.folders.stacksNamed()
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "Shall tools")
    }

    @Test func aStackNamesChoiceFromAnotherDeviceTakesEffectAtOnce() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let namer = FakeStackNamer()
        rig.folders = rig.make(stackNamer: namer)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.store.set(Settings.stackNames, to: .titles, at: .everywhere)
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(namer.asked.isEmpty)

        // Everywhere's choice, changed on another device and arriving by sync: named with no refresh.
        rig.store.set(Settings.stackNames, to: .appleIntelligence, at: .everywhere)
        let theirs = rig.store.state.shared
        rig.store.set(Settings.stackNames, to: .titles, at: .everywhere)
        rig.store.applyFromSync(theirs)
        try await until { namer.asked.count == 1 }
        await rig.folders.stacksNamed()
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "Shall tools")
    }

    @Test func aNameAnotherDeviceMadeStandsAndOneMadeForAStackThatChangedMeanwhileIsDropped() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let namer = FakeStackNamer(gated: true)
        rig.folders = rig.make(stackNamer: namer)
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerStacks("octo/app", .body(Self.shallStack))

        // The other device named it already, from both: not asked here.
        let both = [StackName.fingerprint(number: 7, title: "feat(shall): analyses and runs"),
                    StackName.fingerprint(number: 8, title: "feat: sizing and flight simulator workers")]
        rig.store.setStackName(StackName(id: "octo/app#2", name: "From the Mac", madeFrom: both, namedAt: rig.clock.now),
                               inLiveFolder: folder.id)
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.folders.stacksAskedToName == 0, "not even waiting its turn")
        #expect(try Self.stack(rig.folders, folder, in: rig.store).name == "From the Mac")

        // #7's title edited, then edited again while the model's at work: the first name is for a stack
        // that's gone, so only the second is kept.
        namer.answer("First", "Second")
        rig.github.answerGraphQL(answer(mine: Self.shallRows(top: "feat(shall): runs")),
                                 answer(mine: Self.shallRows(top: "feat(shall): runs and charts")))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.refresh(folder.id, force: true)
        namer.release()
        namer.release()
        await rig.folders.stacksNamed()
        #expect(namer.asked.count == 2)
        let named = try #require(rig.store.state.liveFolder(folder.id)?.stackNames.first)
        #expect(named.name == "Second")
        #expect(Set(named.madeFrom) == [StackName.fingerprint(number: 7, title: "feat(shall): runs and charts"), both[1]])
    }

    @Test func aGoneStacksNameIsPrunedAfterACompleteAnswerOnceItsAnHourOld() async throws {
        let rig = try await rig()
        defer { end(rig) }
        rig.folders = rig.make(stackNamer: FakeStackNamer())
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.store.setStackName(StackName(id: "octo/app#5", name: "Elsewhere", madeFrom: [], namedAt: rig.clock.now),
                               inLiveFolder: folder.id)
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(Set(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.id) ?? []) == ["octo/app#2", "octo/app#5"],
                "a name just made, for a stack this device's list doesn't hold yet, stays")

        // An hour on, a complete answer: the name of the stack no row is in goes.
        rig.advance(LiveFolders.stackNameGrace)
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.id) == ["octo/app#2"])

        // A failed answer prunes nothing; a complete one without the stack does.
        rig.github.answerGraphQL(.status(502, [:]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.id) == ["octo/app#2"])
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_z", number: 40)]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.isEmpty == true)
    }

    @Test func aNameIsntPrunedWhenItsRepositorysStacksWerentHeard() async throws {
        let rig = try await rig()
        defer { end(rig) }
        rig.folders = rig.make(stackNamer: FakeStackNamer())
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        rig.github.answerStacks("octo/app", .body(Self.shallStack))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await rig.folders.refresh(folder.id, force: true)
        await rig.folders.stacksNamed()
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.id) == ["octo/app#2"])

        // A relaunch with no cache (signed out and in, say), an hour on, octo/app's stacks list failing:
        // its rows have no places, which says nothing of the stack. The name stays.
        await rig.folders.cacheWritten()
        try FileManager.default.removeItem(at: rig.directory.appending(path: "live.json"))
        rig.advance(LiveFolders.stackNameGrace)
        let relaunched = rig.make(stackNamer: FakeStackNamer())
        rig.github.answerStacks("octo/app", .status(502, [:]))
        rig.github.answerGraphQL(answer(mine: Self.shallRows()))
        await relaunched.refresh(folder.id, force: true)
        #expect(rig.store.state.liveFolder(folder.id)?.stackNames.map(\.id) == ["octo/app#2"])
    }
}
