import Foundation

// MARK: - Split View
//
// A split shows two to four of a Space's other tabs at once, side by side or stacked (`SplitAxis`). Like
// a folder it's derived from its tabs (`Tab.splitID`): its panes are its tabs in `tabs` order, kept
// together there, so the split lists where they are, as one entry (`SidebarItem.split`). Only tabs that
// are neither pinned, in a folder, Incognito nor a live folder's row's are in one.
//
// The tab in front (`activeTabID`) is the focused pane: showing a split is having one of its tabs in
// front, and focusing another pane is activating it. Its tabs archive together, once all are idle.
//
// A split shows only while two or more of its tabs are open here. One whose other tabs haven't arrived
// from another device yet shows as its tab alone and keeps its split, so the repair isn't sent back as a
// change. Taking a tab out here (closing, separating, pinning, moving it) ends a split it leaves alone.

/// How a split lays out its panes.
public enum SplitAxis: String, Hashable, Codable, Sendable {
    /// Left to right.
    case sideBySide
    /// Top to bottom.
    case stacked

    /// Unknown raw values (a newer build's) decode as `.sideBySide`.
    public init(from decoder: any Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(SplitAxis.init(rawValue:)) ?? .sideBySide
    }
}

/// Which side of a pane another goes on: left or above it (`.before`), right or below (`.after`).
public enum SplitSide: Hashable, Sendable {
    case before, after
}

/// Tabs shown together (see the top of this file).
public struct Split: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var spaceID: UUID
    /// Kept as the Mac sets it. The iPhone lays a split out by how it's held, and never changes it.
    public var axis: SplitAxis
    public let createdAt: Date

    public init(id: UUID = UUID(), spaceID: UUID, axis: SplitAxis = .sideBySide, createdAt: Date = .now) {
        self.id = id
        self.spaceID = spaceID
        self.axis = axis
        self.createdAt = createdAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            spaceID: try container.decodeIfPresent(UUID.self, forKey: .spaceID) ?? Space.defaultID,
            axis: (try? container.decodeIfPresent(SplitAxis.self, forKey: .axis)) ?? .sideBySide,
            createdAt: try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        )
    }

    /// The most panes a split has.
    public static let maxPanes = 4
}

/// What `closeSplit` closed, for its Undo (`undoCloseSplit`).
public struct ClosedSplit: Sendable {
    let split: Split
    /// Each with its index in `tabs` as it closed, in that order.
    let tabs: [(index: Int, tab: Tab)]
    let activeTabID: UUID?
    let fractions: [Double]?
}

extension BrowserState {
    public func split(_ splitID: UUID) -> Split? { splits.first { $0.id == splitID } }

    /// The split's tabs, its panes in order (`tabs` order).
    public func tabs(inSplit splitID: UUID) -> [Tab] {
        tabs.filter { $0.splitID == splitID }
    }

    /// The split the tab shows in: its own, while two or more of its tabs are open.
    public func shownSplit(of tabID: UUID?) -> Split? {
        guard let tabID, let splitID = tab(tabID)?.splitID, let split = split(splitID),
              tabs.count(where: { $0.splitID == splitID }) > 1 else { return nil }
        return split
    }

    /// The split on screen: the tab in front's (`shownSplit(of:)`).
    public var activeSplit: Split? { shownSplit(of: activeTabID) }

    /// Whether the tab could be a pane: one of its Space's other tabs, not in a folder, not Incognito.
    /// A live folder's row's tab can: it stops being the row's.
    public func canBeInSplit(_ tabID: UUID) -> Bool {
        guard let tab = tab(tabID) else { return false }
        return !tab.isPinned && !tab.isIncognito && tab.folderID == nil
    }

    /// Whether `split(_:with:)` would put `otherID` beside `tabID`: both could be panes, of one Space,
    /// and `tabID`'s split has room.
    public func canSplit(_ tabID: UUID, with otherID: UUID) -> Bool {
        guard tabID != otherID, canBeInSplit(tabID), canBeInSplit(otherID),
              let first = tab(tabID), let other = tab(otherID), first.spaceID == other.spaceID else { return false }
        guard let split = shownSplit(of: tabID) else { return true }
        if other.splitID == split.id { return false }
        return tabs(inSplit: split.id).count < Split.maxPanes
    }

