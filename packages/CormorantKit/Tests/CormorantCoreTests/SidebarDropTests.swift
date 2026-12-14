import CoreGraphics
import Foundation
import Testing
@testable import CormorantCore

@Suite struct SidebarDropTests {
    /// Home with six tabs opened an hour apart: A and B tiles, C in the pinned list, D, E, F the
    /// others (listed F, E, D).
    private func home() -> (BrowserState, a: Tab, b: Tab, c: Tab, d: Tab, e: Tab, f: Tab) {
        var state = BrowserState()
        let tabs = ["A", "B", "C", "D", "E", "F"].enumerated().map { index, name in
            state.openTab(url: url("https://\(name.lowercased()).example"), title: name, now: t0 + Double(index) * hour)
        }
        state.pin(tabID: tabs[0].id)
        state.pin(tabID: tabs[1].id)
        state.pin(tabID: tabs[2].id, place: .list)
        return (state, tabs[0], tabs[1], tabs[2], tabs[3], tabs[4], tabs[5])
    }

    /// Drops it there, expecting it to move.
    private func move(_ state: inout BrowserState, _ drag: SidebarDrag, to drop: SidebarDrop, now: Date = t0 + 10 * hour,
                      sourceLocation: SourceLocation = #_sourceLocation) {
        let moved = state.drop(drag, at: drop, now: now)
        #expect(moved, sourceLocation: sourceLocation)
    }

    /// The sidebar as it shows: "tiles | pinned list | other tabs", a folder as name[its tabs].
    private func sidebar(_ state: BrowserState) -> String {
        func shape(_ items: [SidebarItem]) -> String {
            items.map { item in
                switch item {
                case .tab(let tab): tab.title
                case .folder(let folder, let tabs): "\(folder.name)[\(tabs.map(\.title).joined(separator: ","))]"
                case .split(_, let tabs): "<\(tabs.map(\.title).joined(separator: "|"))>"
                }
            }.joined(separator: ",")
        }
        let space = Space.defaultID
        return [state.tilePins(inSpace: space).map(\.title).joined(separator: ","),
                shape(state.pinnedList(inSpace: space)), shape(state.listedItems(inSpace: space))].joined(separator: " | ")
    }

    @Test func reordersWhereItIs() {
        var (state, a, b, _, d, e, f) = home()
        #expect(sidebar(state) == "A,B | C | F,E,D")
        move(&state, .tab(d.id), to: .tabs(before: f.id))
        #expect(sidebar(state) == "A,B | C | D,F,E")
        move(&state, .tab(d.id), to: .tabs(before: nil))
        #expect(sidebar(state) == "A,B | C | F,E,D")
        move(&state, .tab(f.id), to: .tabs(before: d.id))
        #expect(sidebar(state) == "A,B | C | E,F,D")
        move(&state, .tab(b.id), to: .tiles(before: a.id))
        #expect(sidebar(state) == "B,A | C | E,F,D")
        move(&state, .tab(b.id), to: .tiles(before: nil))
        #expect(sidebar(state) == "A,B | C | E,F,D")
        // Before itself is where it is: it can go there, and stays.
        #expect(state.canDrop(.tab(e.id), at: .tabs(before: e.id)))
        let refused = state.drop(.tab(e.id), at: .tabs(before: e.id))
        #expect(!refused)
        #expect(sidebar(state) == "A,B | C | E,F,D")
    }

    @Test func movingAcrossPinsAndUnpins() throws {
        var (state, a, b, c, d, _, f) = home()
        move(&state, .tab(d.id), to: .tiles(before: b.id), now: t0 + 10 * hour)
        #expect(sidebar(state) == "A,D,B | C | F,E")
        let pinned = try #require(state.tab(d.id))
        #expect(pinned.isPinned && pinned.pinPlace == .tile && pinned.pinnedURL == d.url && pinned.pinName == "D")

        move(&state, .tab(a.id), to: .pinnedList(before: c.id))
        #expect(sidebar(state) == "D,B | A,C | F,E")
        #expect(state.tab(a.id)?.pinPlace == .list)

        move(&state, .tab(c.id), to: .tabs(before: f.id), now: t0 + 10 * hour)
        #expect(sidebar(state) == "D,B | A | C,F,E")
        let unpinned = try #require(state.tab(c.id))
        #expect(!unpinned.isPinned && unpinned.pinnedURL == nil && unpinned.pinPlace == .tile)
        #expect(unpinned.lastViewedAt == t0 + 10 * hour, "counted as viewed, so it doesn't archive at once")

        move(&state, .tab(b.id), to: .tabs(before: nil))
        #expect(sidebar(state) == "D | A | C,F,E,B")
    }

