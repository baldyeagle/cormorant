import CormorantCore
import Foundation

/// Live folders' definitions (CormorantCore's `LiveFolders.swift`), and settings at levels
/// (`SettingLevels.swift`). What a live folder holds now is `LiveFolders`' (LiveFolderService.swift).
extension BrowserStore {
    // MARK: Live folders

    /// The active Space's live folders: shown at the top of its pinned list.
    public var activeLiveFolders: [LiveFolder] { state.liveFolders(inSpace: state.activeSpaceID) }

    /// Makes the GitHub live folder (only one for now: the existing one if there is one), in the Space.
    @discardableResult
    public func addGitHubLiveFolder(inSpace spaceID: UUID, name: String = LiveFolder.defaultGitHubName) -> LiveFolder? {
        if let existing = state.gitHubLiveFolder { return existing }
        var folder: LiveFolder?
        changeState { folder = $0.addLiveFolder(name: name, source: .gitHub(.default), inSpace: spaceID) }
        return folder
    }

    public func renameLiveFolder(_ id: UUID, to name: String) {
        changeState { $0.updateLiveFolder(id) { $0.name = name } }
    }

    public func moveLiveFolder(_ id: UUID, toSpace spaceID: UUID) {
        changeState { $0.updateLiveFolder(id) { $0.spaceID = spaceID } }
    }

    /// `icon` one of `Folder.icons`, or nil for the source's own mark.
    public func setLiveFolderIcon(_ id: UUID, _ icon: String?) {
        changeState { $0.updateLiveFolder(id) { $0.icon = icon } }
    }

    public func setGitHubFilters(_ id: UUID, _ filters: GitHubPullRequestFilters) {
        changeState { $0.updateLiveFolder(id) { $0.source = .gitHub(filters) } }
    }

    public func deleteLiveFolder(_ id: UUID) {
        changeState { $0.removeLiveFolder(id) }
    }

    func hide(_ hidden: HiddenPullRequest, inLiveFolder id: UUID) {
        changeState { $0.hide(hidden, inLiveFolder: id) }
    }

    func unhide(_ pullRequestID: String, inLiveFolder id: UUID) {
        changeState { $0.unhide(pullRequestID, inLiveFolder: id) }
    }

    /// What becomes of a live folder's gone rows' tabs (`LiveFolders`).
    struct LiveFolderTabChange {
        /// Archived, as an archived tab is, not kept for Reopen Closed Tab.
        var closing: [UUID] = []
        /// In front: kept in the folder until closed (`Tab.keptInLiveFolder`).
        var keeping: [UUID] = []
        /// Their rows listed again: the rows' tabs, kept no more.
        var unkeeping: [UUID] = []
        /// Ordinary tabs again.
        var releasing: [UUID] = []

        var isEmpty: Bool { closing.isEmpty && keeping.isEmpty && unkeeping.isEmpty && releasing.isEmpty }
    }

    func changeLiveFolderTabs(_ change: LiveFolderTabChange) {
        guard !change.isEmpty else { return }
        changeState { state in
            for tabID in change.closing { state.archive(tabID: tabID) }
            for tabID in change.keeping { state.setKeptInLiveFolder(tabID, true) }
            for tabID in change.unkeeping { state.setKeptInLiveFolder(tabID, false) }
            for tabID in change.releasing { state.releaseLiveFolderTab(tabID) }
        }
    }

    func setStackName(_ name: StackName, inLiveFolder id: UUID) {
        changeState { $0.setStackName(name, inLiveFolder: id) }
    }

    func pruneStackNames(inLiveFolder id: UUID, keep: (StackName) -> Bool) {
        guard let folder = state.liveFolder(id), !folder.stackNames.allSatisfy(keep) else { return }
        changeState { $0.pruneStackNames(inLiveFolder: id, keep: keep) }
    }

    func pruneHidden(inLiveFolder id: UUID, stillHidden: (HiddenPullRequest) -> Bool) {
        guard let folder = state.liveFolder(id), !folder.hidden.allSatisfy(stillHidden) else { return }
        changeState { $0.pruneHidden(inLiveFolder: id, stillHidden: stillHidden) }
    }

    // MARK: Settings at levels

