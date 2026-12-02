import CormorantCore
import Foundation

// MARK: - Pull requests open in tabs
//
// A tab on a github.com pull request page (`/owner/repo/pull/12`, or any page under it: `/files`,
// `/checks`) shows a dot on its favicon for how the pull request's checks stand, as a live folder's row
// does. A pull request the live folder holds already has them; for the others, a few lookups ride along
// in the live folder's own refresh (`GitHubClient.pullRequests(for:alsoCounting:checking:following:token:)`),
// never a request of their own: GitHub charges nothing more for them (single objects, no lists:
// measured 2026-12-01, 3 points with or without 20 lookups).

/// Which pull request a github.com page is about. Owner and name are kept lowercased (GitHub ignores
/// their case), so two spellings of one pull request are equal.
public struct GitHubPullRequestReference: Hashable, Codable, Sendable, CustomStringConvertible {
    public let owner: String
    public let name: String
    public let number: Int

    /// `owner` and `name` plain GitHub names (`GitHubPullRequestFilters.isRepositoryName`), `number`
    /// above zero; else nil.
    public init?(owner: String, name: String, number: Int) {
        guard number > 0, number <= Int(Int32.max),
              GitHubPullRequestFilters.isRepositoryName("\(owner)/\(name)") else { return nil }
        self.owner = owner.lowercased()
        self.name = name.lowercased()
        self.number = number
    }

    /// From a pull request's `owner/name` and number.
    public init?(repository: String, number: Int) {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]), number: number)
    }

    /// The pull request a page is on: `https://github.com/<owner>/<repo>/pull/<number>`, or any page
    /// under it, whatever its query or fragment. Only github.com over https (`GitHubURL`); nil for
    /// anything else, the list of pull requests (`/pulls`) too.
    public init?(url: URL?) {
        guard let url, GitHubURL.isGitHub(url) else { return nil }
        let parts = url.path().split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[2] == "pull", parts[3].allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(parts[3]) else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]), number: number)
    }

    /// "owner/name#12".
    public var description: String { "\(owner)/\(name)#\(number)" }
}

extension GitHubPullRequest {
    /// Which pull request this is, to match a tab's page with.
    public var reference: GitHubPullRequestReference? {
        GitHubPullRequestReference(repository: repository, number: number)
    }
}

/// Which open tabs' pull requests to look up, and what a tab's page shows: state in, a decision out.
public enum GitHubTabChecks {
    /// At most this many lookups ride along in one refresh: the tabs most recently looked at.
    public static let limit = 10

    /// The pull requests open tabs are on that `known` (the live folders' own, and any GitHub couldn't
    /// answer for) doesn't hold, each once, the most recently viewed tab's first, at most `limit`.
    /// Never an Incognito tab's: its pages aren't asked about with the user's GitHub account.
    public static func lookups(tabs: [Tab], known: Set<GitHubPullRequestReference>,
                               limit: Int = limit) -> [GitHubPullRequestReference] {
        var seen = known
        var chosen: [GitHubPullRequestReference] = []
        for tab in tabs.filter({ !$0.isIncognito }).sorted(by: { $0.lastViewedAt > $1.lastViewedAt }) {
            guard chosen.count < limit else { break }
            guard let reference = GitHubPullRequestReference(url: tab.url), seen.insert(reference).inserted else { continue }
            chosen.append(reference)
        }
        return chosen
    }

    /// How the checks stand for the pull request a page is on: a live folder's row for it first (nil
    /// when it has no checks), else what a lookup found. Nil for any other page.
    public static func checks(for url: URL?, pullRequests: [GitHubPullRequest],
                              lookedUp: [GitHubPullRequestReference: GitHubPullRequest.Checks]) -> GitHubPullRequest.Checks? {
        guard let reference = GitHubPullRequestReference(url: url) else { return nil }
        if let row = pullRequests.first(where: { $0.reference == reference }) { return row.checks }
        return lookedUp[reference]
    }

    /// What tabs' dots show after a refresh that asked about `asked`: what GitHub said of each (nothing
    /// for one with no checks, or one it didn't answer for: in an answer that worked, that's a pull
    /// request it can't find or won't show, not a passing failure); and, for each pull request a tab
    /// is on that the folders held before (`rowsBefore`) but not now (`rowsNow`: merged, closed, or the
    /// filters changed), its row's last checks, until the next refresh looks it up.
    public static func afterRefresh(asked: [GitHubPullRequestReference],
                                    checks: [GitHubPullRequestReference: GitHubPullRequest.Checks],
                                    rowsBefore: [GitHubPullRequest], rowsNow: [GitHubPullRequest],
                                    tabs: [Tab]) -> [GitHubPullRequestReference: GitHubPullRequest.Checks] {
        let asked = Set(asked)
        var kept = checks.filter { asked.contains($0.key) }
        let held = Set(rowsNow.compactMap(\.reference))
        let open = Set(tabs.filter { !$0.isIncognito }.compactMap { GitHubPullRequestReference(url: $0.url) })
        for row in rowsBefore {
            guard let reference = row.reference, let checks = row.checks, !held.contains(reference),
                  open.contains(reference), kept[reference] == nil else { continue }
            kept[reference] = checks
        }
        return kept
    }
}
