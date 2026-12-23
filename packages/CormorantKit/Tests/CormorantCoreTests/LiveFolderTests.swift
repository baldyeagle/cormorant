import Foundation
import Testing
@testable import CormorantCore

@Suite struct SettingLevelTests {
    private let key = SettingKey("k", default: true, levels: [.everywhere, .device, .profile, .space])
    private let space = UUID(), profile = UUID()

    @Test func theMostSpecificLevelWins() {
        var layers = SettingLayers(space: (space, [:]), profile: (profile, [:]))
        #expect(layers.resolve(key) == ResolvedSetting(value: true, level: nil))
        layers.everywhere["k"] = .bool(false)
        #expect(layers.resolve(key) == ResolvedSetting(value: false, level: .everywhere))
        layers.device["k"] = .bool(true)
        #expect(layers.resolve(key) == ResolvedSetting(value: true, level: .device))
        layers.profile?.values["k"] = .bool(false)
        #expect(layers.resolve(key) == ResolvedSetting(value: false, level: .profile(profile)))
        layers.space?.values["k"] = .bool(true)
        #expect(layers.resolve(key) == ResolvedSetting(value: true, level: .space(space)))
        // What Reset at the Space would leave: the profile's.
        #expect(layers.resolve(key, below: .space(space)) == ResolvedSetting(value: false, level: .profile(profile)))
        #expect(layers.resolve(key, below: .device) == ResolvedSetting(value: false, level: .everywhere))
        #expect(layers.resolve(key, below: .everywhere) == ResolvedSetting(value: true, level: nil))
    }

    @Test func aLevelTheSettingCantBeSetAtIsSkipped() {
        let deviceOnly = SettingKey("d", default: true, levels: [.everywhere, .device])
        let layers = SettingLayers(space: (space, ["d": .bool(false)]), device: [:], everywhere: [:])
        #expect(layers.resolve(deviceOnly) == ResolvedSetting(value: true, level: nil))
        #expect(!layers.isSet(deviceOnly, at: .space(space)))
        #expect(!deviceOnly.canBeSet(at: .space(space)))
    }

    @Test func aValueOfAnotherTypeIsSkipped() {
        let layers = SettingLayers(device: ["k": .string("yes")], everywhere: ["k": .bool(false)])
        #expect(layers.resolve(key) == ResolvedSetting(value: false, level: .everywhere))
        #expect(!layers.isSet(key, at: .device))
    }

    @Test func valuesRoundTripAsPlainJSON() throws {
        let values: SettingValues = ["b": .bool(true), "i": .int(3), "s": .string("x")]
        let data = try JSONEncoder().encode(values)
        #expect(String(decoding: data, as: UTF8.self).contains("\"b\":true"))
        #expect(try JSONDecoder().decode(SettingValues.self, from: data) == values)
    }
}

