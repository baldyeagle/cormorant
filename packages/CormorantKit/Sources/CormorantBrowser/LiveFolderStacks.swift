import CormorantAI
import CormorantCore
import CormorantLiveFolders
import Foundation

// MARK: - Stacks in a live folder
//
// A stack (pull requests each built on the one before) two or more of whose pull requests are in the
// folder is drawn as one group: a header naming it, then its pull requests, top of the stack first,
// down to the branch it's built on. One alone is an ordinary row with its "2/4" mark.

/// What a live folder lists, in order: pull requests, and stacks of them.
public nonisolated enum LiveFolderItem: Hashable, Identifiable, Sendable {
    case pullRequest(GitHubPullRequest)
    case stack(LiveFolderStack)

    public var id: String {
        switch self {
        case .pullRequest(let pullRequest): pullRequest.id
        case .stack(let stack): stack.id
        }
    }

    /// The folder's rows (most recently updated first) as it lists them: a stack with two or more of
    /// them is one group, in the place of its most recently updated one, called as `naming` says (by
    /// its name in `names`, the folder's `stackNames`, for Apple Intelligence). `canRename(nameID,
    /// fingerprints)`: this device will name the stack as it is now, so a name it has outgrown
    /// (`StackName.isOutdated`) stands until then; otherwise such a name gives way to the rules', which
    /// nothing here would bring up to date.
    public static func items(_ rows: [GitHubPullRequest], names: [StackName], naming: StackNaming,
                             canRename: (_ nameID: String, _ fingerprints: [String]) -> Bool = { _, _ in false })
        -> [LiveFolderItem] {
        var groups: [LiveFolderStack.Key: [GitHubPullRequest]] = [:]
        for row in rows {
            if let key = LiveFolderStack.Key(row) { groups[key, default: []].append(row) }
        }
        var items: [LiveFolderItem] = []
        var placed = Set<LiveFolderStack.Key>()
        for row in rows {
            guard let key = LiveFolderStack.Key(row), let members = groups[key], members.count >= 2 else {
                items.append(.pullRequest(row))
                continue
            }
            if placed.insert(key).inserted {
                let named = names.first { $0.id == StackName.id(repository: key.repository, number: key.number) }
                items.append(.stack(LiveFolderStack(key: key, rows: members, named: named, naming: naming,
                                                    canRename: canRename)))
            }
        }
        return items
    }
}

