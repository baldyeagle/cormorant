import CormorantCore
import Foundation

/// An open pull request a GitHub live folder holds.
public struct GitHubPullRequest: Identifiable, Hashable, Codable, Sendable {
    /// What a reviewer has decided so far, when the repository requires reviews.
    public enum ReviewDecision: String, Hashable, Codable, Sendable {
        case approved = "APPROVED"
        case changesRequested = "CHANGES_REQUESTED"
        case reviewRequired = "REVIEW_REQUIRED"
    }

    /// How the checks on its last commit stand.
    public enum Checks: String, Hashable, Codable, Sendable {
        case success = "SUCCESS"
        case failure = "FAILURE"
        case error = "ERROR"
        case pending = "PENDING"
        case expected = "EXPECTED"
    }

    /// GitHub's node ID: the same for the pull request everywhere, so it's what a hidden one is kept by.
    public let id: String
    public var number: Int
    public var title: String
    public var url: URL
    /// `owner/name`.
    public var repository: String
    /// Nil when the account that opened it is gone.
    public var author: String?
    /// Opened by an app (Dependabot, Renovate), not a person.
    public var authorIsBot: Bool
    public var isDraft: Bool
    public var updatedAt: Date
    public var reviewDecision: ReviewDecision?
    public var checks: Checks?
    /// The SHA of its branch's last commit: a new one means new commits, which ends a "hide until it
    /// changes" (unlike `updatedAt`, which comments and labels move too).
    public var headCommit: String?
    /// When its latest review was submitted, by anyone: a later one ends a "hide until it changes".
    public var lastReviewAt: Date?
    /// Where it sits in a stack of pull requests, each built on the one before.
    public var stack: GitHubStack?
    /// It asks the signed-in account itself for a review (whichever filter found it).
    public var isWaitingOnMyReview: Bool
    /// The folder's filters that found it.
    public var matched: Set<GitHubSearch.Filter>
    /// When it merged: a merged one stays in its folder a while (`LiveFolders.mergedRowLifetime`),
    /// marked so, before it leaves. Nil while it's open.
    public var mergedAt: Date?

    public var isMerged: Bool { mergedAt != nil }

    public init(id: String, number: Int, title: String, url: URL, repository: String, author: String?,
                authorIsBot: Bool = false, isDraft: Bool = false, updatedAt: Date,
                reviewDecision: ReviewDecision? = nil, checks: Checks? = nil, stack: GitHubStack? = nil,
                isWaitingOnMyReview: Bool = false, headCommit: String? = nil, lastReviewAt: Date? = nil,
                matched: Set<GitHubSearch.Filter> = [], mergedAt: Date? = nil) {
        self.id = id
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
        self.author = author
        self.authorIsBot = authorIsBot
        self.isDraft = isDraft
        self.updatedAt = updatedAt
        self.reviewDecision = reviewDecision
        self.checks = checks
        self.stack = stack
        self.isWaitingOnMyReview = isWaitingOnMyReview
        self.headCommit = headCommit
        self.lastReviewAt = lastReviewAt
        self.matched = matched
        self.mergedAt = mergedAt
    }
}

/// A pull request's place in its stack: `position` of `size`, from 1 (the bottom, built on the base
/// branch); and the stack itself, as GitHub's stacks list said it last.
public struct GitHubStack: Hashable, Codable, Sendable {
    public var position: Int
    public var size: Int
    /// GitHub's number for the stack, in its repository: its page is
    /// `github.com/<owner>/<name>/stack/<number>`. Nil from a list kept before it was read.
    public var number: Int?
    /// The branch its bottom pull request is built on ("main").
    public var base: String?
    /// Its pull requests, bottom first (empty from a list kept before they were read).
    public var members: [GitHubStackMember]

    public init(position: Int, size: Int, number: Int? = nil, base: String? = nil, members: [GitHubStackMember] = []) {
        self.position = position
        self.size = size
        self.number = number
        self.base = base
        self.members = members
    }

    private enum CodingKeys: String, CodingKey { case position, size, number, base, members }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        position = try container.decode(Int.self, forKey: .position)
        size = try container.decode(Int.self, forKey: .size)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        base = try container.decodeIfPresent(String.self, forKey: .base)
        members = (try? container.decodeIfPresent([GitHubStackMember].self, forKey: .members)) ?? []
    }
}

