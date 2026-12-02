import Foundation

// MARK: - A GitHub live folder's filters
//
// Which open pull requests a GitHub live folder holds: the union of a few GitHub searches, one per
// filter that's on. GitHub's search ANDs its qualifiers (only repeated `repo:` / `user:` / `org:` OR
// together), and its newer OR syntax mishandles `user:` inside an OR group, so each filter is its own
// search and the results are joined by pull request (checked against github.com 2026-12-01). Each
// account or organization is a search of its own, so Settings can say how many each one holds.

/// A GitHub account or organization, whose repositories a live folder takes every open pull request from.
public struct GitHubOwner: Hashable, Codable, Sendable {
    /// The login, as in `github.com/<login>`.
    public var login: String
    public var isOrganization: Bool

    public init(login: String, isOrganization: Bool) {
        self.login = login
        self.isOrganization = isOrganization
    }

    var qualifier: String { "\(isOrganization ? "org" : "user"):\(login)" }
}

/// The filters of a GitHub live folder (see the top of this file).
public struct GitHubPullRequestFilters: Hashable, Codable, Sendable {
    /// Pull requests the signed-in account opened.
    public var createdByMe: Bool
    /// Pull requests that ask the signed-in account itself for a review (not one of its teams).
    public var reviewRequestedOfMe: Bool
    /// `owner/name`: every open pull request in each of these repositories.
    public var repositories: [String]
    /// Every open pull request in each of these accounts' and organizations' repositories (Dependabot's too).
    public var owners: [GitHubOwner]

    public init(createdByMe: Bool = false, reviewRequestedOfMe: Bool = false, repositories: [String] = [],
                owners: [GitHubOwner] = []) {
        self.createdByMe = createdByMe
        self.reviewRequestedOfMe = reviewRequestedOfMe
        self.repositories = repositories
        self.owners = owners
    }

    /// A new folder's: what you opened and what's waiting on your review.
    public static let `default` = GitHubPullRequestFilters(createdByMe: true, reviewRequestedOfMe: true)

    /// The searches whose pull requests the folder holds, in a fixed order; none when every filter is off.
    public var searches: [GitHubSearch] {
        var filters: [GitHubSearch.Filter] = []
        if createdByMe { filters.append(.createdByMe) }
        if reviewRequestedOfMe { filters.append(.reviewRequestedOfMe) }
        filters += Self.unique(owners).map { .owner($0) }
        filters.append(.repositories)
        return filters.compactMap(search(for:))
    }

    /// The search a filter runs, whether or not it's on (Settings counts the ones that are off too).
    /// Nil for a filter with nothing to search: no repositories, or a name that isn't one.
    public func search(for filter: GitHubSearch.Filter) -> GitHubSearch? {
        switch filter {
        case .createdByMe:
            return GitHubSearch(filter, "author:@me")
        case .reviewRequestedOfMe:
            return GitHubSearch(filter, "user-review-requested:@me")
        case .owner(let owner):
            return Self.isName(Substring(owner.login)) ? GitHubSearch(filter, owner.qualifier) : nil
        case .repositories:
            // GitHub's names ignore case: octo/App and octo/app are one repository.
            var seen = Set<String>()
            let repositories = repositories.filter { Self.isRepositoryName($0) && seen.insert($0.lowercased()).inserted }
            if repositories.isEmpty { return nil }
            return GitHubSearch(filter, repositories.map { "repo:\($0)" }.joined(separator: " "))
        }
    }

    /// `owner/name`, each part a plain GitHub name: nothing that could add a qualifier to the search.
    public static func isRepositoryName(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { isName($0) }
    }

    private static func isName(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    private static func unique<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        return items.filter { seen.insert($0).inserted }
    }
}

/// One GitHub search a live folder runs: which filter it is, and its query.
public struct GitHubSearch: Hashable, Sendable {
    public enum Filter: Hashable, Codable, Sendable {
        case createdByMe
        case reviewRequestedOfMe
        case owner(GitHubOwner)
        case repositories
    }

    public let filter: Filter
    /// The whole query: open pull requests outside archived repositories, most recently updated first,
    /// that match the filter's qualifiers.
    public let query: String

    init(_ filter: Filter, _ qualifiers: String) {
        self.filter = filter
        query = "is:pr is:open archived:false \(qualifiers) sort:updated-desc"
    }
}
