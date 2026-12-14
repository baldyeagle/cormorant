import Foundation
import Testing
@testable import CormorantCore

@Suite struct SplitTests {
    /// Home with four tabs opened an hour apart; `d` is active. Listed newest first: d, c, b, a.
    private func home() -> (BrowserState, a: Tab, b: Tab, c: Tab, d: Tab) {
        var state = BrowserState()
        let a = state.openTab(url: url("https://a.example"), title: "A", now: t0)
        let b = state.openTab(url: url("https://b.example"), title: "B", now: t0 + hour)
        let c = state.openTab(url: url("https://c.example"), title: "C", now: t0 + 2 * hour)
        let d = state.openTab(url: url("https://d.example"), title: "D", now: t0 + 3 * hour)
        return (state, a, b, c, d)
    }

    private func shape(_ items: [SidebarItem]) -> [String] {
        items.map { item in
            switch item {
            case .tab(let tab): tab.title
            case .folder(let folder, let tabs): "\(folder.name)[\(tabs.map(\.title).joined(separator: ","))]"
            case .split(_, let tabs): "<\(tabs.map(\.title).joined(separator: "|"))>"
            }
        }
    }

    private func listed(_ state: BrowserState) -> [String] { shape(state.listedItems(inSpace: Space.defaultID)) }

    @Test func aSplitListsAsOneEntryWhereItsTabWasWithItsPanesInOrder() throws {
        var (state, a, b, c, d) = home()
        let made = state.split(c.id, with: a.id, now: t0 + 4 * hour)
        let split = try #require(made)
        #expect(listed(state) == ["D", "<C|A>", "B"])
        #expect(state.tabs(inSplit: split.id).map(\.id) == [c.id, a.id])
        #expect(state.activeSplit == nil, "d is in front, in no split")

        // A pane on the left of one goes before it.
        state.split(c.id, with: d.id, side: .before)
        #expect(listed(state) == ["<D|C|A>", "B"])
        state.activate(tabID: c.id)
        #expect(state.activeSplit?.id == split.id)

        // The iPhone's cards group it too, where its most recently viewed tab is.
        #expect(shape(state.unpinnedItems(inSpace: Space.defaultID)) == ["<D|C|A>", "B"])
        _ = b
    }

    @Test func aSplitHoldsAtMostFourPanes() throws {
        var state = BrowserState()
        let tabs = (0..<5).map { state.openTab(url: url("https://\($0).example"), title: "\($0)", now: t0 + Double($0) * hour) }
        for other in tabs[1...3] {
            let made = state.split(tabs[0].id, with: other.id)
            #expect(made != nil)
        }
        #expect(!state.canSplit(tabs[0].id, with: tabs[4].id))
        #expect(!state.canAddPane(beside: tabs[0].id))
        let r2 = state.split(tabs[0].id, with: tabs[4].id)
        #expect(r2 == nil)
        let r3 = state.openTabInSplit(url: nil, beside: tabs[0].id)
        #expect(r3 == nil)
    }

    @Test func closingTheFocusedPaneFocusesItsNeighbourAndTheLastPaneEndsTheSplit() throws {
        var (state, a, b, c, _) = home()
        state.split(a.id, with: b.id)
        state.split(b.id, with: c.id)
        state.activate(tabID: b.id)
        state.close(tabID: b.id)
        #expect(state.activeTabID == c.id, "the next pane")
        state.close(tabID: c.id)
        #expect(state.activeTabID == a.id, "the one before, the last")
        #expect(state.splits.isEmpty, "one tab left isn't a split")
        #expect(state.tab(a.id)?.splitID == nil)
        #expect(listed(state) == ["D", "A"])
    }

    @Test func separatingListsTheTabJustUnderTheSplit() throws {
        var (state, a, b, c, _) = home()
        state.split(c.id, with: a.id)
        state.split(a.id, with: b.id)
        #expect(listed(state) == ["D", "<C|A|B>"])
        state.separate(a.id)
        #expect(listed(state) == ["D", "<C|B>", "A"])
        state.separate(b.id)
        #expect(listed(state) == ["D", "C", "B", "A"])
        #expect(state.splits.isEmpty)
    }

