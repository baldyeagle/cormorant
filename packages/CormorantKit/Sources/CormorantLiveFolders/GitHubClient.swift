import CormorantCore
import Foundation
import os

// MARK: - Fetching a GitHub live folder
//
// One GraphQL request per refresh: an aliased `search` per filter (`s0`, `s1`, …), the signed-in
// login, and the rate limit, for a few points of the hourly 5,000 (each pull request's last review is
// a list of its own, which takes five searches from 1 point to 3; measured 2026-12-01). Checks come from the pull
// request's own `statusCheckRollup`: reaching them through `commits` needs the app to read code
// (Contents), which it doesn't ask for (GitHub refuses that field, checked 2026-12-01). So does a pull
// request's `stack` and `stackEntry` (FORBIDDEN, checked 2026-12-14): stacks come from the REST API's
// stacks list, a request per repository (`stacks(in:token:)`). GitHub's GraphQL API, never its HTML:
// Arc's live folder parsed github.com's pages and broke when they changed.
//
// Besides the folder's own searches, the same request asks which pull requests wait on the user's
// review (to mark them, whichever filter found them) and, for Settings, how many a filter that's off
// would add: counts only, no pull requests. And how the checks stand on a few pull requests open in
// tabs that the folder doesn't hold (`checking`, as `c0`, `c1`, …): single lookups, which GitHub
// charges nothing more for (`GitHubPullRequestReference.swift`).
//
// What comes back is read leniently: a pull request that can't be read is skipped, not the folder, and
// a search that fails costs its own filter's pull requests, not the others'. Only an answer with none of
// it readable is an error (`GitHubError.responseChanged`), and the caller keeps showing what it had.
// Search's index runs minutes behind: a pull request merged or closed just now can still be found by
// `is:open`, so each says its own `state`: a closed one is left out (not skipped), a merged one comes
// back with `mergedAt`. And the pull requests the folder held last time (`following`, by ID) are asked
// after in the same request (`known`), so one that has left the search because it merged is known to
// have merged, and its folder can show it so a while.

public struct GitHubClient: Sendable {
    public static let endpoint = URL(string: "https://api.github.com/graphql")!
    /// Per search (GitHub allows up to 100): more than a sidebar can usefully list. More than this
    /// and the filter is `truncated`.
    public static let pageSize = 50
    /// The longest a rate limit is waited out before trying again, whatever GitHub's answer says, so a
    /// bad date can't stop a folder refreshing for good.
    static let longestWait: TimeInterval = 60 * 60

    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    public init(transport: any HTTPTransport = URLSessionTransport(), now: @escaping @Sendable () -> Date = { .now }) {
        self.transport = transport
        self.now = now
    }

