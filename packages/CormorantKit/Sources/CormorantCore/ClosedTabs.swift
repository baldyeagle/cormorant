import Foundation

/// A tab closed on this device, as it was, for Reopen Closed Tab (`BrowserState.closedTabs`).
public struct ClosedTab: Codable, Hashable, Sendable {
    /// The tab itself, its ID included: the archive entry closing made has the same one, and so does
    /// the back/forward history the app keeps for it.
    public let tab: Tab
    /// Its place in `BrowserState.tabs` as it closed.
    let index: Int
    /// The folder it was in, to put back if closing it emptied the folder.
    let folder: Folder?
    /// The profile its Space used: its back/forward history was made in that profile's website data.
    public let profileID: UUID
    public let closedAt: Date
}

extension ClosedTab {
    /// The same entry with the tab changed.
    func with(_ tab: Tab) -> ClosedTab {
        ClosedTab(tab: tab, index: index, folder: folder, profileID: profileID, closedAt: closedAt)
    }
}

extension BrowserState {
    /// At most this many closed tabs are kept to reopen.
    static let closedTabLimit = 25
    /// A tab closed longer ago than this isn't reopened: its back/forward history, which can hold what
    /// was typed into its pages, isn't kept on the device for longer.
    public static let closedTabLifetime: TimeInterval = 7 * 24 * 60 * 60

    /// Whether `reopenClosedTab(now:)` has a tab to bring back.
    public func canReopenClosedTab(now: Date = .now) -> Bool {
        closedTabs.reversed().contains { isReopenable($0, now: now) }
    }

    /// Lets go of the closed tabs that can't be reopened any more (closed more than
    /// `closedTabLifetime` before `now`, or out of the archive since), so the app drops their
    /// back/forward histories. Without `now`, only those out of the archive.
    public mutating func pruneClosedTabs(now: Date?) {
        closedTabs = closedTabs.filter { isReopenable($0, now: now) }
    }

    /// Brings back the tab closed last on this device, as it was: the same tab (its ID, so the app
    /// restores its back/forward history), in its place among its Space's tabs and in its folder (the
    /// folder back too, if closing it emptied it) or its live folder's row, in front. Its archive entry
    /// goes. Skips a tab no longer in the archive (restored from it, deleted, or dropped on another
    /// device), one open again, and one closed more than `closedTabLifetime` ago. A Space gone or
    /// archived since, it comes back in the Space outside Incognito. Nil when there's none.
    @discardableResult
    public mutating func reopenClosedTab(now: Date = .now) -> Tab? {
        reopenClosedTabEntry(now: now)?.tab
    }

    /// `reopenClosedTab(now:)`, with the entry it reopened: the tab as it is now, and the profile it
    /// was closed on.
    public mutating func reopenClosedTabEntry(now: Date = .now) -> (tab: Tab, profileID: UUID)? {
        while let entry = closedTabs.popLast() {
            guard isReopenable(entry, now: now) else { continue }
            archived.removeAll { $0.id == entry.tab.id }
            var tab = entry.tab
            if tab.spaceID == Space.incognitoID || space(tab.spaceID)?.isArchived != false {
                tab.spaceID = spaceOutsideIncognito
                tab.folderID = nil
            }
            if let folderID = tab.folderID {
                if folder(folderID) != nil {
                    // Since become a folder of pins: not for this tab.
                    if isPinnedFolder(folderID) { tab.folderID = nil }
                } else if let folder = entry.folder, folder.id == folderID, folder.spaceID == tab.spaceID {
                    folders.append(folder)
                } else {
                    tab.folderID = nil
                }
            }
            // A live folder's row's tab comes back the row's, unless the folder's gone or in another
            // Space, or the row has another tab since: then it's a tab of its own.
            let backInItsRow = if let folderID = tab.liveFolderID, let itemID = tab.liveFolderItemID {
                liveFolder(folderID)?.spaceID == tab.spaceID && tab.folderID == nil
                    && liveFolderTab(folderID, item: itemID) == nil
            } else {
                false
            }
            if !backInItsRow {
                tab.liveFolderID = nil
                tab.liveFolderItemID = nil
            }
            // A pane comes back a tab of its own: its split may be gone, full or moved since.
            tab.splitID = nil
            // In another Space than it was, last: its place was among the other Space's tabs.
            tabs.insert(tab, at: tab.spaceID == entry.tab.spaceID ? min(entry.index, tabs.endIndex) : tabs.endIndex)
            activate(tabID: tab.id, now: now)
            return self.tab(tab.id).map { ($0, entry.profileID) }
        }
        return nil
    }

    /// For `close(tabID:)`: an ordinary tab with a page, about to close, as it is now. Nil for a pin, an
    /// Incognito tab, one with no page or one on a file on this device (none of which go to the archive as themselves).
    func closing(_ tabID: UUID, now: Date) -> ClosedTab? {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
        let tab = tabs[index]
        guard !tab.isPinned, !tab.isIncognito, let url = tab.url, !url.isFileURL else { return nil }
        return ClosedTab(tab: tab, index: index, folder: tab.folderID.flatMap(folder),
                         profileID: profile(forSpace: tab.spaceID).id, closedAt: now)
    }

    /// Keeps `closed` to reopen if closing it archived it, past `closedTabLimit` dropping the oldest.
    mutating func keep(_ closed: ClosedTab, now: Date) {
        guard archived.contains(where: { $0.id == closed.tab.id }) else { return }
        closedTabs.removeAll { $0.tab.id == closed.tab.id || !(0...Self.closedTabLifetime).contains(now.timeIntervalSince($0.closedAt)) }
        closedTabs.append(closed)
        if closedTabs.count > Self.closedTabLimit { closedTabs.removeFirst(closedTabs.count - Self.closedTabLimit) }
    }

    /// Clear History: tabs closed since `date` (every one, when nil) can't be reopened, so their
    /// back/forward histories go too.
    public mutating func forgetClosedTabs(since date: Date?) {
        guard let date else { return closedTabs.removeAll() }
        closedTabs.removeAll { $0.closedAt >= date }
    }

    /// Tabs closed while their Space used this profile can't be reopened: it was deleted.
    mutating func forgetClosedTabs(ofProfile profileID: UUID) {
        closedTabs.removeAll { $0.profileID == profileID }
    }

    private func isReopenable(_ entry: ClosedTab, now: Date?) -> Bool {
        // Closed "in the future" (the clock set back since): too old to tell, so as if too old.
        now.map { (0...Self.closedTabLifetime).contains($0.timeIntervalSince(entry.closedAt)) } != false
            && tab(entry.tab.id) == nil
            && archived.contains { $0.id == entry.tab.id && $0.folder == nil }
    }
}