    @Test func panesMoveAlongTheirSplitAndTheAxisIsKept() throws {
        var (state, a, b, c, _) = home()
        let r4 = state.split(a.id, with: b.id)
        let split = try #require(r4)
        state.split(b.id, with: c.id)
        state.setPaneFractions(split.id, [2, 1, 1])
        state.movePane(a.id, by: 1)
        #expect(state.tabs(inSplit: split.id).map(\.id) == [b.id, a.id, c.id])
        #expect(state.paneFractions(ofSplit: split.id) == [0.25, 0.5, 0.25], "a's share moves with it")
        state.movePane(a.id, by: 5)
        #expect(state.tabs(inSplit: split.id).map(\.id) == [b.id, c.id, a.id])
        state.setSplitAxis(split.id, .stacked)
        let r5 = state.split(split.id)
        #expect(r5?.axis == .stacked)
        state.setPaneFractions(split.id, [1, 0])
        #expect(state.paneFractions(ofSplit: split.id) == [0.25, 0.25, 0.5], "a zero share is ignored")
    }

    @Test func pinningFolderingOrMovingAPaneTakesItOut() throws {
        var (state, a, b, c, d) = home()
        state.split(a.id, with: b.id)
        state.pin(tabID: a.id)
        #expect(state.splits.isEmpty)
        #expect(state.tab(b.id)?.splitID == nil)

        state.split(b.id, with: c.id)
        state.newFolder(with: c.id)
        #expect(state.splits.isEmpty)

        state.split(b.id, with: d.id)
        let work = state.addSpace(name: "Work")
        state.moveTab(d.id, toSpace: work.id)
        #expect(state.splits.isEmpty)
        #expect(state.tab(b.id)?.splitID == nil)
        #expect(!state.canSplit(b.id, with: a.id), "a pin can't be a pane")
    }

    @Test func aSplitArchivesWholeOnceAllItsTabsAreIdle() throws {
        var (state, a, b, c, d) = home()
        state.split(a.id, with: b.id, now: t0)
        state.activate(tabID: b.id, now: t0 + 4 * hour)
        state.markViewed(tabID: c.id, now: t0 + 40 * hour)
        state.markViewed(tabID: d.id, now: t0 + 40 * hour)
        #expect(state.runArchive(now: t0 + 40 * hour).isEmpty, "b is in front, so the split stays")
        state.activate(tabID: d.id, now: t0 + 40 * hour)
        // a was last viewed at t0, b at t0 + 4h: a alone is due at t0 + 27h, but the split waits for b.
        #expect(state.runArchive(now: t0 + 27 * hour).isEmpty)
        #expect(state.tabsDue(inSpace: Space.defaultID, now: t0 + 27 * hour).isEmpty)
        #expect(Set(state.tabsDue(inSpace: Space.defaultID, now: t0 + 29 * hour).map(\.id)) == [a.id, b.id])
        let archived = state.runArchive(now: t0 + 29 * hour)
        #expect(Set(archived.map(\.id)) == [a.id, b.id])
        #expect(state.splits.isEmpty)
    }

    @Test func aSplitWithOneTabHereShowsAsThatTabAndKeepsItsSplit() throws {
        // Another device's split whose other tab hasn't arrived yet.
        var (state, a, _, _, _) = home()
        let split = Split(spaceID: Space.defaultID, createdAt: t0)
        var tabs = state.tabs
        tabs[tabs.firstIndex { $0.id == a.id }!].splitID = split.id
        state = BrowserState(tabs: tabs, splits: [split], activeTabID: a.id)
        #expect(state.tab(a.id)?.splitID == split.id, "kept: not repaired")
        #expect(state.splits.map(\.id) == [split.id])
        #expect(state.activeSplit == nil)
        #expect(listed(state) == ["D", "C", "B", "A"])

        // Split here with another, it's a new split.
        let r6 = state.split(a.id, with: state.tabs.first { $0.title == "B" }!.id)
        let fresh = try #require(r6)
        #expect(fresh.id != split.id)
        #expect(state.splits.map(\.id) == [fresh.id])
    }