    @Test func intoAndOutOfFolders() throws {
        var (state, a, _, c, d, e, f) = home()
        let folderMade = state.newFolder(with: e.id, name: "Trip")
        let folder = try #require(folderMade)
        #expect(sidebar(state) == "A,B | C | F,Trip[E],D")

        move(&state, .tab(d.id), to: .folder(folder.id, before: nil))
        #expect(sidebar(state) == "A,B | C | F,Trip[E,D]")
        move(&state, .tab(d.id), to: .folder(folder.id, before: e.id))
        #expect(sidebar(state) == "A,B | C | F,Trip[D,E]")
        move(&state, .tab(f.id), to: .folder(folder.id, before: e.id))
        #expect(sidebar(state) == "A,B | C | Trip[D,F,E]")

        // Out, just before the folder or after it.
        move(&state, .tab(f.id), to: .tabs(before: folder.id))
        #expect(sidebar(state) == "A,B | C | F,Trip[D,E]")
        move(&state, .tab(e.id), to: .tabs(before: nil))
        #expect(sidebar(state) == "A,B | C | F,Trip[D],E")

        // A pin dropped in is unpinned; a tab dropped in a pinned folder is pinned in the list.
        move(&state, .tab(a.id), to: .folder(folder.id, before: nil))
        #expect(sidebar(state) == "B | C | F,Trip[D,A],E")
        #expect(state.tab(a.id)?.isPinned == false)
        let pinnedFolderMade = state.newFolder(with: c.id, name: "Work")
        let pinnedFolder = try #require(pinnedFolderMade)
        move(&state, .tab(f.id), to: .folder(pinnedFolder.id, before: nil))
        #expect(sidebar(state) == "B | Work[C,F] | Trip[D,A],E")
        #expect(state.tab(f.id)?.isPinned == true && state.tab(f.id)?.pinPlace == .list)

        // Dragging a folder's only tab out of it by the folder itself: it stays, and the folder goes.
        move(&state, .tab(e.id), to: .folder(folder.id, before: nil))
        move(&state, .tab(d.id), to: .tabs(before: nil))
        move(&state, .tab(a.id), to: .tabs(before: nil))
        #expect(sidebar(state) == "B | Work[C,F] | Trip[E],D,A")
        move(&state, .tab(e.id), to: .tabs(before: folder.id))
        #expect(sidebar(state) == "B | Work[C,F] | E,D,A")
        #expect(state.folder(folder.id) == nil)
    }

    @Test func aTileDroppedInAFolderJoinsThePinnedList() throws {
        var (state, a, _, c, _, _, _) = home()
        let folderMade = state.newFolder(with: c.id, name: "Work")
        let folder = try #require(folderMade)
        move(&state, .tab(a.id), to: .folder(folder.id, before: c.id))
        #expect(sidebar(state) == "B | Work[A,C] | F,E,D")
        #expect(state.tab(a.id)?.pinPlace == .list)
        move(&state, .tab(a.id), to: .tiles(before: nil))
        #expect(sidebar(state) == "B,A | Work[C] | F,E,D")
        #expect(state.tab(a.id)?.folderID == nil)
    }

    @Test func foldersMoveWhole() throws {
        var (state, _, _, c, d, e, f) = home()
        let folderMade = state.newFolder(with: e.id, name: "Trip")
        let folder = try #require(folderMade)
        state.addToFolder(d.id, folder.id)
        #expect(sidebar(state) == "A,B | C | F,Trip[E,D]")
        move(&state, .folder(folder.id), to: .tabs(before: f.id))
        #expect(sidebar(state) == "A,B | C | Trip[E,D],F")
        #expect(!state.canDrop(.folder(folder.id), at: .tiles(before: nil)))
        #expect(!state.canDrop(.folder(folder.id), at: .folder(folder.id, before: nil)))

        // Up into the pinned list it pins its tabs; back down it unpins them.
        move(&state, .folder(folder.id), to: .pinnedList(before: c.id))
        #expect(sidebar(state) == "A,B | Trip[E,D],C | F")
        #expect(state.tab(d.id)?.isPinned == true)
        move(&state, .folder(folder.id), to: .tabs(before: nil))
        #expect(sidebar(state) == "A,B | C | F,Trip[E,D]")
        #expect(state.tab(d.id)?.isPinned == false)
    }

