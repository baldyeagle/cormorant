import AppKit
import CormorantBrowser
import CormorantCore
import WebKit

extension BrowserStore {
    /// The page on screen's link: Copy URL (⇧⌘C, Arc's Supercopy) with its trackers taken off, Copy
    /// Raw URL as it is. The web view's (while a page loads, the one it's going to, as the address
    /// shows): the tab's can be ahead of it (another device moved the tab, and the page here was
    /// kept), or behind it (not saved yet).
    func copyActivePageLink(raw: Bool = false) {
        guard let url = activeSession?.webView.url ?? activeTab?.url else { return }
        if raw {
            writeLink(url, toast: "Raw URL Copied")
        } else {
            writeLink(TrackingParameters.removed(from: url), toast: "URL Copied")
        }
    }

    /// A link's Copy Link: `url` with its trackers taken off (`TrackingParameters`).
    func copyLink(_ url: URL) {
        writeLink(TrackingParameters.removed(from: url), toast: "Link Copied")
    }

    /// As a link and as plain text (apps that paste only text, Chrome's and Electron's, get nothing
    /// from a bare URL), with a toast saying so.
    private func writeLink(_ url: URL, toast message: String) {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .URL)
        item.setString(url.absoluteString, forType: .string)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        showToast(Toast(icon: .symbol("link"), message: message, actions: []))
    }
}
