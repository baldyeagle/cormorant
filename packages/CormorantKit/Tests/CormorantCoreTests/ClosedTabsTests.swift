import Foundation
import Testing
@testable import CormorantCore

/// Reopen Closed Tab: the tabs closed on this device, brought back as they were, last closed first
/// (`BrowserState.closedTabs`, `reopenClosedTab(now:)`).
@Suite struct ClosedTabsTests {
    @Test func reopeningBringsBackTheSameTabInItsPlaceLastClosedFirst() throws {
        var state = BrowserState()
        let a = state.openTab(url: url("https://a.example"), now: t0)
        let b = state.openTab(url: url("https://b.example"), now: t0 + hour)
        let c = state.openTab(url: url("https://c.example"), now: t0 + 2 * hour)
        state.close(tabID: b.id, now: t0 + 3 * hour)
        state.close(tabID: c.id, now: t0 + 4 * hour)
        #expect(state.archived.map(\.id) == [b.id, c.id])
        #expect(state.canReopenClosedTab(now: t0 + 5 * hour))

        let reopening = state.reopenClosedTab(now: t0 + 5 * hour)
        let reopened = try #require(reopening)
        #expect(reopened.id == c.id && reopened.url == c.url)
        #expect(state.activeTabID == c.id)
        #expect(state.archived.map(\.id) == [b.id])
        state.reopenClosedTab(now: t0 + 6 * hour)
        #expect(state.tabs.map(\.id) == [a.id, b.id, c.id], "not back in its place")
        #expect(state.activeTabID == b.id)
        #expect(state.archived.isEmpty)
        #expect(!state.canReopenClosedTab(now: t0 + 6 * hour))
        #expect(state.reopenClosedTab(now: t0 + 6 * hour) == nil)
    }

    @Test func pinsIncognitoBlankAndFileTabsAreNeverReopened() {
        var state = BrowserState()
        let home = state.openTab(url: url("https://home.example"), now: t0)
        let pin = state.openTab(url: url("https://pin.example"), now: t0 + hour)
        state.pin(tabID: pin.id)
        state.close(tabID: pin.id, now: t0 + 2 * hour)
        let blank = state.openTab(url: nil, now: t0 + 3 * hour)
        state.close(tabID: blank.id, now: t0 + 4 * hour)
        let secret = state.openIncognitoTab(url: url("https://secret.example"), now: t0 + 5 * hour)
        state.close(tabID: secret.id, now: t0 + 6 * hour)
        let file = state.openTab(url: URL(filePath: "/Users/me/page.html"), now: t0 + 6 * hour)
        state.close(tabID: file.id, now: t0 + 6 * hour)
        #expect(state.closedTabs.isEmpty)
        #expect(state.reopenClosedTab(now: t0 + 7 * hour) == nil)
        #expect(state.tab(home.id) != nil)
    }

    @Test func aTabNoLongerInTheArchiveOrTooOldIsSkipped() throws {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        let old = state.openTab(url: url("https://old.example"), now: t0)
        state.close(tabID: old.id, now: t0)
        let restored = state.openTab(url: url("https://restored.example"), now: t0 + hour)
        state.close(tabID: restored.id, now: t0 + hour)
        let deleted = state.openTab(url: url("https://deleted.example"), now: t0 + hour)
        state.close(tabID: deleted.id, now: t0 + hour)
        let synced = state.openTab(url: url("https://synced.example"), now: t0 + hour)
        state.close(tabID: synced.id, now: t0 + hour)

        state.deleteArchived(deleted.id)
        _ = state.restore(archivedID: restored.id, now: t0 + 2 * hour)
        // Another device emptied the archive's entry for it.
        var shared = state.shared
        shared.archived.removeAll { $0.id == synced.id }
        state.setShared(shared)
        #expect(state.closedTabs.map(\.tab.id) == [old.id], "kept a tab another device took out of the archive")
        // Still in the archive, one closed before them comes back.
        let fresh = state.openTab(url: url("https://fresh.example"), now: t0 + 3 * hour)
        state.close(tabID: fresh.id, now: t0 + 3 * hour)
        state.archived.removeAll { $0.id == fresh.id }
        #expect(state.reopenClosedTab(now: t0 + 4 * hour)?.id == old.id)
        state.close(tabID: old.id, now: t0 + 5 * hour)

        let later = t0 + BrowserState.closedTabLifetime + 6 * hour
        #expect(state.canReopenClosedTab(now: t0 + 6 * hour))
        #expect(!state.canReopenClosedTab(now: later))
        state.pruneClosedTabs(now: later)
        #expect(state.closedTabs.isEmpty, "a tab too old to reopen was kept")
        #expect(state.reopenClosedTab(now: later) == nil)
        #expect(state.archived.contains { $0.id == old.id }, "the archive kept it")
    }

