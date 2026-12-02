import CormorantCore
import Foundation
import Testing
@testable import CormorantLiveFolders

@Suite struct GitHubTabChecksTests {
    private typealias Reference = GitHubPullRequestReference

    private func reference(_ text: String) -> Reference? { Reference(url: URL(string: text)) }

    // MARK: A page's pull request

    @Test func aPullRequestPageAndEveryPageUnderItNameThePullRequest() throws {
        let expected = try #require(Reference(owner: "octo", name: "app", number: 12))
        for page in ["https://github.com/octo/app/pull/12", "https://github.com/octo/app/pull/12/",
                     "https://github.com/octo/app/pull/12/files", "https://github.com/octo/app/pull/12/checks?check_run_id=3",
                     "https://github.com/octo/app/pull/12/commits/abc123#diff-1", "https://github.com/Octo/App/pull/12",
                     "https://GitHub.com/octo/app/pull/12?w=1"] {
            #expect(reference(page) == expected, "\(page)")
        }
        #expect(expected.description == "octo/app#12")
        #expect(reference("https://github.com/my-org/repo.name_2/pull/7")?.description == "my-org/repo.name_2#7")
    }

    @Test func anythingElseNamesNone() {
        for page in ["http://github.com/octo/app/pull/12", "https://www.github.com/octo/app/pull/12",
                     "https://api.github.com/repos/octo/app/pulls/12", "https://github.com.evil.example/octo/app/pull/12",
                     "https://gitlab.com/octo/app/pull/12", "https://github.com/octo/app/pulls",
                     "https://github.com/octo/app/pull", "https://github.com/octo/app/issues/12",
                     "https://github.com/octo/app/pull/abc", "https://github.com/octo/app/pull/0",
                     "https://github.com/octo/app/pull/-1", "https://github.com/octo/app/pull/1e3",
                     "https://github.com/octo/app/pull/99999999999999", "https://github.com/pulls",
                     "https://github.com/octo%20x/app/pull/12", "https://github.com/octo/app", "javascript:alert(1)"] {
            #expect(reference(page) == nil, "\(page)")
        }
        #expect(Reference(url: nil) == nil)
        #expect(Reference(repository: "octo/app/extra", number: 1) == nil)
        #expect(Reference(repository: "octo app/x", number: 1) == nil)
    }

    @Test func aFolderRowsPullRequestHasTheSameReferenceAsItsPage() {
        let pullRequest = GitHubPullRequest(id: "PR_a", number: 12, title: "Fix", url: URL(string: "https://github.com/Octo/App/pull/12")!,
                                            repository: "Octo/App", author: "octocat", updatedAt: .now)
        #expect(pullRequest.reference == reference("https://github.com/octo/app/pull/12/files"))
    }

    // MARK: Which tabs are looked up

    private func tab(_ url: String, viewed: TimeInterval, incognito: Bool = false) -> Tab {
        Tab(spaceID: incognito ? Space.incognitoID : Space.defaultID, url: URL(string: url),
            lastViewedAt: Date(timeIntervalSince1970: 1_796_000_000 + viewed))
    }

    @Test func theMostRecentlyViewedPullRequestTabsTheFolderDoesntHoldEachOnce() throws {
        let known = try #require(reference("https://github.com/octo/app/pull/1"))
        let tabs = [
            tab("https://github.com/octo/app/pull/1", viewed: 50),
            tab("https://github.com/octo/app/pull/2", viewed: 10),
            tab("https://github.com/octo/app/pull/3/files", viewed: 30),
            tab("https://github.com/octo/app/pull/3", viewed: 20),
            tab("https://example.com/octo/app/pull/4", viewed: 60),
            tab("https://github.com/octo/app/pull/5", viewed: 70, incognito: true),
            Tab(url: nil, lastViewedAt: .distantFuture),
        ]
        let lookups = GitHubTabChecks.lookups(tabs: tabs, known: [known])
        #expect(lookups.map(\.description) == ["octo/app#3", "octo/app#2"])
    }