    /// Every level's values for a Space (nil: the active one's), its profile, this device and everywhere.
    public func settingLayers(forSpace spaceID: UUID? = nil) -> SettingLayers {
        let space = state.spaces.first { $0.id == (spaceID ?? state.activeSpaceID) }
        let profile = space.flatMap { space in state.profiles.first { $0.id == space.profileID } }
        return SettingLayers(space: space.map { ($0.id, $0.settings) }, profile: profile.map { ($0.id, $0.settings) },
                             device: settings.deviceSettings, everywhere: state.everywhereSettings)
    }

    /// The setting where it's read: in the Space (nil: the active one).
    public func resolved<Value>(_ key: SettingKey<Value>, inSpace spaceID: UUID? = nil) -> ResolvedSetting<Value> {
        settingLayers(forSpace: spaceID).resolve(key)
    }

    /// The values set at one level.
    public func settingValues(at level: SettingLevel) -> SettingValues {
        switch level {
        case .everywhere: state.everywhereSettings
        case .device: settings.deviceSettings
        case .profile(let id): state.profiles.first { $0.id == id }?.settings ?? [:]
        case .space(let id): state.spaces.first { $0.id == id }?.settings ?? [:]
        }
    }

    /// Sets the setting at a level, or (`value` nil) resets it there, back to the level below. A level
    /// the setting can't be set at is left alone.
    public func set<Value>(_ key: SettingKey<Value>, to value: Value?, at level: SettingLevel) {
        guard key.canBeSet(at: level) else { return }
        let stored = value?.setting
        switch level {
        case .device:
            settings.deviceSettings[key.name] = stored
        case .everywhere:
            changeState { $0.everywhereSettings[key.name] = stored }
        case .profile(let id):
            changeState { $0.updateProfile(id) { $0.settings[key.name] = stored } }
        case .space(let id):
            changeState { _ = $0.updateSpace(id) { $0.settings[key.name] = stored } }
        }
    }
}

extension BrowserStore {
    /// Opens a live folder's row in the row's own tab, shown as the row (highlighted) rather than among
    /// the other tabs: the one it opened before if it's still open, else a tab already on that page in
    /// the folder's Space (taken in), else a new one. Only a github.com page. Returns the tab's ID.
    @discardableResult
    public func openLiveFolderItem(_ url: URL, item itemID: String, inLiveFolder folderID: UUID) -> UUID? {
        guard isLoaded, url.scheme?.lowercased() == "https", url.host()?.lowercased() == "github.com",
              let folder = state.liveFolder(folderID) else { return nil }
        let spaceID = folder.spaceID
        if let tab = state.liveFolderTab(folderID, item: itemID) {
            if state.activeSpaceID != spaceID { switchToSpace(spaceID) }
            activate(tab.id)
            return tab.id
        }
        if let tab = state.tabs.first(where: {
            $0.spaceID == spaceID && !$0.isPinned && !$0.isIncognito && $0.folderID == nil && !$0.isInLiveFolder
                && LiveFolderWording.isSamePage($0.url, url)
        }) {
            changeState { $0.adopt(tab.id, intoLiveFolder: folderID, item: itemID) }
            if state.activeSpaceID != spaceID { switchToSpace(spaceID) }
            activate(tab.id)
            return tab.id
        }
        if state.activeSpaceID != spaceID { switchToSpace(spaceID) }
        guard let tabID = openLink(url, inBackground: false, inSpace: spaceID, from: nil, handoff: nil) else { return nil }
        changeState { $0.adopt(tabID, intoLiveFolder: folderID, item: itemID) }
        return tabID
    }

    /// Opens a github.com page (sign-in, the app's installations): the tab in the Space already on that
    /// page if there is one (switched to), else a new tab there. Returns the tab's ID.
    @discardableResult
    public func openLiveFolderRow(_ url: URL, inSpace spaceID: UUID) -> UUID? {
        guard isLoaded, url.scheme?.lowercased() == "https", url.host()?.lowercased() == "github.com" else { return nil }
        // Never Incognito, which has none of the user's GitHub sign-in (and keeps nothing).
        let spaceID = spaceID == Space.incognitoID ? state.spaceOutsideIncognito : spaceID
        if let tab = state.tabs.first(where: { $0.spaceID == spaceID && !$0.isIncognito && LiveFolderWording.isSamePage($0.url, url) }) {
            if state.activeSpaceID != spaceID { switchToSpace(spaceID) }
            activate(tab.id)
            return tab.id
        }
        return openLink(url, inBackground: false, inSpace: spaceID, from: nil, handoff: nil)
    }
}