@Suite struct LiveFolderTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func hidden(until: Date? = nil) -> HiddenPullRequest {
        HiddenPullRequest(id: "PR_a", until: until, headCommit: "sha1", lastReviewAt: t0, wasWaitingOnMyReview: false,
                          hiddenAt: t0)
    }

    @Test func aHideEndsOnItsTimeOrOnNewActivity() {
        let now = t0 + 60
        #expect(hidden().hides(headCommit: "sha1", lastReviewAt: t0, isWaitingOnMyReview: false, now: now))
        #expect(!hidden(until: now).hides(headCommit: "sha1", lastReviewAt: t0, isWaitingOnMyReview: false, now: now))
        #expect(!hidden().hides(headCommit: "sha2", lastReviewAt: t0, isWaitingOnMyReview: false, now: now), "new commits")
        #expect(!hidden().hides(headCommit: "sha1", lastReviewAt: t0 + 1, isWaitingOnMyReview: false, now: now), "a new review")
        #expect(!hidden().hides(headCommit: "sha1", lastReviewAt: t0, isWaitingOnMyReview: true, now: now), "asked for my review")
        #expect(hidden().hides(headCommit: nil, lastReviewAt: nil, isWaitingOnMyReview: false, now: now),
                "a field GitHub didn't send isn't a change")
    }

    @Test func hideDurations() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 21))!
        #expect(HideDuration.untilItChanges.until(from: evening, calendar: calendar) == nil)
        #expect(HideDuration.oneHour.until(from: evening, calendar: calendar) == evening + 3600)
        #expect(HideDuration.untilTomorrow.until(from: evening, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 12, day: 2)))
        #expect(HideDuration.oneWeek.until(from: evening, calendar: calendar) == evening + 7 * 86400)
    }

    @Test func aLiveFolderStaysInAnExistingSpace() throws {
        var state = BrowserState()
        let work = state.addSpace(name: "Work")
        let folder = state.addLiveFolder(name: "  ", source: .gitHub(.default), inSpace: work.id)
        #expect(folder.name == LiveFolder.defaultGitHubName)
        #expect(state.liveFolders(inSpace: work.id).map(\.id) == [folder.id])
        #expect(state.addLiveFolder(name: "X", source: .gitHub(.default), inSpace: Space.incognitoID).spaceID == Space.defaultID)

        state.updateLiveFolder(folder.id) { $0.spaceID = UUID(); $0.name = "" }
        #expect(state.liveFolder(folder.id)?.spaceID == work.id)
        #expect(state.liveFolder(folder.id)?.name == LiveFolder.defaultGitHubName)

        // A Space that's gone (deleted on another device) leaves its live folder in Home.
        var shared = state.shared
        shared.spaces.removeAll { $0.id == work.id }
        state.setShared(shared)
        #expect(state.liveFolder(folder.id)?.spaceID == Space.defaultID)
    }

    /// Two devices that each made the GitHub folder before hearing of the other's: what sync brings
    /// in goes through `setShared`, which keeps the older with both's hides.
    @Test func twoGitHubFoldersBecomeTheOlderWithBothsHides() {
        var state = BrowserState()
        let older = state.addLiveFolder(name: "Mac's", source: .gitHub(.default), inSpace: Space.defaultID, now: t0)
        var shared = state.shared
        let newer = LiveFolder(spaceID: Space.defaultID, name: "Phone's", source: .gitHub(.default),
                               hidden: [hidden()], createdAt: t0 + 5)
        shared.liveFolders.append(newer)
        state.setShared(shared)
        #expect(state.liveFolders.map(\.id) == [older.id])
        #expect(state.liveFolders.first?.hidden.map(\.id) == ["PR_a"])
    }

    /// This device's folder is the newer one and first in the list: its row's tab moves to the older.
    @Test func whenTheNewerGitHubFolderComesFirstItsRowsTabsMoveToTheOlder() {
        var state = BrowserState()
        let mine = state.addLiveFolder(name: "Mac's", source: .gitHub(.default), inSpace: Space.defaultID, now: t0 + 5)
        let tab = state.openTab(url: URL(string: "https://github.com/octo/app/pull/1")!)
        state.adopt(tab.id, intoLiveFolder: mine.id, item: "PR_1")
        var shared = state.shared
        let older = LiveFolder(spaceID: Space.defaultID, name: "Phone's", source: .gitHub(.default), createdAt: t0)
        shared.liveFolders.append(older)
        state.setShared(shared)
        #expect(state.liveFolders.map(\.id) == [older.id])
        #expect(state.liveFolderTab(older.id, item: "PR_1")?.id == tab.id)
    }

    @Test func hidingAgainReplacesTheOldHideAndUnhidingRemovesIt() {
        var state = BrowserState()
        let folder = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID)
        state.hide(hidden(), inLiveFolder: folder.id)
        state.hide(hidden(until: t0 + 5), inLiveFolder: folder.id)
        #expect(state.liveFolder(folder.id)?.hidden.map(\.until) == [t0 + 5])
        state.unhide("PR_a", inLiveFolder: folder.id)
        #expect(state.liveFolder(folder.id)?.hidden.isEmpty == true)
    }

    @Test func aStacksNameIsOutdatedOnlyByAPullRequestItWasntMadeFrom() {
        let a = StackName.fingerprint(number: 675, title: "feat: sizing and flight simulator workers")
        let b = StackName.fingerprint(number: 676, title: "feat(shall): analyses and runs")
        #expect(a == StackName.fingerprint(number: 675, title: "feat: sizing and flight simulator workers"), "the same every launch")
        #expect(a.count == 16)
        let name = StackName(id: StackName.id(repository: "vialumi/vialumi", number: 677), name: "Shall tools",
                             madeFrom: [a, b], namedAt: t0)
        #expect(name.id == "vialumi/vialumi#677")
        #expect(!name.isOutdated(by: [a, b]))
        #expect(!name.isOutdated(by: [b]), "one merged and gone from the folder")
        #expect(!name.isOutdated(by: []))
        #expect(name.isOutdated(by: [a, b, StackName.fingerprint(number: 678, title: "feat(shall): reports")]), "a new one")
        #expect(name.isOutdated(by: [a, StackName.fingerprint(number: 676, title: "feat(shall): analyses, runs and reports")]),
                "a title edited")
    }

    @Test func namingAStackAgainReplacesItsNameAndPruningDropsOnlyWhatItSays() {
        var state = BrowserState()
        let folder = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID)
        state.setStackName(StackName(id: "o/r#1", name: "One", madeFrom: ["x"], namedAt: t0), inLiveFolder: folder.id)
        state.setStackName(StackName(id: "o/r#2", name: "Two", madeFrom: ["y"], namedAt: t0), inLiveFolder: folder.id)
        state.setStackName(StackName(id: "o/r#1", name: "Uno", madeFrom: ["x", "z"], namedAt: t0 + 1), inLiveFolder: folder.id)
        #expect(state.liveFolder(folder.id)?.stackNames.map(\.name) == ["Two", "Uno"])
        state.pruneStackNames(inLiveFolder: folder.id) { $0.id != "o/r#2" }
        #expect(state.liveFolder(folder.id)?.stackNames.map(\.id) == ["o/r#1"])
    }

    @Test func aFolderFromBeforeStackNamesOrWithNamesThisBuildCantReadKeepsTheFolder() throws {
        var state = BrowserState()
        let folder = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID)
        state.setStackName(StackName(id: "o/r#1", name: "One", madeFrom: ["x"], namedAt: t0), inLiveFolder: folder.id)
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(BrowserState.self, from: data).liveFolders.first?.stackNames.map(\.name) == ["One"])
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var folders = try #require(json["liveFolders"] as? [[String: Any]])
        folders[0]["stackNames"] = nil
        json["liveFolders"] = folders
        #expect(try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: json))
            .liveFolders.first?.stackNames == [])
        folders[0]["stackNames"] = [["id": 7]]
        json["liveFolders"] = folders
        let odd = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(odd.liveFolders.map(\.id) == [folder.id])
        #expect(odd.liveFolders.first?.stackNames == [])
    }

    @Test func liveFoldersAndSettingsSurviveARelaunchAndOneThatCantBeReadCostsOnlyItself() throws {
        var state = BrowserState()
        let folder = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID)
        state.everywhereSettings["a"] = .bool(false)
        _ = state.updateSpace(Space.defaultID) { $0.settings["b"] = .string("x") }
        let data = try JSONEncoder().encode(state)
        let back = try JSONDecoder().decode(BrowserState.self, from: data)
        #expect(back.liveFolders == [folder])
        #expect(back.everywhereSettings == ["a": .bool(false)])
        #expect(back.spaces.first?.settings == ["b": .string("x")])
        #expect(back.schemaVersion == BrowserState.currentSchemaVersion)

        // A newer build's source and setting value.
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var folders = try #require(json["liveFolders"] as? [[String: Any]])
        folders.append(["id": UUID().uuidString, "spaceID": Space.defaultID.uuidString, "source": ["linear": [:]]])
        json["liveFolders"] = folders
        json["everywhereSettings"] = ["a": false, "future": ["x": 1]]
        let mixed = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(mixed.liveFolders == [folder])
        #expect(mixed.everywhereSettings == ["a": .bool(false)])
    }
}

