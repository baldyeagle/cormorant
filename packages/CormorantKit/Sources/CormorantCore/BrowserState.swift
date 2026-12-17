import Foundation

/// Everything the browser persists about tabs. One value, saved atomically.
public struct BrowserState: Codable, Sendable, Equatable {
    /// Version of the on-disk shape. Bump when an older build saving the file would drop data: the
    /// store keeps a copy of any file newer than this build (see `JSONBrowserStateStore.load()`).
    /// 2: profiles, and Space icon / color / profile / archive policy / archived date.
    /// 3: the archive time a Space gets back when Archive Idle Tabs is turned on (`archivePolicyBeforeOff`).
    /// 4: deleted profiles whose website data is still to be erased (`profilesToErase`).
    /// 5: pinned tabs' page and names (`Tab.pinnedURL`, `pinnedTitle`, `customTitle`).
    /// 6: folders (`folders`, `Tab.folderID`, `ArchivedTab.folder`) and the pinned list (`Tab.pinPlace`).
    /// 7: live folders (`liveFolders`) and settings at levels (`everywhereSettings`, `Space.settings`,
    ///    `Profile.settings`).
    /// 8: splits (`splits`, `Tab.splitID`) and their pane sizes on this device (`paneFractions`).
    public static let currentSchemaVersion = 8

    /// Schema version this value was decoded from (or `currentSchemaVersion` for new values), for
    /// migrations. Encoding always writes `currentSchemaVersion`.
    public var schemaVersion: Int
    /// In display order. Always holds Home (`Space.defaultID`); see `normalize()`.
    /// Change through the Space methods (`addSpace`, `updateSpace`, ...), which keep these consistent.
    public internal(set) var spaces: [Space]
    /// Always holds the default profile (`Profile.defaultID`).
    public internal(set) var profiles: [Profile]
    /// Change through the tab methods (`openTab`, `activate`, `moveTab`, ...), which keep every tab in
    /// an existing Space.
    public internal(set) var tabs: [Tab]
    /// Change through the folder methods (`newFolder`, `addToFolder`, ...); see `Folders.swift`.
    public internal(set) var folders: [Folder]
    /// Change through the live folder methods (`addLiveFolder`, ...); see `LiveFolders.swift`.
    public internal(set) var liveFolders: [LiveFolder]
    /// Change through the split methods (`split(_:with:)`, `separate`, ...); see `Splits.swift`.
    public internal(set) var splits: [Split]
    /// Each split's panes' shares on this device, in pane order (`paneFractions(ofSplit:)`). Saved, not
    /// shared by sync.
    public internal(set) var paneFractions: [UUID: [Double]]
    /// Settings set for everywhere (see `SettingLevels.swift`). Synced.
    public var everywhereSettings: SettingValues
    public internal(set) var archived: [ArchivedTab]
    /// Never an archived Space. Change with `switchToSpace` (or `activate`, `restore`). Incognito
    /// (`Space.incognitoID`) only while it has tabs.
    public internal(set) var activeSpaceID: UUID {
        didSet {
            if activeSpaceID == Space.incognitoID, oldValue != Space.incognitoID { spaceBeforeIncognito = oldValue }
        }
    }
    /// The Space that was active when Incognito became the active one, which closing its last tab
    /// goes back to (`spaceOutsideIncognito`). Never saved.
    public internal(set) var spaceBeforeIncognito: UUID?
    /// A tab in the active Space, or nil. Each tab put in front goes first in `recentTabs`.
    public internal(set) var activeTabID: UUID? {
        didSet {
            guard let activeTabID, activeTabID != oldValue else { return }
            noteShown(activeTabID)
        }
    }
    /// The tabs put in front on this device, the latest first, each with the Space it was in then: what
    /// closing the tab in front goes back through, and what a Space shows when switched to
    /// (`tabToShow(inSpace:excluding:)`). Every Space's together; a Space looks first at tabs shown in
    /// it, so one moved away and back (Move to Space's Undo) doesn't jump ahead of the tab you left
    /// there. Not shared by sync: another device's viewing doesn't change where Close goes here.
    /// Only tabs here are ever put in front on their own: one opened in the background or arriving from
    /// another device waits until you open it, and a pin closed is a new tab (`resetPin`), not here
    /// until it's opened again. Can name tabs that are gone (closed, archived): they're skipped, and one
    /// that comes back with its ID (a folder's Undo) has its place again. Past `recentTabLimit` the
    /// oldest of those go; an open tab's entry never does. Saved, without Incognito's (`persisted`),
    /// which never move in or out; a file without it starts from the tabs it shows were viewed
    /// (`seededRecentTabs`).
    public internal(set) var recentTabs: [ShownTab]
    static let recentTabLimit = 200
    /// Tabs closed on this device that Reopen Closed Tab can bring back, the last closed last
    /// (`reopenClosedTab(now:)`): ordinary tabs only, never a pin or an Incognito tab. Saved, not shared
    /// by sync: a tab closed on another device isn't reopened here. At most `closedTabLimit`, none
    /// older than `closedTabLifetime`.
    public internal(set) var closedTabs: [ClosedTab]
    /// Profiles `deleteProfile` removed whose website data store and history the app hasn't erased yet
    /// (a store can't be removed while a web view still uses it), oldest first. Saved with the state, so
    /// erasing is only ever decided by a state that loaded and shows the profile deleted. Never holds
    /// the default profile or one in `profiles`. See `profileErased(_:)`.
    public internal(set) var profilesToErase: [UUID]

