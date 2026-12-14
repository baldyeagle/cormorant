import Foundation

// MARK: - Dragging tabs and folders in a list of a Space's tabs
//
// The Mac's sidebar shows a Space's tiles, its pinned list and its other tabs, folders among them.
// A drag lands before something as the list shows it (nil: last): reordering where it is, or moving
// across, which pins (into the tiles or the pinned list, or a pinned folder) or unpins (down among
// the other tabs, or into one of their folders). It never leaves its Space.
//
// Pins show in `tabs` order and the other tabs the other way (`listedTabs`), so "before" an
// unpinned tab is after it in `tabs`.

/// What's dragged: a tab (a tile, a row, a row in a folder), a folder with its tabs, a split with its
/// tabs, or a live folder.
public enum SidebarDrag: Hashable, Sendable {
    case tab(UUID)
    case folder(UUID)
    case split(UUID)
    case liveFolder(UUID)

    public var id: UUID {
        switch self {
        case .tab(let id), .folder(let id), .split(let id), .liveFolder(let id): id
        }
    }
}

/// One entry of a Space's pinned list as it shows: a tab or folder, or a live folder.
public enum PinnedEntry: Identifiable, Hashable, Sendable {
    case item(SidebarItem)
    case liveFolder(LiveFolder)

    public var id: UUID {
        switch self {
        case .item(let item): item.id
        case .liveFolder(let folder): folder.id
        }
    }

    var isLive: Bool { if case .liveFolder = self { true } else { false } }
}

/// A Space's pinned list's tabs and folders in order, and each folder's tabs, as they were before a
/// change (`BrowserState.livePinnedOrders`).
public struct PinnedOrder: Equatable, Sendable {
    public var items: [UUID]
    public var members: [UUID: [UUID]]
    /// Each pin's page and age, which a pin closed keeps (`resetPin`, a new ID).
    var pins: [UUID: Pin]

    struct Pin: Hashable, Sendable {
        let createdAt: Date
        let url: URL?
    }
}

/// A live folder moved off the tab or folder it followed (`from`), which went, onto another (`to`).
public struct LiveFolderDisplacement: Equatable, Sendable {
    let from: UUID
    let to: UUID?
}

/// Where a drag lands, named by what it goes before as the list shows it; nil for last.
public enum SidebarDrop: Hashable, Sendable {
    /// Among the tiles, before a tile.
    case tiles(before: UUID?)
    /// In the pinned list, before one of its tabs (not one in a folder), folders or live folders.
    case pinnedList(before: UUID?)
    /// Among the other tabs, before one of them (not one in a folder) or their folders.
    case tabs(before: UUID?)
    /// In the folder, before one of its tabs.
    case folder(UUID, before: UUID?)
    /// Onto one of the other tabs, or a split, to show beside it on `side`: a split with it, or in its
    /// split before its first pane or after its last.
    case split(with: UUID, side: SplitSide = .after)

    /// What it lands before, if anything; for `split(with:)`, what it lands on.
    var anchor: UUID? {
        switch self {
        case .tiles(let before), .pinnedList(let before), .tabs(let before), .folder(_, let before): before
        case .split(let target, _): target
        }
    }
}

extension BrowserState {
    /// The Space's pinned list with its live folders, each live folder just after the tab or folder it
    /// follows (`pinnedAfter`), else first; live folders after the same one in `liveFolders` order.
    public func pinnedEntries(inSpace spaceID: UUID) -> [PinnedEntry] {
        let items = pinnedList(inSpace: spaceID)
        let live = liveFolders(inSpace: spaceID)
        let ids = Set(items.map(\.id))
        var entries = live.filter { $0.pinnedAfter.map { !ids.contains($0) } ?? true }.map(PinnedEntry.liveFolder)
        for item in items {
            entries.append(.item(item))
            entries += live.filter { $0.pinnedAfter == item.id }.map(PinnedEntry.liveFolder)
        }
        return entries
    }

