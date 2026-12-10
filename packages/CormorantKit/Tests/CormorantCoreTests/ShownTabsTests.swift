import Foundation
import Testing
@testable import CormorantCore

/// Which tab is in front after the one there goes: the tabs put in front on this device, latest first
/// (`BrowserState.recentTabs`, `tabToShow(inSpace:excluding:)`).
@Suite struct ShownTabsTests {
    @Test func closingPinsOneAfterAnotherGoesBackTheWayYouCame() throws {
        var state = BrowserState()
        let tab = state.openTab(url: url("https://t.example"), now: t0)
        var pins: [Tab] = []
        for (index, name) in ["one", "two", "three"].enumerated() {
            let pin = state.openTab(url: url("https://\(name).example"), now: t0 + Double(index + 1) * hour)
            state.pin(tabID: pin.id)
            pins.append(pin)
        }
        #expect(state.activeTabID == pins[2].id)

        state.close(tabID: pins[2].id, now: t0 + 4 * hour)
        #expect(state.activeTabID == pins[1].id)
        // Not back to the pin just closed, whose fresh tab keeps its last view.
        state.close(tabID: pins[1].id, now: t0 + 5 * hour)
        #expect(state.activeTabID == pins[0].id)
        state.close(tabID: pins[0].id, now: t0 + 6 * hour)
        #expect(state.activeTabID == tab.id)
        // The closed pins stay closed: nothing is shown once the last tab goes.
        state.close(tabID: tab.id, now: t0 + 7 * hour)
        #expect(state.activeTabID == nil)
        #expect(state.pinnedTabs(inSpace: Space.defaultID).count == 3)
    }

    @Test func aClosedPinShownAgainIsInTheListAgain() throws {
        var state = BrowserState()
        let tab = state.openTab(url: url("https://t.example"), now: t0)
        let pin = state.openTab(url: url("https://p.example"), now: t0 + hour)
        state.pin(tabID: pin.id)
        state.close(tabID: pin.id, now: t0 + 2 * hour)
        #expect(state.activeTabID == tab.id)
        let fresh = try #require(state.pinnedTabs(inSpace: Space.defaultID).first)
        state.activate(tabID: fresh.id, now: t0 + 3 * hour)
        state.close(tabID: tab.id, now: t0 + 4 * hour)
        state.activate(tabID: fresh.id, now: t0 + 5 * hour)
        #expect(state.tabAfterArchiving(fresh.id) == nil)
        let other = state.openTab(url: url("https://o.example"), now: t0 + 6 * hour)
        #expect(state.tabAfterArchiving(other.id) == fresh.id)
    }

    @Test func closingGoesBackToTheTabShownBeforeNotOneOpenedBehindIt() {
        var state = BrowserState()
        let first = state.openTab(url: url("https://first.example"), now: t0)
        let current = state.openTab(url: url("https://current.example"), now: t0 + hour)
        // Opened in the background later, and viewed on another device later still (sync brings that).
        let behind = state.openTab(url: url("https://behind.example"), under: current.id, activate: false, now: t0 + 2 * hour)
        state.markViewed(tabID: first.id, now: t0 - hour)
        state.markViewed(tabID: behind.id, now: t0 + 3 * hour)

        state.close(tabID: current.id, now: t0 + 4 * hour)
        #expect(state.activeTabID == first.id)
        // Nothing you had open is left: the empty tab, not the one never looked at here.
        state.close(tabID: first.id, now: t0 + 5 * hour)
        #expect(state.activeTabID == nil)
        state.switchToSpace(state.addSpace(name: "Work").id, now: t0 + 6 * hour)
        state.switchToSpace(Space.defaultID, now: t0 + 7 * hour)
        #expect(state.activeTabID == nil)
        #expect(state.tab(behind.id) != nil)
    }

    @Test func switchingSpacesFindsTheTabYouLeftThere() throws {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        let left = state.openTab(url: url("https://left.example"), now: t0)
        let newer = state.openTab(url: url("https://newer.example"), activate: false, now: t0 + hour)
        state.switchToSpace(work.id, now: t0 + 2 * hour)
        // Another device viewed `newer` since.
        state.markViewed(tabID: newer.id, now: t0 + 3 * hour)
        state.switchToSpace(Space.defaultID, now: t0 + 4 * hour)
        #expect(state.activeTabID == left.id)
    }