    /// Missing Home or default profile are added (see `normalize()`). `recentTabs` starts from the tabs
    /// given that were viewed (`seededRecentTabs`).
    public init(spaces: [Space] = [.default], profiles: [Profile] = [.default], tabs: [Tab] = [],
                folders: [Folder] = [], liveFolders: [LiveFolder] = [], splits: [Split] = [],
                paneFractions: [UUID: [Double]] = [:], everywhereSettings: SettingValues = [:],
                archived: [ArchivedTab] = [], activeSpaceID: UUID = Space.defaultID,
                activeTabID: UUID? = nil, profilesToErase: [UUID] = []) {
        self.schemaVersion = Self.currentSchemaVersion
        self.spaces = spaces
        self.profiles = profiles
        self.tabs = tabs
        self.folders = folders
        self.liveFolders = liveFolders
        self.splits = splits
        self.paneFractions = paneFractions
        self.everywhereSettings = everywhereSettings
        self.archived = archived
        self.activeSpaceID = activeSpaceID
        self.activeTabID = activeTabID
        self.recentTabs = []
        self.closedTabs = []
        self.profilesToErase = profilesToErase
        recentTabs = seededRecentTabs
        normalize()
        if let activeTabID = self.activeTabID { noteShown(activeTabID) }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, spaces, profiles, tabs, folders, liveFolders, splits, paneFractions, everywhereSettings, archived
        case activeSpaceID
        case activeTabID, recentTabs, closedTabs, profilesToErase
    }

