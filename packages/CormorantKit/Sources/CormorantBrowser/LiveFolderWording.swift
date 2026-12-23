import CormorantAI
import CormorantCore
import CormorantLiveFolders
import Foundation

// MARK: - What live folders say
//
// The words and marks a live folder's UI shows, the same on every platform: a pull request row's
// second line and status marks, how old the list is, what a folder shows, where a setting is set.
// State in, text out, so it's tested here (`LiveFolderWordingTests`).

public nonisolated enum LiveFolderWording {
    // MARK: A pull request's row

    /// The row's second line: "owner/repo #12", or "dependabot in owner/repo #12" for one a bot opened.
    public static func subtitle(_ pullRequest: GitHubPullRequest) -> String {
        let place = "\(pullRequest.repository) #\(pullRequest.number)"
        guard pullRequest.authorIsBot, let bot = pullRequest.author.map(botName), !bot.isEmpty else { return place }
        return "\(bot) in \(place)"
    }

    /// "owner/repo#12", which GitHub links wherever it's pasted.
    public static func reference(_ pullRequest: GitHubPullRequest) -> String {
        "\(pullRequest.repository)#\(pullRequest.number)"
    }

    /// A bot's login as people say it: "dependabot", not "dependabot[bot]" or "app/dependabot".
    static func botName(_ login: String) -> String {
        var name = Substring(login)
        if name.hasPrefix("app/") { name = name.dropFirst(4) }
        if name.hasSuffix("[bot]") { name = name.dropLast(5) }
        return String(name)
    }

    /// The review mark at the end of the row: one, and only when there's something to say.
    public nonisolated enum ReviewMark: Hashable, Sendable {
        /// It asks the user for a review (eye).
        case waitingOnMe
        /// Red file-diff.
        case changesRequested
        /// Green circled check.
        case approved

        public var label: String {
            switch self {
            case .waitingOnMe: "Waiting on your review"
            case .changesRequested: "Changes requested"
            case .approved: "Approved"
            }
        }
    }

    /// Waiting on the user's review comes first: it's the one asking for something.
    public static func reviewMark(_ pullRequest: GitHubPullRequest) -> ReviewMark? {
        // Merged: reviewing's over.
        if pullRequest.isMerged { return nil }
        if pullRequest.isWaitingOnMyReview { return .waitingOnMe }
        return switch pullRequest.reviewDecision {
        case .changesRequested: .changesRequested
        case .approved: .approved
        case .reviewRequired, nil: nil
        }
    }

    /// The CI mark at the end of the row (a draft's too).
    public nonisolated enum ChecksMark: Hashable, Sendable {
        /// Check.
        case passed
        /// Amber dot.
        case running
        /// X.
        case failed
        /// Only on a tab's favicon (`LiveFolders.tabMark(forTabAt:)`): the pull request it's on merged,
        /// whatever its checks did. A merged row says "Merged" instead.
        case merged

        public var label: String {
            switch self {
            case .passed: "Checks passed"
            case .running: "Checks running"
            case .failed: "Checks failed"
            case .merged: "Merged"
            }
        }
    }

    public static func checksMark(_ pullRequest: GitHubPullRequest) -> ChecksMark? {
        pullRequest.isMerged ? nil : checksMark(pullRequest.checks)
    }

    /// The mark for checks standing so: also the dot on a pull request tab's favicon
    /// (`LiveFolders.checks(forTabAt:)`).
    public static func checksMark(_ checks: GitHubPullRequest.Checks?) -> ChecksMark? {
        switch checks {
        case .success: .passed
        case .pending, .expected: .running
        case .failure, .error: .failed
        case nil: nil
        }
    }

    /// The stack mark's text, "2/3".
    public static func stackText(_ stack: GitHubStack) -> String { "\(stack.position)/\(stack.size)" }

    /// What VoiceOver says of the stack mark.
    public static func stackLabel(_ stack: GitHubStack) -> String {
        "\(stack.position) of \(stack.size) in a stack"
    }

    /// What VoiceOver says of the leading mark.
    public static func kindLabel(_ pullRequest: GitHubPullRequest) -> String {
        pullRequest.isMerged ? "Merged pull request" : pullRequest.isDraft ? "Draft pull request" : "Open pull request"
    }

    /// A merged row's one mark, where an open one's checks and review go.
    public static let merged = "Merged"

    /// The whole row for VoiceOver, after its title: kind, place, then each mark in the order shown.
    public static func accessibilityValue(_ pullRequest: GitHubPullRequest) -> String {
        var parts = [kindLabel(pullRequest), subtitle(pullRequest)]
        // Merged, its stack, review and checks are over.
        guard !pullRequest.isMerged else { return parts.joined(separator: ", ") }
        if let stack = pullRequest.stack { parts.append(stackLabel(stack)) }
        if let review = reviewMark(pullRequest) { parts.append(review.label) }
        if let checks = checksMark(pullRequest) { parts.append(checks.label) }
        return parts.joined(separator: ", ")
    }

    // MARK: How old the list is

    /// "Updated just now", "Updated 2 minutes ago", "Updated 3 hours ago", "Updated 2 days ago";
    /// "Not updated yet" with no good refresh.
    public static func updated(_ lastSuccessAt: Date?, now: Date) -> String {
        guard let lastSuccessAt else { return "Not updated yet" }
        let seconds = max(0, now.timeIntervalSince(lastSuccessAt))
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        let days = hours / 24
        if minutes < 1 { return "Updated just now" }
        if hours < 1 { return "Updated \(count(minutes, "minute")) ago" }
        if days < 1 { return "Updated \(count(hours, "hour")) ago" }
        return "Updated \(count(days, "day")) ago"
    }

    /// The age beside the clock once the list is old: "20m", "3h", "2d"; nil with no good refresh.
    public static func age(_ lastSuccessAt: Date?, now: Date) -> String? {
        guard let lastSuccessAt else { return nil }
        let minutes = Int(max(0, now.timeIntervalSince(lastSuccessAt)) / 60)
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 24 * 60 { return "\(minutes / 60)h" }
        return "\(minutes / (24 * 60))d"
    }

    /// The line under a folder's name, and the first line of its menu: when it last updated, and why it
    /// couldn't since, when it couldn't. "Updating" while a first refresh runs.
    @MainActor
    public static func status(_ status: LiveFolderStatus, isRefreshing: Bool, now: Date,
                              timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        if status.lastSuccessAt == nil, isRefreshing { return "Updating" }
        guard let problem = status.problem else {
            guard status.hidesSingleSignOnOrganizations else { return updated(status.lastSuccessAt, now: now) }
            return "\(updated(status.lastSuccessAt, now: now)). An organization needs single sign-on, so its pull requests are missing."
        }
        let why = problem.explanation(timeStyle: timeStyle)
        guard status.lastSuccessAt != nil else { return why }
        return "\(updated(status.lastSuccessAt, now: now)). \(why)"
    }

    /// What an open folder with no rows says: still asking, or why it couldn't ask. Nothing once GitHub
    /// has answered with none open: the folder is just open with nothing under it, as in Arc.
    @MainActor
    public static func emptyNote(_ status: LiveFolderStatus, isRefreshing: Bool) -> String? {
        if status.lastSuccessAt != nil { return nil }
        guard !isRefreshing, let problem = status.problem else { return "Asking GitHub" }
        return problem.explanation()
    }

    // MARK: What a folder shows

    /// A filter's name in Settings' list.
    public static func title(_ filter: GitHubSearch.Filter) -> String {
        switch filter {
        case .createdByMe: "Created by me"
        case .reviewRequestedOfMe: "Waiting on my review"
        case .owner(let owner): "Everything open in \(owner.login)"
        case .repositories: "Everything open in these repositories"
        }
    }

    /// One line for what the folder shows: "Created by me, waiting on my review, 1 repository".
    public static func summary(_ filters: GitHubPullRequestFilters) -> String {
        var parts: [String] = []
        if filters.createdByMe { parts.append("created by me") }
        if filters.reviewRequestedOfMe { parts.append("waiting on my review") }
        parts += filters.owners.map { "everything in \($0.login)" }
        let repositories = Set(filters.repositories.filter(GitHubPullRequestFilters.isRepositoryName)).count
        if repositories > 0 { parts.append(count(repositories, "repository", plural: "repositories")) }
        guard let first = parts.first else { return "Nothing" }
        parts[0] = first.prefix(1).uppercased() + first.dropFirst()
        return parts.joined(separator: ", ")
    }

    /// Above the filters: how many pull requests the folder holds as of the last refresh.
    public static func total(_ count: Int) -> String {
        count == 0 ? "No pull requests now" : "\(Self.count(count, "pull request")) now"
    }

    /// "Installed on octocat and octo-org."
    public static func installedOn(_ owners: [GitHubOwner]) -> String {
        let logins = owners.map(\.login)
        guard !logins.isEmpty else { return "Not installed on any account yet." }
        return "Installed on \(list(logins))."
    }

    /// What Add Repository takes: "owner/name", or the repository's github.com address pasted whole.
    /// Nil for anything that isn't one (`GitHubPullRequestFilters.isRepositoryName`).
    public static func repositoryName(_ text: String) -> String? {
        var name = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        for prefix in ["https://github.com/", "http://github.com/", "github.com/"]
        where name.lowercased().hasPrefix(prefix) {
            name = name.dropFirst(prefix.count)
            // The repository's own page or any page in it: its first two parts.
            name = name.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).prefix(2)
                .joined(separator: "/")[...]
        }
        while name.hasSuffix("/") { name = name.dropLast() }
        if name.hasSuffix(".git") { name = name.dropLast(4) }
        let candidate = String(name)
        return GitHubPullRequestFilters.isRepositoryName(candidate) ? candidate : nil
    }

    /// Where to authorize an organization's single sign-on, when GitHub said (always a github.com page).
    public static func singleSignOnURL(_ status: LiveFolderStatus) -> URL? {
        if case .singleSignOn(let url?) = status.problem { url } else { nil }
    }

    /// Whether a tab on `tabURL` shows the pull request at `url`: the same page whatever its fragment,
    /// query or trailing slash.
    public static func isSamePage(_ tabURL: URL?, _ url: URL) -> Bool {
        guard let tabURL else { return false }
        func key(_ url: URL) -> String {
            var path = url.path()
            while path.hasSuffix("/") { path.removeLast() }
            return "\(url.host()?.lowercased() ?? "")\(path)"
        }
        return key(tabURL) == key(url)
    }

    /// Why GitHub sign-in stopped, for the sign-in window or sheet.
    public static func signInError(_ error: GitHubSignInError) -> String {
        switch error {
        case .expired: "The code ran out before it was entered. Try again."
        case .denied: "Signing in was turned down on GitHub."
        case .deviceFlowDisabled: "GitHub isn't accepting sign-ins from Cormorant right now."
        case .offline: "Couldn't reach GitHub."
        case .failed(let message): "GitHub said: \(message)"
        }
    }

    // MARK: Settings at levels

    /// The note under a setting set at the chosen level: "Set on this iPhone."
    public static func setHere(_ level: SettingLevel, device: String, name: String?) -> String {
        switch level {
        case .everywhere: "Set everywhere."
        case .device: "Set on this \(device)."
        case .profile: "Set for the \(name ?? "profile") profile."
        case .space: "Set for the \(name ?? "Space") Space."
        }
    }

    // MARK: Stack names

    /// A Stack Names choice, as Settings lists it.
    public static func stackNamingTitle(_ naming: StackNaming) -> String {
        switch naming {
        case .appleIntelligence: "Apple Intelligence"
        case .titles: "From Titles"
        case .number: "Stack Number"
        }
    }

    /// A choice's example, under it in the list.
    public static func stackNamingExample(_ naming: StackNaming) -> String {
        switch naming {
        case .appleIntelligence: "Like \u{201C}Dependency updates\u{201D}"
        case .titles: "Like \u{201C}flight-dynamics-model\u{201D}"
        case .number: "Like \u{201C}Stack #677\u{201D}"
        }
    }

    /// What the choice does, whatever level it's set at, and why this device can't name stacks when
    /// that matters: for Apple Intelligence, or for why it isn't offered (`stackNamingChoices`).
    public static func stackNamingExplanation(_ naming: StackNaming, device: String,
                                              availability: StackNamerAvailability) -> String {
        let what = switch naming {
        case .appleIntelligence: "Named by Apple Intelligence, the same on every device."
        case .titles: "The scope or branch folder a stack\u{2019}s pull requests share."
        case .number: "Each stack by its number on GitHub."
        }
        let why: String? = switch availability {
        case .available: nil
        case .turnedOff: "Apple Intelligence is off on this \(device)"
        case .notEligible: "This \(device) can\u{2019}t run Apple Intelligence"
        case .notReady: "Apple Intelligence is still getting ready on this \(device)"
        }
        guard let why else { return what }
        return naming == .appleIntelligence
            ? "\(what) \(why), so it shows names your other devices made, and the rest from titles."
            : "\(what) \(why)."
    }

    /// The choices Settings offers: Apple Intelligence only where this device has it, or where it's
    /// what applies (set everywhere from another device).
    public static func stackNamingChoices(canName: Bool, current: StackNaming) -> [StackNaming] {
        StackNaming.allCases.filter { $0 != .appleIntelligence || canName || current == .appleIntelligence }
    }

    // MARK: Helpers

    static func count(_ count: Int, _ singular: String, plural: String? = nil) -> String {
        "\(count) \(count == 1 ? singular : plural ?? singular + "s")"
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}