    @Test func noMoreThanTheLimit() {
        let tabs = (1...25).map { tab("https://github.com/octo/app/pull/\($0)", viewed: TimeInterval($0)) }
        let lookups = GitHubTabChecks.lookups(tabs: tabs, known: [])
        #expect(GitHubTabChecks.limit == 10)
        #expect(lookups.map(\.number) == Array((16...25).reversed()))
        #expect(GitHubTabChecks.lookups(tabs: tabs, known: [], limit: 2).map(\.number) == [25, 24])
    }

    // MARK: What a tab shows

    @Test func aFolderRowAnswersForItsPullRequestElseALookup() throws {
        let row = GitHubPullRequest(id: "PR_a", number: 1, title: "Fix", url: URL(string: "https://github.com/octo/app/pull/1")!,
                                    repository: "octo/app", author: "octocat", updatedAt: .now, checks: nil)
        let one = try #require(reference("https://github.com/octo/app/pull/1"))
        let two = try #require(reference("https://github.com/octo/app/pull/2"))
        let lookedUp: [Reference: GitHubPullRequest.Checks] = [one: .failure, two: .pending]
        #expect(GitHubTabChecks.checks(for: URL(string: "https://github.com/octo/app/pull/1/files"), pullRequests: [row],
                                       lookedUp: lookedUp) == nil, "the row's: no checks")
        var passing = row
        passing.checks = .success
        #expect(GitHubTabChecks.checks(for: URL(string: "https://github.com/octo/app/pull/1"), pullRequests: [passing],
                                       lookedUp: lookedUp) == .success)
        #expect(GitHubTabChecks.checks(for: URL(string: "https://github.com/OCTO/app/pull/2"), pullRequests: [row],
                                       lookedUp: lookedUp) == .pending)
        #expect(GitHubTabChecks.checks(for: URL(string: "https://github.com/octo/app/pull/3"), pullRequests: [row],
                                       lookedUp: lookedUp) == nil)
        #expect(GitHubTabChecks.checks(for: URL(string: "https://github.com/octo/app"), pullRequests: [row],
                                       lookedUp: lookedUp) == nil)
    }

    @Test func afterARefreshTabsShowWhatItFoundAndARowThatLeftKeepsItsLastChecks() throws {
        let one = try #require(reference("https://github.com/octo/app/pull/1"))
        let two = try #require(reference("https://github.com/octo/app/pull/2"))
        let three = try #require(reference("https://github.com/octo/app/pull/3"))
        func row(_ number: Int, _ checks: GitHubPullRequest.Checks?) -> GitHubPullRequest {
            GitHubPullRequest(id: "PR_\(number)", number: number, title: "Fix",
                              url: URL(string: "https://github.com/octo/app/pull/\(number)")!, repository: "octo/app",
                              author: "octocat", updatedAt: .now, checks: checks)
        }
        let tabs = [tab("https://github.com/octo/app/pull/1", viewed: 0), tab("https://github.com/octo/app/pull/4/files", viewed: 0),
                    tab("https://github.com/octo/app/pull/5", viewed: 0, incognito: true)]
        let after = GitHubTabChecks.afterRefresh(
            asked: [one, two], checks: [one: .failure, two: .pending, three: .success],
            rowsBefore: [row(4, .pending), row(5, .failure), row(6, .success), row(7, .success)],
            rowsNow: [row(7, .failure)], tabs: tabs)
        #expect(after == [one: .failure, two: .pending, try #require(reference("https://github.com/octo/app/pull/4")): .pending],
                "three: not asked; #4 left the folder and a tab is on it; #5 only in Incognito; #6 no tab; #7 still held")
        #expect(GitHubTabChecks.afterRefresh(asked: [one], checks: [:], rowsBefore: [], rowsNow: [], tabs: tabs).isEmpty,
                "unanswered or no checks: no dot")
    }
}
