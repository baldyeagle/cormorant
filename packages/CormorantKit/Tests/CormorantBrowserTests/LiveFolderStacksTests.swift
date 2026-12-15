import CormorantLiveFolders
import Foundation
import Testing
@testable import CormorantBrowser

/// A live folder's stacks drawn as groups (`LiveFolderItem.items`, `LiveFolderStack`).
struct LiveFolderStacksTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Stack #659 in vialumi/vialumi, bottom first, as GitHub's list gives it.
    private static let fdm = [
        GitHubStackMember(number: 654, branch: "fdm/cr-1-score"), GitHubStackMember(number: 656, branch: "fdm/cr-2-aero"),
        GitHubStackMember(number: 657, branch: "fdm/cr-3-data"), GitHubStackMember(number: 658, branch: "fdm/cr-4-oracle"),
    ]

    private static func row(_ number: Int, _ title: String, repository: String = "vialumi/vialumi", minutesAgo: Double,
                            stack: Int? = 659, members: [GitHubStackMember] = fdm, checks: GitHubPullRequest.Checks? = .success,
                            merged: Bool = false, waitingOnMe: Bool = false) -> GitHubPullRequest {
        let position = (members.firstIndex { $0.number == number } ?? 0) + 1
        return GitHubPullRequest(
            id: "PR_\(number)", number: number, title: title, url: URL(string: "https://github.com/\(repository)/pull/\(number)")!,
            repository: repository, author: "octocat", updatedAt: now.addingTimeInterval(-60 * minutesAgo), checks: checks,
            stack: stack.map { GitHubStack(position: position, size: members.count, number: $0, base: "main", members: members) },
            isWaitingOnMyReview: waitingOnMe, mergedAt: merged ? now : nil)
    }

    /// As the folder had it: most recently updated first.
    private static let rows = [
        row(656, "feat(flight-dynamics-model): aero pipeline, geometry in, tables out", minutesAgo: 1),
        row(80, "Reopen Closed Tab puts a live folder's tab back in its row", repository: "baldyeagle/cormorant",
            minutesAgo: 2, stack: nil, checks: .pending),
        row(654, "feat(flight-dynamics-model): handbook score, one command over every POH case", minutesAgo: 3),
        row(657, "feat(flight-dynamics-model): C172 data from public sources, fitted to the handbook", minutesAgo: 4),
        row(658, "refactor(flight-dynamics-model): JSBSim-derived files quarantined as a test-only oracle", minutesAgo: 5),
    ]

    private static func stack(_ items: [LiveFolderItem]) throws -> LiveFolderStack {
        let stacks = items.compactMap { if case .stack(let stack) = $0 { stack } else { nil } }
        return try #require(stacks.first)
    }

    private static func titles(_ stack: LiveFolderStack) -> [String] {
        stack.entries.map {
            switch $0 {
            case .pullRequest(let pullRequest, let title, _): "#\(pullRequest.number) \(title)"
            case .missing(let number): "#\(number) missing"
            }
        }
    }

    @Test func aStackIsOneGroupInItsNewestMembersPlaceTopFirst() throws {
        let items = LiveFolderItem.items(Self.rows)
        #expect(items.map(\.id) == ["stack:vialumi/vialumi#659", "PR_80"])
        let stack = try Self.stack(items)
        #expect(Self.titles(stack) == [
            "#658 JSBSim-derived files quarantined as a test-only oracle",
            "#657 C172 data from public sources, fitted to the handbook",
            "#656 aero pipeline, geometry in, tables out",
            "#654 handbook score, one command over every POH case",
        ])
        #expect(stack.name == "flight-dynamics-model")
        #expect(stack.base == "main")
        #expect(stack.url?.absoluteString == "https://github.com/vialumi/vialumi/stack/659")
        #expect(stack.checks == .passed)
        #expect(LiveFolderWording.stackSubtitle(stack) == "Stack #659 in vialumi/vialumi")
        #expect(LiveFolderWording.stackCount(stack) == "4 open")
        guard case .pullRequest(let top, _, let branch) = stack.entries[0] else { Issue.record("no top row"); return }
        #expect(LiveFolderWording.stackMemberSubtitle(top, branch: branch) == "#658 fdm/cr-4-oracle")
    }

    @Test func aStackWithOneRowInTheFolderIsAnOrdinaryRow() {
        let rows = [Self.rows[0], Self.rows[1]]
        #expect(LiveFolderItem.items(rows).map(\.id) == ["PR_656", "PR_80"])
        // And a stack the list kept before stacks had numbers can't be grouped.
        let unnumbered = Self.rows.map { row in
            var row = row
            row.stack?.number = nil
            return row
        }
        #expect(LiveFolderItem.items(unnumbered).count == 5)
    }

    @Test func anOpenMemberTheFolderDoesntShowIsMissingAndAMergedOneLeftIsnt() throws {
        var members = Self.fdm
        members[0].isOpen = false
        members[0].isMerged = true
        let rows = [Self.row(658, "refactor(flight-dynamics-model): oracle", minutesAgo: 1, members: members),
                    Self.row(656, "feat(flight-dynamics-model): aero", minutesAgo: 2, members: members, checks: .failure)]
        let stack = try Self.stack(LiveFolderItem.items(rows))
        #expect(Self.titles(stack) == ["#658 oracle", "#657 missing", "#656 aero"])
        #expect(stack.checks == .failed, "the worst check wins")
        #expect(LiveFolderWording.stackCount(stack) == "1 of 4 merged")
    }

    @Test func aMergedRowStaysInItsPlaceAndItsChecksDontCount() throws {
        let rows = [Self.row(656, "feat(flight-dynamics-model): aero", minutesAgo: 1, checks: .pending),
                    Self.row(654, "feat(flight-dynamics-model): score", minutesAgo: 2, checks: .failure, merged: true)]
        let stack = try Self.stack(LiveFolderItem.items(rows))
        #expect(Self.titles(stack) == ["#658 missing", "#657 missing", "#656 aero", "#654 score"])
        #expect(stack.checks == .running)
        #expect(stack.openCount == 3, "#656 and the two the folder doesn't show")
        #expect(LiveFolderWording.stackCount(stack) == "1 of 4 merged")
    }

    @Test func waitingOnMyReviewShowsOnTheHeader() throws {
        let rows = [Self.row(656, "feat(fdm): a", minutesAgo: 1), Self.row(654, "feat(fdm): b", minutesAgo: 2, waitingOnMe: true)]
        #expect(try Self.stack(LiveFolderItem.items(rows)).isWaitingOnMyReview)
    }

    @Test func aStackIsNamedByItsTitlesThenItsBranchesThenItsNumber() {
        let name = { (titles: [String], branches: [String?]) in
            LiveFolderStack.naming(titles: titles, branches: branches, number: 83)
        }
        #expect(name(["feat(ui): a", "fix(ui)!: b"], ["x", "y"]) == ("ui", true))
        #expect(name(["Fix (iOS): a", "feat(iOS): b"], ["x", "y"]) == ("iOS", true))
        #expect(name(["Live folders: a", "Live folders: b"], [nil, nil]) == ("Live folders", true))
        // Different scopes, or a bare type, name nothing: the branches do, untrimmed.
        #expect(name(["feat(ui): a", "feat(api): b"], ["fdm/1", "fdm/2"]) == ("fdm", false))
        #expect(name(["fix: a", "fix: b"], ["fdm/1", "fdm/2"]) == ("fdm", false))
        #expect(name(["a", "b"], ["fdm/1", "main-2"]) == ("Stack #83", false))
        #expect(name(["a", "b"], ["fdm/1", nil]) == ("Stack #83", false))
        #expect(LiveFolderStack.trimmed("refactor(flight-dynamics-model): JSBSim") == "JSBSim")
        #expect(LiveFolderStack.trimmed("Bump astro: 7.0.3") == "7.0.3")
        #expect(LiveFolderStack.trimmed("no prefix") == "no prefix")
    }

    @Test func aStackNamedByItsNumberSaysOnlyItsRepositoryUnderneath() throws {
        let rows = [Self.row(656, "one", minutesAgo: 1, members: Self.fdm.map { GitHubStackMember(number: $0.number) }),
                    Self.row(654, "two", minutesAgo: 2, members: Self.fdm.map { GitHubStackMember(number: $0.number) })]
        let stack = try Self.stack(LiveFolderItem.items(rows))
        #expect(stack.name == "Stack #659")
        #expect(LiveFolderWording.stackSubtitle(stack) == "vialumi/vialumi")
    }

    @Test func oneClosedWithoutMergingIsntCounted() throws {
        var members = Self.fdm
        members[2].isOpen = false
        let rows = [Self.row(658, "feat(fdm): d", minutesAgo: 1, members: members),
                    Self.row(656, "feat(fdm): b", minutesAgo: 2, members: members)]
        let stack = try Self.stack(LiveFolderItem.items(rows))
        #expect(Self.titles(stack) == ["#658 d", "#656 b", "#654 missing"])
        #expect(stack.size == 3)
        #expect(LiveFolderWording.stackCount(stack) == "3 open")
    }

    @Test func theClosedKeyIsOneKeyValueObservingCanWatch() throws {
        let rows = [Self.row(656, "a", repository: "o.rg/re-po_1", minutesAgo: 1), Self.row(654, "b", repository: "o.rg/re-po_1", minutesAgo: 2)]
        let stack = try Self.stack(LiveFolderItem.items(rows))
        let folderID = UUID(uuidString: "6F0C6D52-0D1B-4E8F-9A35-0E3C4B4C3A11")!
        let key = stack.closedKey(folderID: folderID)
        #expect(key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
        #expect(key.hasPrefix("liveFolderStackClosed_6F0C6D520D1B4E8F9A350E3C4B4C3A11_"))
        let other = try Self.stack(LiveFolderItem.items([Self.row(656, "a", repository: "o_rg/re-po_1", minutesAgo: 1),
                                                         Self.row(654, "b", repository: "o_rg/re-po_1", minutesAgo: 2)]))
        #expect(other.closedKey(folderID: folderID) != key, "no two stacks share a key")
    }

    @Test func aRepositoryNameThatIsntOneHasNoStackPage() throws {
        let rows = [Self.row(656, "a", repository: "../evil", minutesAgo: 1), Self.row(654, "b", repository: "../evil", minutesAgo: 2)]
        #expect(try Self.stack(LiveFolderItem.items(rows)).url == nil)
    }
}