    @Test func refusesWhatCantGoThere() throws {
        var (state, a, _, _, d, _, _) = home()
        let blank = state.openTab(url: nil, now: t0 + 7 * hour)
        #expect(!state.canDrop(.tab(blank.id), at: .tiles(before: nil)), "not a web page: can't be pinned")
        #expect(!state.canDrop(.tab(blank.id), at: .pinnedList(before: nil)))
        #expect(state.canDrop(.tab(blank.id), at: .tabs(before: d.id)))

        let folderMade = state.newFolder(with: d.id, name: "Trip")
        let folder = try #require(folderMade)
        let blankFolderMade = state.newFolder(with: blank.id, name: "Blank")
        let blankFolder = try #require(blankFolderMade)
        #expect(!state.canDrop(.folder(blankFolder.id), at: .pinnedList(before: nil)), "no tab of it can be pinned")
        #expect(!state.canDrop(.tab(a.id), at: .tiles(before: d.id)), "not a tile")
        #expect(!state.canDrop(.tab(a.id), at: .tabs(before: d.id)), "in a folder")
        #expect(state.canDrop(.tab(a.id), at: .folder(folder.id, before: d.id)))

        let work = state.addSpace(name: "Work")
        let elsewhere = state.openTab(url: url("https://w.example"), inSpace: work.id, activate: false, now: t0)
        #expect(state.canDrop(.tab(elsewhere.id), at: .tabs(before: nil)), "its own Space's last place")
        #expect(!state.canDrop(.tab(elsewhere.id), at: .folder(folder.id, before: nil)), "a folder of another Space")
        #expect(!state.canDrop(.tab(a.id), at: .tabs(before: elsewhere.id)), "a tab of another Space")
    }

    @Test func aFolderPinnedWholeLeavesBehindWhatCantBePinned() throws {
        var (state, _, _, c, _, e, _) = home()
        let blank = state.openTab(url: nil, now: t0 + 7 * hour)
        let made = state.newFolder(with: e.id, name: "Trip")
        let folder = try #require(made)
        state.addToFolder(blank.id, folder.id)
        // E came from a live folder's row: pinned, it's a pin of its own.
        let index = try #require(state.tabs.firstIndex { $0.id == e.id })
        state.tabs[index].liveFolderID = UUID()
        state.tabs[index].liveFolderItemID = "1"
        #expect(sidebar(state) == "A,B | C | F,Trip[E,],D")
        move(&state, .folder(folder.id), to: .pinnedList(before: c.id))
        #expect(sidebar(state) == "A,B | Trip[E],C | F,,D")
        #expect(state.tab(blank.id)?.folderID == nil)
        #expect(state.tab(e.id)?.liveFolderID == nil && state.tab(e.id)?.liveFolderItemID == nil)
    }

    @Test func incognitoTabsOnlyMoveAmongTheOthers() {
        var (state, a, _, _, _, _, _) = home()
        let first = state.openTab(url: url("https://x.example"), title: "X", inSpace: Space.incognitoID, now: t0 + 7 * hour)
        let second = state.openTab(url: url("https://y.example"), title: "Y", inSpace: Space.incognitoID, now: t0 + 8 * hour)
        #expect(state.spaceID(of: .tab(first.id)) == Space.incognitoID)
        #expect(!state.canDrop(.tab(first.id), at: .tiles(before: nil)))
        #expect(!state.canDrop(.tab(first.id), at: .pinnedList(before: nil)))
        #expect(!state.canDrop(.tab(first.id), at: .tabs(before: a.id)), "a tab of another Space")
        move(&state, .tab(first.id), to: .tabs(before: second.id))
        #expect(state.listedTabs(inSpace: Space.incognitoID).map(\.title) == ["X", "Y"])
    }