    /// Whether a new pane could go beside the tab (`openTabInSplit`).
    public func canAddPane(beside tabID: UUID) -> Bool {
        guard canBeInSplit(tabID) else { return false }
        guard let split = shownSplit(of: tabID) else { return true }
        return tabs(inSplit: split.id).count < Split.maxPanes
    }

    // MARK: Making and changing splits

    /// Puts `otherID` beside `tabID` on `side`: in `tabID`'s split if it's in one, else in a new one laid
    /// out `axis`. `otherID` leaves any split it was in. Returns the split, or nil when `canSplit` says no.
    @discardableResult
    public mutating func split(_ tabID: UUID, with otherID: UUID, side: SplitSide = .after,
                               axis: SplitAxis = .sideBySide, now: Date = .now) -> Split? {
        guard canSplit(tabID, with: otherID) else { return nil }
        takeOutOfSplit(otherID)
        let split: Split
        if let existing = shownSplit(of: tabID) {
            split = existing
        } else {
            let fresh = Split(spaceID: tab(tabID)!.spaceID, axis: axis, createdAt: now)
            // A split this tab was left alone in (its others not here yet) isn't this one.
            if let index = tabs.firstIndex(where: { $0.id == tabID }) {
                tabs[index].splitID = fresh.id
                // As below: a live folder's row's tab, made a pane, stops being the row's.
                tabs[index].liveFolderID = nil
                tabs[index].liveFolderItemID = nil
            }
            splits.append(fresh)
            split = fresh
        }
        guard let from = tabs.firstIndex(where: { $0.id == otherID }) else { return nil }
        var moving = tabs.remove(at: from)
        moving.splitID = split.id
        // As `pin`: a live folder's row's tab, put in a split, is a pane of its own.
        moving.liveFolderID = nil
        moving.liveFolderItemID = nil
        let at = tabs.firstIndex { $0.id == tabID }!
        tabs.insert(moving, at: side == .after ? at + 1 : at)
        paneFractions[split.id] = nil
        pruneSplits()
        return split
    }

    /// Opens a new tab as a pane beside `tabID` on `side` (a split made if there's none), on `url` (nil:
    /// blank, for the address field), the focused pane when `activate`. Nil when `canAddPane` says no.
    @discardableResult
    public mutating func openTabInSplit(url: URL?, title: String = "", beside tabID: UUID, side: SplitSide = .after,
                                        axis: SplitAxis = .sideBySide, activate: Bool = true, now: Date = .now) -> Tab? {
        guard canAddPane(beside: tabID), let beside = tab(tabID) else { return nil }
        let tab = Tab(spaceID: beside.spaceID, url: url, title: title, kind: .today, createdAt: now)
        tabs.append(tab)
        guard split(tabID, with: tab.id, side: side, axis: axis, now: now) != nil else {
            tabs.removeAll { $0.id == tab.id }
            return nil
        }
        if activate, beside.spaceID == activeSpaceID { self.activate(tabID: tab.id, now: now) }
        return self.tab(tab.id)
    }

    /// Puts `tabID` in the place of the blank pane `paneID` (one opened for the address field, which chose
    /// an open tab for it), focused; the blank tab goes. False when `paneID` isn't a blank pane or the tab
    /// couldn't join its split (`canBeInSplit`, of another Space, already in it).
    @discardableResult
    public mutating func fillBlankPane(_ paneID: UUID, with tabID: UUID, now: Date = .now) -> Bool {
        guard let pane = tab(paneID), pane.url == nil, let split = shownSplit(of: paneID), tabID != paneID,
              canBeInSplit(tabID), let other = tab(tabID), other.spaceID == split.spaceID, other.splitID != split.id
        else { return false }
        takeOutOfSplit(tabID)
        guard let from = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        var moving = tabs.remove(at: from)
        moving.splitID = split.id
        moving.liveFolderID = nil
        moving.liveFolderItemID = nil
        tabs.insert(moving, at: tabs.firstIndex { $0.id == paneID }!)
        let fractions = paneFractions[split.id]
        drop(tabID: paneID)
        paneFractions[split.id] = fractions
        if split.spaceID == activeSpaceID { activate(tabID: tabID, now: now) }
        return true
    }

    /// Takes the tab out of its split, listed just under it (`listedTabs`); the split ends if that leaves
    /// one tab in it. It stays in front if it was.
    public mutating func separate(_ tabID: UUID) {
        guard let from = tabs.firstIndex(where: { $0.id == tabID }), let splitID = tabs[from].splitID else { return }
        var moving = tabs.remove(at: from)
        moving.splitID = nil
        // Listed under the split is before its tabs in `tabs`.
        let at = tabs.firstIndex { $0.splitID == splitID } ?? from
        tabs.insert(moving, at: at)
        paneFractions[splitID] = nil
        dissolveIfLone(splitID)
    }