    @Test func aTabThatEmptiedItsFolderComesBackInIt() throws {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        let inside = state.openTab(url: url("https://inside.example"), now: t0 + hour)
        let made = state.newFolder(with: inside.id, now: t0 + hour)
        let folder = try #require(made)
        state.close(tabID: inside.id, now: t0 + 2 * hour)
        #expect(state.folder(folder.id) == nil)

        state.reopenClosedTab(now: t0 + 3 * hour)
        #expect(state.folder(folder.id) != nil)
        #expect(state.tab(inside.id)?.folderID == folder.id)
    }

    @Test func aLiveFolderRowsTabComesBackAsTheRowsUnlessTheRowHasAnotherOrTheFolderIsGone() throws {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        let live = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID, now: t0)
        let pr = state.openTab(url: url("https://github.com/octo/app/pull/1"), now: t0 + hour)
        state.adopt(pr.id, intoLiveFolder: live.id, item: "PR_1")
        state.close(tabID: pr.id, now: t0 + 2 * hour)
        state.reopenClosedTab(now: t0 + 3 * hour)
        #expect(state.liveFolderTab(live.id, item: "PR_1")?.id == pr.id, "not back in its row")
        #expect(state.activeTabID == pr.id)

        // The row opened another tab while this one was closed: this one comes back a tab of its own.
        state.close(tabID: pr.id, now: t0 + 4 * hour)
        let again = state.openTab(url: url("https://github.com/octo/app/pull/1"), now: t0 + 5 * hour)
        state.adopt(again.id, intoLiveFolder: live.id, item: "PR_1")
        state.reopenClosedTab(now: t0 + 6 * hour)
        #expect(state.tab(pr.id)?.isInLiveFolder == false)
        #expect(state.liveFolderTab(live.id, item: "PR_1")?.id == again.id)