/// One of a stack's pull requests, as the stack's list says it.
public struct GitHubStackMember: Hashable, Codable, Sendable {
    public var number: Int
    /// Its branch ("fdm/cr-1-score").
    public var branch: String?
    /// Merged, or closed without merging: not open, either way.
    public var isOpen: Bool
    public var isMerged: Bool

    public init(number: Int, branch: String? = nil, isOpen: Bool = true, isMerged: Bool = false) {
        self.number = number
        self.branch = branch
        self.isOpen = isOpen
        self.isMerged = isMerged
    }
}

/// What one refresh of a GitHub live folder found.
public struct GitHubPullRequestResults: Hashable, Sendable {
    /// Every filter's pull requests, each once, most recently updated first.
    public var pullRequests: [GitHubPullRequest]
    /// The signed-in account.
    public var login: String?
    public var rateLimit: GitHubRateLimit?
    /// How many open pull requests each search matched, the folder's and those only counted, as GitHub
    /// counts them (beyond the page it sent).
    public var counts: [GitHubSearch.Filter: Int]
    /// The filters that matched more pull requests than one request brings back.
    public var truncated: Set<GitHubSearch.Filter>
    /// The filters whose search failed while the others' worked: their pull requests are missing.
    public var failed: Set<GitHubSearch.Filter>
    /// Pull requests GitHub sent that couldn't be read, left out.
    public var skipped: Int
    /// Some organization asks for single sign-on before its pull requests show (GitHub left them out).
    public var hidesSingleSignOnOrganizations: Bool
    /// The looked-up pull requests (open tabs') GitHub answered for. One missing wasn't found, or
    /// couldn't be read: it costs only itself.
    public var lookedUp: Set<GitHubPullRequestReference> = []
    /// How the checks stand on each looked-up pull request that has them.
    public var checks: [GitHubPullRequestReference: GitHubPullRequest.Checks] = [:]
    /// The looked-up pull requests that have merged.
    public var merged: Set<GitHubPullRequestReference> = []
    /// Of the pull requests asked after by ID (`following`, the ones the folder held), those that have
    /// merged, with when: one that leaves the search's results this way is shown merged a while.
    public var mergedAt: [String: Date] = [:]

    public init(pullRequests: [GitHubPullRequest] = [], login: String? = nil, rateLimit: GitHubRateLimit? = nil,
                counts: [GitHubSearch.Filter: Int] = [:], truncated: Set<GitHubSearch.Filter> = [], failed: Set<GitHubSearch.Filter> = [], skipped: Int = 0,
                hidesSingleSignOnOrganizations: Bool = false) {
        self.pullRequests = pullRequests
        self.login = login
        self.rateLimit = rateLimit
        self.counts = counts
        self.truncated = truncated
        self.failed = failed
        self.skipped = skipped
        self.hidesSingleSignOnOrganizations = hidesSingleSignOnOrganizations
    }
}

/// How much of the hour's GraphQL allowance is left.
public struct GitHubRateLimit: Hashable, Codable, Sendable {
    public var remaining: Int
    public var resetAt: Date

    public init(remaining: Int, resetAt: Date) {
        self.remaining = remaining
        self.resetAt = resetAt
    }
}

/// Why a GitHub request didn't bring pull requests back.
public enum GitHubError: Error, Hashable, Sendable {
    /// The token is wrong, revoked or expired: sign in again.
    case unauthorized
    /// The token works but may not read what was asked (the app lost a permission or an installation).
    case forbidden
    /// An organization wants single sign-on first; the URL, when GitHub gives one, starts it.
    case singleSignOnRequired(URL?)
    /// Out of allowance until `resetAt` (unknown when GitHub didn't say).
    case rateLimited(resetAt: Date?)
    /// No answer from GitHub: no network, or it couldn't be reached. Retry quietly later.
    case offline
    /// GitHub answered with an error status of its own (5xx). Retry later.
    case server(status: Int)
    /// GitHub's answer isn't what this build reads: its API changed, or a query it now refuses.
    /// Says so loudly instead of showing an empty folder.
    case responseChanged(String)
}