    /// Missing fields take defaults (files from before `schemaVersion` existed are version 1), then
    /// `normalize()` repairs dangling references.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        spaces = try container.decodeIfPresent([Space].self, forKey: .spaces) ?? []
        profiles = try container.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        tabs = try container.decodeIfPresent([Tab].self, forKey: .tabs) ?? []
        // A folder this build can't read costs the folders, not the file: their tabs stay, out of them.
        folders = (try? container.decodeIfPresent([Folder].self, forKey: .folders)) ?? []
        // Each live folder and setting read on its own: one this build can't read costs only itself.
        liveFolders = ((try? container.decodeIfPresent([Lenient<LiveFolder>].self, forKey: .liveFolders)) ?? [])
            .compactMap(\.value)
        // As folders: a split this build can't read costs the splits, not the file.
        splits = (try? container.decodeIfPresent([Split].self, forKey: .splits)) ?? []
        paneFractions = (try? container.decodeIfPresent([UUID: [Double]].self, forKey: .paneFractions)) ?? [:]
        everywhereSettings = ((try? container.decodeIfPresent([String: Lenient<SettingValue>].self,
                                                               forKey: .everywhereSettings)) ?? [:])
            .compactMapValues(\.value)
        archived = try container.decodeIfPresent([ArchivedTab].self, forKey: .archived) ?? []
        activeSpaceID = try container.decodeIfPresent(UUID.self, forKey: .activeSpaceID) ?? Space.defaultID
        activeTabID = try container.decodeIfPresent(UUID.self, forKey: .activeTabID)
        let recent = try? container.decodeIfPresent([ShownTab].self, forKey: .recentTabs)
        recentTabs = recent ?? []
        closedTabs = (try? container.decodeIfPresent([ClosedTab].self, forKey: .closedTabs)) ?? []
        profilesToErase = try container.decodeIfPresent([UUID].self, forKey: .profilesToErase) ?? []
        // Never written (`encode` saves `persisted`), and never read back.
        tabs.removeAll(where: \.isIncognito)
        // A file from before the list, or one it couldn't be read from. Before `normalize()`, whose
        // repairs pick tabs from it.
        if recent == nil { recentTabs = seededRecentTabs }
        normalize()
        if let activeTabID { noteShown(activeTabID) }
    }

    /// Always writes `currentSchemaVersion`: the encoded shape is this build's, whatever was read.
    /// Writes `persisted`: nothing of Incognito.
    public func encode(to encoder: any Encoder) throws {
        let state = persisted
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try container.encode(state.spaces, forKey: .spaces)
        try container.encode(state.profiles, forKey: .profiles)
        try container.encode(state.tabs, forKey: .tabs)
        if !state.folders.isEmpty { try container.encode(state.folders, forKey: .folders) }
        if !state.liveFolders.isEmpty { try container.encode(state.liveFolders, forKey: .liveFolders) }
        if !state.splits.isEmpty { try container.encode(state.splits, forKey: .splits) }
        if !state.paneFractions.isEmpty { try container.encode(state.paneFractions, forKey: .paneFractions) }
        if !state.everywhereSettings.isEmpty { try container.encode(state.everywhereSettings, forKey: .everywhereSettings) }
        try container.encode(state.archived, forKey: .archived)
        try container.encode(state.activeSpaceID, forKey: .activeSpaceID)
        try container.encodeIfPresent(state.activeTabID, forKey: .activeTabID)
        // Even empty: a file without it is seeded (`seededRecentTabs`).
        try container.encode(state.recentTabs, forKey: .recentTabs)
        if !state.closedTabs.isEmpty { try container.encode(state.closedTabs, forKey: .closedTabs) }
        if !state.profilesToErase.isEmpty { try container.encode(state.profilesToErase, forKey: .profilesToErase) }
    }

    public static let empty = BrowserState()

    /// Tabs in the active Space, pinned ones too, most recently viewed first.
    public var activeSpaceTabs: [Tab] { tabs(inSpace: activeSpaceID) }

    /// Archived tabs grouped by calendar day of archiving, newest day first.
    public func archivedByDay(calendar: Calendar = .current) -> [(day: Date, tabs: [ArchivedTab])] {
        let groups = Dictionary(grouping: archived) { calendar.startOfDay(for: $0.archivedAt) }
        return groups.keys.sorted(by: >).map { day in
            (day, groups[day]!.sorted { $0.archivedAt > $1.archivedAt })
        }
    }
}

/// Decodes a value, or nil when it can't be read, so one element of a list costs only itself.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// A tab put in front, and the Space it was in then (`BrowserState.recentTabs`).
public struct ShownTab: Codable, Hashable, Sendable {
    public let tabID: UUID
    public let spaceID: UUID

    public init(tabID: UUID, spaceID: UUID) {
        self.tabID = tabID
        self.spaceID = spaceID
    }
}

/// Thrown by `BrowserStateStore.load()` when a file exists but cannot be decoded. The store moves
/// the unreadable file aside first so a later save cannot overwrite it; `quarantinedTo` is where it went.
public enum BrowserStateStoreError: Error, Sendable {
    case unreadable(quarantinedTo: URL?, underlying: String)
}

/// Persists `BrowserState`. Implementations must be safe to call from any task.
/// `load()` throws `BrowserStateStoreError.unreadable` for a corrupt or incompatible file; callers must
/// NOT fall back to `.empty` and then save, since that destroys the user's data.
public protocol BrowserStateStore: Sendable {
    func load() async throws -> BrowserState
    func save(_ state: BrowserState) async throws
}

