#if os(macOS)
import AppKit
import WebKit

/// A tab's web view on the Mac: lets the app add to the menu WebKit shows for a right-click (Open Link
/// in Split View), and keeps a key the page doesn't claim from beeping.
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

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        onWillOpenMenu?(menu, event)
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