    @Test func normalizingKeepsSplitsToTabsThatCanBePanes() throws {
        var state = BrowserState()
        let split = Split(spaceID: Space.defaultID, createdAt: t0)
        var tabs = (0..<6).map { Tab(url: url("https://\($0).example"), title: "\($0)", createdAt: t0, splitID: split.id) }
        tabs[1].kind = .pinned
        // Apart in `tabs`: gathered where the first is.
        tabs.insert(Tab(url: url("https://x.example"), title: "X", createdAt: t0), at: 3)
        state = BrowserState(tabs: tabs, splits: [split, split])
        #expect(state.splits.count == 1)
        let panes = state.tabs(inSplit: split.id).map(\.title)
        #expect(panes == ["0", "2", "3", "4"], "not the pin, and four at most")
        #expect(state.tab(tabs[6].id)?.splitID == nil)
        #expect(state.tabs.map(\.title) == ["0", "2", "3", "4", "1", "X", "5"])
    }

    @Test func closingASplitArchivesItsTabsAndUndoPutsItBack() throws {
        var (state, a, b, _, d) = home()
        let r7 = state.split(a.id, with: b.id)
        let split = try #require(r7)
        state.setPaneFractions(split.id, [0.7, 0.3])
        state.activate(tabID: b.id)
        let before = state
        let r8 = state.closeSplit(split.id)
        let closed = try #require(r8)
        #expect(state.activeTabID == d.id)
        #expect(Set(state.archived.map(\.id)) == [a.id, b.id])
        #expect(state.splits.isEmpty)
        state.undoCloseSplit(closed)
        #expect(state.tabs == before.tabs)
        #expect(state.splits == before.splits)
        #expect(state.activeTabID == b.id)
        #expect(state.paneFractions(ofSplit: split.id) == [0.7, 0.3])
        #expect(state.archived.isEmpty)
    }

    @Test func aBlankPaneGoesWithBlankTabsAndEndsItsSplit() throws {
        var (state, a, _, _, _) = home()
        let r9 = state.openTabInSplit(url: nil, beside: a.id, now: t0 + 5 * hour)
        let pane = try #require(r9)
        #expect(state.activeTabID == pane.id)
        #expect(state.activeSplit != nil)
        state.removeBlankTabs()
        #expect(state.splits.isEmpty)
        #expect(state.tab(a.id)?.splitID == nil)
    }

    @Test func aBlankPaneTakesAnOpenTabInItsPlace() throws {
        var (state, a, b, c, _) = home()
        state.split(a.id, with: b.id)
        let opened = state.openTabInSplit(url: nil, beside: a.id, side: .before)
        let pane = try #require(opened)
        #expect(listed(state) == ["D", "C", "<|A|B>"])

        let filled = state.fillBlankPane(pane.id, with: c.id)
        #expect(filled)
        #expect(listed(state) == ["D", "<C|A|B>"])
        #expect(state.tab(pane.id) == nil, "the blank tab is gone, not archived")
        #expect(state.archived.isEmpty)
        #expect(state.activeTabID == c.id)

        // Only a blank pane, and only with a tab that isn't in its split already.
        let notBlank = state.fillBlankPane(a.id, with: c.id)
        #expect(!notBlank)
    }