/// A stack as its folder draws it.
public nonisolated struct LiveFolderStack: Hashable, Identifiable, Sendable {
    /// What the group holds, top of the stack first.
    public enum Entry: Hashable, Identifiable, Sendable {
        /// One of the folder's pull requests: its title less the prefix the group's name says, and its branch.
        case pullRequest(GitHubPullRequest, title: String, branch: String?)
        /// An open one of the stack's that the folder doesn't show (its filters don't find it, or it's hidden).
        case missing(number: Int)

        public var id: String {
            switch self {
            case .pullRequest(let pullRequest, _, _): pullRequest.id
            case .missing(let number): "missing#\(number)"
            }
        }
    }

    struct Key: Hashable {
        var repository: String
        var number: Int

        init?(_ pullRequest: GitHubPullRequest) {
            guard let number = pullRequest.stack?.number else { return nil }
            repository = pullRequest.repository
            self.number = number
        }
    }

    public let repository: String
    public let number: Int
    /// The branch it's built on ("main").
    public let base: String?
    public let size: Int
    /// What it's called, as the Stack Names setting says (`StackNaming`): the name a device's model made
    /// for it (`StackName`), else `ruleName`; `ruleName`; or "Stack #659".
    public let name: String
    /// The name the rules give it: the scope its titles share ("flight-dynamics-model"), else its
    /// branches' ("fdm"), else "Stack #659".
    public let ruleName: String
    public let entries: [Entry]
    /// The folder's pull requests in it, as `entries` orders them.
    public let pullRequests: [GitHubPullRequest]

    /// What a tab opened on the stack's page is kept by in its folder, as a row's tab is by its pull request's ID.
    public var id: String { Self.itemID(repository: repository, number: number) }

    public static func itemID(repository: String, number: Int) -> String { "\(itemIDPrefix)\(repository)#\(number)" }

    /// What every stack's `id` starts with.
    public static let itemIDPrefix = "stack:"

    /// The defaults key for whether the group is closed in `folderID`. Letters, digits and "_" only:
    /// SwiftUI's `AppStorage` watches a key through key-value observing, which a "." or "/" in it breaks.
    public func closedKey(folderID: UUID) -> String {
        let name = id.unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII ? String(scalar) : "_\(String(scalar.value, radix: 16))_"
        }.joined()
        return "liveFolderStackClosed_\(folderID.uuidString.replacing("-", with: ""))_\(name)"
    }

    /// GitHub's page for the stack; nil for a repository name that isn't one.
    public var url: URL? {
        guard GitHubClient.stacksURL(repository) != nil else { return nil }
        return URL(string: "https://github.com/\(repository)/stack/\(number)")
    }

    /// The worst of its open pull requests' checks: failed, then running, then passed.
    public var checks: LiveFolderWording.ChecksMark? {
        let marks = pullRequests.compactMap { LiveFolderWording.checksMark($0) }
        return [.failed, .running, .passed].first(where: marks.contains)
    }

    /// One of its pull requests asks the user for a review.
    public var isWaitingOnMyReview: Bool { pullRequests.contains { !$0.isMerged && $0.isWaitingOnMyReview } }

    /// Open: the folder's unmerged rows and the open ones it doesn't show.
    public var openCount: Int {
        pullRequests.count { !$0.isMerged } + entries.count { if case .missing = $0 { true } else { false } }
    }

    /// Merged, by the stack's list, or the folder's rows when that says less.
    public var mergedCount: Int { max(members.count(where: \.isMerged), pullRequests.count(where: \.isMerged)) }

    private let members: [GitHubStackMember]

    /// The ID of its `StackName`.
    public var nameID: String { StackName.id(repository: repository, number: number) }

    /// Its pull requests in the folder, as a name sees them (`StackName.fingerprint(number:title:)`).
    public var fingerprints: [String] { pullRequests.map { StackName.fingerprint(number: $0.number, title: $0.title) } }

    /// What a model names it from: its pull requests in the folder, top first, with their branches.
    public var namingRequest: StackNamingRequest {
        StackNamingRequest(repository: repository, pullRequests: entries.compactMap { entry in
            guard case .pullRequest(let pullRequest, _, let branch) = entry else { return nil }
            return .init(title: pullRequest.title, branch: branch)
        }, base: base)
    }

    init(key: Key, rows: [GitHubPullRequest], named: StackName? = nil, naming style: StackNaming = .titles,
         canRename: (_ nameID: String, _ fingerprints: [String]) -> Bool = { _, _ in false }) {
        repository = key.repository
        number = key.number
        // The freshest word on the stack: an open row's (a merged one keeps what it had while open).
        let stack = (rows.first { !$0.isMerged } ?? rows[0]).stack!
        base = stack.base
        members = stack.members
        // Not counting one closed without merging: it's left the stack.
        let kept = stack.members.isEmpty ? stack.size : stack.members.count { $0.isOpen || $0.isMerged }
        size = max(kept, rows.count)
        let byNumber = Dictionary(rows.map { ($0.number, $0) }) { first, _ in first }
        let memberNumbers = Set(stack.members.map(\.number))
        // Each with its place, bottom = 1: the list's, else (a row it doesn't have) the row's own.
        var placed: [(position: Int, row: GitHubPullRequest?, number: Int, branch: String?)] = []
        for (index, member) in stack.members.enumerated() {
            if let row = byNumber[member.number] {
                placed.append((index + 1, row, member.number, member.branch))
            } else if member.isOpen && !member.isMerged {
                placed.append((index + 1, nil, member.number, member.branch))
            }
        }
        for row in rows where !memberNumbers.contains(row.number) {
            placed.append((row.stack?.position ?? 0, row, row.number, nil))
        }
        placed.sort { ($0.position, $0.number) > ($1.position, $1.number) }
        let shown = placed.compactMap(\.row)
        let naming = Self.naming(titles: shown.map(\.title), branches: placed.filter { $0.row != nil }.map(\.branch),
                                 authors: shown.compactMap(\.author), number: key.number)
        ruleName = naming.name
        let fingerprints = shown.map { StackName.fingerprint(number: $0.number, title: $0.title) }
        let current = named.flatMap { named in
            !named.isOutdated(by: fingerprints) || canRename(named.id, fingerprints) ? named : nil
        }
        name = switch style {
        case .appleIntelligence: current?.name ?? naming.name
        case .titles: naming.name
        case .number: "Stack #\(key.number)"
        }
        pullRequests = shown
        // A title loses its prefix only under a header that says it.
        let trims = naming.trims && name == naming.name
        entries = placed.map { place in
            guard let row = place.row else { return .missing(number: place.number) }
            return .pullRequest(row, title: trims ? Self.trimmed(row.title, naming: naming.name) : row.title, branch: place.branch)
        }
    }

    /// The group's name, and whether its members' titles lose the prefix that names it. Titles name it when
    /// they all have the same prefix ("Live folders: a", "Live folders: b"), or at least half of them have
    /// the same commit scope and none has another prefix ("feat(ui): a", "fix: b" → "ui"; a colon in a
    /// sentence isn't a scope, so it never names a stack on its own); else branches do when, past the
    /// prefixes that name nothing ("t3/", "feature/", the author's login), they all start with the same
    /// folder ("t3/fdm/a", "fdm/b" → "fdm"); else its number does.
    static func naming(titles: [String], branches: [String?], authors: [String] = [], number: Int) -> (name: String, trims: Bool) {
        let prefixes = titles.map { prefix(of: $0) }
        if let first = prefixes.first, let key = first?.key, prefixes.allSatisfy({ $0?.key == key }) { return (key, true) }
        let named = prefixes.compactMap { $0 }
        if let key = named.first?.key, named.count * 2 >= titles.count,
           named.allSatisfy({ $0.key == key && $0.isScope }) {
            return (key, true)
        }
        let ignored = branchPrefixesNamingNothing.union(authors.map { $0.lowercased() })
        let roots = branches.map { branch -> String? in
            guard let branch else { return nil }
            let folders = branch.split(separator: "/", omittingEmptySubsequences: false).dropLast()
            return folders.first { !ignored.contains($0.lowercased()) }.map(String.init)
        }
        if let first = roots.first, let root = first, !root.isEmpty, roots.allSatisfy({ $0 == root }) { return (root, false) }
        return ("Stack #\(number)", false)
    }

    /// A title less its prefix when that's what names the group ("feat(flight-dynamics-model): aero pipeline"
    /// → "aero pipeline"); a title with another prefix, or none, stays whole.
    static func trimmed(_ title: String, naming name: String) -> String {
        guard let prefix = prefix(of: title), prefix.key == name else { return title }
        return prefix.rest
    }

    /// Branch folders that say who or what made a branch, or what kind it is, not what it's about:
    /// coding agents' and bots' ("t3/", "claude/", "dependabot/") and git-flow's ("feature/", "fix/").
    private static let branchPrefixesNamingNothing: Set<String> = types.union([
        "t3", "claude", "codex", "cursor", "copilot", "devin", "jules", "aider", "agent", "bot",
        "dependabot", "renovate", "feature", "features", "bugfix", "hotfix", "release", "user", "users",
    ])

    /// Commit-message types, which name nothing on their own ("feat:"), only with a scope ("feat(ui):").
    private static let types: Set<String> = ["feat", "fix", "refactor", "chore", "docs", "test", "tests", "perf",
                                             "build", "ci", "style", "revert", "wip"]

    /// What a title's prefix names, and the rest, and whether it's a commit scope: "feat(scope): rest"
    /// names its scope, "Live folders: rest" its prefix; a bare type ("fix: rest") or no prefix names nothing.
    static func prefix(of title: String) -> (key: String, rest: String, isScope: Bool)? {
        guard let colon = title.range(of: ": ") else { return nil }
        let head = title[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
        let rest = title[colon.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, head.count <= 40, !rest.isEmpty else { return nil }
        if let open = head.firstIndex(of: "("), head.hasSuffix(")") || head.hasSuffix(")!") {
            let type = head[..<open].lowercased().trimmingCharacters(in: .whitespaces)
            let close = head.lastIndex(of: ")")!
            let scope = head[head.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            guard types.contains(type), !scope.isEmpty, !scope.contains("(") else { return nil }
            return (scope, rest, true)
        }
        if types.contains(head.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "!"))) { return nil }
        return (head, rest, false)
    }
}