/// JSON file store. Writes atomically; a missing file loads as `.empty`; an undecodable file is
/// quarantined (see `load()`).
public actor JSONBrowserStateStore: BrowserStateStore {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Store inside the app-group container so a share extension can read the same state later.
    /// Returns nil when the app group is unavailable (misconfigured entitlement) rather than silently
    /// using a different directory.
    public init?(appGroup: String = AppGroup.identifier, fileManager: FileManager = .default) {
        guard let base = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        self.fileURL = base.appending(path: "browser-state.json")
    }

    /// Loads the saved state. A missing file is `.empty`. Read errors other than "no such file" (for
    /// example data protection before first unlock) propagate unchanged and leave the file alone.
    /// A file that exists but does not decode is moved aside to
    /// `<name>.corrupt-<ISO 8601 timestamp>.json` and `BrowserStateStoreError.unreadable` is thrown,
    /// so the next `save` starts a fresh file without destroying the old one. A file from a newer
    /// build (higher `schemaVersion`) loads, but is first copied to `<name>.v<version>-<timestamp>.json`,
    /// since saving it in this build's shape drops what this build doesn't know.
    public func load() async throws -> BrowserState {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .empty
        }
        let state: BrowserState
        do {
            state = try CoreJSON.decoder().decode(BrowserState.self, from: data)
        } catch {
            throw BrowserStateStoreError.unreadable(quarantinedTo: quarantine(), underlying: "\(error)")
        }
        if state.schemaVersion > BrowserState.currentSchemaVersion {
            try keepNewerCopy(version: state.schemaVersion)
        }
        return state
    }

    /// Copies a newer build's file aside, once per version. If that fails, the file is quarantined
    /// instead (`unreadable`), so nothing saves over the only copy.
    private func keepNewerCopy(version: Int) throws {
        let prefix = "\(fileURL.deletingPathExtension().lastPathComponent).v\(version)-"
        let directory = fileURL.deletingLastPathComponent()
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        guard !existing.contains(where: { $0.hasPrefix(prefix) }) else { return }
        do {
            try FileManager.default.copyItem(at: fileURL, to: sideFile(tag: "v\(version)"))
        } catch {
            throw BrowserStateStoreError.unreadable(quarantinedTo: quarantine(),
                                                    underlying: "couldn't keep a copy of a v\(version) file: \(error)")
        }
    }

    /// Moves the unreadable file next to itself under a timestamped name. Best effort: nil on failure.
    private func quarantine() -> URL? {
        let destination = sideFile(tag: "corrupt")
        do {
            try FileManager.default.moveItem(at: fileURL, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    /// An unused path next to the file: `<name>.<tag>-<timestamp>.json`.
    private func sideFile(tag: String, now: Date = .now) -> URL {
        let directory = fileURL.deletingLastPathComponent()
        let base = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "json" : fileURL.pathExtension
        // Basic ISO 8601 (no `:`), e.g. 20261022T070701.123Z, so the name is safe everywhere.
        let stamp = now.formatted(.iso8601
            .year().month().day().dateSeparator(.omitted)
            .time(includingFractionalSeconds: true).timeSeparator(.omitted))
        let destination = directory.appending(path: "\(base).\(tag)-\(stamp).\(ext)")
        guard FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else { return destination }
        return directory.appending(path: "\(base).\(tag)-\(stamp)-\(UUID().uuidString.prefix(8)).\(ext)")
    }

    public func save(_ state: BrowserState) async throws {
        let data = try CoreJSON.encoder().encode(state)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}

/// Decides which tabs are due for archiving.
public struct ArchivePolicy: Sendable, Hashable, Codable {
    /// Idle time before a tab is archived. `nil` disables auto-archive.
    public var interval: TimeInterval?

    public init(interval: TimeInterval? = 24 * 60 * 60) {
        self.interval = interval
    }

    public static let twelveHours = ArchivePolicy(interval: 12 * 60 * 60)
    public static let oneDay = ArchivePolicy(interval: 24 * 60 * 60)
    public static let off = ArchivePolicy(interval: nil)

    private enum CodingKeys: String, CodingKey { case interval }

    /// Off is written as `"interval": null`, so a shape this build doesn't know (no `interval` key)
    /// reads as 24 hours rather than off. A time that isn't positive, or is longer than a century, is
    /// unreadable (the archiver would take every tab at once, or the label couldn't show it): the Space
    /// decoder then falls back to 24 hours.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.interval) else { self = .oneDay; return }
        interval = try container.decodeNil(forKey: .interval) ? nil : container.decode(TimeInterval.self, forKey: .interval)
        if let interval, !(interval > 0 && interval <= Self.longest) {
            throw DecodingError.dataCorruptedError(forKey: .interval, in: container,
                                                   debugDescription: "archive interval \(interval) out of range")
        }
    }

    /// The longest time a file may hold: a century.
    static let longest: TimeInterval = 100 * 365 * 24 * 60 * 60

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(interval, forKey: .interval)
    }

    /// Tabs idle at least `interval`, excluding `activeTabID`, any tab whose `kind` keeps it open and
    /// any in a folder or split (each archives whole: `BrowserState.tabsDue(inSpace:policy:now:)`).
    ///
    /// Blank (URL-less) tabs are returned too, so the archiver drops them.
    public func tabsDue(in tabs: [Tab], activeTabID: UUID?, now: Date = .now) -> [Tab] {
        guard let interval else { return [] }
        return tabs.filter { tab in
            tab.kind == .today
                && tab.folderID == nil
                && tab.splitID == nil
                && tab.id != activeTabID
                && now.timeIntervalSince(tab.lastViewedAt) >= interval
        }
    }
}

/// Mutations on `BrowserState` that the UI and the archiver both use.
extension BrowserState {
    /// Maximum number of archived entries kept; the oldest are dropped beyond this.
    public static let archiveCapacity = 2_000

    /// Adds a Today tab and makes it active, or leaves the active tab alone when `activate` is false
    /// (a background tab).
    ///
    /// The tab goes in `spaceID` (a tab opened by another tab's page belongs with its opener, whatever
    /// Space is showing), or the active Space when that's nil, unknown or archived. A tab opened outside
    /// the active Space never becomes active. Incognito, named or active, opens it there
    /// (`openIncognitoTab`), active only if Incognito is the active Space.
    /// - Parameter openerID: a listed tab of the same Space to list the new one under (`listedTabs`);
    ///   otherwise (none, a pin) it's listed first.
    public mutating func openTab(url: URL?, title: String = "", inSpace spaceID: UUID? = nil, under openerID: UUID? = nil,
                                 activate: Bool = true, now: Date = .now) -> Tab {
        if (spaceID ?? activeSpaceID) == Space.incognitoID {
            return openIncognitoTab(url: url, title: title, under: openerID,
                                    activate: activate && activeSpaceID == Space.incognitoID, now: now)
        }
        var target = activeSpaceID
        if let spaceID, space(spaceID)?.isArchived == false { target = spaceID }
        let tab = Tab(spaceID: target, url: url, title: title, kind: .today, createdAt: now)
        insert(tab, under: openerID)
        if activate, target == activeSpaceID { activeTabID = tab.id }
        return tab
    }

    /// A new tab on the tab's page, in its Space, listed right under it and in its folder; a pin's copy
    /// is an ordinary tab, listed first. Never a pane of a split or a live folder's row. Active if the
    /// tab's Space is. Nil for an unknown tab, one with no page, or one in an archived Space.
    @discardableResult
    public mutating func duplicateTab(_ tabID: UUID, now: Date = .now) -> Tab? {
        guard let source = tab(tabID), let url = source.url,
              source.isIncognito || space(source.spaceID)?.isArchived == false else { return nil }
        var copy = openTab(url: url, title: source.title, inSpace: source.spaceID,
                           under: source.isPinned ? nil : tabID, now: now)
        // A pinned folder holds pins only, so only an unpinned tab's folder takes the copy.
        if !source.isPinned, let folderID = source.folderID, folder(folderID) != nil,
           let index = tabs.firstIndex(where: { $0.id == copy.id }) {
            tabs[index].folderID = folderID
            copy = tabs[index]
        }
        return copy
    }

    /// Just before `openerID` in `tabs`, so it's listed right under it, if that's a listed tab of its
    /// Space; otherwise last, listed first. Under a split's tab it goes under the whole split, which
    /// keeps the split's tabs together.
    mutating func insert(_ tab: Tab, under openerID: UUID?) {
        if let openerID, var index = tabs.firstIndex(where: { $0.id == openerID && $0.spaceID == tab.spaceID && !$0.isPinned }) {
            if let splitID = tabs[index].splitID, let first = tabs.firstIndex(where: { $0.splitID == splitID }) {
                index = first
            }
            tabs.insert(tab, at: index)
        } else {
            tabs.append(tab)
        }
    }

    /// The tab closing (or archiving, or moving away) this one makes active if it's active:
    /// `tabToShow(inSpace:excluding:)` in its Space. Nil for an unknown tab or when there's none.
    /// A pane of a split that shows hands focus to its neighbour (`neighbouringPane`).
    public func tabAfterArchiving(_ tabID: UUID) -> UUID? {
        guard let tab = tab(tabID) else { return nil }
        if let neighbour = neighbouringPane(of: tabID) { return neighbour }
        return tabToShow(inSpace: tab.spaceID, excluding: tabID)
    }

    /// The tab `spaceID` shows when the one in front there goes: the open one put in front last on this
    /// device (`recentTabs`), so closing tab after tab goes back the way you came. Never one not put in
    /// front here (opened in the background, from another device, a pin closed and not opened since):
    /// nil when there's none, and the Space shows its empty tab. Switching to a Space is
    /// `tabToShow(onSwitchingTo:)`.
    public func tabToShow(inSpace spaceID: UUID, excluding excluded: UUID? = nil) -> UUID? {
        tabToShow(inSpace: spaceID, excludingAll: excluded.map { [$0] } ?? [])
    }

    func tabToShow(inSpace spaceID: UUID, excludingAll excluded: Set<UUID>) -> UUID? {
        let open = Set(tabs.lazy.filter { $0.spaceID == spaceID && !excluded.contains($0.id) }.map(\.id))
        // One put in front here first, so a tab moved away and back doesn't jump ahead of the one you
        // left here; then one put in front in another Space and moved here since.
        return (recentTabs.first { $0.spaceID == spaceID && open.contains($0.tabID) }
            ?? recentTabs.first { open.contains($0.tabID) })?.tabID
    }

    /// The tab `spaceID` shows when it's switched to: the one you left there (`tabToShow(inSpace:)`). In
    /// a Space nothing was put in front in on this device (its tabs opened there in the background, or
    /// the Space made on another device), its most recently viewed tab that isn't a pin, so it doesn't
    /// open on the empty tab with its tabs sitting there. A Space left on its empty tab stays on it, and
    /// a pin closed stays closed.
    public func tabToShow(onSwitchingTo spaceID: UUID) -> UUID? {
        if let shown = tabToShow(inSpace: spaceID) { return shown }
        guard !recentTabs.contains(where: { $0.spaceID == spaceID }) else { return nil }
        return tabs(inSpace: spaceID).first { !$0.isPinned }?.id
    }

    /// `recentTabs` for a state made without it (a file saved before it): every tab viewed since it
    /// opened (`lastViewedAt` after `createdAt`; a tab opened in the background and never looked at
    /// isn't), most recent first. A pin closed in such a file can't be told from an open one, and kept
    /// its last view, so a pin is only listed where it's in front: the active tab, or the tab another
    /// Space was left on. Elsewhere it waits until it's opened, as a closed pin does.
    var seededRecentTabs: [ShownTab] {
        var spacesSeen = Set<UUID>()
        return tabs.filter { $0.lastViewedAt > $0.createdAt }
            .sorted { $0.lastViewedAt > $1.lastViewedAt }
            .filter { tab in
                let leftThere = spacesSeen.insert(tab.spaceID).inserted && tab.spaceID != activeSpaceID
                return !tab.isPinned || tab.id == activeTabID || leftThere
            }
            .prefix(Self.recentTabLimit)
            .map { ShownTab(tabID: $0.id, spaceID: $0.spaceID) }
    }

    /// Puts the tab first in `recentTabs`, in the Space it's in now (the active one when it isn't
    /// listed yet). Past `recentTabLimit`, the oldest entries for tabs that are gone go; open tabs' stay,
    /// and so does each Space's latest (which marks a Space left on its empty tab as shown here).
    mutating func noteShown(_ tabID: UUID) {
        let shown = ShownTab(tabID: tabID, spaceID: tab(tabID)?.spaceID ?? activeSpaceID)
        if recentTabs.first == shown { return }
        recentTabs.removeAll { $0 == shown }
        recentTabs.insert(shown, at: 0)
        guard recentTabs.count > Self.recentTabLimit else { return }
        // Only entries for tabs that are gone, oldest first: an open tab's never goes, so a quiet Space
        // keeps the tab you left there, nor a Space's latest, so `tabToShow(onSwitchingTo:)` still
        // knows a Space left on its empty tab was shown here.
        let open = Set(tabs.map(\.id))
        var latestOfSpace = Set<Int>(), spacesSeen = Set<UUID>()
        for (index, entry) in recentTabs.enumerated() where spacesSeen.insert(entry.spaceID).inserted {
            latestOfSpace.insert(index)
        }
        var excess = recentTabs.count - Self.recentTabLimit
        for index in recentTabs.indices.reversed()
        where excess > 0 && !open.contains(recentTabs[index].tabID) && !latestOfSpace.contains(index) {
            recentTabs.remove(at: index)
            excess -= 1
        }
    }

    /// Moves the tab to the archive (or drops it if it has no URL) and picks a new active tab.
    ///
    /// If the archived tab was active, `tabAfterArchiving(_:)` becomes active (or nil if there is
    /// none). Archiving a background tab leaves the active tab alone.
    ///
    /// An Incognito tab is deleted, not archived. Its last one going ends Incognito: when it was the
    /// active Space, the one before it is active again (`spaceOutsideIncognito`).
    public mutating func archive(tabID: UUID, now: Date = .now) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if activeTabID == tabID { activeTabID = tabAfterArchiving(tabID) }
        let tab = tabs.remove(at: index)
        if tab.folderID != nil { pruneFolders() }
        if let splitID = tab.splitID {
            paneFractions[splitID] = nil
            dissolveIfLone(splitID)
        }
        if tab.isIncognito {
            leaveIncognitoIfEmpty()
        } else if let entry = ArchivedTab(archiving: tab, at: now) {
            archived.append(entry)
            trimArchive()
        }
    }

    /// Removes the tab without archiving it (one that only ever downloaded a file: there's nothing to
    /// come back to), picking a new active tab as `archive(tabID:)` does.
    public mutating func drop(tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if activeTabID == tabID { activeTabID = tabAfterArchiving(tabID) }
        let tab = tabs.remove(at: index)
        pruneFolders()
        if let splitID = tab.splitID {
            paneFractions[splitID] = nil
            dissolveIfLone(splitID)
        }
    }

    /// Archives every tab its Space's `archivePolicy` says is due, and every folder whose tabs all are
    /// (whole, so it comes back whole), and every split whose tabs all are (each as a tab of its own).
    /// Archived Spaces keep their tabs.
    @discardableResult
    public mutating func runArchive(now: Date = .now) -> [ArchivedTab] {
        let spaces = switchableSpaces
        let due = spaces.flatMap { space in
            space.archivePolicy.tabsDue(in: tabs.filter { $0.spaceID == space.id }, activeTabID: activeTabID, now: now)
        }
        let dueFolders = spaces.flatMap { foldersDue(inSpace: $0.id, policy: $0.archivePolicy, now: now) }
        let dueSplits = spaces.flatMap { splitsDue(inSpace: $0.id, policy: $0.archivePolicy, now: now) }
        guard !due.isEmpty || !dueFolders.isEmpty || !dueSplits.isEmpty else { return [] }
        var ids = Set(due.map(\.id))
        for tab in due { archive(tabID: tab.id, now: now) }
        for folder in dueFolders {
            let members = tabs(inFolder: folder.id).map(\.id)
            ids.formUnion(members)
            archiveTogether(members, folder: folder, now: now)
        }
        for split in dueSplits {
            let members = tabs(inSplit: split.id).map(\.id)
            ids.formUnion(members)
            for tabID in members { archive(tabID: tabID, now: now) }
        }
        return archived.filter { ids.contains($0.id) }
    }

    /// Reopens an archived tab as a Today tab and makes it active.
    ///
    /// The tab returns to its original Space if that Space still exists and isn't archived (switching
    /// to it), otherwise it opens in the active Space (in Incognito, the Space Incognito goes back to:
    /// an archived tab is never restored into it).
    /// A tab archived with its folder brings the folder back with all its tabs (`restoreFolder`).
    @discardableResult
    public mutating func restore(archivedID: UUID, now: Date = .now) -> Tab? {
        guard let index = archived.firstIndex(where: { $0.id == archivedID }) else { return nil }
        if archived[index].folder != nil { return restoreFolder(of: archived[index], now: now) }
        let entry = archived.remove(at: index)
        // Back as a new tab: Reopen Closed Tab has nothing left to bring back.
        closedTabs.removeAll { $0.tab.id == archivedID }
        let spaceID = entry.spaceID != Space.incognitoID && space(entry.spaceID)?.isArchived == false
            ? entry.spaceID : spaceOutsideIncognito
        let tab = Tab(spaceID: spaceID, url: entry.url, title: entry.title, kind: .today, createdAt: now)
        tabs.append(tab)
        if spaceID != activeSpaceID, let activeTabID { markViewed(tabID: activeTabID, now: now) }
        activeSpaceID = spaceID
        activeTabID = tab.id
        return tab
    }

    /// Marks a tab as viewed now and active. Switches to the tab's Space, restoring it first if it was
    /// archived (the user chose one of its tabs). No-op for unknown IDs.
    public mutating func activate(tabID: UUID, now: Date = .now) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        restoreSpace(tabs[index].spaceID, now: now)
        if tabs[index].spaceID != activeSpaceID, let activeTabID { markViewed(tabID: activeTabID, now: now) }
        tabs[index].lastViewedAt = now
        activeSpaceID = tabs[index].spaceID
        activeTabID = tabID
    }

    /// Counts the tab as viewed at `now` without changing which tab is active (so it doesn't auto-archive
    /// as if idle since it was last activated). No-op for unknown IDs.
    public mutating func markViewed(tabID: UUID, now: Date = .now) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[index].lastViewedAt = now
    }

    /// Drops every URL-less tab, clearing the active tab if it was one.
    public mutating func removeBlankTabs() {
        let splitsLeft = Set(tabs.filter { $0.url == nil }.compactMap(\.splitID))
        tabs.removeAll { $0.url == nil }
        pruneFolders()
        for splitID in splitsLeft { dissolveIfLone(splitID) }
        if let activeTabID, !tabs.contains(where: { $0.id == activeTabID }) { self.activeTabID = nil }
    }

    /// Sets whichever of `url` and `title` is non-nil. No-op for unknown IDs.
    /// A pinned tab on its pinned page takes the page's title as its pin's (see `Tab.pinnedTitle`), but
    /// not in a call that also moves it there: as a navigation starts, the web view has the new address
    /// and still the old page's title.
    public mutating func update(tabID: UUID, url: URL?, title: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let moved = url != nil && url != tabs[index].url
        if let url { tabs[index].url = url }
        if let title { tabs[index].title = title }
        if !moved, let title, !title.isEmpty, tabs[index].isPinned, !tabs[index].isAwayFromPin {
            tabs[index].pinnedTitle = title
        }
    }

    /// Drops the oldest archived entries beyond `archiveCapacity`, preserving the order of the rest.
    mutating func trimArchive() {
        let overflow = archived.count - Self.archiveCapacity
        guard overflow > 0 else { return }
        let dropped = Set(
            archived.indices
                .sorted { archived[$0].archivedAt < archived[$1].archivedAt }
                .prefix(overflow)
        )
        archived = archived.indices.filter { !dropped.contains($0) }.map { archived[$0] }
        pruneClosedTabs(now: nil)
    }

    public mutating func deleteArchived(_ archivedID: UUID) {
        archived.removeAll { $0.id == archivedID }
        closedTabs.removeAll { $0.tab.id == archivedID }
    }

    public mutating func clearArchive() {
        archived.removeAll()
        closedTabs.removeAll()
    }
}

public enum AppGroup {
    public static let identifier = "group.dev.baldyeagle.cormorant"
}