    /// The open pull requests the folder's filters find, each once, and how many each filter matches,
    /// `alsoCounting` too (filters that are off, for Settings); and how the checks stand on the pull
    /// requests in `checking` (open tabs'), in the same request. Throws `GitHubError`, or `CancellationError`.
    public func pullRequests(for filters: GitHubPullRequestFilters, alsoCounting: [GitHubSearch.Filter] = [],
                             checking: [GitHubPullRequestReference] = [], following: [String] = [],
                             token: String) async throws -> GitHubPullRequestResults {
        let planned = Self.plan(filters, alsoCounting: alsoCounting)
        // Lookups only ride along: never a request of their own.
        if planned.isEmpty { return GitHubPullRequestResults() }
        let lookups = Self.lookups(checking)
        var seen = Set<String>()
        let following = Array(following.filter { seen.insert($0).inserted }.prefix(Self.followLimit))
        let request = Self.request(for: planned, lookups: lookups, following: following, token: token)
        let (data, response) = try await send(request, with: transport, unreachable: GitHubError.offline)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.responseChanged("Not an HTTP response") }
        let now = now()
        try Self.checkStatus(http, now: now)
        return try Self.results(from: data, planned: planned, lookups: lookups, response: http, now: now)
    }

    /// GitHub's most for `nodes(ids:)`.
    static let followLimit = 100

    /// Each pull request once, at most `GitHubTabChecks.limit` of them, whoever asks.
    static func lookups(_ references: [GitHubPullRequestReference]) -> [GitHubPullRequestReference] {
        var seen = Set<GitHubPullRequestReference>()
        return Array(references.filter { seen.insert($0).inserted }.prefix(GitHubTabChecks.limit))
    }

    /// The accounts and organizations the GitHub App is installed on that the signed-in account can
    /// see, in GitHub's order: what "Everything open in …" offers, and "Installed on …" names.
    public func installations(token: String) async throws -> [GitHubOwner] {
        var request = URLRequest(url: Self.installationsURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.timeoutInterval = 30
        let (data, response) = try await send(request, with: transport, unreachable: GitHubError.offline)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.responseChanged("Not an HTTP response") }
        try Self.checkStatus(http, now: now())
        struct Page: Decodable {
            struct Installation: Decodable { var account: Account? }
            struct Account: Decodable {
                var login: String
                var type: String?
            }
            var installations: [Installation]
        }
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
            throw GitHubError.responseChanged("Unreadable installations")
        }
        return page.installations.compactMap(\.account).map {
            GitHubOwner(login: $0.login, isOrganization: $0.type == "Organization")
        }
    }

    /// The signed-in account's login, from GitHub's REST API (which a GitHub App's user token can read).
    public func login(token: String) async throws -> String {
        var request = URLRequest(url: Self.userURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.timeoutInterval = 30
        let (data, response) = try await send(request, with: transport, unreachable: GitHubError.offline)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.responseChanged("Not an HTTP response") }
        try Self.checkStatus(http, now: now())
        struct User: Decodable { var login: String }
        guard let user = try? JSONDecoder().decode(User.self, from: data), !user.login.isEmpty else {
            throw GitHubError.responseChanged("Unreadable user")
        }
        return user.login
    }

    public static let userURL = URL(string: "https://api.github.com/user")!

    /// The open stacks in `repository` (`owner/name`): each of their pull requests' places, by number.
    /// From GitHub's REST API, which the app's pull request permission reads (GraphQL's `stack` field
    /// it doesn't). Only the first page: the newest 100 stacks, open and closed (logged when there are more).
    /// Throws `GitHubError`, or `CancellationError`.
    public func stacks(in repository: String, token: String) async throws -> [Int: GitHubStack] {
        guard let url = Self.stacksURL(repository) else { return [:] }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        // The folder's rows wait on it: a list that's slow to come costs its marks, not the refresh.
        request.timeoutInterval = 10
        let (data, response) = try await send(request, with: transport, unreachable: GitHubError.offline)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.responseChanged("Not an HTTP response") }
        try Self.checkStatus(http, now: now())
        if http.value(forHTTPHeaderField: "Link")?.contains(#"rel="next""#) == true {
            log.notice("More than 100 stacks in \(repository, privacy: .public): only the newest are read")
        }
        return try Self.stacks(from: data)
    }

    /// `https://api.github.com/repos/owner/name/stacks?per_page=100`, or nil for a name that isn't
    /// `owner/name` in the characters GitHub allows.
    public static func stacksURL(_ repository: String) -> URL? {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".."
            && $0.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) } }) else { return nil }
        return URL(string: "https://api.github.com/repos/\(parts[0])/\(parts[1])/stacks?per_page=100")
    }

    /// An open stack's pull requests come bottom first: the first is position 1, built on the base branch.
    static func stacks(from data: Data) throws -> [Int: GitHubStack] {
        struct Stack: Decodable {
            struct Base: Decodable { var ref: String? }
            struct Head: Decodable { var ref: String? }
            struct Member: Decodable {
                var number: Int
                var state: String?
                var merged_at: String?
                var head: Head?
            }
            var number: Int?
            var open: Bool?
            var base: Base?
            var pull_requests: [Member]
        }
        guard let stacks = try? JSONDecoder().decode([Stack].self, from: data) else {
            throw GitHubError.responseChanged("Unreadable stacks")
        }
        var places: [Int: GitHubStack] = [:]
        // Newest first: should a pull request be in two open stacks, the newer says where.
        for stack in stacks where stack.open != false {
            let members = stack.pull_requests.map {
                GitHubStackMember(number: $0.number, branch: $0.head?.ref, isOpen: $0.state != "closed",
                                  isMerged: $0.merged_at != nil)
            }
            // One closed without merging has left the stack: it takes no place, as a group counts it.
            let kept = stack.pull_requests.filter { $0.state != "closed" || $0.merged_at != nil }
            for (index, member) in kept.enumerated() where places[member.number] == nil {
                places[member.number] = GitHubStack(position: index + 1, size: kept.count,
                                                    number: stack.number, base: stack.base?.ref, members: members)
            }
        }
        return places
    }

    /// At most 100 installations: more than one person has accounts and organizations.
    public static let installationsURL = URL(string: "https://api.github.com/user/installations?per_page=100")!

    // MARK: Request

    /// What a search is for.
    enum Use: Equatable {
        /// Its pull requests are the folder's.
        case shown
        /// Only to mark which pull requests wait on the user's review (when that filter is off).
        case marksReviewRequests
        /// Only its count.
        case countOnly
    }

    struct Planned: Equatable {
        var search: GitHubSearch
        var use: Use
    }

    static func plan(_ filters: GitHubPullRequestFilters, alsoCounting: [GitHubSearch.Filter]) -> [Planned] {
        var planned = filters.searches.map { Planned(search: $0, use: .shown) }
        if !planned.isEmpty, !planned.contains(where: { $0.search.filter == .reviewRequestedOfMe }),
           let review = filters.search(for: .reviewRequestedOfMe) {
            planned.append(Planned(search: review, use: .marksReviewRequests))
        }
        for filter in alsoCounting where !planned.contains(where: { $0.search.filter == filter }) {
            if let search = filters.search(for: filter) { planned.append(Planned(search: search, use: .countOnly)) }
        }
        return planned
    }

    static func request(for planned: [Planned], lookups: [GitHubPullRequestReference] = [], following: [String] = [],
                        token: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        var variables: [String: Any] = [:]
        for (index, item) in planned.enumerated() { variables["q\(index)"] = item.search.query }
        for (index, lookup) in lookups.enumerated() {
            variables["o\(index)"] = lookup.owner
            variables["n\(index)"] = lookup.name
            variables["p\(index)"] = lookup.number
        }
        if !following.isEmpty { variables["ids"] = following }
        let body: [String: Any] = ["query": query(for: planned.map(\.use), lookups: lookups.count, following: !following.isEmpty),
                                   "variables": variables]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// The GraphQL document: the queries (and the looked-up pull requests' owners, names and numbers)
    /// go in as variables, so nothing in them needs escaping.
    static func query(for uses: [Use], lookups: Int = 0, following: Bool = false) -> String {
        let parameters = (uses.indices.map { "$q\($0): String!" }
            + (0..<lookups).map { "$o\($0): String!, $n\($0): String!, $p\($0): Int!" }
            + (following ? ["$ids: [ID!]!"] : [])).joined(separator: ", ")
        let searches = uses.enumerated().map { index, use in
            let fields = switch use {
            case .shown: "first: \(pageSize)) { issueCount nodes { __typename ...PR } }"
            case .marksReviewRequests: "first: \(pageSize)) { issueCount nodes { ... on PullRequest { id } } }"
            case .countOnly: "first: 0) { issueCount }"
            }
            return "  s\(index): search(type: ISSUE, query: $q\(index), \(fields)"
        } + (0..<lookups).map { index in
            "  c\(index): repository(owner: $o\(index), name: $n\(index)) { pullRequest(number: $p\(index)) { state statusCheckRollup { state } } }"
        } + (following ? ["  known: nodes(ids: $ids) { ... on PullRequest { id state mergedAt } }"] : [])
        return """
        query(\(parameters)) {
          viewer { login }
          rateLimit { remaining resetAt }
        \(searches.joined(separator: "\n"))
        }
        fragment PR on PullRequest {
          id number title url state mergedAt isDraft updatedAt reviewDecision headRefOid
          repository { nameWithOwner }
          author { __typename login }
          statusCheckRollup { state }
          reviews(last: 1) { nodes { submittedAt } }
        }
        """
    }

    // MARK: Response

    static func checkStatus(_ response: HTTPURLResponse, now: Date) throws {
        let status = response.statusCode
        if (200..<300).contains(status) { return }
        if status == 401 { throw GitHubError.unauthorized }
        if let sso = response.value(forHTTPHeaderField: "X-GitHub-SSO"), sso.hasPrefix("required") {
            throw GitHubError.singleSignOnRequired(singleSignOnURL(sso))
        }
        if status == 429 || (status == 403 && isRateLimited(response)) {
            throw GitHubError.rateLimited(resetAt: resetDate(response, now: now))
        }
        if status == 403 { throw GitHubError.forbidden }
        if status >= 500 { throw GitHubError.server(status: status) }
        throw GitHubError.responseChanged("HTTP \(status)")
    }

    private static func isRateLimited(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
            || response.value(forHTTPHeaderField: "Retry-After") != nil
    }

    private static func resetDate(_ response: HTTPURLResponse, now: Date) -> Date? {
        if let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) {
            return clamped(now.addingTimeInterval(retry), now: now)
        }
        return response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init)
            .map { clamped(Date(timeIntervalSince1970: $0), now: now) }
    }

    /// `date`, kept between now and `longestWait` from now.
    public static func clamped(_ date: Date, now: Date) -> Date {
        min(max(date, now), now.addingTimeInterval(longestWait))
    }

    /// From `required; url=https://github.com/orgs/…/sso?authorization_request=…`; only a github.com
    /// page over https, since it's opened for the user to sign in.
    static func singleSignOnURL(_ header: String) -> URL? {
        header.split(separator: ";").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("url=") }
            .flatMap { URL(string: String($0.dropFirst(4))) }
            .flatMap { GitHubURL.isGitHub($0) ? $0 : nil }
    }

    static func results(from data: Data, planned: [Planned], lookups: [GitHubPullRequestReference] = [],
                        response: HTTPURLResponse, now: Date) throws -> GitHubPullRequestResults {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope: Envelope
        do {
            envelope = try decoder.decode(Envelope.self, from: data)
        } catch {
            throw GitHubError.responseChanged("Unreadable response: \(error)")
        }
        let errors = envelope.errors ?? []
        // A field GitHub refuses comes back null with an error, which reads as nothing to show: logged,
        // so a refusal (the app lacking a permission) can be told from an empty answer.
        if !errors.isEmpty {
            log.notice("GitHub answered with \(errors.count) errors: \(errorSummary(errors), privacy: .public)")
        }
        // Answered: the folder's own searches, or (when it has none) any of the counts.
        let needed = planned.indices.filter { planned[$0].use == .shown }
        let answered = (needed.isEmpty ? Array(planned.indices) : needed).filter { envelope.data?.searches[$0] != nil }
        if answered.isEmpty {
            if errors.contains(where: { $0.type == "RATE_LIMITED" }) {
                throw GitHubError.rateLimited(resetAt: envelope.data?.rateLimit.map { clamped($0.resetAt, now: now) })
            }
            throw GitHubError.responseChanged(errors.first?.message ?? "No search results")
        }

        var results = GitHubPullRequestResults(
            login: envelope.data?.viewer?.login,
            rateLimit: envelope.data?.rateLimit.map { GitHubRateLimit(remaining: $0.remaining, resetAt: $0.resetAt) },
            hidesSingleSignOnOrganizations: response.value(forHTTPHeaderField: "X-GitHub-SSO")?
                .hasPrefix("partial-results") == true
        )
        var byID: [String: GitHubPullRequest] = [:]
        var order: [String] = []
        var waitingOnReview = Set<String>()
        for (index, item) in planned.enumerated() {
            let search = item.search
            guard let connection = envelope.data?.searches[index] else {
                if item.use == .shown { results.failed.insert(search.filter) }
                continue
            }
            results.counts[search.filter] = connection.issueCount
            if search.filter == .reviewRequestedOfMe { waitingOnReview.formUnion(connection.nodes.compactMap(\.id)) }
            guard item.use == .shown else { continue }
            if connection.issueCount > connection.nodes.count { results.truncated.insert(search.filter) }
            for node in connection.nodes {
                guard var pullRequest = node.pullRequest else {
                    if !node.isNoLongerOpen { results.skipped += 1 }
                    continue
                }
                if let existing = byID[pullRequest.id] {
                    pullRequest = existing
                } else {
                    order.append(pullRequest.id)
                }
                pullRequest.matched.insert(search.filter)
                byID[pullRequest.id] = pullRequest
            }
        }
        for (index, reference) in lookups.enumerated() {
            guard let lookup = envelope.data?.lookups[index] else { continue }
            results.lookedUp.insert(reference)
            results.checks[reference] = lookup.checks
            if lookup.isMerged { results.merged.insert(reference) }
        }
        for known in envelope.data?.known ?? [] {
            guard let known, known.state == "MERGED", let mergedAt = known.mergedAt else { continue }
            results.mergedAt[known.id] = mergedAt
        }
        results.pullRequests = order.compactMap { byID[$0] }
            .map { pullRequest in
                var pullRequest = pullRequest
                pullRequest.isWaitingOnMyReview = waitingOnReview.contains(pullRequest.id)
                return pullRequest
            }
            .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        return results
    }
}