    /// Each Space's pinned list (its tabs and folders, and each folder's tabs) where a live folder
    /// follows one of them: what `liveFolderPlaces(before:displaced:)` needs from before a change.
    public var livePinnedOrders: [UUID: PinnedOrder] {
        var orders: [UUID: PinnedOrder] = [:]
        for folder in liveFolders where folder.pinnedAfter != nil && orders[folder.spaceID] == nil {
            let items = pinnedList(inSpace: folder.spaceID)
            var members: [UUID: [UUID]] = [:]
            var pins: [UUID: PinnedOrder.Pin] = [:]
            for item in items {
                switch item {
                case .folder(let pinnedFolder, let tabs): members[pinnedFolder.id] = tabs.map(\.id)
                // (As `resetPin` keeps it.)
                case .tab(let tab): pins[tab.id] = PinnedOrder.Pin(createdAt: tab.createdAt, url: tab.pinnedURL ?? tab.url)
                // Pins are in no split.
                case .split: break
                }
            }
            orders[folder.spaceID] = PinnedOrder(items: items.map(\.id), members: members, pins: pins)
        }
        return orders
    }

    /// Where each live folder goes after a change, to stay where it was in its Space's pinned list
    /// when the tab or folder it followed has gone from it, as `orders` (`livePinnedOrders` before
    /// the change) had them:
    /// - a pin closed (back on its page as a new tab, `resetPin`; on another device too, coming in by
    ///   sync): that tab, the one with the pin's page and age;
    /// - a tab put in a new folder in its place (New Folder): that folder;
    /// - a folder ungrouped: the last of its tabs;
    /// - else (unpinned, put in another folder, closed): the nearest one before it that's still
    ///   there, else first; and `displaced` remembers it, last on top, so an undo (`undoing`) that
    ///   brings it back just after the one the live folder follows now puts the live folder back
    ///   after it. Back any other way, or anywhere else, it's forgotten.
    /// One whose tab or folder `orders` didn't have (not synced here yet) is left as it is. Returns
    /// the live folders that move, with what each now follows, and what's still `displaced`.
    public func liveFolderPlaces(before orders: [UUID: PinnedOrder], displaced: [UUID: [LiveFolderDisplacement]],
                                 undoing: Bool = false)
        -> (moves: [UUID: UUID?], displaced: [UUID: [LiveFolderDisplacement]]) {
        var moves: [UUID: UUID?] = [:], stillDisplaced: [UUID: [LiveFolderDisplacement]] = [:]
        var lists: [UUID: [UUID]] = [:]
        func list(_ spaceID: UUID) -> [UUID] {
            if let ids = lists[spaceID] { return ids }
            let ids = pinnedList(inSpace: spaceID).map(\.id)
            lists[spaceID] = ids
            return ids
        }
        for folder in liveFolders {
            // What it remembers, only while it still follows what it was last moved onto.
            var away = displaced[folder.id].flatMap { $0.last?.to == folder.pinnedAfter ? $0 : nil } ?? []
            var after = folder.pinnedAfter
            if !away.isEmpty {
                let ids = list(folder.spaceID)
                if undoing {
                    while let last = away.last, let at = ids.firstIndex(of: last.from) {
                        away.removeLast()
                        let place = after.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                        guard at == place else { away = []; break }
                        after = last.from
                    }
                } else {
                    away.removeAll { ids.contains($0.from) }
                    if away.last?.to != after { away = [] }
                }
            }
            defer { if !away.isEmpty { stillDisplaced[folder.id] = away } }
            // (Not `moves[id] = after`: a nil there would take the move out, not move it first.)
            if after != folder.pinnedAfter { moves.updateValue(after, forKey: folder.id) }
            guard let anchor = after, let order = orders[folder.spaceID] else { continue }
            let ids = list(folder.spaceID)
            guard !ids.contains(anchor), let at = order.items.firstIndex(of: anchor) else { continue }
            let pin = order.pins[anchor]
            let now: UUID?
            if let pin, let reset = pinnedList(inSpace: folder.spaceID).lazy.compactMap({ item -> UUID? in
                guard case .tab(let tab) = item, !order.items.contains(tab.id), tab.createdAt == pin.createdAt,
                      tab.pinnedURL == pin.url else { return nil }
                return tab.id
            }).first {
                now = reset
            } else if let folderID = tab(anchor)?.folderID, ids.contains(folderID), !order.items.contains(folderID) {
                now = folderID
            } else if let last = order.members[anchor]?.last(where: { ids.contains($0) }) {
                now = last
            } else {
                now = order.items[..<at].last { ids.contains($0) }
                away.append(LiveFolderDisplacement(from: anchor, to: now))
            }
            moves.updateValue(now, forKey: folder.id)
            // Still in its place, under another name: what it remembers follows that.
            if let last = away.last, last.to == anchor { away[away.count - 1] = LiveFolderDisplacement(from: last.from, to: now) }
        }
        return (moves, stillDisplaced)
    }

