import Foundation
import Testing
@testable import CormorantCore

/// ⌃Tab: the active Space's recent tabs, the one in front first (`BrowserState.tabSwitcherTabs`,
/// `TabSwitcherList`).
@Suite struct TabSwitcherTests {
    /// Tabs opened one an hour apart, each put in front as it opens: the last is in front.
    private func opened(_ count: Int, in state: inout BrowserState, from start: Date = t0) -> [UUID] {
        (0..<count).map { state.openTab(url: url("https://\($0).example"), now: start + Double($0) * hour).id }
    }

    @Test func theTabInFrontFirstThenTheWayYouCameAtMostFive() {
        var state = BrowserState()
        let tabs = opened(7, in: &state)
        // Back to the third: it's in front, and the last one shown is next.
        state.activate(tabID: tabs[2], now: t0 + 8 * hour)
        #expect(state.tabSwitcherTabs() == [tabs[2], tabs[6], tabs[5], tabs[4], tabs[3]])
    }

    @Test func onlyTheActiveSpacesTabsIncognitoIncluded() {
        var state = BrowserState()
        let home = opened(2, in: &state)
        let work = state.addSpace(name: "Work")
        state.switchToSpace(work.id, now: t0 + 3 * hour)
        let workTab = state.openTab(url: url("https://work.example"), now: t0 + 4 * hour)
        #expect(state.tabSwitcherTabs() == [workTab.id])

        state.switchToSpace(Space.defaultID, now: t0 + 5 * hour)
        #expect(state.tabSwitcherTabs() == [home[1], home[0]])

        let incognito = state.openIncognitoTab(url: url("https://private.example"), now: t0 + 6 * hour)
        #expect(state.activeSpaceID == Space.incognitoID)
        #expect(state.tabSwitcherTabs() == [incognito.id])
        state.switchToSpace(Space.defaultID, now: t0 + 7 * hour)
        #expect(!state.tabSwitcherTabs().contains(incognito.id))
    }

    @Test func tabsNeverPutInFrontHereComeAfterTheRecentOnes() {
        var state = BrowserState()
        let shown = opened(2, in: &state)
        // Opened in the background, the later one viewed more recently (as another device would).
        let viewed = state.openTab(url: url("https://viewed.example"), activate: false, now: t0 + 3 * hour)
        let other = state.openTab(url: url("https://other.example"), activate: false, now: t0 + 4 * hour)
        // The one opened first was viewed since (as on another device): most recently viewed first.
        state.markViewed(tabID: viewed.id, now: t0 + 5 * hour)
        #expect(state.tabSwitcherTabs() == [shown[1], shown[0], viewed.id, other.id])
    }

    @Test func aMovedTabCountsFromWhenItWasPutInFrontHere() throws {
        var state = BrowserState()
        let home = opened(2, in: &state)
        let work = state.addSpace(name: "Work")
        state.switchToSpace(work.id, now: t0 + 3 * hour)
        let earlier = state.openTab(url: url("https://earlier.example"), now: t0 + 4 * hour)
        let left = state.openTab(url: url("https://work.example"), now: t0 + 5 * hour)
        // Home's tab, put in front there after both Work tabs, moves to Work: it comes after the tabs
        // put in front in Work, not ahead of them.
        state.switchToSpace(Space.defaultID, now: t0 + 6 * hour)
        state.activate(tabID: home[1], now: t0 + 7 * hour)
        try #require(state.moveTab(home[1], toSpace: work.id, now: t0 + 8 * hour) != nil)
        state.switchToSpace(work.id, now: t0 + 9 * hour)
        #expect(state.activeTabID == left.id)
        #expect(state.tabSwitcherTabs() == [left.id, earlier.id, home[1]])
        // Once put in front here, it's where it was put in front.
        state.activate(tabID: home[1], now: t0 + 10 * hour)
        state.activate(tabID: left.id, now: t0 + 11 * hour)
        #expect(state.tabSwitcherTabs() == [left.id, home[1], earlier.id])
    }

    @Test func aClosedPinAndAPagelessTabAreLeftOut() throws {
        var state = BrowserState()
        let tabs = opened(2, in: &state)
        let pin = state.openTab(url: url("https://pin.example"), now: t0 + 3 * hour)
        let pinned = state.pin(tabID: pin.id)
        try #require(pinned)
        state.close(tabID: pin.id, now: t0 + 4 * hour)
        _ = state.openTab(url: nil, activate: false, now: t0 + 5 * hour)
        #expect(state.tabSwitcherTabs() == [tabs[1], tabs[0]])
        // A pin opened is listed like any tab.
        let fresh = try #require(state.pinnedTabs(inSpace: Space.defaultID).first)
        state.activate(tabID: fresh.id, now: t0 + 6 * hour)
        #expect(state.tabSwitcherTabs() == [fresh.id, tabs[1], tabs[0]])
    }

    @Test func theSpacesEmptyTabHasNoCard() {
        var state = BrowserState()
        let tabs = opened(2, in: &state)
        state.close(tabID: tabs[1], now: t0 + 3 * hour)
        state.close(tabID: tabs[0], now: t0 + 4 * hour)
        #expect(state.activeTabID == nil)
        let behind = state.openTab(url: url("https://behind.example"), activate: false, now: t0 + 5 * hour)
        #expect(state.tabSwitcherTabs() == [behind.id])
        let list = TabSwitcherList(state: state, backwards: false)
        #expect(list?.startsWithCurrent == false)
        #expect(list?.selectedTabID == behind.id)
    }

    // MARK: Choosing

    @Test func nowhereToGoIsNoList() {
        let tab = UUID()
        #expect(TabSwitcherList(tabIDs: [], current: nil, backwards: false) == nil)
        #expect(TabSwitcherList(tabIDs: [tab], current: tab, backwards: false) == nil)
        #expect(TabSwitcherList(tabIDs: [tab], current: tab, backwards: true) == nil)
        #expect(TabSwitcherList(tabIDs: [tab], current: nil, backwards: false)?.selectedTabID == tab)
    }

    @Test func forwardChoosesTheTabBeforeBackwardsTheLast() throws {
        let tabs = (0..<4).map { _ in UUID() }
        let forward = try #require(TabSwitcherList(tabIDs: tabs, current: tabs[0], backwards: false))
        #expect(forward.selectedTabID == tabs[1])
        let backwards = try #require(TabSwitcherList(tabIDs: tabs, current: tabs[0], backwards: true))
        #expect(backwards.selectedTabID == tabs[3])
    }

    @Test func steppingGoesRoundBothWays() throws {
        let tabs = (0..<3).map { _ in UUID() }
        var list = try #require(TabSwitcherList(tabIDs: tabs, current: tabs[0], backwards: false))
        list.step(backwards: false)
        #expect(list.selectedTabID == tabs[2])
        list.step(backwards: false)
        // Round to the tab in front: letting go there stays put.
        #expect(list.selectedTabID == tabs[0])
        list.step(backwards: true)
        #expect(list.selectedTabID == tabs[2])
        list.select(tabs[1])
        #expect(list.selectedTabID == tabs[1])
        list.select(UUID())
        #expect(list.selectedTabID == tabs[1])
    }
}