// MARK: - Decoding

private struct Envelope: Decodable {
    var data: ResponseData?
    var errors: [GraphQLError]?
}

private struct GraphQLError: Decodable {
    var message: String?
    var type: String?
    /// Where in the answer it was refused, e.g. `["s0", "nodes", 3, "stack"]`: names and indexes.
    var path: [PathItem]?

    enum PathItem: Decodable {
        case name(String), index(Int)
        /// Never throws: it's only for the log, and mustn't cost the answer.
        init(from decoder: any Decoder) {
            let container = try? decoder.singleValueContainer()
            if let index = try? container?.decode(Int.self) { self = .index(index) }
            else { self = .name((try? container?.decode(String.self)) ?? "?") }
        }
    }
}

private let log = Logger(subsystem: "dev.baldyeagle.cormorant", category: "github")

/// GitHub's errors, one line: each kind once (by type, message and the field refused, its indexes
/// dropped, so a field refused for every pull request is one entry), with how many there were.
private func errorSummary(_ errors: [GraphQLError]) -> String {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for error in errors {
        let field = (error.path ?? []).compactMap { if case .name(let name) = $0 { name } else { nil } }
            .joined(separator: ".")
        let key = "\(error.type ?? "?") at \(field.isEmpty ? "?" : field): \(error.message ?? "")"
        if counts[key] == nil { order.append(key) }
        counts[key, default: 0] += 1
    }
    return order.map { "\(counts[$0]!)x \($0)" }.joined(separator: " | ")
}