    /// Moves live folders to follow what `liveFolderPlaces(before:displaced:)` says.
    public mutating func placeLiveFolders(_ moves: [UUID: UUID?]) {
        for index in liveFolders.indices {
            if let after = moves[liveFolders[index].id] { liveFolders[index].pinnedAfter = after }
        }
    }

    /// Whether `drop(_:at:)` would move it there: both of one Space; the place one that's there
    /// (`anchor` a tab or folder of that place); a tab going among the pins that's pinned or can be
    /// (`canPin`), an Incognito tab only among the other tabs; a folder only in the pinned list or
    /// among the other tabs, into the pinned list only if a tab of it can be pinned; a live folder only
    /// in the pinned list. Before itself is where it is: it can go there, and `drop` leaves it.
    public func canDrop(_ drag: SidebarDrag, at drop: SidebarDrop) -> Bool {
        if case .split(let target, let side) = drop {
            guard case .tab(let tabID) = drag else { return false }
            return canSplitByDrop(tabID, onto: target, side: side)
        }
        guard let spaceID = spaceID(of: drag), isPlace(drop, inSpace: spaceID) else { return false }
        switch drag {
        case .tab(let tabID):
            let tab = tab(tabID)!
            guard !tab.isIncognito else {
                if case .tabs = drop { return true }
                return false
            }
            return !landsPinned(drop) || tab.isPinned || canPin(tabID)
        case .folder(let folderID):
            switch drop {
            case .tiles, .folder, .split: return false
            case .tabs: return true
            case .pinnedList:
                return tabs.contains { $0.folderID == folderID && ($0.isPinned || canPin($0.id)) }
            }
        case .split:
            if case .tabs = drop { return true }
            return false
        case .liveFolder:
            if case .pinnedList = drop { return true }
            return false
        }
    }

    /// Moves the tab or folder there (`canDrop` says where it can go), pinning or unpinning as the
    /// place is: pinned there on the page it's on, keeping its name; unpinned, counted as viewed now.
    /// A folder's tabs that can't be pinned leave it, where it was. Returns whether it moved.
    @discardableResult
    public mutating func drop(_ drag: SidebarDrag, at drop: SidebarDrop, now: Date = .now) -> Bool {
        guard drop.anchor != drag.id, canDrop(drag, at: drop), let spaceID = spaceID(of: drag) else { return false }
        if case .split(let target, let side) = drop, case .tab(let tabID) = drag {
            return splitByDrop(tabID, onto: target, side: side, now: now)
        }
        // The pinned list as it'll show, live folders among its tabs and folders.
        var order = pinnedEntries(inSpace: spaceID).map { (id: $0.id, isLive: $0.isLive) }
        // A live folder following a tab or folder that isn't here (not synced yet) keeps its place.
        let itemsBefore = Set(order.filter { !$0.isLive }.map(\.id))
        let unplaced = Set(liveFolders.filter { folder in
            folder.id != drag.id && folder.pinnedAfter.map { !itemsBefore.contains($0) } == true
        }.map(\.id))
        order.removeAll { $0.id == drag.id }
        var place = drop
        if case .pinnedList(let before) = drop {
            let at = before.flatMap { before in order.firstIndex { $0.id == before } } ?? order.endIndex
            order.insert((drag.id, { if case .liveFolder = drag { true } else { false } }()), at: at)
            // A tab or folder goes before the next tab or folder: live folders aren't in `tabs`.
            place = .pinnedList(before: order[(at + 1)...].first { !$0.isLive }?.id)
        }
        if case .liveFolder = drag {} else { move(drag, to: place, now: now) }
        // Each live folder after the tab or folder before it (gone ones aside), in that order.
        let items = Set(pinnedList(inSpace: spaceID).map(\.id))
        var after: UUID?, live: [UUID] = []
        for entry in order {
            if entry.isLive {
                if !unplaced.contains(entry.id), let index = liveFolders.firstIndex(where: { $0.id == entry.id }),
                   liveFolders[index].pinnedAfter != after {
                    liveFolders[index].pinnedAfter = after
                }
                live.append(entry.id)
            } else if items.contains(entry.id) {
                after = entry.id
            }
        }
        let slots = liveFolders.indices.filter { live.contains(liveFolders[$0].id) }
        let byID = Dictionary(uniqueKeysWithValues: liveFolders.map { ($0.id, $0) })
        for (slot, id) in zip(slots, live) where liveFolders[slot].id != id { liveFolders[slot] = byID[id]! }
        return true
    }