    @Test func aSpaceNothingWasShownInHereShowsItsLatestTabButNotAPin() throws {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        state.openTab(url: url("https://home.example"), now: t0)
        // Opened there in the background (Open in Space), or arrived from another device.
        let pin = state.openTab(url: url("https://pin.example"), inSpace: work.id, activate: false, now: t0 + 3 * hour)
        state.pin(tabID: pin.id)
        let older = state.openTab(url: url("https://older.example"), inSpace: work.id, activate: false, now: t0 + hour)
        let latest = state.openTab(url: url("https://latest.example"), inSpace: work.id, activate: false, now: t0 + 2 * hour)
        #expect(state.tabToShow(onSwitchingTo: work.id) == latest.id)
        state.switchToSpace(work.id, now: t0 + 4 * hour)
        #expect(state.activeTabID == latest.id)
        // From then on it's the Space's list: closing goes back only to tabs shown here.
        state.close(tabID: latest.id, now: t0 + 5 * hour)
        #expect(state.activeTabID == nil)
        state.switchToSpace(Space.defaultID, now: t0 + 6 * hour)
        state.switchToSpace(work.id, now: t0 + 7 * hour)
        #expect(state.activeTabID == nil)
        #expect(state.tab(older.id) != nil)
    }

    @Test func aSpaceOfClosedPinsShowsNoTab() {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        state.openTab(url: url("https://home.example"), now: t0)
        state.switchToSpace(work.id, now: t0 + hour)
        let pin = state.openTab(url: url("https://pin.example"), now: t0 + 2 * hour)
        state.pin(tabID: pin.id)
        state.close(tabID: pin.id, now: t0 + 3 * hour)
        #expect(state.activeTabID == nil)
        state.switchToSpace(Space.defaultID, now: t0 + 4 * hour)
        state.switchToSpace(work.id, now: t0 + 5 * hour)
        #expect(state.activeTabID == nil)
    }