/// `viewer`, `rateLimit`, and `s0`, `s1`, … each read on its own, so one that's missing or changed
/// costs only itself.
private struct ResponseData: Decodable {
    struct Viewer: Decodable { var login: String }
    struct RateLimit: Decodable {
        var remaining: Int
        var resetAt: Date
    }

    var viewer: Viewer?
    var rateLimit: RateLimit?
    /// By search index.
    var searches: [Int: Connection] = [:]
    /// By lookup index: only those GitHub found.
    var lookups: [Int: Lookup] = [:]
    /// The followed pull requests, in the order asked; nil for one gone (or not a pull request).
    var known: [Known?]?

    struct Known: Decodable {
        var id: String
        var state: String?
        var mergedAt: Date?
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        viewer = try? container.decodeIfPresent(Viewer.self, forKey: Key(stringValue: "viewer"))
        rateLimit = try? container.decodeIfPresent(RateLimit.self, forKey: Key(stringValue: "rateLimit"))
        known = (try? container.decodeIfPresent([Lenient<Known>].self, forKey: Key(stringValue: "known")))?.map(\.value)
        for key in container.allKeys where key.stringValue.hasPrefix("s") {
            guard let index = Int(key.stringValue.dropFirst()),
                  let connection = try? container.decodeIfPresent(Connection.self, forKey: key) else { continue }
            searches[index] = connection
        }
        for key in container.allKeys where key.stringValue.hasPrefix("c") {
            guard let index = Int(key.stringValue.dropFirst()),
                  let lookup = try? container.decodeIfPresent(Lookup.self, forKey: key) else { continue }
            lookups[index] = lookup
        }
    }
}