    /// Moves a tab or folder there, out of the pinned list's live folders' way.
    private mutating func move(_ drag: SidebarDrag, to drop: SidebarDrop, now: Date) {
        let pinned = landsPinned(drop)
        switch drag {
        case .tab(let tabID):
            // Out of its split, which ends if that leaves one tab in it.
            takeOutOfSplit(tabID)
            let from = tabs.firstIndex { $0.id == tabID }!
            var tab = tabs.remove(at: from)
            if pinned, !tab.isPinned {
                tab.kind = .pinned
                tab.pinnedURL = tab.url
                tab.pinnedTitle = tab.title.isEmpty ? nil : tab.title
                // A live folder's row's tab, pinned, is a pin of its own: no longer the row's.
                tab.liveFolderID = nil
                tab.liveFolderItemID = nil
            } else if !pinned, tab.isPinned {
                tab.kind = .today
                tab.pinnedURL = nil
                tab.pinnedTitle = nil
                tab.lastViewedAt = max(tab.lastViewedAt, now)
            }
            if case .folder(let folderID, _) = drop { tab.folderID = folderID } else { tab.folderID = nil }
            if case .tiles = drop { tab.pinPlace = .tile } else { tab.pinPlace = pinned ? .list : .tile }
            tabs.insert(tab, at: index(placing: drop, pinned: pinned) ?? from)
        case .folder(let folderID):
            if isPinnedFolder(folderID) != pinned { moveFolder(folderID, toPinned: pinned, now: now) }
            guard let from = tabs.firstIndex(where: { $0.folderID == folderID }) else { return }
            // Its tabs together, in the order they keep among themselves.
            let block = tabs.filter { $0.folderID == folderID }
            tabs.removeAll { $0.folderID == folderID }
            tabs.insert(contentsOf: block, at: index(placing: drop, pinned: pinned) ?? min(from, tabs.endIndex))
        case .split(let splitID):
            guard let from = tabs.firstIndex(where: { $0.splitID == splitID }) else { return }
            let block = tabs.filter { $0.splitID == splitID }
            tabs.removeAll { $0.splitID == splitID }
            tabs.insert(contentsOf: block, at: index(placing: drop, pinned: pinned) ?? min(from, tabs.endIndex))
        case .liveFolder:
            return
        }
        pruneFolders()
    }

    /// The Space of the dragged tab or folder.
    public func spaceID(of drag: SidebarDrag) -> UUID? {
        switch drag {
        case .tab(let tabID): tab(tabID)?.spaceID
        case .folder(let folderID): folder(folderID)?.spaceID
        case .split(let splitID): split(splitID)?.spaceID
        case .liveFolder(let folderID): liveFolder(folderID)?.spaceID
        }
    }

    /// Whether what lands there is a pin.
    private func landsPinned(_ drop: SidebarDrop) -> Bool {
        switch drop {
        case .tiles, .pinnedList: true
        case .tabs, .split: false
        case .folder(let folderID, _): isPinnedFolder(folderID)
        }
    }

    /// Whether the place is in the Space, and what it goes before is in that place.
    private func isPlace(_ drop: SidebarDrop, inSpace spaceID: UUID) -> Bool {
        if case .split = drop { return false }
        if case .folder(let folderID, _) = drop, folder(folderID)?.spaceID != spaceID { return false }
        guard let anchor = drop.anchor else { return true }
        if let live = liveFolder(anchor) {
            guard case .pinnedList = drop else { return false }
            return live.spaceID == spaceID
        }
        if let anchorFolder = folder(anchor) {
            guard anchorFolder.spaceID == spaceID else { return false }
            switch drop {
            case .pinnedList: return isPinnedFolder(anchor)
            case .tabs: return !isPinnedFolder(anchor)
            case .tiles, .folder, .split: return false
            }
        }
        if let anchorSplit = split(anchor) {
            guard case .tabs = drop else { return false }
            return anchorSplit.spaceID == spaceID && tabs.count(where: { $0.splitID == anchor }) > 1
        }
        guard let tab = tab(anchor), tab.spaceID == spaceID else { return false }
        switch drop {
        case .split: return false
        case .tiles: return tab.isPinned && tab.pinPlace == .tile
        case .pinnedList: return tab.isPinned && tab.pinPlace == .list && tab.folderID == nil
        // A split's tab lists as its split, which is what it goes before.
        case .tabs: return !tab.isPinned && tab.folderID == nil && shownSplit(of: tab.id) == nil
        case .folder(let folderID, _): return tab.folderID == folderID
        }
    }