    @Test func aPaneThatStaysHereKeepsItsSideThroughASyncMerge() throws {
        var (state, a, b, _, _) = home()
        state.split(a.id, with: b.id)
        let opened = state.openTabInSplit(url: nil, beside: a.id, side: .before)
        let blank = try #require(opened)
        let split = try #require(state.shownSplit(of: a.id))
        #expect(state.tabs(inSplit: split.id).map(\.id) == [blank.id, a.id, b.id])

        // The blank pane isn't shared, so the merge puts it back among the shared tabs.
        state.setShared(state.shared)
        #expect(state.tabs(inSplit: split.id).map(\.id) == [blank.id, a.id, b.id])
        #expect(listed(state) == ["D", "C", "<|A|B>"])
    }

    @Test func aTabOpenedFromAPaneListsUnderTheWholeSplit() throws {
        var (state, a, _, c, _) = home()
        state.split(c.id, with: a.id)
        #expect(listed(state) == ["D", "<C|A>", "B"])
        // From the second pane: it would otherwise land between the split's tabs.
        _ = state.openTab(url: url("https://n.example"), title: "N", under: a.id, now: t0 + 5 * hour)
        #expect(listed(state) == ["D", "<C|A>", "N", "B"])
        let before = state.tabs.map(\.id)
        state.normalize()
        #expect(state.tabs.map(\.id) == before, "nothing left for normalizing to gather")
    }

    @Test func aLiveFolderRowsTabMadeAPaneStopsBeingTheRows() throws {
        var (state, a, b, _, _) = home()
        let index = try #require(state.tabs.firstIndex { $0.id == a.id })
        state.tabs[index].liveFolderID = UUID()
        state.tabs[index].liveFolderItemID = "row"
        state.split(a.id, with: b.id)
        #expect(state.tab(a.id)?.liveFolderID == nil && state.tab(a.id)?.liveFolderItemID == nil)
    }

    @Test func splitsAndPaneSizesAreSavedButSizesAreNotShared() throws {
        var (state, a, b, _, _) = home()
        let r10 = state.split(a.id, with: b.id, axis: .stacked)
        let split = try #require(r10)
        state.setPaneFractions(split.id, [3, 1])
        let data = try CoreJSON.encoder().encode(state)
        let back = try CoreJSON.decoder().decode(BrowserState.self, from: data)
        #expect(back.splits == state.splits)
        #expect(back.tabs == state.tabs)
        #expect(back.paneFractions(ofSplit: split.id) == [0.75, 0.25])
        #expect(back.shared.splits == [split])

        // Set from another device's copy, this device's sizes stay.
        var other = back
        other.setShared(state.shared)
        #expect(other.paneFractions(ofSplit: split.id) == [0.75, 0.25])
    }

    @Test func anUnknownAxisReadsAsSideBySide() throws {
        let json = #"{"id":"\#(UUID().uuidString)","spaceID":"\#(Space.defaultID.uuidString)","axis":"grid"}"#
        let split = try JSONDecoder().decode(Split.self, from: Data(json.utf8))
        #expect(split.axis == .sideBySide)
    }

    // MARK: The sidebar

    @Test func droppingATabOntoAnotherSplitsThem() throws {
        var (state, a, b, c, d) = home()
        #expect(state.canDrop(.tab(a.id), at: .split(with: c.id)))
        let r11 = state.drop(.tab(a.id), at: .split(with: c.id))
        #expect(r11)
        #expect(listed(state) == ["D", "<C|A>", "B"])
        let split = try #require(state.tab(c.id)?.splitID)

        // Onto the split: its last pane. Not onto one of its tabs: the split is the target.
        #expect(!state.canDrop(.tab(d.id), at: .split(with: c.id)))
        let r12 = state.drop(.tab(d.id), at: .split(with: split))
        #expect(r12)
        #expect(listed(state) == ["<C|A|D>", "B"])
        #expect(!state.canDrop(.tab(a.id), at: .split(with: split)), "already in it")

        // A tab in a folder leaves it to split.
        let r13 = state.newFolder(with: b.id)
        let folder = try #require(r13)
        _ = folder
        let e = state.openTab(url: url("https://e.example"), title: "E", now: t0 + 6 * hour)
        let r14 = state.drop(.tab(b.id), at: .split(with: e.id))
        #expect(r14)
        #expect(state.folders.isEmpty)
        #expect(listed(state) == ["<E|B>", "<C|A|D>"])
    }

