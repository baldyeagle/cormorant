import Foundation

// MARK: - Tab Switcher
//
// ⌃Tab, Arc's: hold ⌃ and press Tab for the active Space's recent tabs, the one in front first; each
// Tab moves right (⇧Tab left), and letting go of ⌃ shows the one chosen. One Space at a time, so
// Incognito's tabs only ever show in Incognito.

extension BrowserState {
    /// The active Space's tabs for the switcher, at most `limit`: the tab in front first (none while
    /// the Space shows its empty tab), then the ones put in front there before it, latest first
    /// (`recentTabs`, as Close goes back through them), then its other tabs, most recently viewed
    /// first, so a Space whose tabs came in the background or from another device isn't empty here. A
    /// tab moved here counts from when it was put in front here, else with the others. Never a pin
    /// that isn't open (closed, or not opened on this device), nor one with no page.
    public func tabSwitcherTabs(limit: Int = TabSwitcherList.limit) -> [UUID] {
        let spaceID = activeSpaceID
        let inSpace = tabs(inSpace: spaceID)
        let here = Dictionary(uniqueKeysWithValues: inSpace.map { ($0.id, $0) })
        var listed: [UUID] = []
        var seen = Set<UUID>()
        func add(_ id: UUID) {
            guard listed.count < limit, seen.insert(id).inserted else { return }
            listed.append(id)
        }
        if let activeTabID, here[activeTabID] != nil { add(activeTabID) }
        for entry in recentTabs where entry.spaceID == spaceID {
            guard let tab = here[entry.tabID], tab.url != nil else { continue }
            add(tab.id)
        }
        for tab in inSpace where !tab.isPinned && tab.url != nil { add(tab.id) }
        return listed
    }
}

/// The switcher's tabs while it's up, and which one is chosen: what letting go of ⌃ shows.
public struct TabSwitcherList: Hashable, Sendable {
    /// Arc's.
    public static let limit = 5

    /// The first is the tab in front when `startsWithCurrent`.
    public private(set) var tabIDs: [UUID]
    /// The tab in front is first: where moving back round to it and letting go leaves you.
    public let startsWithCurrent: Bool
    /// An index of `tabIDs`.
    public private(set) var selected: Int

    /// The list as ⌃Tab (or with ⇧, `backwards`) opens it: forward chooses the first tab that isn't
    /// the one in front (the tab you were on before, for a quick ⌃Tab back and forth); backwards the
    /// last. Nil with nowhere to go: no tabs, or only the one in front.
    public init?(tabIDs: [UUID], current: UUID?, backwards: Bool) {
        let startsWithCurrent = current != nil && tabIDs.first == current
        guard tabIDs.count > (startsWithCurrent ? 1 : 0) else { return nil }
        self.tabIDs = tabIDs
        self.startsWithCurrent = startsWithCurrent
        selected = backwards ? tabIDs.count - 1 : (startsWithCurrent ? 1 : 0)
    }

    /// The active Space's (`BrowserState.tabSwitcherTabs`).
    public init?(state: BrowserState, backwards: Bool) {
        self.init(tabIDs: state.tabSwitcherTabs(), current: state.activeTabID, backwards: backwards)
    }

    public var selectedTabID: UUID { tabIDs[selected] }

    /// The next tab right, or left (`backwards`), round from the end to the start.
    public mutating func step(backwards: Bool) {
        let count = tabIDs.count
        selected = (selected + (backwards ? count - 1 : 1)) % count
    }

    /// Chooses the tab, if it's listed (a click).
    public mutating func select(_ tabID: UUID) {
        if let index = tabIDs.firstIndex(of: tabID) { selected = index }
    }
}
