import Foundation

// MARK: - What sync shares
//
// The part of the state every device holds the same: Spaces, profiles (their names, not their website
// data), open tabs, their folders, live folders, settings set for everywhere and the tab archive. Which Space and tab are in front stays each device's own, and
// so do Incognito's tabs, blank tabs (a new tab nothing was loaded in yet) and tabs on a file on this device.

extension BrowserState {
    public struct Shared: Equatable, Sendable {
        /// In display order.
        public var spaces: [Space]
        public var profiles: [Profile]
        /// In `BrowserState.tabs` order. No Incognito tab, no blank one and none on a file (`isShared`).
        public var tabs: [Tab]
        /// The folders `tabs` are in, oldest first (`Shared.sorted`): a folder has no place of its own,
        /// so no order to keep. Not one that only blank tabs are in: no other device would have a tab in it.
        public var folders: [Folder]
        /// Oldest first (`Shared.sorted`).
        public var liveFolders: [LiveFolder]
        public var everywhereSettings: SettingValues
        public var archived: [ArchivedTab]

        public init(spaces: [Space] = [], profiles: [Profile] = [], tabs: [Tab] = [], folders: [Folder] = [],
                    liveFolders: [LiveFolder] = [], everywhereSettings: SettingValues = [:], archived: [ArchivedTab] = []) {
            self.spaces = spaces
            self.profiles = profiles
            self.tabs = tabs
            self.folders = Self.sorted(folders)
            self.liveFolders = Self.sorted(liveFolders)
            self.everywhereSettings = everywhereSettings
            self.archived = archived
        }

        /// The one order live folders are compared in, on every device.
        public static func sorted(_ folders: [LiveFolder]) -> [LiveFolder] {
            folders.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        }

        /// The one order folders are compared in, on every device.
        public static func sorted(_ folders: [Folder]) -> [Folder] {
            folders.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        }
    }

    /// Whether sync shares the tab: not Incognito's, not blank, and not on a file on this device (a
    /// web page opened from the Finder), which no other device could open.
    public static func isShared(_ tab: Tab) -> Bool {
        guard !tab.isIncognito, let url = tab.url else { return false }
        return !url.isFileURL
    }

    public var shared: Shared {
        let shared = tabs.filter(Self.isShared)
        let used = Set(shared.compactMap(\.folderID))
        return Shared(spaces: spaces, profiles: profiles, tabs: shared, folders: folders.filter { used.contains($0.id) },
                      liveFolders: liveFolders, everywhereSettings: everywhereSettings, archived: archived)
    }

    /// Replaces the shared part, as merged with another device's. Incognito's tabs and blank tabs stay,
    /// after the shared ones, and so does a folder only they are in. A folder none of the tabs is in
    /// goes, as always (`pruneFolders`). A profile that's gone is erased here as if deleted here
    /// (`profilesToErase`, `forgetClosedTabs(ofProfile:)`). The active Space and tab stay if they still exist; when the active tab is
    /// gone, the one the Space shows (`tabToShow`) takes its place.
    public mutating func setShared(_ shared: Shared) {
        let incoming = shared.tabs.filter(Self.isShared)
        let incomingIDs = Set(incoming.map(\.id))
        let kept = tabs.filter { !Self.isShared($0) && !incomingIDs.contains($0.id) }
        let hadActiveTab = activeTabID != nil
        let remaining = Set(shared.profiles.map(\.id))
        let gone = profiles.map(\.id).filter { !remaining.contains($0) }
        profilesToErase.append(contentsOf: gone)
        // As when deleted here: their tabs closed here go, and their back/forward histories.
        for profileID in gone { forgetClosedTabs(ofProfile: profileID) }
        spaces = shared.spaces
        profiles = shared.profiles
        tabs = incoming + kept
        let stillUsed = Set(kept.compactMap(\.folderID)).subtracting(shared.folders.map(\.id))
        folders = shared.folders + folders.filter { stillUsed.contains($0.id) }
        liveFolders = shared.liveFolders
        everywhereSettings = shared.everywhereSettings
        archived = shared.archived
        normalize()
        // Tabs closed here whose archive entry another device restored or deleted.
        pruneClosedTabs(now: nil)
        if hadActiveTab, activeTabID == nil { activeTabID = tabToShow(inSpace: activeSpaceID) }
    }
}