    /// Where in `tabs` what's dropped goes, with it out of `tabs`; nil when what it goes before has
    /// gone with it (a folder it emptied), for it to stay where it was.
    private func index(placing drop: SidebarDrop, pinned: Bool) -> Int? {
        // A folder's or split's tabs in `tabs`; a tab alone.
        func indices(of id: UUID) -> [Int] {
            tabs.indices.filter { tabs[$0].id == id || tabs[$0].folderID == id || tabs[$0].splitID == id }
        }
        switch drop {
        case .tiles(let before), .pinnedList(let before):
            guard let before else { return tabs.endIndex }
            return indices(of: before).first
        case .tabs(let before):
            // Last as listed is first in `tabs`; before one as listed is after its last in `tabs`.
            guard let before else { return 0 }
            return indices(of: before).last.map { $0 + 1 }
        case .split:
            return nil
        case .folder(let folderID, let before):
            if let before {
                return tabs.firstIndex { $0.id == before }.map { pinned ? $0 : $0 + 1 }
            }
            let members = tabs.indices.filter { tabs[$0].folderID == folderID }
            return pinned ? members.last.map { $0 + 1 } : members.first
        }
    }
}

// MARK: - Dropping a tab onto another to split

extension BrowserState {
    /// The pane a tab dropped onto `target` on `side` goes beside: the tab, or the split's first or last.
    private func splitPane(for target: UUID, side: SplitSide) -> UUID? {
        if let split = split(target) {
            let panes = tabs(inSplit: split.id)
            return panes.count > 1 ? (side == .before ? panes.first?.id : panes.last?.id) : nil
        }
        return tab(target)?.id
    }

    /// Whether dropping the tab onto `target` (one of the other tabs, not one in a folder or a split's, or a
    /// split with room) would split it there: the tab one of the same Space's other tabs (in a folder is
    /// fine: it leaves it), not already in that split.
    func canSplitByDrop(_ tabID: UUID, onto target: UUID, side: SplitSide = .after) -> Bool {
        guard let paneID = splitPane(for: target, side: side) else { return false }
        // Onto a tab of a split that shows, its split is the target.
        if split(target) == nil, shownSplit(of: paneID) != nil { return false }
        return canDrop(tabID, beside: paneID)
    }

    /// Splits the tab beside `target` (`canSplitByDrop`), out of any folder it was in.
    private mutating func splitByDrop(_ tabID: UUID, onto target: UUID, side: SplitSide, now: Date) -> Bool {
        guard let paneID = splitPane(for: target, side: side) else { return false }
        return drop(tabID, beside: paneID, side: side, now: now)
    }

    /// Whether a tab dragged onto a pane, or the page on screen, could go beside it: the tab one of the same
    /// Space's other tabs that could be a pane (in a folder is fine: it leaves it), not already in that
    /// pane's split, which has room. A blank pane (`isBlankPane`) takes the tab in its place, so needs no
    /// room; a blank tab of its own has no page to split with.
    public func canDrop(_ tabID: UUID, beside paneID: UUID) -> Bool {
        guard let tab = tab(tabID), !tab.isPinned, !tab.isIncognito, paneID != tabID, canBeInSplit(paneID),
              let pane = self.tab(paneID), pane.spaceID == tab.spaceID else { return false }
        guard let split = shownSplit(of: paneID) else { return pane.url != nil }
        return tab.splitID != split.id && (isBlankPane(paneID) || tabs(inSplit: split.id).count < Split.maxPanes)
    }

    /// A pane opened blank for the address field (`openTabInSplit(url: nil, ...)`), still blank.
    public func isBlankPane(_ tabID: UUID) -> Bool {
        tab(tabID)?.url == nil && shownSplit(of: tabID) != nil
    }

    /// Puts the tab beside the pane on `side` (`canDrop(_:beside:)`), out of any folder it was in: in the
    /// pane's split, or a new one side by side; in a blank pane's place (`fillBlankPane`). Returns whether it did.
    @discardableResult
    public mutating func drop(_ tabID: UUID, beside paneID: UUID, side: SplitSide, now: Date = .now) -> Bool {
        guard canDrop(tabID, beside: paneID) else { return false }
        if let index = tabs.firstIndex(where: { $0.id == tabID }), tabs[index].folderID != nil {
            tabs[index].folderID = nil
            pruneFolders()
        }
        if isBlankPane(paneID) { return fillBlankPane(paneID, with: tabID, now: now) }
        return split(paneID, with: tabID, side: side, now: now) != nil
    }
}