@Suite struct LiveFolderTabTests {
    private func setUp() -> (BrowserState, LiveFolder, Tab) {
        var state = BrowserState()
        let folder = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID)
        let tab = state.openTab(url: URL(string: "https://github.com/octo/app/pull/1")!)
        return (state, folder, tab)
    }

    @Test func aRowsTabIsLeftOutOfTheListsOnlyWhereItsRowIsShown() {
        var (state, folder, tab) = setUp()
        let other = state.openTab(url: URL(string: "https://example.com")!)
        state.adopt(tab.id, intoLiveFolder: folder.id, item: "PR_1")
        #expect(state.liveFolderTab(folder.id, item: "PR_1")?.id == tab.id)
        #expect(state.listedTabs(inSpace: Space.defaultID).map(\.id) == [other.id, tab.id], "its row not shown here")
        #expect(state.listedTabs(inSpace: Space.defaultID, excluding: [tab.id]).map(\.id) == [other.id])
        #expect(state.unpinnedTabs(inSpace: Space.defaultID, excluding: [tab.id]).map(\.id) == [other.id])
    }

    @Test func deletingOrMovingTheFolderOrMovingTheTabMakesItAnOrdinaryTab() {
        var (state, folder, tab) = setUp()
        state.adopt(tab.id, intoLiveFolder: folder.id, item: "PR_1")
        state.removeLiveFolder(folder.id)
        #expect(state.tab(tab.id)?.isInLiveFolder == false, "its folder deleted")

        let again = state.addLiveFolder(name: "PRs", source: .gitHub(.default), inSpace: Space.defaultID)
        state.adopt(tab.id, intoLiveFolder: again.id, item: "PR_1")
        let work = state.addSpace(name: "Work")
        state.updateLiveFolder(again.id) { $0.spaceID = work.id }
        #expect(state.tab(tab.id)?.isInLiveFolder == false, "its folder moved to another Space")

        state.updateLiveFolder(again.id) { $0.spaceID = Space.defaultID }
        state.adopt(tab.id, intoLiveFolder: again.id, item: "PR_1")
        _ = state.moveTab(tab.id, toSpace: work.id)
        #expect(state.tab(tab.id)?.isInLiveFolder == false, "the tab moved to another Space")
    }

    @Test func onlyAnOrdinaryTabInTheFoldersSpaceCanBeARowsAndOnlyOnePerRow() {
        var (state, folder, tab) = setUp()
        let work = state.addSpace(name: "Work")
        let elsewhere = state.openTab(url: URL(string: "https://github.com/x")!, inSpace: work.id)
        state.adopt(elsewhere.id, intoLiveFolder: folder.id, item: "PR_1")
        #expect(state.tab(elsewhere.id)?.isInLiveFolder == false, "another Space")
        state.adopt(tab.id, intoLiveFolder: folder.id, item: "PR_1")
        let second = state.openTab(url: URL(string: "https://github.com/octo/app/pull/1")!)
        state.adopt(second.id, intoLiveFolder: folder.id, item: "PR_1")
        #expect(state.tab(second.id)?.isInLiveFolder == false, "the row has its tab")
        state.pin(tabID: tab.id)
        #expect(state.tab(tab.id)?.isInLiveFolder == false, "pinned: a pin of its own")
    }
}