/// A value that's nil, not an error, when it can't be read: one odd entry costs only itself.
private struct Lenient<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// One looked-up pull request: found (its repository and the pull request both there, which the token
/// can read), with its checks; nil checks when it has none, or a state this build doesn't know.
private struct Lookup: Decodable {
    var checks: GitHubPullRequest.Checks?
    var isMerged: Bool

    private struct Repository: Decodable { var pullRequest: PullRequest }
    private struct PullRequest: Decodable {
        var state: String?
        var statusCheckRollup: Rollup?
    }
    private struct Rollup: Decodable { var state: String? }

    init(from decoder: any Decoder) throws {
        let repository = try Repository(from: decoder)
        checks = repository.pullRequest.statusCheckRollup?.state.flatMap(GitHubPullRequest.Checks.init(rawValue:))
        isMerged = repository.pullRequest.state == "MERGED"
    }
}

private struct Connection: Decodable {
    var issueCount: Int
    var nodes: [Node]

    private enum CodingKeys: String, CodingKey { case issueCount, nodes }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A count-only search asks for no nodes.
        nodes = try container.decodeIfPresent([Node].self, forKey: .nodes) ?? []
        issueCount = (try? container.decode(Int.self, forKey: .issueCount)) ?? nodes.count
    }
}

/// One search result: a pull request when it reads as one and is open, else nil (skipped, unless it
/// was merged or closed since search last indexed it); and its ID, which is all a search that only
/// marks pull requests asks for.
private struct Node: Decodable {
    var pullRequest: GitHubPullRequest?
    var id: String?
    /// Merged or closed, though the search still found it as open.
    var isNoLongerOpen = false