        // Its live folder deleted since: a tab of its own.
        state.close(tabID: again.id, now: t0 + 7 * hour)
        state.removeLiveFolder(live.id)
        state.reopenClosedTab(now: t0 + 8 * hour)
        #expect(state.tab(again.id)?.isInLiveFolder == false)
    }

    /// Another device's GitHub folder, older than this one's, turned up while the row's tab was closed:
    /// the folders become the older one, and the tab comes back in its row there.
    @Test func aLiveFolderRowsTabComesBackInTheFolderItsFolderBecame() throws {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        let mine = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID, now: t0 + hour)
        let pr = state.openTab(url: url("https://github.com/octo/app/pull/1"), now: t0 + hour)
        state.adopt(pr.id, intoLiveFolder: mine.id, item: "PR_1")
        state.close(tabID: pr.id, now: t0 + 2 * hour)
        var shared = state.shared
        let older = LiveFolder(spaceID: Space.defaultID, name: "PRs", source: .gitHub(.default), createdAt: t0)
        shared.liveFolders.append(older)
        state.setShared(shared)
        #expect(state.liveFolders.map(\.id) == [older.id])

        state.reopenClosedTab(now: t0 + 3 * hour)
        #expect(state.liveFolderTab(older.id, item: "PR_1")?.id == pr.id)
    }

    @Test func aTabWhoseSpaceIsGoneComesBackInTheActiveOne() throws {
        let trip = Space(name: "Trip")
        var state = BrowserState(spaces: [.default, trip])
        state.openTab(url: url("https://home.example"), now: t0)
        state.switchToSpace(trip.id, now: t0)
        let tab = state.openTab(url: url("https://trip.example"), now: t0 + hour)
        state.close(tabID: tab.id, now: t0 + 2 * hour)
        state.switchToSpace(Space.defaultID, now: t0 + 3 * hour)
        state.deleteSpace(trip.id, now: t0 + 4 * hour)

        let reopening = state.reopenClosedTab(now: t0 + 5 * hour)
        let reopened = try #require(reopening)
        #expect(reopened.id == tab.id && reopened.spaceID == Space.defaultID)
        #expect(state.activeTabID == tab.id)
    }

    @Test func atMostTheLimitAreKept() {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        var closed: [UUID] = []
        for index in 0..<(BrowserState.closedTabLimit + 5) {
            let tab = state.openTab(url: url("https://\(index).example"), now: t0)
            state.close(tabID: tab.id, now: t0)
            closed.append(tab.id)
        }
        #expect(state.closedTabs.map(\.tab.id) == Array(closed.suffix(BrowserState.closedTabLimit)))
    }

    @Test func theyAreSavedButNeverShared() throws {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        let tab = state.openTab(url: url("https://a.example"), now: t0 + hour)
        state.close(tabID: tab.id, now: t0 + 2 * hour)
        let decoded = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(state))
        #expect(decoded.closedTabs == state.closedTabs)
        #expect(decoded == state)

        // Another device's state replacing the shared part leaves them be.
        var other = BrowserState()
        other.setShared(state.shared)
        #expect(other.closedTabs.isEmpty)
        state.setShared(other.shared)
        #expect(state.closedTabs.map(\.tab.id) == [tab.id])
    }

    @Test func clearingHistoryOrDeletingTheProfileForgetsThem() throws {
        let vialumi = Profile(name: "Vialumi")
        let work = Space(name: "Work", profileID: vialumi.id)
        var state = BrowserState(spaces: [.default, work], profiles: [.default, vialumi])
        state.openTab(url: url("https://home.example"), now: t0)
        let early = state.openTab(url: url("https://early.example"), now: t0)
        state.close(tabID: early.id, now: t0 + hour)
        let late = state.openTab(url: url("https://late.example"), now: t0 + 2 * hour)
        state.close(tabID: late.id, now: t0 + 3 * hour)
        state.forgetClosedTabs(since: t0 + 2 * hour)
        #expect(state.closedTabs.map(\.tab.id) == [early.id])
        state.forgetClosedTabs(since: nil)
        #expect(state.closedTabs.isEmpty)

        state.switchToSpace(work.id, now: t0 + 4 * hour)
        let worked = state.openTab(url: url("https://work.example"), now: t0 + 4 * hour)
        state.close(tabID: worked.id, now: t0 + 5 * hour)
        #expect(state.closedTabs.count == 1)
        // Its Space gone before the profile: still forgotten with it.
        state.switchToSpace(Space.defaultID, now: t0 + 6 * hour)
        state.deleteSpace(work.id, now: t0 + 6 * hour)
        state.deleteProfile(vialumi.id)
        #expect(state.closedTabs.isEmpty)

        let other = state.openTab(url: url("https://other.example"), now: t0 + 7 * hour)
        state.close(tabID: other.id, now: t0 + 8 * hour)
        state.clearArchive()
        #expect(state.closedTabs.isEmpty)
    }

    @Test func aProfileDeletedOnAnotherDeviceForgetsThem() {
        let vialumi = Profile(name: "Vialumi")
        let work = Space(name: "Work", profileID: vialumi.id)
        var state = BrowserState(spaces: [.default, work], profiles: [.default, vialumi])
        state.openTab(url: url("https://home.example"), now: t0)
        let home = state.openTab(url: url("https://home2.example"), now: t0)
        state.close(tabID: home.id, now: t0 + hour)
        state.switchToSpace(work.id, now: t0 + 2 * hour)
        let worked = state.openTab(url: url("https://work.example"), now: t0 + 2 * hour)
        state.close(tabID: worked.id, now: t0 + 3 * hour)
        #expect(state.closedTabs.count == 2)

        // The other device deleted the profile; its Space moved to the default one.
        var other = state
        other.switchToSpace(Space.defaultID, now: t0 + 4 * hour)
        other.deleteProfile(vialumi.id)
        state.setShared(other.shared)
        #expect(state.closedTabs.map(\.tab.id) == [home.id])
        #expect(state.profilesToErase.contains(vialumi.id))
    }

    @Test func aTabClosedInTheFutureCountsAsTooOld() {
        var state = BrowserState()
        state.openTab(url: url("https://home.example"), now: t0)
        let ahead = state.openTab(url: url("https://ahead.example"), now: t0)
        // Closed with the clock a day ahead, then set right.
        state.close(tabID: ahead.id, now: t0 + 24 * hour)
        #expect(!state.canReopenClosedTab(now: t0))
        state.pruneClosedTabs(now: t0)
        #expect(state.closedTabs.isEmpty)
    }
}
