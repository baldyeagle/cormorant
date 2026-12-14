import CormorantCore
import Foundation
import WebKit

/// Split View (CormorantCore's `Splits.swift`): panes shown together, the focused one the tab in front.
extension BrowserStore {
    /// The split on screen: the tab in front's, when it's in one that shows.
    public var activeSplit: Split? { state.activeSplit }

    /// The split's panes' tabs, in order.
    public func panes(ofSplit splitID: UUID) -> [Tab] { state.tabs(inSplit: splitID) }

    /// Focuses the pane: its tab is the one in front.
    public func focusPane(_ tabID: UUID) {
        guard state.activeTabID != tabID else { return }
        activate(tabID)
    }

    /// Whether `split(with:beside:)` would put `tabID` beside `paneID`, within this platform's panes.
    public func canSplit(_ tabID: UUID, beside paneID: UUID) -> Bool {
        state.canSplit(paneID, with: tabID) && hasRoomForPane(beside: paneID)
    }

    /// Whether a new pane could go beside the tab (`addPane`, `openLinkInSplit`), within this
    /// platform's panes.
    public func canAddPane(beside tabID: UUID) -> Bool {
        state.canAddPane(beside: tabID) && hasRoomForPane(beside: tabID)
    }

    private func hasRoomForPane(beside tabID: UUID) -> Bool {
        guard let split = state.shownSplit(of: tabID) else { return true }
        return state.tabs(inSplit: split.id).count < platform.maxSplitPanes
    }

    /// Shows `tabID` as a pane beside `paneID` (the tab in front when nil), on `side`, focused: in its
    /// split, or a new one. Returns whether it did.
    @discardableResult
    public func split(with tabID: UUID, beside paneID: UUID? = nil, side: SplitSide = .after,
                      axis: SplitAxis = .sideBySide) -> Bool {
        guard let paneID = paneID ?? state.activeTabID, canSplit(tabID, beside: paneID) else { return false }
        var made: Split?
        changeState { state in
            made = state.split(paneID, with: tabID, side: side, axis: axis)
            if made != nil, state.tab(paneID)?.spaceID == state.activeSpaceID { state.activate(tabID: tabID) }
        }
        return made != nil
    }

    /// Whether a tab dragged onto the pane (or the page on screen) could go beside it, within this
    /// platform's panes.
    public func canDrop(_ tabID: UUID, beside paneID: UUID) -> Bool {
        state.canDrop(tabID, beside: paneID) && (state.isBlankPane(paneID) || hasRoomForPane(beside: paneID))
    }

    /// Puts a tab dragged onto the pane beside it on `side`, focused (out of any folder it was in).
    /// Returns whether it did.
    @discardableResult
    public func drop(_ tabID: UUID, beside paneID: UUID, side: SplitSide) -> Bool {
        guard canDrop(tabID, beside: paneID) else { return false }
        var done = false
        changeState { state in
            done = state.drop(tabID, beside: paneID, side: side)
            if done, state.tab(paneID)?.spaceID == state.activeSpaceID { state.activate(tabID: tabID) }
        }
        return done
    }

    /// Puts an open tab where the blank pane (`addPane`) is, focused; the blank tab goes. Returns
    /// whether it did (`BrowserState.fillBlankPane`).
    @discardableResult
    public func fillBlankPane(_ paneID: UUID, with tabID: UUID) -> Bool {
        var filled = false
        changeState { filled = $0.fillBlankPane(paneID, with: tabID) }
        return filled
    }

    /// The tab in front, when it's a blank pane (`addPane`) waiting for the address field.
    public var activeBlankPane: UUID? {
        guard let tab = activeTab, tab.url == nil, state.activeSplit != nil else { return nil }
        return tab.id
    }

    /// Closes the tab if it's a pane still blank and not loading anything: one left behind when focus
    /// moves off it to another pane or tab, as the bar that would have filled it goes.
    public func closeIfBlankPane(_ tabID: UUID) {
        guard let tab = state.tab(tabID), tab.url == nil, state.shownSplit(of: tabID) != nil else { return }
        if let session = existingSession(for: tabID), session.isLoading || session.webView.url != nil { return }
        close(tabID)
    }

    /// Takes the tab out of its split, listed just under it.
    public func separate(_ tabID: UUID) {
        changeState { $0.separate(tabID) }
    }

    /// Ends the split, its tabs staying open as tabs of their own.
    public func unsplit(_ splitID: UUID) {
        changeState { $0.unsplit(splitID) }
    }

    /// Moves the pane `by` places along its split (negative: left or up).
    public func movePane(_ tabID: UUID, by offset: Int) {
        changeState { $0.movePane(tabID, by: offset) }
    }

    public func setSplitAxis(_ splitID: UUID, _ axis: SplitAxis) {
        changeState { $0.setSplitAxis(splitID, axis) }
    }

    /// Each pane's share of the split, in pane order, on this device; nil for even.
    public func paneFractions(ofSplit splitID: UUID) -> [Double]? { state.paneFractions(ofSplit: splitID) }

    /// Sets each pane's share (nil for even). Saved, not synced.
    public func setPaneFractions(_ splitID: UUID, _ fractions: [Double]?) {
        var changed = state
        changed.setPaneFractions(splitID, fractions)
        guard changed != state else { return }
        changeState { $0 = changed }
    }

    /// Closes the split and its tabs. A toast says so, with Undo, which puts it back as it was.
    public func closeSplit(_ splitID: UUID) {
        let count = state.tabs(inSplit: splitID).count
        var closed: ClosedSplit?
        changeState { closed = $0.closeSplit(splitID) }
        guard let closed else { return }
        showToast(Toast(icon: .symbol("rectangle.split.2x1"), message: "Closed \(count) tabs", actions: [
            Toast.Action("Undo") { [weak self] in
                self?.undoing { self?.changeState { $0.undoCloseSplit(closed) } }
            },
        ]))
    }
}
