import CormorantCore
import Foundation
import Testing
@testable import CormorantLiveFolders

@Suite struct GitHubClientTests {
    /// Shaped like github.com's answer (2026-12-01), names made up.
    private func pullRequest(_ id: String, number: Int, repo: String = "octo/app", updated: String,
                             author: String = #"{"__typename":"User","login":"octocat"}"#,
                             draft: Bool = false, review: String = "null", checks: String? = #""SUCCESS""#) -> String {
        """
        {"__typename":"PullRequest","id":"\(id)","number":\(number),"title":"Fix \(number)",\
        "url":"https://github.com/\(repo)/pull/\(number)","isDraft":\(draft),"updatedAt":"\(updated)",\
        "reviewDecision":\(review),"headRefOid":"sha-\(number)","repository":{"nameWithOwner":"\(repo)"},"author":\(author),\
        "statusCheckRollup":\(checks.map { "{\"state\":\($0)}" } ?? "null"),\
        "reviews":{"nodes":[{"submittedAt":"2026-11-0\(number % 9 + 1)T08:00:00Z"}]}}
        """
    }

    private func body(_ searches: [String?], errors: String? = nil) -> String {
        let aliases = searches.enumerated().map { index, nodes in
            "\"s\(index)\":" + (nodes.map { "{\"issueCount\":\($0.isEmpty ? 0 : $0.components(separatedBy: "\"__typename\":\"PullRequest\"").count - 1),\"nodes\":[\($0)]}" } ?? "null")
        }
        let data = (["\"viewer\":{\"login\":\"octocat\"}",
                     "\"rateLimit\":{\"remaining\":4939,\"resetAt\":\"2026-12-01T19:38:05Z\"}"] + aliases)
            .joined(separator: ",")
        return "{\"data\":{\(data)}" + (errors.map { ",\"errors\":\($0)" } ?? "") + "}"
    }

    private let filters = GitHubPullRequestFilters.default
    private var searches: [GitHubSearch] { filters.searches }

    @Test func sendsOneRequestWithAnAliasedSearchPerFilter() async throws {
        let transport = FakeTransport([.ok(body(["", ""]))])
        _ = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        let request = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(request.url == GitHubClient.endpoint)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let query = try #require(request.jsonBody["query"] as? String)
        #expect(query.contains("s0: search(type: ISSUE, query: $q0, first: 50)"))
        #expect(query.contains("s1: search(type: ISSUE, query: $q1, first: 50)"))
        #expect(!query.contains("s2:"))
        let variables = try #require(request.jsonBody["variables"] as? [String: String])
        #expect(variables == ["q0": searches[0].query, "q1": searches[1].query])
    }

    @Test func noSearchesSendsNothing() async throws {
        let transport = FakeTransport([])
        let results = try await GitHubClient(transport: transport).pullRequests(for: GitHubPullRequestFilters(), token: "tok")
        #expect(results.pullRequests.isEmpty)
        #expect(transport.requests.isEmpty)
    }

    @Test func joinsTheFiltersPullRequestsOnceEachNewestFirst() async throws {
        let shared = pullRequest("PR_b", number: 2, updated: "2026-12-01T10:00:00Z")
        let transport = FakeTransport([.ok(body([
            pullRequest("PR_a", number: 1, updated: "2026-11-30T10:00:00Z") + "," + shared,
            shared + "," + pullRequest("PR_c", number: 3, repo: "octo/lib", updated: "2026-12-01T12:00:00Z",
                                       author: #"{"__typename":"Bot","login":"dependabot"}"#, draft: true,
                                       review: #""CHANGES_REQUESTED""#, checks: #""FAILURE""#),
        ]))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")

        #expect(results.pullRequests.map(\.id) == ["PR_c", "PR_b", "PR_a"])
        #expect(results.pullRequests.map(\.matched) == [[.reviewRequestedOfMe], [.createdByMe, .reviewRequestedOfMe], [.createdByMe]])
        let bot = results.pullRequests[0]
        #expect(bot.number == 3)
        #expect(bot.title == "Fix 3")
        #expect(bot.url == URL(string: "https://github.com/octo/lib/pull/3"))
        #expect(bot.repository == "octo/lib")
        #expect(bot.author == "dependabot")
        #expect(bot.authorIsBot)
        #expect(bot.isDraft)
        #expect(bot.reviewDecision == .changesRequested)
        #expect(bot.checks == .failure)
        #expect(results.pullRequests[1].checks == .success)
        #expect(results.pullRequests[1].headCommit == "sha-2")
        #expect(results.pullRequests[1].lastReviewAt == ISO8601DateFormatter().date(from: "2026-11-03T08:00:00Z"))
        #expect(results.pullRequests[1].reviewDecision == nil)
        #expect(!results.pullRequests[1].authorIsBot)
        #expect(results.login == "octocat")
        #expect(results.rateLimit?.remaining == 4939)
        #expect(results.rateLimit?.resetAt == ISO8601DateFormatter().date(from: "2026-12-01T19:38:05Z"))
        #expect(results.failed.isEmpty && results.truncated.isEmpty && results.skipped == 0)
    }

    @Test func everyPullRequestWaitingOnMyReviewIsMarkedEvenWithThatFilterOff() async throws {
        let mine = GitHubPullRequestFilters(createdByMe: true)
        let transport = FakeTransport([.ok(body([
            pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z") + ","
                + pullRequest("PR_b", number: 2, updated: "2026-12-01T09:00:00Z"),
            #"{"id":"PR_b"},{"id":"PR_elsewhere"}"#,
        ]).replacing(#""s1":{"issueCount":0"#, with: #""s1":{"issueCount":2"#))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: mine, token: "tok")

        let query = try #require(transport.requests.first?.jsonBody["query"] as? String)
        #expect(query.contains("s1: search(type: ISSUE, query: $q1, first: 50) { issueCount nodes { ... on PullRequest { id } } }"))
        #expect(results.pullRequests.map(\.id) == ["PR_a", "PR_b"], "only the folder's own filters add pull requests")
        #expect(results.pullRequests.map(\.isWaitingOnMyReview) == [false, true])
        #expect(results.pullRequests[1].matched == [.createdByMe])
        #expect(results.counts == [.createdByMe: 2, .reviewRequestedOfMe: 2])
    }

    @Test func filtersThatAreOffCanBeCountedForSettings() async throws {
        let vialumi = GitHubOwner(login: "vialumi", isOrganization: true)
        let transport = FakeTransport([.ok(#"{"data":{"s0":{"issueCount":0,"nodes":[]},"s1":{"issueCount":0,"nodes":[]},"s2":{"issueCount":12}}}"#)])
        let results = try await GitHubClient(transport: transport)
            .pullRequests(for: filters, alsoCounting: [.owner(vialumi), .createdByMe, .repositories], token: "tok")

        let request = try #require(transport.requests.first)
        let query = try #require(request.jsonBody["query"] as? String)
        #expect(query.contains("s2: search(type: ISSUE, query: $q2, first: 0) { issueCount }"))
        #expect(!query.contains("s3:"), "created by me is already searched, and there are no repositories to count")
        #expect((request.jsonBody["variables"] as? [String: String])?["q2"]
            == "is:pr is:open archived:false org:vialumi sort:updated-desc")
        #expect(results.counts[.owner(vialumi)] == 12)
        #expect(results.pullRequests.isEmpty)
    }

    @Test func withEveryFilterOffCountsStillCome() async throws {
        let me = GitHubOwner(login: "octocat", isOrganization: false)
        let transport = FakeTransport([.ok(#"{"data":{"s0":{"issueCount":37}}}"#)])
        let results = try await GitHubClient(transport: transport)
            .pullRequests(for: GitHubPullRequestFilters(), alsoCounting: [.owner(me)], token: "tok")
        #expect(results.counts == [.owner(me): 37])
        #expect(results.pullRequests.isEmpty && results.failed.isEmpty)
    }

    @Test func aRepositorysOpenStacksGiveTheirPullRequestsPlacesBottomFirst() async throws {
        let transport = FakeTransport([.ok(#"[{"number":12,"open":true,"base":{"ref":"main"},"pull_requests":[{"number":4,"state":"closed","merged_at":"2026-12-14T23:00:00Z","head":{"ref":"x/1"}},{"number":6,"state":"open","head":{"ref":"x/2"}},{"number":5,"head":{"ref":"x/3"}}]},{"number":9,"open":false,"pull_requests":[{"number":1},{"number":2}]},{"number":13,"pull_requests":[{"number":21,"state":"closed"},{"number":20}]},{"number":11,"open":true,"pull_requests":[{"number":6},{"number":30}]}]"#)])
        let places = try await GitHubClient(transport: transport).stacks(in: "octo/app", token: "tok")
        // #6 is in two open stacks: the newer (first) says where. #21, closed unmerged, has no place.
        #expect(places.mapValues { "\($0.number ?? 0): \($0.position)/\($0.size)" }
            == [4: "12: 1/3", 6: "12: 2/3", 5: "12: 3/3", 20: "13: 1/1", 30: "11: 2/2"])
        let stack = try #require(places[6])
        #expect(stack.base == "main")
        #expect(stack.members == [GitHubStackMember(number: 4, branch: "x/1", isOpen: false, isMerged: true),
                                  GitHubStackMember(number: 6, branch: "x/2"), GitHubStackMember(number: 5, branch: "x/3")])
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.github.com/repos/octo/app/stacks?per_page=100")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(request.httpMethod == "GET")
    }

    @Test func aRefusedOrUnreadableStacksListThrows() async throws {
        await #expect(throws: GitHubError.forbidden) {
            try await GitHubClient(transport: FakeTransport([.response(status: 403, headers: [:], body: "{}")]))
                .stacks(in: "octo/app", token: "tok")
        }
        await #expect(throws: GitHubError.self) {
            try await GitHubClient(transport: FakeTransport([.ok(#"{"message":"Not Found"}"#)])).stacks(in: "octo/app", token: "tok")
        }
    }

    @Test func onlyAnOwnerAndNameMakeAStacksURL() {
        #expect(GitHubClient.stacksURL("octo/app.js")?.absoluteString == "https://api.github.com/repos/octo/app.js/stacks?per_page=100")
        for bad in ["octo", "octo/app/x", "../app", "octo/..", "octo/a?b", "octo/a b", "/app", "octo/", "octo/ápp"] {
            #expect(GitHubClient.stacksURL(bad) == nil, "\(bad)")
        }
    }

    @Test func installationsAreTheAccountsAndOrganizationsTheAppIsOn() async throws {
        let transport = FakeTransport([.ok("""
            {"total_count":2,"installations":[{"id":1,"account":{"login":"octocat","type":"User"}},\
            {"id":2,"account":{"login":"octo-org","type":"Organization"}},{"id":3,"account":null}]}
            """)])
        let owners = try await GitHubClient(transport: transport).installations(token: "tok")
        #expect(owners == [GitHubOwner(login: "octocat", isOrganization: false), GitHubOwner(login: "octo-org", isOrganization: true)])
        let request = try #require(transport.requests.first)
        #expect(request.url == GitHubClient.installationsURL)
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")

        let signedOut = FakeTransport([.response(status: 401, headers: [:], body: "{}")])
        await #expect(throws: GitHubError.unauthorized) { try await GitHubClient(transport: signedOut).installations(token: "tok") }
    }

    @Test func aPullRequestThatCantBeReadIsSkippedNotTheFolder() async throws {
        let transport = FakeTransport([.ok(body([
            pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z")
                + #",{"__typename":"PullRequest","id":"PR_x","number":"not a number"}"#
                + #",{"__typename":"Issue"}"#
                + "," + pullRequest("PR_d", number: 4, updated: "2026-12-01T09:00:00Z", author: "null", checks: #""SOMETHING_NEW""#),
            "",
        ]))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        #expect(results.pullRequests.map(\.id) == ["PR_a", "PR_d"])
        #expect(results.skipped == 2)
        #expect(results.pullRequests[1].author == nil, "a deleted account")
        #expect(results.pullRequests[1].checks == nil, "a state this build doesn't know")
    }

    @Test func aPullRequestClosedSinceSearchIndexedItIsLeftOutAndAMergedOneSaysSo() async throws {
        let state = { (pr: String, state: String) in pr.replacingOccurrences(of: #""isDraft""#, with: #""state":\#(state),"isDraft""#) }
        let open = state(pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z"), #""OPEN","mergedAt":null"#)
        let merged = state(pullRequest("PR_m", number: 2, updated: "2026-12-01T09:00:00Z"), #""MERGED","mergedAt":"2026-12-01T09:30:00Z""#)
        let closed = state(pullRequest("PR_c", number: 3, updated: "2026-12-01T08:00:00Z"), #""CLOSED","mergedAt":null"#)
        let transport = FakeTransport([.ok(body([[open, merged, closed].joined(separator: ","), ""]))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        #expect(results.pullRequests.map(\.id) == ["PR_a", "PR_m"])
        #expect(results.pullRequests[0].mergedAt == nil)
        #expect(results.pullRequests[1].mergedAt == ISO8601DateFormatter().date(from: "2026-12-01T09:30:00Z"))
        #expect(results.skipped == 0, "not unreadable: the answer is still complete")
    }

    @Test func pullRequestsFollowedByIDSayWhichHaveMerged() async throws {
        let data = body([pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z"), ""])
            .replacingOccurrences(of: #"{"data":{"#, with: #"{"data":{"known":[{"id":"PR_m","state":"MERGED","mergedAt":"2026-12-01T09:30:00Z"},{"id":"PR_c","state":"CLOSED","mergedAt":null},null,{"id":"PR_o","state":"OPEN","mergedAt":null},{"id":7}],"#)
        let transport = FakeTransport([.ok(data)])
        let results = try await GitHubClient(transport: transport)
            .pullRequests(for: filters, following: ["PR_m", "PR_c", "PR_gone", "PR_o", "PR_m"], token: "tok")
        #expect(results.mergedAt == ["PR_m": ISO8601DateFormatter().date(from: "2026-12-01T09:30:00Z")!])
        #expect(results.pullRequests.map(\.id) == ["PR_a"])
        let sent = try #require(transport.requests.first?.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect((sent["variables"] as? [String: Any])?["ids"] as? [String] == ["PR_m", "PR_c", "PR_gone", "PR_o"], "each once")
        #expect((sent["query"] as? String)?.contains("known: nodes(ids: $ids)") == true)

        // Following nothing asks after nothing.
        let none = FakeTransport([.ok(body([pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z"), ""]))])
        _ = try await GitHubClient(transport: none).pullRequests(for: filters, token: "tok")
        let plain = try #require(none.requests.first?.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(!plain.contains("nodes(ids"))
    }

    @Test func aPullRequestWhoseURLIsntAGitHubPageIsSkipped() async throws {
        let forged = pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z")
        let transport = FakeTransport([.ok(body([
            forged.replacing("https://github.com/octo/app/pull/1", with: "javascript:alert(1)") + ","
                + forged.replacing("https://github.com/", with: "https://github.com.evil.example/")
                    .replacing("PR_a", with: "PR_b") + ","
                + forged.replacing("https://github.com/", with: "http://github.com/").replacing("PR_a", with: "PR_c") + ","
                + forged.replacing("PR_a", with: "PR_d"),
            "",
        ]))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        #expect(results.pullRequests.map(\.id) == ["PR_d"])
        #expect(results.skipped == 3)
        #expect(results.pullRequests.allSatisfy { $0.hasGitHubURL })
    }

    @Test func aSearchThatFailsCostsOnlyItsOwnFilter() async throws {
        let transport = FakeTransport([.ok(body(
            [pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z"), nil],
            errors: #"[{"type":"SERVICE_UNAVAILABLE","path":["s1"],"message":"Something went wrong"}]"#
        ))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        #expect(results.pullRequests.map(\.id) == ["PR_a"])
        #expect(results.failed == [.reviewRequestedOfMe])
    }

    @Test func aFieldGitHubWontShowCostsOnlyThatField() async throws {
        // As github.com answers a field the app lacks the permission for: null, plus an error naming it.
        let transport = FakeTransport([.ok(body(
            [pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z", checks: nil), ""],
            errors: #"[{"type":"FORBIDDEN","path":["s0","nodes",0,"statusCheckRollup"],"message":"Resource not accessible by integration"}]"#
        ))])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        #expect(results.pullRequests.map(\.id) == ["PR_a"])
        #expect(results.pullRequests[0].checks == nil)
        #expect(results.failed.isEmpty)
    }

    @Test func moreThanAPageIsTruncated() async throws {
        let one = pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z")
        let page = #"{"data":{"s0":{"issueCount":120,"nodes":["# + one + #"]},"s1":{"issueCount":0,"nodes":[]}}}"#
        let results = try await GitHubClient(transport: FakeTransport([.ok(page)])).pullRequests(for: filters, token: "tok")
        #expect(results.truncated == [.createdByMe])
        #expect(results.login == nil && results.rateLimit == nil, "each part read on its own")
    }

    @Test func organizationsBehindSingleSignOnAreFlagged() async throws {
        let transport = FakeTransport([.ok(body(["", ""]), headers: ["X-GitHub-SSO": "partial-results; organizations=21955855,20582480"])])
        let results = try await GitHubClient(transport: transport).pullRequests(for: filters, token: "tok")
        #expect(results.hidesSingleSignOnOrganizations)
    }

    // MARK: Errors

    /// Shortly before the rate limit in the fixtures resets.
    private static let now = Date(timeIntervalSince1970: 1_796_153_000)

    private func error(_ reply: FakeTransport.Reply) async -> GitHubError? {
        do {
            _ = try await GitHubClient(transport: FakeTransport([reply]), now: { Self.now })
                .pullRequests(for: filters, token: "tok")
            return nil
        } catch {
            return error as? GitHubError
        }
    }

    @Test func statusesBecomeTypedErrors() async {
        #expect(await error(.response(status: 401, headers: [:], body: #"{"message":"Bad credentials"}"#)) == .unauthorized)
        #expect(await error(.response(status: 403, headers: [:], body: "{}")) == .forbidden)
        #expect(await error(.response(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796153885"], body: "{}"))
            == .rateLimited(resetAt: Date(timeIntervalSince1970: 1796153885)))
        #expect(await error(.response(status: 429, headers: [:], body: "{}")) == .rateLimited(resetAt: nil))
        #expect(await error(.response(status: 429, headers: ["Retry-After": "120"], body: "{}"))
            == .rateLimited(resetAt: Self.now.addingTimeInterval(120)))
        #expect(await error(.response(status: 502, headers: [:], body: "<html>")) == .server(status: 502))
        #expect(await error(.response(
            status: 403, headers: ["X-GitHub-SSO": "required; url=https://github.com/orgs/octo/sso?authorization_request=abc"], body: "{}"))
            == .singleSignOnRequired(URL(string: "https://github.com/orgs/octo/sso?authorization_request=abc")))
    }

    @Test func noConnectionIsOffline() async {
        #expect(await error(.failure(.notConnectedToInternet)) == .offline)
        #expect(await error(.failure(.timedOut)) == .offline)
        #expect(await error(.failure(.serverCertificateUntrusted)) == .offline, "a captive portal or interception")
    }

    @Test func aRedirectIsNotFollowedNorRead() async {
        #expect(await error(.response(status: 307, headers: ["Location": "https://example.com/graphql"], body: ""))
            == .responseChanged("HTTP 307"))
    }

    @Test func aWaitGitHubAsksForIsKeptWithinAnHour() async {
        #expect(await error(.response(status: 429, headers: ["Retry-After": "99999999"], body: "{}"))
            == .rateLimited(resetAt: Self.now.addingTimeInterval(GitHubClient.longestWait)))
        #expect(await error(.response(status: 429, headers: ["Retry-After": "-50"], body: "{}"))
            == .rateLimited(resetAt: Self.now))
        #expect(await error(.response(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "4102444800"], body: "{}"))
            == .rateLimited(resetAt: Self.now.addingTimeInterval(GitHubClient.longestWait)))
    }

    @Test func aSingleSignOnURLOffGitHubIsDropped() async {
        #expect(await error(.response(status: 403, headers: ["X-GitHub-SSO": "required; url=https://evil.example/sso"], body: "{}"))
            == .singleSignOnRequired(nil))
        #expect(await error(.response(status: 403, headers: ["X-GitHub-SSO": "required; url=javascript:alert(1)"], body: "{}"))
            == .singleSignOnRequired(nil))
    }

    @Test func anAnswerWithNothingReadableSaysTheResponseChanged() async {
        let html = await error(.ok("<!doctype html>"))
        #expect({ if case .responseChanged = html { true } else { false } }())
        #expect(await error(.ok(#"{"errors":[{"type":"UNDEFINED_FIELD","message":"Field 'search' doesn't exist"}]}"#))
            == .responseChanged("Field 'search' doesn't exist"))
        #expect(await error(.ok(#"{"data":{"s0":{"nodes":"changed"},"s1":null}}"#)) == .responseChanged("No search results"))
    }

    @Test func aGraphQLRateLimitIsRateLimited() async {
        #expect(await error(.ok(#"{"data":null,"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded"}]}"#))
            == .rateLimited(resetAt: nil))
    }

    // MARK: Open tabs' pull requests

    private func references(_ numbers: [Int]) -> [GitHubPullRequestReference] {
        numbers.compactMap { GitHubPullRequestReference(owner: "octo", name: "app", number: $0) }
    }

    @Test func tabsPullRequestsRideAlongInTheSameRequest() async throws {
        let transport = FakeTransport([.ok(body(["", ""]))])
        _ = try await GitHubClient(transport: transport).pullRequests(for: filters, checking: references([7, 8]), token: "tok")
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        let query = try #require(request.jsonBody["query"] as? String)
        #expect(query.contains("$o0: String!, $n0: String!, $p0: Int!"))
        #expect(query.contains("c0: repository(owner: $o0, name: $n0) { pullRequest(number: $p0) { state statusCheckRollup { state } } }"))
        #expect(query.contains("c1: repository(owner: $o1, name: $n1)"))
        #expect(!query.contains("c2:"))
        let variables = request.jsonBody["variables"] as? [String: Any] ?? [:]
        #expect(variables["o1"] as? String == "octo")
        #expect(variables["n1"] as? String == "app")
        #expect(variables["p1"] as? Int == 8)
    }

    @Test func noMoreLookupsThanTheLimitEachOnce() async throws {
        let transport = FakeTransport([.ok(body(["", ""]))])
        let asked = references([1, 1] + Array(2...20))
        _ = try await GitHubClient(transport: transport).pullRequests(for: filters, checking: asked, token: "tok")
        let variables = try #require(transport.requests.first).jsonBody["variables"] as? [String: Any] ?? [:]
        let numbers = variables.filter { $0.key.hasPrefix("p") }.compactMap { $0.value as? Int }.sorted()
        #expect(numbers == Array(1...GitHubTabChecks.limit))
    }

    @Test func lookupsAloneSendNothing() async throws {
        let transport = FakeTransport([])
        _ = try await GitHubClient(transport: transport).pullRequests(for: GitHubPullRequestFilters(), checking: references([1]),
                                                                      token: "tok")
        #expect(transport.requests.isEmpty)
    }

    @Test func eachLookupIsReadOnItsOwn() async throws {
        let lookups = [
            #""c0":{"pullRequest":{"statusCheckRollup":{"state":"FAILURE"}}}"#,
            #""c1":{"pullRequest":{"statusCheckRollup":null}}"#,
            #""c2":null"#,
            #""c3":{"pullRequest":null}"#,
            #""c4":{"pullRequest":{"statusCheckRollup":{"state":"SOMETHING_NEW"}}}"#,
            #""c5":{"pullRequest":{"statusCheckRollup":{"state":"PENDING"}}}"#,
            #""c6":{"pullRequest":{"state":"MERGED","statusCheckRollup":{"state":"SUCCESS"}}}"#,
        ].joined(separator: ",")
        let mine = pullRequest("PR_a", number: 1, updated: "2026-12-01T10:00:00Z")
        var answer = body([mine, ""], errors: #"[{"type":"NOT_FOUND","path":["c2"],"message":"Could not resolve to a Repository"}]"#)
        answer = answer.replacingOccurrences(of: #""s0":"#, with: lookups + #","s0":"#)
        let asked = references([11, 12, 13, 14, 15, 16, 17])
        let results = try await GitHubClient(transport: FakeTransport([.ok(answer)]))
            .pullRequests(for: filters, checking: asked, token: "tok")
        #expect(results.pullRequests.map(\.id) == ["PR_a"], "the folder's own list is untouched")
        #expect(results.lookedUp == [asked[0], asked[1], asked[4], asked[5], asked[6]])
        #expect(results.checks == [asked[0]: .failure, asked[5]: .pending, asked[6]: .success])
        #expect(results.merged == [asked[6]])
    }
}