    @Test func pinnedFoldersOnlyTabDroppedBeforeItsFolderStays() throws {
        var (state, _, _, c, _, _, _) = home()
        let made = state.newFolder(with: c.id, name: "Work")
        let folder = try #require(made)
        move(&state, .tab(c.id), to: .pinnedList(before: folder.id))
        #expect(sidebar(state) == "A,B | C | F,E,D")
        #expect(state.folder(folder.id) == nil)
    }

    @Test func liveFoldersMoveAmongThePinnedList() {
        var (state, _, _, c, d, _, f) = home()
        let live = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID).id
        func pinned() -> [String] {
            state.pinnedEntries(inSpace: Space.defaultID).map { entry in
                switch entry {
                case .liveFolder(let folder): folder.name
                case .item(let item): item.tabs.map(\.title).joined()
                }
            }
        }
        #expect(pinned() == ["PRs", "C"], "first until moved")
        move(&state, .liveFolder(live), to: .pinnedList(before: nil))
        #expect(pinned() == ["C", "PRs"])
        #expect(state.liveFolder(live)?.pinnedAfter == c.id)

        // A tab dropped just before it goes in between.
        move(&state, .tab(d.id), to: .pinnedList(before: live))
        #expect(pinned() == ["C", "D", "PRs"])
        // What it follows moving away, it follows what was before that.
        move(&state, .tab(d.id), to: .tiles(before: nil))
        #expect(pinned() == ["C", "PRs"])
        #expect(state.liveFolder(live)?.pinnedAfter == c.id)
        move(&state, .tab(c.id), to: .tabs(before: nil))
        #expect(pinned() == ["PRs"])
        move(&state, .tab(f.id), to: .pinnedList(before: live))
        #expect(pinned() == ["F", "PRs"])

