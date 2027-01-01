#if os(macOS)
import AppKit
import WebKit

/// A tab's web view on the Mac: lets the app add to the menu WebKit shows for a right-click (Open Link
/// in Split View), keeps a key the page doesn't claim from beeping, and has Writing Tools in that menu
/// rather than as a Siri button on the page's text fields.
public final class PageWebView: WKWebView {
    public var onWillOpenMenu: ((NSMenu, NSEvent) -> Void)?

    /// Key downs handed to the page, until they come back. One the page doesn't claim, WebKit sends
    /// back through the app (so a menu can take it as a shortcut), and it reaches `keyDown` again;
    /// from there it would go on up to the window, which beeps. YouTube's arrow keys do that when the
    /// page rather than the player has focus: the page seeks but doesn't claim the key, and WebKit's
    /// sideways scroll finds nothing to scroll. Safari doesn't beep for these, so they end here.
    ///
    /// A key reaches the page one of two ways: arrows, function keys and Control or Command keys are
    /// offered to the window as shortcuts first, and WebKit takes them there (`performKeyEquivalent`);
    /// the rest come to `keyDown`. Either way, the one that comes back is the same event.
    private var keyDownsAtPage: [WeakEvent] = []

    /// No Siri button at the edge of the page's text fields. AppKit asks a text view whether it wants
    /// one (`NSTextField.allowsWritingToolsAffordance`, off by default); WebKit says yes while text is
    /// selected or a field that isn't single-line has focus, and leaves the button floating where it
    /// was after the page goes. Not public on `WKWebView`, so nothing to override in Swift: AppKit's
    /// call finds this one. Where the button shows, WebKit leaves Writing Tools out of its right-click
    /// menu, so `addWritingTools(to:)` puts it back.
    @objc nonisolated var allowsWritingToolsAffordance: Bool { false }

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        addWritingTools(to: menu)
        onWillOpenMenu?(menu, event)
    }

    /// AppKit's Writing Tools submenu, where WebKit puts its own: in a text field's menu before
    /// Spelling and Grammar, and for text selected on the page after Share. Not where WebKit leaves it
    /// out on purpose (a password field, a link or an image with nothing selected), nor where WebKit's
    /// is already there (no new Siri on this Mac). Each tool is sent to this web view, which says which
    /// ones it can do now: for an empty field, only Show Writing Tools and Compose.
    func addWritingTools(to menu: NSMenu, available: Bool = NSWritingToolsCoordinator.isWritingToolsAvailable) {
        guard available, !menu.items.contains(where: Self.isWritingTools) else { return }
        let ids = menu.items.map(\.identifier?.rawValue)
        let anchor: Int
        if let spelling = ids.firstIndex(of: MenuID.spelling) {
            anchor = spelling
        } else if !ids.contains(MenuID.paste), let copy = ids.firstIndex(of: MenuID.copy) {
            let selection = ids.firstIndex(of: MenuID.share) ?? copy
            // The start of the next group, else the end.
            anchor = menu.items.indices.first { index in
                index > selection && !menu.items[index].isSeparatorItem && menu.items[index - 1].isSeparatorItem
            } ?? menu.items.count
        } else {
            return
        }
        let items = NSMenuItem.writingToolsItems
        for item in items {
            item.submenu?.autoenablesItems = false
            for tool in item.submenu?.items ?? [] where !tool.isSeparatorItem {
                tool.target = self
                tool.isEnabled = validateUserInterfaceItem(tool)
            }
        }
        let inserted = [NSMenuItem.separator()] + items + (anchor < menu.items.count ? [.separator()] : [])
        for (offset, item) in inserted.enumerated() {
            menu.insertItem(item, at: anchor + offset)
        }
    }

    /// WebKit's own Writing Tools item (AppKit's submenu as is), or its tools at the top level.
    private static func isWritingTools(_ item: NSMenuItem) -> Bool {
        let showWritingTools = #selector(NSResponder.showWritingTools(_:))
        return item.action == showWritingTools
            || item.submenu?.items.contains { $0.action == showWritingTools } == true
            || item.identifier.map { MenuID.writingTools.contains($0.rawValue) } == true
    }

    /// The identifiers WebKit gives its right-click menu's items.
    enum MenuID {
        static let copy = "WKMenuItemIdentifierCopy"
        static let paste = "WKMenuItemIdentifierPaste"
        static let share = "WKMenuItemIdentifierShareMenu"
        static let spelling = "WKMenuItemIdentifierSpellingMenu"
        static let writingTools: Set = [
            "WKMenuItemIdentifierWritingTools", "WKMenuItemIdentifierProofread",
            "WKMenuItemIdentifierRewrite", "WKMenuItemIdentifierSummarize",
            "__NSTextViewContextSubmenuIdentifierWritingTools",
        ]
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // WebKit takes it for the page only while this view has focus, and not on its way back.
        guard event.type == .keyDown, window?.firstResponder === self, !isAtPage(event) else {
            return super.performKeyEquivalent(with: event)
        }
        keyDownsAtPage.append(WeakEvent(event: event))
        let taken = super.performKeyEquivalent(with: event)
        if !taken { keyDownsAtPage.removeAll { $0.event === event } }
        return taken
    }

    public override func keyDown(with event: NSEvent) {
        if isAtPage(event) {
            keyDownsAtPage.removeAll { $0.event === event }
            // A shortcut no menu took still beeps, as anywhere else on the Mac.
            if !event.modifierFlags.contains(.command) { return }
        } else {
            keyDownsAtPage.append(WeakEvent(event: event))
        }
        super.keyDown(with: event)
    }

    private func isAtPage(_ event: NSEvent) -> Bool {
        keyDownsAtPage.removeAll { $0.event == nil }
        return keyDownsAtPage.contains { $0.event === event }
    }

    /// WebKit holds a key down until the page answers, so one that's gone was answered and won't come back.
    private struct WeakEvent {
        weak var event: NSEvent?
    }
}
#endif