    @Test func aTabDroppedOnAPaneGoesBesideThatPane() throws {
        var (state, a, b, c, d) = home()
        let r1 = state.split(a.id, with: b.id)
        let split = try #require(r1)
        // Onto the page of a tab alone: a split with it.
        #expect(state.canDrop(c.id, beside: d.id))
        // Onto a pane of a split: beside that pane, not at an end.
        let r2 = state.newFolder(with: c.id)
        _ = try #require(r2)
        let dropped = state.drop(c.id, beside: a.id, side: .after)
        #expect(dropped)
        #expect(state.tabs(inSplit: split.id).map(\.title) == ["A", "C", "B"])
        #expect(state.folders.isEmpty, "it leaves its folder")
        #expect(!state.canDrop(b.id, beside: a.id), "already in that split")
        #expect(!state.canDrop(d.id, beside: d.id))
        let r3 = state.drop(d.id, beside: a.id, side: .before)
        #expect(r3)
        #expect(state.tabs(inSplit: split.id).map(\.title) == ["D", "A", "C", "B"])
        let e = state.openTab(url: url("https://e.example"), title: "E", now: t0 + 6 * hour)
        #expect(!state.canDrop(e.id, beside: a.id), "the split is full")
    }

    @Test func aTabDroppedOnABlankPaneTakesItsPlace() throws {
        var (state, a, b, c, d) = home()
        state.split(a.id, with: b.id)
        state.split(b.id, with: c.id)
        let opened = state.openTabInSplit(url: nil, beside: a.id, side: .before)
        let blank = try #require(opened)
        #expect(listed(state) == ["D", "<|A|B|C>"])
        // The split is full, but the blank pane makes way for the tab rather than sitting beside it.
        #expect(state.canDrop(d.id, beside: blank.id))
        let dropped = state.drop(d.id, beside: blank.id, side: .after)
        #expect(dropped)
        #expect(listed(state) == ["<D|A|B|C>"])
        #expect(state.tab(blank.id) == nil)
        #expect(state.activeTabID == d.id)
    }

    @Test func aBlankTabOfItsOwnHasNoPageToSplitWith() {
        var (state, a, _, _, _) = home()
        let blank = state.openTab(url: nil, now: t0 + 4 * hour)
        #expect(!state.canDrop(a.id, beside: blank.id))
        #expect(state.canDrop(blank.id, beside: a.id), "it can still go beside a page")
    }

    @Test func deletingASpaceDropsItsSplits() throws {
        var state = BrowserState()
        let work = state.addSpace(name: "Work", now: t0)
        let a = state.openTab(url: url("https://a.example"), title: "A", inSpace: work.id, now: t0)
        let b = state.openTab(url: url("https://b.example"), title: "B", inSpace: work.id, now: t0 + hour)
        let made = state.split(a.id, with: b.id)
        let split = try #require(made)
        state.setPaneFractions(split.id, [0.3, 0.7])
        let deleted = state.deleteSpace(work.id, now: t0 + 2 * hour)
        #expect(deleted)
        #expect(state.splits.isEmpty)
        #expect(state.paneFractions.isEmpty)
    }

    @Test func aClosedPaneReopensAsATabOfItsOwn() throws {
        var (state, a, b, c, _) = home()
        state.split(a.id, with: b.id)
        state.split(b.id, with: c.id)
        state.close(tabID: c.id, now: t0 + 4 * hour)
        let r1 = state.reopenClosedTab(now: t0 + 5 * hour)
        let reopened = try #require(r1)
        #expect(reopened.splitID == nil)
        #expect(state.tabs(inSplit: try #require(state.tab(a.id)?.splitID)).map(\.title) == ["A", "B"])

        // Its split gone since: no dangling split either.
        state.close(tabID: b.id, now: t0 + 6 * hour)
        #expect(state.splits.isEmpty)
        let r2 = state.reopenClosedTab(now: t0 + 7 * hour)
        #expect(try #require(r2).splitID == nil)
        #expect(state.splits.isEmpty)
    }

