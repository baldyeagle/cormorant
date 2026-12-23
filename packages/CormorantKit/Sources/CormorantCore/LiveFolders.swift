import CryptoKit
import Foundation

// MARK: - Live folders
//
// A live folder is a pinned folder whose rows come from elsewhere (GitHub's pull requests) instead of
// from tabs. What syncs is its definition: name, icon, Space, what it shows, and the pull requests
// hidden from it. What it currently holds is fetched by each device on its own and kept in that
// device's cache, never in the state. A live folder shows in its Space's pinned list just after the
// tab or folder it follows (`pinnedAfter`), else at the top.

/// Where a live folder's rows come from.
public enum LiveFolderSource: Hashable, Codable, Sendable {
    case gitHub(GitHubPullRequestFilters)

    public var gitHubFilters: GitHubPullRequestFilters? {
        switch self {
        case .gitHub(let filters): filters
        }
    }
}

/// A live folder's definition (see the top of this file).
public struct LiveFolder: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var spaceID: UUID
    public var name: String
    /// The SF Symbol drawn on the folder, one of `Folder.icons`; nil for the source's own mark.
    public var icon: String?
    public var source: LiveFolderSource
    /// Rows hidden from it, by their source's ID.
    public var hidden: [HiddenPullRequest]
    public let createdAt: Date
    /// The tab or folder of the pinned list it shows just after; nil (or one no longer there): first.
    public var pinnedAfter: UUID?
    /// Names a device made for its stacks (`StackName`), synced so every device shows the same one.
    public var stackNames: [StackName]

    public init(id: UUID = UUID(), spaceID: UUID, name: String, icon: String? = nil, source: LiveFolderSource,
                hidden: [HiddenPullRequest] = [], createdAt: Date = .now, pinnedAfter: UUID? = nil,
                stackNames: [StackName] = []) {
        self.id = id
        self.spaceID = spaceID
        self.name = name
        self.icon = icon
        self.source = source
        self.hidden = hidden
        self.createdAt = createdAt
        self.pinnedAfter = pinnedAfter
        self.stackNames = stackNames
    }

    public static let defaultGitHubName = "Pull Requests"

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            spaceID: try container.decode(UUID.self, forKey: .spaceID),
            name: try container.decodeIfPresent(String.self, forKey: .name) ?? Self.defaultGitHubName,
            icon: try? container.decodeIfPresent(String.self, forKey: .icon),
            source: try container.decode(LiveFolderSource.self, forKey: .source),
            // Hides this build can't read cost the hides, not the folder.
            hidden: (try? container.decodeIfPresent([HiddenPullRequest].self, forKey: .hidden)) ?? [],
            createdAt: try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast,
            pinnedAfter: try? container.decodeIfPresent(UUID.self, forKey: .pinnedAfter),
            // Names this build can't read cost the names (the rules name those stacks), not the folder.
            stackNames: (try? container.decodeIfPresent([StackName].self, forKey: .stackNames)) ?? []
        )
    }
}

/// A pull request hidden from a live folder: for a while, or until it changes. Any new activity ends
/// it early: new commits, a new review, or a new request for the user's review. Not `updatedAt`, which
/// comments and labels move too.
public struct HiddenPullRequest: Hashable, Codable, Sendable {
    /// GitHub's node ID.
    public var id: String
    /// When it comes back on its own; nil to stay hidden until it changes.
    public var until: Date?
    /// What it was when hidden, to see it change.
    public var headCommit: String?
    public var lastReviewAt: Date?
    public var wasWaitingOnMyReview: Bool
    public var hiddenAt: Date

    public init(id: String, until: Date?, headCommit: String?, lastReviewAt: Date?, wasWaitingOnMyReview: Bool,
                hiddenAt: Date) {
        self.id = id
        self.until = until
        self.headCommit = headCommit
        self.lastReviewAt = lastReviewAt
        self.wasWaitingOnMyReview = wasWaitingOnMyReview
        self.hiddenAt = hiddenAt
    }

