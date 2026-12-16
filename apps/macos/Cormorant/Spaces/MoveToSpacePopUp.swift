import AppKit
import CormorantBrowser
import CormorantCore

/// Move to Space as a pop-up menu at the pointer: a toast's Move… (a link from another app), which the
/// iPhone answers with its Move sheet. The sidebar's Move to Space submenu: every other Space, its badge,
/// name and `MoveDestination.subtitle`.
final class MoveToSpacePopUp: NSObject {
    private let tabID: UUID
    private let store: BrowserStore

    private init(tabID: UUID, store: BrowserStore) {
        self.tabID = tabID
        self.store = store
    }

    /// Shows the menu and returns once it closes, the tab moved if a Space was chosen. Returns false if
    /// there was nowhere to move it.
    @discardableResult
    static func show(for tabID: UUID, store: BrowserStore) -> Bool {
        let destinations = store.moveDestinations(for: tabID).filter { !$0.isCurrent }
        guard !destinations.isEmpty else { return false }
        let popUp = MoveToSpacePopUp(tabID: tabID, store: store)
        let menu = NSMenu()
        for destination in destinations {
            let item = NSMenuItem(title: destination.space.name, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = popUp
            item.representedObject = destination.space.id
            item.image = SpaceBadge.menuImage(for: destination.space)
            item.subtitle = destination.subtitle
            menu.addItem(item)
        }
        // At the pointer, in screen coordinates: over the button just clicked. Blocks while it's up, and
        // sends a chosen item's action before it returns; items hold their target weakly.
        withExtendedLifetime(popUp) {
            _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        return true
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let spaceID = item.representedObject as? UUID else { return }
        store.moveTab(tabID, toSpace: spaceID)
    }
}
