import Foundation
import Testing
@testable import CormorantCore

@Suite struct GitHubPullRequestFiltersTests {
    @Test func aNewFolderSearchesForWhatYouOpenedAndWhatWaitsOnYourReview() {
        let searches = GitHubPullRequestFilters.default.searches
        #expect(searches.map(\.filter) == [.createdByMe, .reviewRequestedOfMe])
        #expect(searches.map(\.query) == [
            "is:pr is:open archived:false author:@me sort:updated-desc",
            "is:pr is:open archived:false user-review-requested:@me sort:updated-desc",
        ])
    }

    @Test func repositoriesAreOneSearchAndEachOwnerItsOwn() {
        let vialumi = GitHubOwner(login: "vialumi", isOrganization: true)
        let me = GitHubOwner(login: "baldyeagle", isOrganization: false)
        let filters = GitHubPullRequestFilters(
            repositories: ["baldyeagle/cormorant", "vialumi/vialumi", "BaldYeagle/Cormorant"],
            owners: [me, vialumi, me]
        )
        #expect(filters.searches.map(\.filter) == [.owner(me), .owner(vialumi), .repositories])
        #expect(filters.searches.map(\.query) == [
            "is:pr is:open archived:false user:baldyeagle sort:updated-desc",
            "is:pr is:open archived:false org:vialumi sort:updated-desc",
            "is:pr is:open archived:false repo:baldyeagle/cormorant repo:vialumi/vialumi sort:updated-desc",
        ])
    }

    @Test func aFilterThatsOffStillHasASearchToCount() {
        let vialumi = GitHubOwner(login: "vialumi", isOrganization: true)
        let filters = GitHubPullRequestFilters()
        #expect(filters.search(for: .owner(vialumi))?.query == "is:pr is:open archived:false org:vialumi sort:updated-desc")
        #expect(filters.search(for: .reviewRequestedOfMe) != nil)
        #expect(filters.search(for: .repositories) == nil, "no repositories to count")
    }

    @Test func everyFilterOffSearchesNothing() {
        #expect(GitHubPullRequestFilters().searches.isEmpty)
    }

    @Test func aNameThatWouldAddAQualifierIsLeftOut() {
        let filters = GitHubPullRequestFilters(
            repositories: ["a/b is:closed", "no-slash", "a/b/c", "/b", "ok/repo.name_1"],
            owners: [GitHubOwner(login: "x author:someone", isOrganization: true), GitHubOwner(login: "", isOrganization: false),
                     GitHubOwner(login: "@me", isOrganization: false)]
        )
        #expect(filters.searches.map(\.query) == ["is:pr is:open archived:false repo:ok/repo.name_1 sort:updated-desc"])
    }

    @Test func filtersRoundTripThroughJSON() throws {
        let filters = GitHubPullRequestFilters(createdByMe: true, repositories: ["a/b"],
                                               owners: [GitHubOwner(login: "octo-org", isOrganization: true)])
        let data = try JSONEncoder().encode(filters)
        #expect(try JSONDecoder().decode(GitHubPullRequestFilters.self, from: data) == filters)
    }
}