    /// Ends the split, its tabs staying where they are as tabs of their own.
    public mutating func unsplit(_ splitID: UUID) {
        for index in tabs.indices where tabs[index].splitID == splitID { tabs[index].splitID = nil }
        splits.removeAll { $0.id == splitID }
        paneFractions[splitID] = nil
    }

    /// Moves the pane `by` places along its split (negative: left or up), as far as it goes.
    public mutating func movePane(_ tabID: UUID, by offset: Int) {
        guard let splitID = tab(tabID)?.splitID else { return }
        var panes = tabs(inSplit: splitID).map(\.id)
        guard let from = panes.firstIndex(of: tabID) else { return }
        let to = min(max(from + offset, 0), panes.count - 1)
        guard to != from else { return }
        panes.insert(panes.remove(at: from), at: to)
        let slots = tabs.indices.filter { tabs[$0].splitID == splitID }
        let byID = Dictionary(uniqueKeysWithValues: tabs.filter { $0.splitID == splitID }.map { ($0.id, $0) })
        for (slot, id) in zip(slots, panes) { tabs[slot] = byID[id]! }
        if var fractions = paneFractions[splitID], fractions.count == panes.count {
            fractions.insert(fractions.remove(at: from), at: to)
            paneFractions[splitID] = fractions
        }
    }

    public mutating func setSplitAxis(_ splitID: UUID, _ axis: SplitAxis) {
        guard let index = splits.firstIndex(where: { $0.id == splitID }) else { return }
        splits[index].axis = axis
    }

    /// Each pane's share of the split, in pane order, summing to 1; nil (or a list that doesn't fit its
    /// panes) for even. This device's own: not shared by sync.
    public func paneFractions(ofSplit splitID: UUID) -> [Double]? {
        guard let fractions = paneFractions[splitID], fractions.count == tabs(inSplit: splitID).count else { return nil }
        return fractions
    }

    /// Sets each pane's share (`paneFractions(ofSplit:)`): scaled to sum to 1, nil for even. A list that
    /// doesn't fit the split's panes, or holds a share that isn't positive, is ignored.
    public mutating func setPaneFractions(_ splitID: UUID, _ fractions: [Double]?) {
        guard split(splitID) != nil else { return }
        guard let fractions else { paneFractions[splitID] = nil; return }
        let total = fractions.reduce(0, +)
        guard fractions.count == tabs(inSplit: splitID).count, fractions.allSatisfy({ $0 > 0 && $0.isFinite }),
              total > 0 else { return }
        paneFractions[splitID] = fractions.map { $0 / total }
    }

    /// Closes the split and its tabs, each archived as a tab of its own. Returns what `undoCloseSplit`
    /// needs to put it back as it was, or nil for an unknown split.
    @discardableResult
    public mutating func closeSplit(_ splitID: UUID, now: Date = .now) -> ClosedSplit? {
        guard let split = split(splitID) else { return nil }
        let closed = ClosedSplit(split: split,
                                 tabs: tabs.indices.filter { tabs[$0].splitID == splitID }.map { ($0, tabs[$0]) },
                                 activeTabID: activeTabID, fractions: paneFractions[splitID])
        let members = Set(closed.tabs.map(\.tab.id))
        if let activeTabID, members.contains(activeTabID) {
            self.activeTabID = tabToShow(inSpace: split.spaceID, excludingAll: members)
        }
        for tabID in closed.tabs.map(\.tab.id) { archive(tabID: tabID, now: now) }
        splits.removeAll { $0.id == splitID }
        paneFractions[splitID] = nil
        return closed
    }

    /// Puts back what `closeSplit` closed, as it was. Their archive entries go. No-op if any of its tabs
    /// is open again, or its Space is gone.
    public mutating func undoCloseSplit(_ closed: ClosedSplit) {
        let ids = Set(closed.tabs.map(\.tab.id))
        guard split(closed.split.id) == nil, !tabs.contains(where: { ids.contains($0.id) }),
              space(closed.split.spaceID) != nil else { return }
        archived.removeAll { ids.contains($0.id) }
        splits.append(closed.split)
        for (index, tab) in closed.tabs { tabs.insert(tab, at: min(index, tabs.endIndex)) }
        paneFractions[closed.split.id] = closed.fractions
        if let active = closed.activeTabID, ids.contains(active), activeSpaceID == closed.split.spaceID {
            activeTabID = active
            let members = recentTabs.filter { ids.contains($0.tabID) }
            recentTabs.removeAll { ids.contains($0.tabID) }
            recentTabs.insert(contentsOf: members, at: 0)
        }
    }

