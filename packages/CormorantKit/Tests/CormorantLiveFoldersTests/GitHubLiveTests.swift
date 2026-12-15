import CormorantCore
import Foundation
import Testing
@testable import CormorantLiveFolders

private let liveToken = ProcessInfo.processInfo.environment["CORMORANT_GITHUB_TOKEN"]

/// The real query against github.com, so a change on GitHub's side fails a test instead of quietly
/// emptying folders. Opt in with `CORMORANT_LIVE_TESTS=1 CORMORANT_GITHUB_TOKEN=$(gh auth token) swift test`.
@Suite("Live GitHub", .enabled(if: ProcessInfo.processInfo.environment["CORMORANT_LIVE_TESTS"] == "1" && liveToken != nil))
struct GitHubLiveTests {
    @Test func everyFilterRunsAndEveryPullRequestReads() async throws {
        let token = try #require(liveToken)
        let login = try await GitHubClient().pullRequests(for: .default, token: token).login
        let me = GitHubOwner(login: try #require(login), isOrganization: false)
        let filters = GitHubPullRequestFilters(createdByMe: true, repositories: ["cli/cli"], owners: [me])
        let results = try await GitHubClient().pullRequests(
            for: filters, alsoCounting: [.owner(GitHubOwner(login: "github", isOrganization: true))], token: token)
        #expect(results.failed.isEmpty)
        #expect(results.skipped == 0)
        #expect(results.login?.isEmpty == false)
        #expect(results.rateLimit != nil)
        #expect(!results.pullRequests.isEmpty, "cli/cli always has open pull requests")
        #expect(results.counts[.owner(GitHubOwner(login: "github", isOrganization: true))] ?? 0 > 0)
        let stacks = try await GitHubClient().stacks(in: "cli/cli", token: token)
        #expect(!stacks.isEmpty, "cli/cli has stacked pull requests (2026-12-01)")
        #expect(results.pullRequests.allSatisfy { $0.url.host() == "github.com" && $0.number > 0 })
    }
}