    @Test func aSplitDragsAsOneRow() throws {
        var (state, a, b, c, d) = home()
        let r15 = state.split(a.id, with: b.id)
        let split = try #require(r15)
        #expect(listed(state) == ["D", "C", "<A|B>"])
        let r16 = state.drop(.split(split.id), at: .tabs(before: d.id))
        #expect(r16)
        #expect(listed(state) == ["<A|B>", "D", "C"])
        let r17 = state.drop(.tab(c.id), at: .tabs(before: split.id))
        #expect(r17)
        #expect(listed(state) == ["C", "<A|B>", "D"])
        #expect(!state.canDrop(.split(split.id), at: .pinnedList(before: nil)))
        #expect(!state.canDrop(.tab(c.id), at: .tabs(before: a.id)), "a split's tab isn't a place: its split is")

        // A pane dragged out of its row leaves the split.
        let r18 = state.drop(.tab(a.id), at: .tabs(before: nil))
        #expect(r18)
        #expect(state.splits.isEmpty)
        #expect(listed(state) == ["C", "B", "D", "A"])
    }

    @Test func theLayoutOffersASplitOverTheMiddleOfARowOnThePointersSide() {
        let first = UUID(), second = UUID(), dragged = UUID()
        let rows: [(row: SidebarDropRow, frame: CGRect)] = [
            (.newTab, CGRect(x: 0, y: 0, width: 200, height: 30)),
            (.listed(first, isFolder: false, isOpen: false), CGRect(x: 0, y: 30, width: 200, height: 30)),
            (.listed(second, isFolder: false, isOpen: false), CGRect(x: 0, y: 60, width: 200, height: 30)),
        ]
        let left = SidebarDropLayout.plan(at: CGPoint(x: 50, y: 45), rows: rows, dragging: .tab(dragged), indent: 20,
                                          canSplitOnto: { id, _ in id == first })
        #expect(left?.drop == .split(with: first, side: .before))
        #expect(left?.indicator == .splitSlot)
        let right = SidebarDropLayout.plan(at: CGPoint(x: 150, y: 45), rows: rows, dragging: .tab(dragged), indent: 20,
                                           canSplitOnto: { id, _ in id == first })
        #expect(right?.drop == .split(with: first, side: .after))
        let top = SidebarDropLayout.plan(at: CGPoint(x: 50, y: 33), rows: rows, dragging: .tab(dragged), indent: 20,
                                         canSplitOnto: { _, _ in true })
        #expect(top?.drop == .tabs(before: first))
        let refused = SidebarDropLayout.plan(at: CGPoint(x: 50, y: 68), rows: rows, dragging: .tab(dragged), indent: 20,
                                             canSplitOnto: { id, _ in id == first })
        #expect(refused?.drop == .tabs(before: second), "no split there: before or after, by the half")
    }

    @Test func droppingOnASideOfATabOrSplitPutsThePaneThere() throws {
        var (state, a, b, c, d) = home()
        let r1 = state.drop(.tab(a.id), at: .split(with: c.id, side: .before))
        #expect(r1)
        #expect(listed(state) == ["D", "<A|C>", "B"])
        let split = try #require(state.tab(c.id)?.splitID)
        // Onto the split's left half: before its first pane.
        let r2 = state.drop(.tab(d.id), at: .split(with: split, side: .before))
        #expect(r2)
        #expect(listed(state) == ["<D|A|C>", "B"])
        let r3 = state.drop(.tab(b.id), at: .split(with: split, side: .after))
        #expect(r3)
        #expect(listed(state) == ["<D|A|C|B>"])
    }
}