        #expect(!state.canDrop(.liveFolder(live), at: .tabs(before: nil)))
        #expect(!state.canDrop(.liveFolder(live), at: .tiles(before: nil)))
        #expect(!state.canDrop(.tab(d.id), at: .tabs(before: live)), "only in the pinned list")
    }

    // MARK: Where a drag lands

    @Test func liveFoldersKeepTheirPlaceWhenWhatTheyFollowGoes() throws {
        var (state, _, _, c, d, e, f) = home()
        // Pinned list C, D, PRs, E.
        state.pin(tabID: d.id, place: .list)
        state.pin(tabID: e.id, place: .list)
        let live = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID).id
        move(&state, .liveFolder(live), to: .pinnedList(before: e.id))
        func pinned() -> [String] {
            state.pinnedEntries(inSpace: Space.defaultID).map { entry in
                switch entry {
                case .liveFolder(let folder): folder.name
                case .item(let item): item.tabs.map(\.title).joined()
                }
            }
        }
        // As the store does around each change.
        var displaced: [UUID: [LiveFolderDisplacement]] = [:]
        func change(undoing: Bool = false, _ body: (inout BrowserState) -> Void) {
            let orders = state.livePinnedOrders
            body(&state)
            let places = state.liveFolderPlaces(before: orders, displaced: displaced, undoing: undoing)
            displaced = places.displaced
            state.placeLiveFolders(places.moves)
        }
        #expect(pinned() == ["C", "D", "PRs", "E"])

        // Closed, a pin goes back to its page as a new tab in the same place: still followed.
        change { $0.close(tabID: d.id) }
        #expect(pinned() == ["C", "D", "PRs", "E"])
        let freshD = try #require(state.pinnedList(inSpace: Space.defaultID)[1].tabs.first)
        #expect(state.liveFolder(live)?.pinnedAfter == freshD.id)

        // Unpinned, it follows the one before; the unpin undone, it follows it again.
        var unpinned: UnpinnedTab?
        change { unpinned = $0.unpin(tabID: freshD.id) }
        #expect(pinned() == ["C", "PRs", "E"])
        let undo = try #require(unpinned)
        change(undoing: true) { $0.undoUnpin(undo) }
        #expect(pinned() == ["C", "D", "PRs", "E"])

        // Two unpinned, then undone last first: back after each in turn.
        var unpinnedD: UnpinnedTab?, unpinnedC: UnpinnedTab?
        change { unpinnedD = $0.unpin(tabID: freshD.id) }
        change { unpinnedC = $0.unpin(tabID: c.id) }
        #expect(pinned() == ["PRs", "E"])
        let undoC = try #require(unpinnedC), undoD = try #require(unpinnedD)
        change(undoing: true) { $0.undoUnpin(undoC) }
        #expect(pinned() == ["C", "PRs", "E"])
        change(undoing: true) { $0.undoUnpin(undoD) }
        #expect(pinned() == ["C", "D", "PRs", "E"])

        // Unpinned, then dragged back in after the live folder: that's where it goes.
        change { _ = $0.unpin(tabID: freshD.id) }
        #expect(pinned() == ["C", "PRs", "E"])
        change { $0.drop(.tab(freshD.id), at: .pinnedList(before: e.id)) }
        #expect(pinned() == ["C", "PRs", "D", "E"])
        change { $0.drop(.tab(freshD.id), at: .tabs(before: nil)) }
        #expect(pinned() == ["C", "PRs", "E"])

        // The pin it follows closed on another device: by sync, a new tab in its place, the live folder
        // unchanged (as from an older build, or before its own record comes): it follows the new tab.
        var other = state
        _ = other.resetPin(c.id)
        let synced = other.tabs
        change { $0.tabs = synced }
        #expect(pinned() == ["C", "PRs", "E"])
        let freshC = try #require(state.pinnedList(inSpace: Space.defaultID).first?.tabs.first)
        #expect(freshC.id != c.id && state.liveFolder(live)?.pinnedAfter == freshC.id)

        // Put in a new folder in its place, it's followed as that folder.
        var folder: Folder?
        change { folder = $0.newFolder(with: freshC.id, name: "Work") }
        let work = try #require(folder)
        #expect(pinned() == ["C", "PRs", "E"])
        #expect(state.liveFolder(live)?.pinnedAfter == work.id)
        // A folder ungrouped: its last tab.
        change { _ = $0.addToFolder(e.id, work.id) }
        #expect(pinned() == ["CE", "PRs"])
        change { $0.ungroupFolder(work.id) }
        #expect(pinned() == ["C", "E", "PRs"])
        // Another leaving doesn't move it.
        change { _ = $0.unpin(tabID: freshC.id) }
        #expect(pinned() == ["E", "PRs"])

        // What it follows unknown here (not synced yet): left as it is.
        var orders = state.livePinnedOrders
        orders[Space.defaultID]?.items.removeAll()
        state.liveFolders[0].pinnedAfter = UUID()
        #expect(state.liveFolderPlaces(before: orders, displaced: [:], undoing: true).moves.isEmpty)
        _ = f
    }

    @Test func rowsAreDrawnInOrderAndKeptByWhatTheyAre() throws {
        var (state, a, b, c, d, e, f) = home()
        let made = state.newFolder(with: e.id, name: "Trip")
        let folder = try #require(made)
        state.addToFolder(d.id, folder.id)
        let live = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID).id
        func rows() -> [SidebarDropRow] {
            SidebarDropRow.rows(tiles: state.tilePins(inSpace: Space.defaultID), pinned: state.pinnedEntries(inSpace: Space.defaultID),
                                listed: state.listedItems(inSpace: Space.defaultID))
        }
        #expect(rows() == [.tile(a.id), .tile(b.id), .tileSlot, .pinned(live, isFolder: false, isOpen: false),
                           .pinned(c.id, isFolder: false, isOpen: false), .newTab,
                           .listed(f.id, isFolder: false, isOpen: false), .listed(folder.id, isFolder: true, isOpen: true),
                           .inFolder(e.id, folder: folder.id), .inFolder(d.id, folder: folder.id)])
        state.setFolderOpen(folder.id, false)
        #expect(rows().last == .listed(folder.id, isFolder: true, isOpen: false))
        #expect(SidebarDropRow.listed(folder.id, isFolder: true, isOpen: false).key
                == SidebarDropRow.listed(folder.id, isFolder: true, isOpen: true).key, "opening keeps its frame")
        let empty = SidebarDropRow.rows(tiles: [], pinned: [], listed: [])
        #expect(empty == [.emptyTiles, .emptyPinnedList, .newTab])
    }

    @Test func anOpenLiveFolderIsOneRowToDropBeforeOrAfter() {
        let live = UUID()
        let rows: [(row: SidebarDropRow, frame: CGRect)] = [
            (.pinned(live, isFolder: false, isOpen: false), CGRect(x: 0, y: 0, width: 224, height: 200)),
            (.newTab, CGRect(x: 0, y: 210, width: 224, height: 36)),
        ]
        func drop(_ y: CGFloat) -> SidebarDrop? {
            SidebarDropLayout.plan(at: CGPoint(x: 50, y: y), rows: rows, dragging: .tab(UUID()), indent: 22)?.drop
        }
        #expect(drop(60) == .pinnedList(before: live))
        #expect(drop(150) == .pinnedList(before: nil), "past its rows")
    }

    private let p = UUID(), folder = UUID(), t1 = UUID(), t2 = UUID(), l1 = UUID(), l2 = UUID()
    private let tiles = (0..<5).map { _ in UUID() }

    /// Five tiles (70 wide, 7 apart, three to a line), then rows 36 high and 2 apart: P, folder (open:
    /// T1, T2), New Tab, L1, L2.
    private func rows(folderOpen: Bool = true) -> [(row: SidebarDropRow, frame: CGRect)] {
        var rows: [(row: SidebarDropRow, frame: CGRect)] = tiles.enumerated().map { index, id in
            (.tile(id), CGRect(x: CGFloat(index % 3) * 77, y: CGFloat(index / 3) * 47, width: 70, height: 40))
        }
        var list: [SidebarDropRow] = [.pinned(p, isFolder: false, isOpen: false), .pinned(folder, isFolder: true, isOpen: folderOpen)]
        if folderOpen { list += [.inFolder(t1, folder: folder), .inFolder(t2, folder: folder)] }
        list += [.newTab, .listed(l1, isFolder: false, isOpen: false), .listed(l2, isFolder: false, isOpen: false)]
        rows += list.enumerated().map { index, row in (row, CGRect(x: 0, y: 100 + CGFloat(index) * 38, width: 224, height: 36)) }
        return rows
    }

    private func drop(atY y: CGFloat, x: CGFloat = 100, dragging: SidebarDrag = .tab(UUID()), folderOpen: Bool = true) -> SidebarDrop? {
        SidebarDropLayout.plan(at: CGPoint(x: x, y: y), rows: rows(folderOpen: folderOpen), dragging: dragging, indent: 22)?.drop
    }

    @Test func overTheTilesBeforeTheTileWhoseLeftHalfItsOn() {
        #expect(drop(atY: 20, x: 80) == .tiles(before: tiles[1]))
        #expect(drop(atY: 20, x: 140) == .tiles(before: tiles[2]))
        #expect(drop(atY: 20, x: 220) == .tiles(before: tiles[3]), "past a line's last: the next line's first")
        #expect(drop(atY: 60, x: 10) == .tiles(before: tiles[3]))
        #expect(drop(atY: 60, x: 140) == .tiles(before: nil), "past the last tile")
        #expect(drop(atY: 60, x: 200) == .tiles(before: nil), "beside the last line")
        #expect(drop(atY: -8, x: 10) == .tiles(before: tiles[0]), "in the padding above the tiles")
        let plan = SidebarDropLayout.plan(at: CGPoint(x: 80, y: 20), rows: rows(), dragging: .tab(UUID()), indent: 22)
        #expect(plan?.indicator == .tileSlot, "shown as the grid will be")
    }

    @Test func theSlotStaysPutUnderThePointerAndTheDraggedTileIsNeverAnAnchor() {
        // Tiles 0, 1, the slot, 2 on the first line; 3, 4 on the second. The dragged tile is tiles[1].
        let order: [SidebarDropRow] = [.tile(tiles[0]), .tile(tiles[1]), .tileSlot, .tile(tiles[2]), .tile(tiles[3]), .tile(tiles[4])]
        var cells: [(row: SidebarDropRow, frame: CGRect)] = order.enumerated().map { index, row in
            (row, CGRect(x: CGFloat(index % 3) * 77, y: CGFloat(index / 3) * 47, width: 70, height: 40))
        }
        func drop(_ x: CGFloat, _ y: CGFloat) -> SidebarDrop? {
            SidebarDropLayout.plan(at: CGPoint(x: x, y: y), rows: cells, dragging: .tab(tiles[1]), indent: 22)?.drop
        }
        #expect(drop(160, 20) == .tiles(before: tiles[2]), "the slot's left half: where it is")
        #expect(drop(220, 20) == .tiles(before: tiles[2]), "the slot's right half: where it is")
        #expect(drop(10, 60) == .tiles(before: tiles[2]), "left half of the tile after it")
        #expect(drop(60, 20) == .tiles(before: tiles[2]), "right half of tile 0: past the dragged tile")
        #expect(drop(100, 20) == .tiles(before: tiles[2]), "the dragged tile itself: where it is")
        #expect(drop(10, 20) == .tiles(before: tiles[0]))
        // Cells drawn in any order count as the grid shows them.
        cells.reverse()
        #expect(drop(10, 20) == .tiles(before: tiles[0]))
        #expect(drop(160, 60) == .tiles(before: tiles[4]))
        #expect(drop(220, 60) == .tiles(before: nil), "the last tile's right half")
    }

    @Test func overRowsBeforeOrAfterAndIntoFolders() {
        // P: 100-136, folder 138-174, T1 176-212, T2 214-250, New Tab 252-288, L1 290-326, L2 328-364.
        #expect(drop(atY: 105) == .pinnedList(before: p))
        #expect(drop(atY: 130) == .pinnedList(before: folder))
        #expect(drop(atY: 140) == .pinnedList(before: folder))
        #expect(drop(atY: 156) == .folder(folder, before: nil))
        #expect(drop(atY: 172) == .folder(folder, before: t1), "under an open folder: first in it")
        #expect(drop(atY: 180) == .folder(folder, before: t1))
        #expect(drop(atY: 205) == .folder(folder, before: t2))
        #expect(drop(atY: 245) == .folder(folder, before: nil))
        #expect(drop(atY: 255) == .pinnedList(before: nil), "New Tab's top: last in the pinned list")
        let last = SidebarDropLayout.plan(at: CGPoint(x: 100, y: 255), rows: rows(), dragging: .tab(UUID()), indent: 22)
        #expect(last?.indicator == .line(y: 251, minX: 4, maxX: 220), "drawn under the pinned list's last row")
        #expect(drop(atY: 285) == .tabs(before: l1), "New Tab's bottom: first of the others")
        #expect(drop(atY: 360) == .tabs(before: nil))
        #expect(drop(atY: 600) == .tabs(before: nil))
        #expect(drop(atY: 137) == .pinnedList(before: folder), "between rows: the nearer edge")

        // Closed, the folder's bottom is after it; held over its middle, it springs open.
        #expect(drop(atY: 172, folderOpen: false) == .pinnedList(before: nil))
        let held = SidebarDropLayout.plan(at: CGPoint(x: 100, y: 156), rows: rows(folderOpen: false), dragging: .tab(UUID()), indent: 22)
        #expect(held?.springLoads == folder)
    }

    @Test func aDraggedFolderTakesFoldersAsOneRow() {
        let dragging = SidebarDrag.folder(UUID())
        #expect(drop(atY: 150, dragging: dragging) == .pinnedList(before: folder))
        #expect(drop(atY: 200, dragging: dragging) == .pinnedList(before: nil), "lower half of the folder and its tabs")
        #expect(drop(atY: 300, dragging: dragging) == .tabs(before: l1))
        // A live folder too: over an open folder's tabs, after the folder, not in it.
        #expect(drop(atY: 200, dragging: .liveFolder(UUID())) == .pinnedList(before: nil))
    }

    @Test func emptyPlacesTakeWhateverLandsOnThem() {
        let rows: [(row: SidebarDropRow, frame: CGRect)] = [
            (.emptyTiles, CGRect(x: 0, y: 0, width: 224, height: 40)),
            (.emptyPinnedList, CGRect(x: 0, y: 50, width: 224, height: 36)),
            (.newTab, CGRect(x: 0, y: 90, width: 224, height: 36)),
        ]
        func plan(_ y: CGFloat) -> SidebarDropPlan? {
            SidebarDropLayout.plan(at: CGPoint(x: 50, y: y), rows: rows, dragging: .tab(UUID()), indent: 22)
        }
        #expect(plan(20)?.drop == .tiles(before: nil))
        #expect(plan(20)?.indicator == .into(rows[0].frame))
        #expect(plan(60)?.drop == .pinnedList(before: nil))
        #expect(plan(120)?.drop == .tabs(before: nil))
    }
}
