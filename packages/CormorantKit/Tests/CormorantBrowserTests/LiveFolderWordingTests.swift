import CormorantCore
import CormorantLiveFolders
import Foundation
import Testing
@testable import CormorantBrowser

/// What live folders say (`LiveFolderWording`): a row's second line and marks, the list's age, a
/// folder's filters, where a setting is set.
@MainActor
struct LiveFolderWordingTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func pullRequest(number: Int = 66, repository: String = "octocat/cormorant", author: String? = "octocat",
                                    bot: Bool = false, draft: Bool = false, review: GitHubPullRequest.ReviewDecision? = nil,
                                    checks: GitHubPullRequest.Checks? = nil, stack: GitHubStack? = nil,
                                    waitingOnMe: Bool = false) -> GitHubPullRequest {
        GitHubPullRequest(id: "PR_\(number)", number: number, title: "Title", url: URL(string: "https://github.com/\(repository)/pull/\(number)")!,
                          repository: repository, author: author, authorIsBot: bot, isDraft: draft, updatedAt: now,
                          reviewDecision: review, checks: checks, stack: stack, isWaitingOnMyReview: waitingOnMe)
    }

    @Test func rowSubtitleNamesABotThatOpenedIt() {
        #expect(LiveFolderWording.subtitle(Self.pullRequest()) == "octocat/cormorant #66")
        #expect(LiveFolderWording.subtitle(Self.pullRequest(number: 67, author: "dependabot", bot: true))
            == "dependabot in octocat/cormorant #67")
        #expect(LiveFolderWording.subtitle(Self.pullRequest(author: "renovate[bot]", bot: true)) == "renovate in octocat/cormorant #66")
        #expect(LiveFolderWording.subtitle(Self.pullRequest(author: "app/dependabot", bot: true)) == "dependabot in octocat/cormorant #66")
        // A bot whose account is gone: just the place.
        #expect(LiveFolderWording.subtitle(Self.pullRequest(author: nil, bot: true)) == "octocat/cormorant #66")
    }

    @Test func referenceIsWhatGitHubAutolinks() {
        #expect(LiveFolderWording.reference(Self.pullRequest(number: 12, repository: "octocat/cascade")) == "octocat/cascade#12")
    }

    @Test func reviewMarkPutsWaitingOnMeFirst() {
        #expect(LiveFolderWording.reviewMark(Self.pullRequest()) == nil)
        #expect(LiveFolderWording.reviewMark(Self.pullRequest(review: .reviewRequired)) == nil)
        #expect(LiveFolderWording.reviewMark(Self.pullRequest(review: .approved)) == .approved)
        #expect(LiveFolderWording.reviewMark(Self.pullRequest(review: .changesRequested)) == .changesRequested)
        #expect(LiveFolderWording.reviewMark(Self.pullRequest(review: .changesRequested, waitingOnMe: true)) == .waitingOnMe)
    }

    @Test func checksMarkFollowsTheRollup() {
        #expect(LiveFolderWording.checksMark(Self.pullRequest()) == nil)
        #expect(LiveFolderWording.checksMark(Self.pullRequest(checks: .success)) == .passed)
        #expect(LiveFolderWording.checksMark(Self.pullRequest(checks: .pending)) == .running)
        #expect(LiveFolderWording.checksMark(Self.pullRequest(checks: .expected)) == .running)
        #expect(LiveFolderWording.checksMark(Self.pullRequest(checks: .failure)) == .failed)
        #expect(LiveFolderWording.checksMark(Self.pullRequest(checks: .error)) == .failed)
        // A draft still shows its checks.
        #expect(LiveFolderWording.checksMark(Self.pullRequest(draft: true, checks: .success)) == .passed)
    }

    @Test func rowReadsInTheOrderItShows() {
        let stacked = Self.pullRequest(review: .approved, checks: .pending, stack: GitHubStack(position: 2, size: 3))
        #expect(LiveFolderWording.stackText(GitHubStack(position: 2, size: 3)) == "2/3")
        #expect(LiveFolderWording.accessibilityValue(stacked)
            == "Open pull request, octocat/cormorant #66, 2 of 3 in a stack, Approved, Checks running")
        #expect(LiveFolderWording.accessibilityValue(Self.pullRequest(draft: true)) == "Draft pull request, octocat/cormorant #66")
    }

    @Test func updatedSaysHowLongAgo() {
        let now = Self.now
        #expect(LiveFolderWording.updated(nil, now: now) == "Not updated yet")
        #expect(LiveFolderWording.updated(now.addingTimeInterval(-20), now: now) == "Updated just now")
        // A clock a little ahead of the list's.
        #expect(LiveFolderWording.updated(now.addingTimeInterval(5), now: now) == "Updated just now")
        #expect(LiveFolderWording.updated(now.addingTimeInterval(-60), now: now) == "Updated 1 minute ago")
        #expect(LiveFolderWording.updated(now.addingTimeInterval(-150), now: now) == "Updated 2 minutes ago")
        #expect(LiveFolderWording.updated(now.addingTimeInterval(-3 * 3600 - 100), now: now) == "Updated 3 hours ago")
        #expect(LiveFolderWording.updated(now.addingTimeInterval(-3600), now: now) == "Updated 1 hour ago")
        #expect(LiveFolderWording.updated(now.addingTimeInterval(-50 * 3600), now: now) == "Updated 2 days ago")
    }

    @Test func ageIsShort() {
        let now = Self.now
        #expect(LiveFolderWording.age(nil, now: now) == nil)
        #expect(LiveFolderWording.age(now.addingTimeInterval(-16 * 60), now: now) == "16m")
        #expect(LiveFolderWording.age(now.addingTimeInterval(-3 * 3600 - 59), now: now) == "3h")
        #expect(LiveFolderWording.age(now.addingTimeInterval(-49 * 3600), now: now) == "2d")
    }

    @Test func statusSaysWhyItCouldNotRefresh() {
        let now = Self.now
        var status = LiveFolderStatus()
        #expect(LiveFolderWording.status(status, isRefreshing: true, now: now) == "Updating")
        #expect(LiveFolderWording.status(status, isRefreshing: false, now: now) == "Not updated yet")
        status.problem = .signedOut
        #expect(LiveFolderWording.status(status, isRefreshing: false, now: now) == "Not signed in to GitHub.")
        status.lastSuccessAt = now.addingTimeInterval(-120)
        status.problem = nil
        #expect(LiveFolderWording.status(status, isRefreshing: true, now: now) == "Updated 2 minutes ago")
        status.lastSuccessAt = now.addingTimeInterval(-3 * 3600)
        status.problem = .offline
        #expect(LiveFolderWording.status(status, isRefreshing: false, now: now) == "Updated 3 hours ago. Couldn't reach GitHub.")
    }

    @Test func summaryListsWhatItShows() {
        #expect(LiveFolderWording.summary(GitHubPullRequestFilters()) == "Nothing")
        #expect(LiveFolderWording.summary(.default) == "Created by me, waiting on my review")
        #expect(LiveFolderWording.summary(GitHubPullRequestFilters(createdByMe: true, reviewRequestedOfMe: true,
                                                                    repositories: ["octocat/cascade"]))
            == "Created by me, waiting on my review, 1 repository")
        // Names that aren't repositories, and repeats, aren't counted.
        #expect(LiveFolderWording.summary(GitHubPullRequestFilters(repositories: ["a/b", "a/b", "c/d", "nope"]))
            == "2 repositories")
        #expect(LiveFolderWording.summary(GitHubPullRequestFilters(reviewRequestedOfMe: true,
                                                                    owners: [GitHubOwner(login: "octo-org", isOrganization: true)]))
            == "Waiting on my review, everything in octo-org")
    }

    @Test func filterTitlesAndTotal() {
        #expect(LiveFolderWording.title(.createdByMe) == "Created by me")
        #expect(LiveFolderWording.title(.reviewRequestedOfMe) == "Waiting on my review")
        #expect(LiveFolderWording.title(.owner(GitHubOwner(login: "octocat", isOrganization: false))) == "Everything open in octocat")
        #expect(LiveFolderWording.title(.repositories) == "Everything open in these repositories")
        #expect(LiveFolderWording.total(0) == "No pull requests now")
        #expect(LiveFolderWording.total(1) == "1 pull request now")
        #expect(LiveFolderWording.total(5) == "5 pull requests now")
    }

    @Test func installedOnListsAccounts() {
        let octocat = GitHubOwner(login: "octocat", isOrganization: false)
        let org = GitHubOwner(login: "octo-org", isOrganization: true)
        let other = GitHubOwner(login: "other", isOrganization: true)
        #expect(LiveFolderWording.installedOn([]) == "Not installed on any account yet.")
        #expect(LiveFolderWording.installedOn([octocat]) == "Installed on octocat.")
        #expect(LiveFolderWording.installedOn([octocat, org]) == "Installed on octocat and octo-org.")
        #expect(LiveFolderWording.installedOn([octocat, org, other]) == "Installed on octocat, octo-org and other.")
    }

    @Test func repositoryNameTakesANameOrItsAddress() {
        #expect(LiveFolderWording.repositoryName(" octocat/hello-world ") == "octocat/hello-world")
        #expect(LiveFolderWording.repositoryName("https://github.com/octocat/hello-world") == "octocat/hello-world")
        #expect(LiveFolderWording.repositoryName("https://github.com/octocat/hello-world/pull/3") == "octocat/hello-world")
        #expect(LiveFolderWording.repositoryName("github.com/octocat/hello.world.git") == "octocat/hello.world")
        #expect(LiveFolderWording.repositoryName("octocat/hello-world/") == "octocat/hello-world")
        #expect(LiveFolderWording.repositoryName("octocat") == nil)
        #expect(LiveFolderWording.repositoryName("https://github.com/octocat") == nil)
        #expect(LiveFolderWording.repositoryName("octocat/hello world") == nil)
        // Nothing that could add a qualifier to the search.
        #expect(LiveFolderWording.repositoryName("octocat/x is:closed") == nil)
        #expect(LiveFolderWording.repositoryName("https://evil.example/octocat/x") == nil)
    }

    @Test func setHereNamesTheLevel() {
        #expect(LiveFolderWording.setHere(.device, device: "iPhone", name: nil) == "Set on this iPhone.")
        #expect(LiveFolderWording.setHere(.everywhere, device: "iPhone", name: nil) == "Set everywhere.")
        #expect(LiveFolderWording.setHere(.profile(UUID()), device: "Mac", name: "Work") == "Set for the Work profile.")
        #expect(LiveFolderWording.setHere(.space(UUID()), device: "Mac", name: "Workspace") == "Set for the Workspace Space.")
    }
}
