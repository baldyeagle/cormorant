import AppKit
import CormorantBrowser
import CormorantCore
import WebKit

/// A tab's Mac side: the page's dialogs as sheets on its window, the file picker, and what the
/// back/forward swipe (`PageSwipe`) needs of it.
final class MacTabChrome: NSObject, TabChrome, WKUIDelegate {
    let pictures: BackForwardPictures
    let swipeScript = PageSwipeScript()
    private weak var session: TabSession?
    private weak var store: BrowserStore?
    private let webView: WKWebView
    private var observations: [NSKeyValueObservation] = []

    init(session: TabSession, store: BrowserStore) {
        self.session = session
        self.store = store
        webView = session.webView
        pictures = BackForwardPictures(webView: webView)
        super.init()
        // `PageSwipe` instead: WebKit's own swipe showed the page it went to blank.
        webView.allowsBackForwardNavigationGestures = false
        let contentController = webView.configuration.userContentController
        contentController.addUserScript(PageSwipeScript.script)
        contentController.add(swipeScript, contentWorld: .defaultClient, name: PageSwipeScript.messageName)
        (webView as? PageWebView)?.onWillOpenMenu = { [weak self] menu, _ in
            self?.addSplitItem(to: menu)
            self?.wrapCopyLink(in: menu)
        }
        observations = [
            webView.observe(\.effectiveAppearance) { [weak session] _, _ in
                MainActor.assumeIsolated { session?.pageBackgroundDidChange() }
            },
            // Pictures for the swipe: a page once it's loaded and had a moment to draw, and one whose
            // address changed without a load (a site moving between its views itself).
            webView.observe(\.isLoading) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    if !webView.isLoading { self?.pictures.takePicture(after: .milliseconds(300)) }
                }
            },
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.pictures.takePicture(after: .milliseconds(800)) }
            },
        ]
    }

    /// False when the tab isn't in a window or a sheet is up on it already.
    func present(_ dialog: PageDialog) -> Bool {
        guard let window = webView.window, window.attachedSheet == nil else { return false }
        let alert = NSAlert()
        switch dialog {
        case .alert(let title, let message, let done):
            alert.setText(title: title, message: message)
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window) { _ in done() }
        case .confirm(let title, let message, let done):
            alert.setText(title: title, message: message)
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
        case .prompt(let title, let message, let defaultText, let done):
            alert.setText(title: title, message: message)
            let field = NSTextField(string: defaultText ?? "")
            field.frame.size.width = 260
            alert.accessoryView = field
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
        case .openInOtherApp(let url, let appName):
            alert.messageText = "Open in \(appName)?"
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) {
                if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
            }
        }
        return true
    }

    func pageBackground() -> PageBackground? {
        let appearance = webView.effectiveAppearance
        var color: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            color = webView.underPageBackgroundColor.usingColorSpace(.sRGB)
        }
        guard let color else { return nil }
        return PageBackground(
            color: RGBColor(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent,
                            alpha: color.alphaComponent),
            appearance: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light)
    }

    /// ⌘-click opens the link in a background tab; ⇧⌘-click opens it and goes there.
    func newTab(for click: WKNavigationAction) -> NewTabRequest? {
        guard click.modifierFlags.contains(.command) else { return nil }
        return NewTabRequest(inBackground: !click.modifierFlags.contains(.shift))
    }

    /// A link's menu: Open Link in Split View after WebKit's Open Link in New Window (which opens a tab
    /// here, so it's called that). It's that item chosen, with the tab to open it as a pane beside this one.
    private func addSplitItem(to menu: NSMenu) {
        guard let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == Self.openLinkInNewWindow })
        else { return }
        let original = menu.items[index]
        original.title = "Open Link in New Tab"
        guard session?.canOpenLinkInSplit?() == true else { return }
        let item = NSMenuItem(title: "Open Link in Split View", action: #selector(openLinkInSplit(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = original
        menu.insertItem(item, at: index + 1)
    }

    @objc private func openLinkInSplit(_ item: NSMenuItem) {
        guard let original = item.representedObject as? NSMenuItem, let action = original.action else { return }
        session?.nextChildOpensInSplitUntil = .now + 2
        NSApp.sendAction(action, to: original.target, from: original)
    }

    /// A link's Copy Link copies it as ⇧⌘C does: its trackers taken off, with a toast. WebKit
    /// knows the link, and doesn't say, so its item still copies, then its copy is swapped for ours.
    private func wrapCopyLink(in menu: NSMenu) {
        guard let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == Self.copyLink }) else { return }
        let original = menu.items[index]
        let item = NSMenuItem(title: original.title, action: #selector(copyLink(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = original
        item.identifier = original.identifier
        menu.removeItem(at: index)
        menu.insertItem(item, at: index)
    }

    @objc private func copyLink(_ item: NSMenuItem) {
        guard let original = item.representedObject as? NSMenuItem, let action = original.action else { return }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        NSApp.sendAction(action, to: original.target, from: original)
        // The page's process writes it a moment later, one type at a time, the plain text last: ours goes
        // in once the link and its text are both there and the same as a moment before, so none of
        // WebKit's writes comes after it. Given up on after three seconds (a page too busy to answer).
        Task { [weak self] in
            var last: (url: URL, text: String)?
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(25))
                guard pasteboard.changeCount != before,
                      let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first,
                      let text = pasteboard.string(forType: .string)
                else { continue }
                if let last, last.url == url, last.text == text {
                    self?.store?.copyLink(url)
                    return
                }
                last = (url, text)
            }
        }
    }

    private static let openLinkInNewWindow = "WKMenuItemIdentifierOpenLinkInNewWindow"
    private static let copyLink = "WKMenuItemIdentifierCopyLink"

    func tabDidBecomeActive() {}
    func tabDidResignActive() {
        pictures.keepNeighboursOnly()
    }
    func sessionDidDetach() {}

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        guard let window = webView.window else { return panel.runModal() == .OK ? panel.urls : nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
}

private extension NSAlert {
    /// A page's dialog is titled with its site, when it has one.
    func setText(title: String?, message: String) {
        messageText = title ?? message
        informativeText = title == nil ? "" : message
    }
}