    private struct ID: Decodable { var id: String }

    private struct Raw: Decodable {
        struct Repository: Decodable { var nameWithOwner: String }
        struct Author: Decodable {
            var __typename: String?
            var login: String
        }
        struct Rollup: Decodable { var state: String? }
        struct Reviews: Decodable { var nodes: [Review?]? }
        struct Review: Decodable { var submittedAt: Date? }

        var __typename: String?
        var id: String
        var number: Int
        var title: String
        var url: URL
        /// OPEN, MERGED or CLOSED; nil (an answer without it) reads as open.
        var state: String?
        var mergedAt: Date?
        var isDraft: Bool?
        var updatedAt: Date
        var reviewDecision: String?
        var headRefOid: String?
        var repository: Repository
        var author: Author?
        var statusCheckRollup: Rollup?
        var reviews: Reviews?
    }

    init(from decoder: any Decoder) throws {
        id = (try? ID(from: decoder))?.id
        guard let raw = try? Raw(from: decoder), raw.__typename == nil || raw.__typename == "PullRequest",
              GitHubURL.isGitHub(raw.url) else {
            pullRequest = nil
            return
        }
        // Merged or closed since search last indexed it: a merged one is kept, as merged.
        let mergedAt = raw.state == "MERGED" ? raw.mergedAt : nil
        if let state = raw.state, state != "OPEN", mergedAt == nil {
            pullRequest = nil
            isNoLongerOpen = true
            return
        }
        pullRequest = GitHubPullRequest(
            id: raw.id, number: raw.number, title: raw.title, url: raw.url,
            repository: raw.repository.nameWithOwner, author: raw.author?.login,
            authorIsBot: raw.author?.__typename == "Bot", isDraft: raw.isDraft ?? false, updatedAt: raw.updatedAt,
            reviewDecision: raw.reviewDecision.flatMap(GitHubPullRequest.ReviewDecision.init(rawValue:)),
            checks: raw.statusCheckRollup?.state.flatMap(GitHubPullRequest.Checks.init(rawValue:)),
            headCommit: raw.headRefOid,
            lastReviewAt: raw.reviews?.nodes?.last??.submittedAt,
            mergedAt: mergedAt
        )
    }
}