    // MARK: Archiving

    /// The Space's splits whose tabs are all idle for `policy` and none of them the active tab:
    /// `runArchive` archives each whole.
    func splitsDue(inSpace spaceID: UUID, policy: ArchivePolicy, now: Date) -> [Split] {
        guard let interval = policy.interval else { return [] }
        return splits.filter { split in
            guard split.spaceID == spaceID else { return false }
            let members = tabs.filter { $0.splitID == split.id }
            return !members.isEmpty && members.allSatisfy { tab in
                !tab.isPinned && tab.id != activeTabID && now.timeIntervalSince(tab.lastViewedAt) >= interval
            }
        }
    }

    // MARK: Keeping splits whole

    /// The neighbouring pane that takes focus when the tab leaves its split: the next one, else the one
    /// before. Nil when it isn't in a split that shows.
    func neighbouringPane(of tabID: UUID) -> UUID? {
        guard let split = shownSplit(of: tabID) else { return nil }
        let panes = tabs(inSplit: split.id).map(\.id)
        guard let index = panes.firstIndex(of: tabID) else { return nil }
        return index + 1 < panes.count ? panes[index + 1] : panes[index - 1]
    }

    /// Takes the tab out of any split, where it is in `tabs`, ending a split that leaves alone.
    mutating func takeOutOfSplit(_ tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }), let splitID = tabs[index].splitID else { return }
        tabs[index].splitID = nil
        paneFractions[splitID] = nil
        dissolveIfLone(splitID)
    }

    /// Ends the split if one tab or none is left in it. Only for a change made here: one that arrives
    /// with the split's others still on their way waits for them (see the top of this file).
    mutating func dissolveIfLone(_ splitID: UUID) {
        guard tabs.count(where: { $0.splitID == splitID }) < 2 else { return }
        unsplit(splitID)
    }

    /// Drops splits that hold no tab, and pane sizes of splits that are gone.
    mutating func pruneSplits() {
        let used = Set(tabs.compactMap(\.splitID))
        splits.removeAll { !used.contains($0.id) }
        let kept = Set(splits.map(\.id))
        paneFractions = paneFractions.filter { kept.contains($0.key) }
    }

    /// For `normalize()`: split IDs are unique and each split is of an existing Space (not Incognito); a
    /// tab's split exists and is of its Space; pinned, Incognito and folders' tabs are in none; a split's
    /// tabs are together in `tabs` (gathered where its first one is), and past `Split.maxPanes` the rest
    /// leave it; a split with no tab goes. One left with a single tab stays (see the top of this file).
    mutating func normalizeSplits() {
        var seen = Set<UUID>()
        let spaceIDs = Set(spaces.map(\.id))
        splits.removeAll { !seen.insert($0.id).inserted || !spaceIDs.contains($0.spaceID) }
        let splitSpaces = Dictionary(uniqueKeysWithValues: splits.map { ($0.id, $0.spaceID) })
        var counts: [UUID: Int] = [:]
        for index in tabs.indices {
            guard let splitID = tabs[index].splitID else { continue }
            let tab = tabs[index]
            if splitSpaces[splitID] != tab.spaceID || tab.isPinned || tab.isIncognito || tab.folderID != nil
                || counts[splitID, default: 0] >= Split.maxPanes {
                tabs[index].splitID = nil
                continue
            }
            counts[splitID, default: 0] += 1
        }
        gatherSplits()
        pruneSplits()
    }

    /// Each split's tabs together in `tabs`, where its first one is, in their order.
    private mutating func gatherSplits() {
        var gathered: [Tab] = [], placed = Set<UUID>()
        for tab in tabs {
            guard let splitID = tab.splitID else { gathered.append(tab); continue }
            guard placed.insert(splitID).inserted else { continue }
            gathered.append(contentsOf: tabs.filter { $0.splitID == splitID })
        }
        if gathered != tabs { tabs = gathered }
    }
}