    /// Whether it's still hidden, given the pull request as it is now.
    public func hides(headCommit: String?, lastReviewAt: Date?, isWaitingOnMyReview: Bool, now: Date) -> Bool {
        if let until, now >= until { return false }
        if headCommit != nil, headCommit != self.headCommit { return false }
        if let lastReviewAt, lastReviewAt > (self.lastReviewAt ?? .distantPast) { return false }
        if isWaitingOnMyReview, !wasWaitingOnMyReview { return false }
        return true
    }
}

/// A stack's name, made by a device's on-device model from the stack's pull requests, and synced with
/// its live folder. It stands until the stack shows a pull request it wasn't made from: one new to the
/// stack, or one whose title has changed. One that leaves (merged, closed, gone from the folder) changes
/// nothing, so the name doesn't move when a stack shrinks.
public struct StackName: Hashable, Codable, Sendable {
    /// The stack's repository and number ("vialumi/vialumi#677").
    public var id: String
    public var name: String
    /// What it was made from: a fingerprint (`fingerprint(number:title:)`) of each pull request it saw.
    public var madeFrom: [String]
    public var namedAt: Date

    public init(id: String, name: String, madeFrom: [String], namedAt: Date) {
        self.id = id
        self.name = name
        self.madeFrom = madeFrom
        self.namedAt = namedAt
    }

    public static func id(repository: String, number: Int) -> String { "\(repository)#\(number)" }

    /// The stack's repository ("vialumi/vialumi"), from `id`.
    public var repository: String { id.lastIndex(of: "#").map { String(id[..<$0]) } ?? id }

