import CormorantCore
import CormorantLiveFolders
import Foundation
import Synchronization
import Testing
@testable import CormorantBrowser

/// Answers GitHub's endpoints from a script; keeps what was asked.
private final class ScriptedGitHub: HTTPTransport {
    /// What GraphQL answers next: a body (200), or a status with headers.
    enum Answer { case body(String), status(Int, [String: String]) }
    private let state = Mutex<(graphQL: [Answer], requests: [URLRequest])>(([], []))
    /// Runs while a GraphQL request is out, before its answer comes back: something happening meanwhile.
    let meanwhile = Mutex<(@Sendable () async -> Void)?>(nil)

    func answerGraphQL(_ answers: Answer...) { state.withLock { $0.graphQL += answers } }
    func whileWaiting(_ action: @escaping @Sendable () async -> Void) { meanwhile.withLock { $0 = action } }
    var graphQLRequests: Int { state.withLock { $0.requests.filter { $0.url == GitHubClient.endpoint }.count } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let answer: Answer = state.withLock {
            $0.requests.append(request)
            switch url {
            case GitHubClient.endpoint: return $0.graphQL.isEmpty ? .status(502, [:]) : $0.graphQL.removeFirst()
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
        }
    }
}

private func pullRequest(_ id: String, head: String = "sha1", checks: String = "SUCCESS") -> String {
    """
    {"__typename":"PullRequest","id":"\(id)","number":1,"title":"Fix","url":"https://github.com/octo/app/pull/1",\
    "isDraft":false,"updatedAt":"2026-12-01T10:00:00Z","reviewDecision":null,"headRefOid":"\(head)",\
    "repository":{"nameWithOwner":"octo/app"},"author":{"__typename":"User","login":"octocat"},\
    "statusCheckRollup":{"state":"\(checks)"},"stack":null,"stackEntry":null,"reviews":{"nodes":[]}}
    """
}

/// The default folder's answer: created by me (`mine`), then waiting on my review (`review`).
private func answer(mine: [String], review: [String] = [], remaining: Int = 4000) -> ScriptedGitHub.Answer {
    .body("""
        {"data":{"viewer":{"login":"octocat"},"rateLimit":{"remaining":\(remaining),"resetAt":"2026-12-01T20:00:00Z"},\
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

        func make(policy: LiveFolderRefreshPolicy = .mac) -> LiveFolders {
            LiveFolders(store: store, tokens: tokens, transport: github, cacheURL: directory.appending(path: "live.json"),
                        policy: policy, now: { [clock] in clock.now }, sleep: { _ in })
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

        // Hidden: its row isn't drawn, so its tab is listed, still the row's for when it's back.
        let pr = try #require(rig.folders.status(folder.id).pullRequests.first)
        rig.folders.hide(pr, in: folder.id, for: .oneHour)
        #expect(rig.store.listedTabs.contains { $0.id == first })
        rig.folders.unhide(pr.id, in: folder.id)
        #expect(!rig.store.listedTabs.contains { $0.id == first })

        // The GitHub switch off on this device: no rows here, every tab listed.
        rig.store.set(Settings.gitHubLiveFolders, to: false, at: .device)
        #expect(rig.store.listedTabs.contains { $0.id == first })
        rig.store.set(Settings.gitHubLiveFolders, to: nil, at: .device)

        // Merged: a refresh without it lists its tab; it stays the row's in case it was a miss.
        rig.github.answerGraphQL(answer(mine: []))
        rig.advance(120)
        await rig.folders.refresh(folder.id, force: true)
        #expect(rig.store.listedTabs.contains { $0.id == first })
        #expect(rig.store.state.tab(first)?.isInLiveFolder == true)

        // Signed out: listed.
        rig.github.answerGraphQL(answer(mine: [pullRequest("PR_a")]))
        await rig.folders.refresh(folder.id, force: true)
        #expect(!rig.store.listedTabs.contains { $0.id == first })
        rig.folders.signOut()
        #expect(rig.store.listedTabs.contains { $0.id == first })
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

    @Test func theDemoGitHubShowsOneOfEachStatus() async throws {
        let rig = try await rig()
        defer { end(rig) }
        let folder = try #require(rig.store.addGitHubLiveFolder(inSpace: Space.defaultID))
        let demo = LiveFolders.demo(store: rig.store, policy: .mac)
        await demo.refreshInstallations()
        await demo.refresh(folder.id, force: true)
        let rows = demo.rows(folder)
        #expect(rows.map(\.number) == [645, 66, 12, 68])
        #expect(rows.first?.isWaitingOnMyReview == true)
        #expect(rows.contains { $0.stack == GitHubStack(position: 2, size: 3) && $0.checks == .pending })
        #expect(demo.installations.count == 2)

        rig.store.setGitHubFilters(folder.id, GitHubPullRequestFilters(owners: [GitHubOwner(login: "octocat", isOrganization: false)]))
        await demo.refresh(folder.id, force: true)
        #expect(demo.rows(try #require(rig.store.state.liveFolder(folder.id))).contains { $0.authorIsBot && $0.reviewDecision == .approved })
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            if ContinuousClock.now > deadline { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