    @Test func theListIsSavedWithoutIncognito() throws {
        var state = BrowserState()
        let a = state.openTab(url: url("https://a.example"), now: t0)
        let b = state.openTab(url: url("https://b.example"), now: t0 + hour)
        let gone = state.openTab(url: url("https://gone.example"), now: t0 + 2 * hour)
        state.archive(tabID: gone.id, now: t0 + 3 * hour)
        state.activate(tabID: a.id, now: t0 + 4 * hour)
        state.openIncognitoTab(url: url("https://secret.example"), now: t0 + 5 * hour)

        let decoded = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(state))
        let home = Space.defaultID
        #expect(decoded.recentTabs == [ShownTab(tabID: a.id, spaceID: home), ShownTab(tabID: b.id, spaceID: home),
                                       ShownTab(tabID: gone.id, spaceID: home)])
        #expect(decoded.activeTabID == a.id)
    }

    @Test func aFileFromBeforeTheListStartsFromTheTabsItShowsWereViewed() throws {
        var state = BrowserState()
        let a = state.openTab(url: url("https://a.example"), now: t0)
        let b = state.openTab(url: url("https://b.example"), now: t0 + hour)
        let behind = state.openTab(url: url("https://behind.example"), activate: false, now: t0 + 2 * hour)
        state.markViewed(tabID: a.id, now: t0 + 30 * 60)
        state.markViewed(tabID: b.id, now: t0 + 3 * hour)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object["recentTabs"] = nil
        let decoded = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: object))
        let home = Space.defaultID
        #expect(decoded.recentTabs == [ShownTab(tabID: b.id, spaceID: home), ShownTab(tabID: a.id, spaceID: home)])
        #expect(decoded.tabAfterArchiving(b.id) == a.id)
        #expect(decoded.tabAfterArchiving(a.id) == b.id)
        #expect(!decoded.recentTabs.contains { $0.tabID == behind.id })
    }

    @Test func anEmptyListIsSavedAndNotSeededAgain() throws {
        var state = BrowserState()
        let tab = state.openTab(url: url("https://a.example"), now: t0)
        state.markViewed(tabID: tab.id, now: t0 + hour)
        state.recentTabs = []
        state.activeTabID = nil
        let decoded = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(state))
        #expect(decoded.recentTabs.isEmpty)
    }

    @Test func aSpaceLeftOnAPinInAnOlderBuildsFileShowsThatPin() throws {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        state.openTab(url: url("https://home.example"), now: t0)
        state.switchToSpace(work.id, now: t0 + hour)
        state.openTab(url: url("https://other.example"), now: t0 + hour)
        let mail = state.openTab(url: url("https://mail.example"), now: t0 + 2 * hour)
        state.pin(tabID: mail.id)
        state.switchToSpace(Space.defaultID, now: t0 + 3 * hour)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object["recentTabs"] = nil
        var decoded = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: object))
        decoded.switchToSpace(work.id, now: t0 + 4 * hour)
        #expect(decoded.activeTabID == mail.id)
    }

    @Test func aSpaceLeftOnAPinStillShowsItAfterManyTabsElsewhere() {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        state.switchToSpace(work.id, now: t0)
        let mail = state.openTab(url: url("https://mail.example"), now: t0)
        state.pin(tabID: mail.id)
        state.switchToSpace(Space.defaultID, now: t0 + hour)
        for index in 0..<(BrowserState.recentTabLimit + 50) {
            let tab = state.openTab(url: url("https://\(index).example"), now: t0 + hour)
            state.close(tabID: tab.id, now: t0 + hour)
        }
        state.switchToSpace(work.id, now: t0 + 2 * hour)
        #expect(state.activeTabID == mail.id)
        #expect(state.recentTabs.count <= BrowserState.recentTabLimit)
    }

    @Test func aSpaceLeftOnItsEmptyTabStaysOnItAfterManyTabsElsewhere() {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        state.switchToSpace(work.id, now: t0)
        let gone = state.openTab(url: url("https://gone.example"), now: t0)
        state.close(tabID: gone.id, now: t0)
        state.openTab(url: url("https://behind.example"), inSpace: work.id, activate: false, now: t0 + hour)
        state.switchToSpace(Space.defaultID, now: t0 + hour)
        for index in 0..<(BrowserState.recentTabLimit + 50) {
            let tab = state.openTab(url: url("https://\(index).example"), now: t0 + hour)
            state.close(tabID: tab.id, now: t0 + hour)
        }
        state.switchToSpace(work.id, now: t0 + 2 * hour)
        #expect(state.activeTabID == nil)
        #expect(state.recentTabs.count <= BrowserState.recentTabLimit)
    }

    @Test func aPinClosedInAnOlderBuildsFileIsntListedUnlessInFront() throws {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        let tab = state.openTab(url: url("https://t.example"), now: t0)
        let closedPin = state.openTab(url: url("https://closed.example"), now: t0 + hour)
        state.pin(tabID: closedPin.id)
        state.switchToSpace(work.id, now: t0 + 2 * hour)
        let leftOn = state.openTab(url: url("https://left.example"), now: t0 + 3 * hour)
        state.pin(tabID: leftOn.id)
        state.switchToSpace(Space.defaultID, now: t0 + 4 * hour)
        state.activate(tabID: closedPin.id, now: t0 + 5 * hour)
        // An older build closed both, keeping the pin's last view, and was left on the empty tab.
        state.close(tabID: tab.id, now: t0 + 6 * hour)
        state.activeTabID = nil
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object["recentTabs"] = nil
        let decoded = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.tabToShow(inSpace: Space.defaultID) == nil)
        #expect(decoded.tabToShow(onSwitchingTo: work.id) == leftOn.id)
    }

    @Test func aClosedPinStaysClosedAfterARelaunch() throws {
        let work = Space(name: "Work")
        var state = BrowserState(spaces: [.default, work])
        state.switchToSpace(work.id, now: t0)
        let pin = state.openTab(url: url("https://pin.example"), now: t0)
        state.pin(tabID: pin.id)
        state.close(tabID: pin.id, now: t0 + hour)
        state.switchToSpace(Space.defaultID, now: t0 + 2 * hour)
        var decoded = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(state))
        decoded.switchToSpace(work.id, now: t0 + 3 * hour)
        #expect(decoded.activeTabID == nil)
    }

    @Test func backToPinnedPageKeepsThePinsPlace() throws {
        var state = BrowserState()
        let a = state.openTab(url: url("https://a.example"), now: t0)
        state.pin(tabID: a.id)
        let b = state.openTab(url: url("https://b.example"), now: t0 + hour)
        state.pin(tabID: b.id)
        let reset = state.resetPin(a.id)
        let fresh = try #require(reset)
        #expect(state.activeTabID == b.id)
        state.close(tabID: b.id, now: t0 + 2 * hour)
        #expect(state.activeTabID == fresh.id)
    }

    @Test func closingAFolderAndUndoingItKeepsTheOrderItsTabsWereShownIn() throws {
        var state = BrowserState()
        let outside = state.openTab(url: url("https://o.example"), now: t0)
        let f1 = state.openTab(url: url("https://f1.example"), now: t0 + hour)
        let f2 = state.openTab(url: url("https://f2.example"), now: t0 + 2 * hour)
        let made = state.newFolder(with: f1.id, now: t0 + 2 * hour)
        let folder = try #require(made)
        state.addToFolder(f2.id, folder.id, now: t0 + 2 * hour)
        state.activate(tabID: outside.id, now: t0 + 3 * hour)
        state.activate(tabID: f2.id, now: t0 + 4 * hour)
        state.activate(tabID: f1.id, now: t0 + 5 * hour)

        let closing = state.closeFolder(folder.id, now: t0 + 6 * hour)
        let closed = try #require(closing)
        #expect(state.activeTabID == outside.id)
        state.undoCloseFolder(closed)
        #expect(state.activeTabID == f1.id)
        #expect(state.tabAfterArchiving(f1.id) == f2.id)
    }
}
