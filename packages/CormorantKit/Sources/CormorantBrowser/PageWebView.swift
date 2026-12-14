#if os(macOS)
import AppKit
import WebKit

/// A tab's web view on the Mac: lets the app add to the menu WebKit shows for a right-click (Open Link
/// in Split View).
public final class PageWebView: WKWebView {
    public var onWillOpenMenu: ((NSMenu, NSEvent) -> Void)?

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        onWillOpenMenu?(menu, event)
    }
}
#endif
