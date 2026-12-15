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
    /// them is one group, in the place of its most recently updated one.
    public static func items(_ rows: [GitHubPullRequest]) -> [LiveFolderItem] {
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
            if placed.insert(key).inserted { items.append(.stack(LiveFolderStack(key: key, rows: members))) }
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
    /// The scope its titles share ("flight-dynamics-model"), else its branches' ("fdm"), else "Stack #659".
    public let name: String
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

    init(key: Key, rows: [GitHubPullRequest]) {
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
        let naming = Self.naming(titles: shown.map(\.title), branches: placed.filter { $0.row != nil }.map(\.branch), number: key.number)
        name = naming.name
        pullRequests = shown
        entries = placed.map { place in
            guard let row = place.row else { return .missing(number: place.number) }
            return .pullRequest(row, title: naming.trims ? Self.trimmed(row.title) : row.title, branch: place.branch)
        }
    }

    /// The group's name, and whether its members' titles lose their shared prefix.
    static func naming(titles: [String], branches: [String?], number: Int) -> (name: String, trims: Bool) {
        let keys = titles.map { prefix(of: $0)?.key }
        if let first = keys.first, let key = first, keys.allSatisfy({ $0 == key }) { return (key, true) }
        let roots = branches.map { $0?.split(separator: "/", maxSplits: 1).first.map(String.init) }
        if branches.allSatisfy({ $0?.contains("/") == true }), let first = roots.first, let root = first,
           roots.allSatisfy({ $0 == root }) {
            return (root, false)
        }
        return ("Stack #\(number)", false)
    }

    /// A title less its prefix ("feat(flight-dynamics-model): aero pipeline" → "aero pipeline").
    static func trimmed(_ title: String) -> String { prefix(of: title)?.rest ?? title }

    /// Commit-message types, which name nothing on their own ("feat:"), only with a scope ("feat(ui):").
    private static let types: Set<String> = ["feat", "fix", "refactor", "chore", "docs", "test", "tests", "perf",
                                             "build", "ci", "style", "revert", "wip"]

    /// What a title's prefix names, and the rest: "feat(scope): rest" names its scope, "Live folders: rest"
    /// its prefix; a bare type ("fix: rest") or no prefix names nothing.
    static func prefix(of title: String) -> (key: String, rest: String)? {
        guard let colon = title.range(of: ": ") else { return nil }
        let head = title[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
        let rest = title[colon.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, head.count <= 40, !rest.isEmpty else { return nil }
        if let open = head.firstIndex(of: "("), head.hasSuffix(")") || head.hasSuffix(")!") {
            let type = head[..<open].lowercased().trimmingCharacters(in: .whitespaces)
            let close = head.lastIndex(of: ")")!
            let scope = head[head.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            guard types.contains(type), !scope.isEmpty, !scope.contains("(") else { return nil }
            return (scope, rest)
        }
        if types.contains(head.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "!"))) { return nil }
        return (head, rest)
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