public nonisolated extension LiveFolderWording {
    /// The stack header's second line: "Stack #659 in vialumi/vialumi", or just the repository when
    /// the name already says the number.
    static func stackSubtitle(_ stack: LiveFolderStack) -> String {
        stack.name == "Stack #\(stack.number)" ? stack.repository : "Stack #\(stack.number) in \(stack.repository)"
    }

    /// "4 open", or "1 of 4 merged" once one has.
    static func stackCount(_ stack: LiveFolderStack) -> String {
        stack.mergedCount > 0 ? "\(stack.mergedCount) of \(stack.size) merged" : "\(stack.openCount) open"
    }

    /// A stack member's second line: "#658 fdm/cr-4-oracle".
    static func stackMemberSubtitle(_ pullRequest: GitHubPullRequest, branch: String?) -> String {
        branch.map { "#\(pullRequest.number) \($0)" } ?? "#\(pullRequest.number)"
    }

    /// "#671 not in this folder".
    static func stackMissing(_ number: Int) -> String { "#\(number) not in this folder" }

    /// The header for VoiceOver, after its name: "Stack #659 in vialumi/vialumi, 4 open, Checks passed".
    static func stackAccessibilityValue(_ stack: LiveFolderStack) -> String {
        var parts = ["Stack #\(stack.number) in \(stack.repository)", stackCount(stack)]
        if stack.isWaitingOnMyReview { parts.append(ReviewMark.waitingOnMe.label) }
        if let checks = stack.checks { parts.append(checks.label) }
        return parts.joined(separator: ", ")
    }
}