    /// A pull request as a name sees it: its number and title, hashed (the name needs only to know
    /// whether it's seen one, and the record stays small).
    public static func fingerprint(number: Int, title: String) -> String {
        let digest = SHA256.hash(data: Data("\(number)\n\(title)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a stack showing these pull requests (`fingerprint(number:title:)`) has one this name
    /// wasn't made from, and so wants a new name.
    public func isOutdated(by fingerprints: some Sequence<String>) -> Bool {
        !Set(fingerprints).isSubset(of: madeFrom)
    }
}

/// How long Hide from Folder hides a pull request (each also ends on new activity).
public enum HideDuration: String, Hashable, Sendable, CaseIterable {
    case untilItChanges, oneHour, untilTomorrow, oneWeek

    public var title: String {
        switch self {
        case .untilItChanges: "Until It Changes"
        case .oneHour: "For 1 Hour"
        case .untilTomorrow: "Until Tomorrow"
        case .oneWeek: "For a Week"
        }
    }

    /// When it ends on its own; nil for `untilItChanges`. Tomorrow is the start of the next day.
    public func until(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .untilItChanges: nil
        case .oneHour: now.addingTimeInterval(60 * 60)
        case .untilTomorrow: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        case .oneWeek: now.addingTimeInterval(7 * 24 * 60 * 60)
        }
    }
}

extension BrowserState {
    /// The Space's live folders, oldest first.
    public func liveFolders(inSpace spaceID: UUID) -> [LiveFolder] {
        liveFolders.filter { $0.spaceID == spaceID }
    }

    public func liveFolder(_ id: UUID) -> LiveFolder? { liveFolders.first { $0.id == id } }

    /// The GitHub live folder, if there is one (only one for now).
    public var gitHubLiveFolder: LiveFolder? { liveFolders.first { $0.source.gitHubFilters != nil } }

    /// Adds a live folder to a Space (an archived or missing one: Home).
    @discardableResult
    public mutating func addLiveFolder(name: String, source: LiveFolderSource, inSpace spaceID: UUID,
                                       now: Date = .now) -> LiveFolder {
        let space = spaces.contains { $0.id == spaceID && !$0.isArchived && $0.id != Space.incognitoID }
            ? spaceID : Space.defaultID
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = LiveFolder(spaceID: space, name: trimmed.isEmpty ? LiveFolder.defaultGitHubName : trimmed,
                                source: source, createdAt: now)
        liveFolders.append(folder)
        return folder
    }

    /// Changes a live folder; it stays in an existing Space, and keeps a name.
    public mutating func updateLiveFolder(_ id: UUID, _ change: (inout LiveFolder) -> Void) {
        guard let index = liveFolders.firstIndex(where: { $0.id == id }) else { return }
        var folder = liveFolders[index]
        change(&folder)
        folder.name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if folder.name.isEmpty { folder.name = liveFolders[index].name }
        if !spaces.contains(where: { $0.id == folder.spaceID }) || folder.spaceID == Space.incognitoID {
            folder.spaceID = liveFolders[index].spaceID
        }
        let movedSpace = folder.spaceID != liveFolders[index].spaceID
        // In another Space it follows nothing of this one's: first there until moved.
        if movedSpace { folder.pinnedAfter = nil }
        liveFolders[index] = folder
        // Its rows' tabs stay where they are, as ordinary tabs: the folder has gone to another Space.
        if movedSpace { releaseLiveFolderTabs(id, keeping: []) }
    }

    /// Removes the live folder; its rows' tabs stay open as ordinary tabs.
    public mutating func removeLiveFolder(_ id: UUID) {
        liveFolders.removeAll { $0.id == id }
        releaseLiveFolderTabs(id, keeping: [])
    }

    /// Hides a pull request from a live folder (again: a new hide replaces an old one).
    public mutating func hide(_ hidden: HiddenPullRequest, inLiveFolder id: UUID) {
        updateLiveFolder(id) { folder in
            folder.hidden.removeAll { $0.id == hidden.id }
            folder.hidden.append(hidden)
        }
    }

    public mutating func unhide(_ pullRequestID: String, inLiveFolder id: UUID) {
        updateLiveFolder(id) { $0.hidden.removeAll { $0.id == pullRequestID } }
    }

    /// Gives a stack of the folder its name (again: it replaces the one it had).
    public mutating func setStackName(_ name: StackName, inLiveFolder id: UUID) {
        updateLiveFolder(id) { folder in
            folder.stackNames.removeAll { $0.id == name.id }
            folder.stackNames.append(name)
        }
    }

    /// Drops the folder's stack names that `keep` says no.
    public mutating func pruneStackNames(inLiveFolder id: UUID, keep: (StackName) -> Bool) {
        guard let folder = liveFolder(id), !folder.stackNames.allSatisfy(keep) else { return }
        updateLiveFolder(id) { $0.stackNames.removeAll { !keep($0) } }
    }

    /// Drops hides that no longer hide anything: those past their time, and those for pull requests a
    /// complete refresh no longer found (merged or closed). `current` are the ones it found, by ID, with
    /// whether each is still hidden. Only after a refresh where every filter answered.
    public mutating func pruneHidden(inLiveFolder id: UUID, stillHidden: (HiddenPullRequest) -> Bool) {
        guard let folder = liveFolder(id) else { return }
        let kept = folder.hidden.filter(stillHidden)
        if kept != folder.hidden { updateLiveFolder(id) { $0.hidden = kept } }
    }

    // MARK: Rows' tabs

    /// The tab a live folder's row opened, if it's still open.
    public func liveFolderTab(_ folderID: UUID, item itemID: String) -> Tab? {
        tabs.first { $0.liveFolderID == folderID && $0.liveFolderItemID == itemID }
    }

    /// Makes the tab the row's: shown as the row from now on, not among the other tabs. A tab another
    /// row had, or one pinned, in a folder or Incognito, is left alone.
    public mutating func adopt(_ tabID: UUID, intoLiveFolder folderID: UUID, item itemID: String) {
        guard let folder = liveFolder(folderID), let index = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[index].isPinned, !tabs[index].isIncognito, tabs[index].folderID == nil,
              tabs[index].splitID == nil, tabs[index].spaceID == folder.spaceID, !tabs[index].isInLiveFolder,
              liveFolderTab(folderID, item: itemID) == nil else { return }
        tabs[index].liveFolderID = folderID
        tabs[index].liveFolderItemID = itemID
        tabs[index].keptInLiveFolder = false
    }

    /// Lets go of the folder's rows' tabs, but for those of `keeping`'s items: each stays open as an
    /// ordinary tab. Only for what holds on every device (the folder deleted or moved): a row that
    /// isn't drawn on one device (signed out there, a refresh that missed it) just lists its tab there.
    public mutating func releaseLiveFolderTabs(_ folderID: UUID, keeping items: Set<String>) {
        for index in tabs.indices where tabs[index].liveFolderID == folderID {
            if let item = tabs[index].liveFolderItemID, items.contains(item) { continue }
            tabs[index].liveFolderID = nil
            tabs[index].liveFolderItemID = nil
            tabs[index].keptInLiveFolder = false
        }
    }

    /// Lets go of one row's tab: it stays open as an ordinary tab.
    public mutating func releaseLiveFolderTab(_ tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[index].liveFolderID = nil
        tabs[index].liveFolderItemID = nil
        tabs[index].keptInLiveFolder = false
    }

    /// Marks a row's tab kept in its folder though its row has gone (`Tab.keptInLiveFolder`), or not.
    public mutating func setKeptInLiveFolder(_ tabID: UUID, _ kept: Bool) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }), tabs[index].isInLiveFolder || !kept else { return }
        tabs[index].keptInLiveFolder = kept
    }

    /// Live folders stay in a Space that exists and isn't Incognito; one whose Space is gone moves to
    /// Home, as tabs do.
    mutating func normalizeLiveFolders() {
        var seen = Set<UUID>()
        liveFolders.removeAll { !seen.insert($0.id).inserted }
        let spaceIDs = Set(spaces.map(\.id)).subtracting([Space.incognitoID])
        for index in liveFolders.indices where !spaceIDs.contains(liveFolders[index].spaceID) {
            liveFolders[index].spaceID = Space.defaultID
        }
        // One GitHub folder (for now): two devices that each made one before hearing of the other's
        // keep the older, with every hide of both.
        let gitHub = liveFolders.filter { $0.source.gitHubFilters != nil }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        if gitHub.count > 1, let keep = liveFolders.firstIndex(where: { $0.id == gitHub[0].id }) {
            let extra = Set(gitHub.dropFirst().map(\.id))
            var hidden = liveFolders[keep].hidden
            for folder in gitHub.dropFirst() {
                for hide in folder.hidden where !hidden.contains(where: { $0.id == hide.id }) { hidden.append(hide) }
            }
            liveFolders[keep].hidden = hidden
            // Its ID, not `keep`: removing the others can move it.
            let keptID = liveFolders[keep].id
            liveFolders.removeAll { extra.contains($0.id) }
            for index in tabs.indices where tabs[index].liveFolderID.map(extra.contains) == true {
                tabs[index].liveFolderID = keptID
            }
            // A row's tab closed here comes back in the folder kept (`reopenClosedTab(now:)`).
            for index in closedTabs.indices where closedTabs[index].tab.liveFolderID.map(extra.contains) == true {
                var tab = closedTabs[index].tab
                tab.liveFolderID = keptID
                closedTabs[index] = closedTabs[index].with(tab)
            }
        }
        // A row's tab stays the row's only while it can be: its folder there and in its Space, the tab
        // neither pinned, in a folder, nor Incognito, and the only one for its row. Otherwise it's an
        // ordinary tab again.
        let folderSpaces = Dictionary(uniqueKeysWithValues: liveFolders.map { ($0.id, $0.spaceID) })
        var rows = Set<String>()
        for index in tabs.indices where tabs[index].liveFolderID != nil || tabs[index].liveFolderItemID != nil {
            let tab = tabs[index]
            let row = "\(tab.liveFolderID?.uuidString ?? "")/\(tab.liveFolderItemID ?? "")"
            if tab.liveFolderID == nil || tab.liveFolderItemID == nil || folderSpaces[tab.liveFolderID!] != tab.spaceID
                || tab.isPinned || tab.isIncognito || tab.folderID != nil || !rows.insert(row).inserted {
                tabs[index].liveFolderID = nil
                tabs[index].liveFolderItemID = nil
            }
        }
        for index in tabs.indices where tabs[index].keptInLiveFolder && !tabs[index].isInLiveFolder {
            tabs[index].keptInLiveFolder = false
        }
    }
}
