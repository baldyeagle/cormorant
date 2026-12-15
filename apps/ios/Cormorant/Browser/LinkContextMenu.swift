import CormorantBrowser
import CormorantCore
import UIKit
import WebKit

/// The long-press menu for links: open here, in a new tab or a background tab, copy, share, with a
/// live preview of http(s) pages. Tapping the preview opens the link in a new tab, the card growing
/// into the page.
///
/// The preview is built like a tab's web view, laid out at the tab's size, so once its page has
/// committed, opening the link in a new tab (from the menu or by tapping the preview) adopts the
/// preview's web view instead of loading the page again (`LinkPreviewHandoff`).
///
/// Without a `WKUIDelegate` menu, WebKit hands http(s) links to the system's DataDetectors link
/// menu, whose Open Link and preview tap open the URL in the default browser, not in this tab.
extension TabSession {
    /// What a long-pressed link can do.
    enum LinkKind {
        /// http(s): this tab or a new one, with a preview.
        case page
        /// Belongs to another app; opening asks first, as a tap on the link does.
        case otherApp
        /// Copy and share only: our own scheme and local files (never opened from a page), and
        /// about:, data: and blob:, which a tap can't open top-level either (and a data: URL could
        /// be megabytes in saved tabs).
        case copyOnly
        /// `javascript:` only means something as a click in its page; no menu.
        case script
    }

    static func linkKind(for url: URL) -> LinkKind {
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "http", "https": return .page
        case "javascript": return .script
        case _ where refusedSchemes.contains(scheme) || webSchemes.contains(scheme) || scheme.isEmpty: return .copyOnly
        default: return .otherApp
        }
    }

    /// Nil only for `javascript:` links, which then get no menu. (Nil for an http(s) link would bring
    /// back the system menu.)
    func linkMenuConfiguration(for url: URL) -> UIContextMenuConfiguration? {
        let kind = Self.linkKind(for: url)
        guard kind != .script else { return nil }
        let preview: UIContextMenuContentPreviewProvider? = kind == .page
            ? { [weak self] in self?.makeLinkPreview(for: url) }
            : nil
        return UIContextMenuConfiguration(identifier: url as NSURL, previewProvider: preview) { [weak self] _ in
            self?.linkMenu(for: url, kind: kind)
        }
    }

    /// The preview was tapped: open the link in a new tab, taking the preview's page with it. The card
    /// grows into the page as a tapped card in the tab switcher does (`CardExpansion`), from the menu's
    /// card, which is hidden. Without a card to start from, the system's own pop plays over the new tab.
    func commitLinkPreview(_ url: URL?, animator: any UIContextMenuInteractionCommitAnimating) {
        guard let url, Self.linkKind(for: url) == .page else { return }
        // Only the style is set. Adding a completion or animations to this animator changed how UIKit
        // played its own commit on iOS 27 (the menu's background and card animating over the growing
        // card), so the card doesn't wait on it.
        animator.preferredCommitStyle = .pop
        let taken = takeHandoff(for: url, freezingPreview: true)
        // Where the browser draws the page, read before the switch: below the status bar, where the card
        // starts, if the page runs under it.
        let window = webView.window
        let page = window.map { webView.convert(webView.bounds, to: $0) }
            .map { $0.inset(by: UIEdgeInsets(top: min(webView.obscuredContentInsets.top, $0.height), left: 0, bottom: 0, right: 0)) }
        guard onOpenInNewTab?(url, false, taken?.handoff) == true else { return }
        // The new tab is showing the adopted page underneath; the card grows over it, as the switcher's
        // does, in place of the system's card.
        if let card = taken?.card, let window, let page {
            card.platter?.isHidden = true
            CardExpansionOverlay.play(
                in: window,
                card: CardExpansion.Card(frame: card.frame, topRadius: card.cornerRadius, bottomRadius: card.cornerRadius),
                snapshot: card.snapshot, host: url.displayHost, page: page,
                // The new tab's page color, known now (it came with the preview's page).
                backdrop: { [weak self, style = window.traitCollection.userInterfaceStyle] in
                    CardExpansion.backdrop(stripColor: self?.ui.activeStripColor?(style))
                }
            )
        }
    }

    /// The menu for `url` closed (dismissed, an action chosen, or the preview tapped). Its end can
    /// arrive after the next menu's preview exists; that one is left running.
    func linkMenuDidEnd(for url: URL?) {
        guard let preview = ui.linkPreview, preview.url == url else { return }
        preview.stop()
        ui.linkPreview = nil
    }

    /// Open Link: loads in this tab, or asks before handing it to another app.
    func openLink(_ url: URL) {
        switch Self.linkKind(for: url) {
        case .page: load(url)
        case .otherApp: confirmOpeningInOtherApp(url)
        case .copyOnly, .script: break
        }
    }

    /// One of the long-press menu's actions: its title and symbol, and what choosing it does.
    /// `linkMenu(for:kind:)` makes them the menu's items; CormorantTests runs them as the menu would.
    struct LinkMenuAction {
        let title: String
        let systemImage: String
        /// Drawn in place of `systemImage` (Open in Incognito's sunglasses, which SF Symbols hasn't got).
        var image: UIImage? = nil
        let perform: () -> Void
    }

    /// The menu's actions for `url`: opening it (Open in Space, a submenu, follows these), then passing
    /// it on.
    func linkMenuActions(for url: URL, kind: LinkKind) -> (open: [LinkMenuAction], pass: [LinkMenuAction]) {
        var open: [LinkMenuAction] = []
        if kind != .copyOnly {
            open.append(LinkMenuAction(title: "Open Link", systemImage: "arrow.up.right") { [weak self] in
                self?.openLink(url)
            })
        }
        if kind == .page {
            open.append(LinkMenuAction(title: "Open in New Tab", systemImage: "plus.square.on.square") { [weak self] in
                self?.openInNewTab(url, inBackground: false)
            })
            open.append(LinkMenuAction(title: "Open in Background Tab", systemImage: "square.on.square") { [weak self] in
                self?.openInBackgroundTab(url)
            })
            // Beside this page, which stays on screen (`SplitPages`).
            if canOpenLinkInSplit?() == true {
                open.append(LinkMenuAction(title: "Open in Split View", systemImage: "rectangle.split.1x2") { [weak self] in
                    guard let self, onOpenInSplit?(url) == true else { return }
                    ui.setBarCollapsed(false)
                })
            }
            // From an Incognito tab, New Tab and Background Tab open in Incognito already.
            if !isIncognito {
                open.append(LinkMenuAction(title: "Open in Incognito", systemImage: "eyeglasses",
                                           image: incognitoIcon?().image(width: 24, isOn: true)) { [weak self] in
                    guard let self, onOpenInIncognito?(url) == true else { return }
                    ui.setBarCollapsed(false)
                })
            }
        }
        var pass: [LinkMenuAction] = []
        if kind == .page {
            pass.append(LinkMenuAction(title: "Download Linked File", systemImage: "arrow.down.circle") { [weak self] in
                self?.downloadLinkedFile(url)
            })
        }
        pass += [
            LinkMenuAction(title: "Copy Link", systemImage: "link") {
                UIPasteboard.general.url = TrackingParameters.removed(from: url)
                #if DEBUG
                OwnPasteboardWrite.record()
                #endif
            },
            LinkMenuAction(title: "Share Link", systemImage: "square.and.arrow.up") { [weak self] in
                self?.share(url)
            },
        ]
        return (open, pass)
    }

    /// WebKit's suggested actions are left out, its image ones (Save to Photos, which would need a
    /// photo-library purpose string) included: linked images get the link menu, as they did before.
    func linkMenu(for url: URL, kind: LinkKind) -> UIMenu {
        let actions = linkMenuActions(for: url, kind: kind)
        var open: [UIMenuElement] = actions.open.map(Self.menuItem(for:))
        if kind == .page, let spaces = openInSpaceMenu(for: url) { open.append(spaces) }
        let pass: [UIMenuElement] = actions.pass.map(Self.menuItem(for:))
        // The address, since a preview can take a moment and other links have none. Capped: a data:
        // URL can be any length, and VoiceOver reads all of it.
        let address = url.absoluteString
        let title = address.count > 200 ? address.prefix(200) + "…" : address
        return UIMenu(title: title, children: [
            UIMenu(options: .displayInline, children: open),
            UIMenu(options: .displayInline, children: pass),
        ].filter { !$0.children.isEmpty })
    }

    // MARK: Private

    private static func menuItem(for action: LinkMenuAction) -> UIAction {
        UIAction(title: action.title, image: action.image ?? UIImage(systemName: action.systemImage)) { _ in action.perform() }
    }

    /// Menu actions run once the menu (and its preview) has gone, before WebKit reports the menu
    /// ended, so the preview's web view is still there to take.
    @discardableResult
    private func openInNewTab(_ url: URL, inBackground: Bool) -> Bool {
        onOpenInNewTab?(url, inBackground, takeHandoff(for: url, freezingPreview: false)?.handoff) == true
    }

    /// The preview's web view for `url`, if its page can become a tab. See `LinkPreviewController.handoff`.
    private func takeHandoff(for url: URL, freezingPreview: Bool) -> (handoff: LinkPreviewHandoff, card: LinkPreviewCard?)? {
        guard let preview = ui.linkPreview, preview.url == url else { return nil }
        return preview.handoff(freezing: freezingPreview)
    }

    /// Open in Space: the other Spaces, each with its profile where it isn't the default. Nil with only
    /// one Space.
    private func openInSpaceMenu(for url: URL) -> UIMenu? {
        let options = spacesToOpenLinksIn?() ?? []
        guard !options.isEmpty else { return nil }
        let actions = options.map { option in
            let action = UIAction(title: option.space.name, image: SpaceBadge.menuImage(for: option.space)) { [weak self] _ in
                self?.openInSpace(url, option: option)
            }
            action.subtitle = option.profileName.map { "\($0) profile" }
            return action
        }
        return UIMenu(title: "Open in Space", image: UIImage(systemName: "arrow.up.forward.square"), children: actions)
    }

    /// A background tab in another Space; the store's toast says where, with Show. The preview's page
    /// goes with it only to a Space on this tab's profile: it was loaded with this tab's website data.
    func openInSpace(_ url: URL, option: LinkSpaceOption) {
        let handoff = option.adoptsPreview ? takeHandoff(for: url, freezingPreview: false)?.handoff : nil
        guard onOpenInSpace?(url, option.space.id, handoff) == true else { return }
        ui.setBarCollapsed(false)
    }

    /// The current page stays. The bar expands so the badge can be seen counting up, with a
    /// VoiceOver announcement (queued, so the menu closing doesn't cut it off).
    private func openInBackgroundTab(_ url: URL) {
        guard openInNewTab(url, inBackground: true) else { return }
        ui.setBarCollapsed(false)
        let announcement = NSAttributedString(string: "Opened in background tab",
                                              attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }

    private func share(_ url: URL) {
        guard let presenter = webView.alertPresenter else { return }
        let controller = UIActivityViewController(activityItems: [TrackingParameters.removed(from: url)],
                                                  applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = webView
            popover.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 0, height: 0)
        }
        presenter.present(controller, animated: true)
    }

    /// The menu's preview, which UIKit asks for as the menu comes up (`linkMenuConfiguration(for:)`).
    func makeLinkPreview(for url: URL) -> LinkPreviewController {
        ui.linkPreview?.stop()
        let preview = LinkPreviewController(url: url, profileID: profileID, blocking: blocking, platform: ui.platform,
                                            settings: viewSettings, layout: PageLayout(of: webView))
        // Small: about half the screen, full menu width.
        if let bounds = webView.window?.bounds {
            preview.preferredContentSize = CGSize(width: bounds.width, height: (bounds.height * 0.5).rounded())
        }
        ui.linkPreview = preview
        return preview
    }
}

/// Where a link preview's card was on screen, and what it showed, for the tab it becomes to grow from.
struct LinkPreviewCard {
    /// In window coordinates.
    let frame: CGRect
    let cornerRadius: CGFloat
    /// The page at the tab's size (the card showed its top below the status bar, shrunk to the
    /// card's width).
    let snapshot: PageSnapshot?
    /// The system's card, hidden while the tab grows from where it was.
    weak var platter: UIView?
}

/// A link's page, shown under its long-press menu. Built from a tab's configuration and laid out at
/// the tab's size (scaled to fit the card), with the opener's zoom and desktop/mobile choice, so the
/// page can become a new tab as it is (`handoff(freezing:)`).
///
/// Until then it is not a tab: its own history, nothing reported to tab or saved state, no windows,
/// other apps or dialogs (no UI delegate), media suspended, and stopped when the menu closes. Its
/// rules match a tab's on the same host.
final class LinkPreviewController: UIViewController, WKNavigationDelegate {
    let url: URL
    private let blocking: BlockingService
    private let settings: TabSession.ViewSettings
    private let layout: PageLayout
    private let contentController: WKUserContentController
    /// The preview's page. Read-only outside this class (CormorantTests waits on its load).
    let webView: WKWebView
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// Host and lists version the current rules were applied for.
    private var appliedHost: String?
    private var appliedListsVersion: Int?
    private var effectiveContentMode: WKWebpagePreferences.ContentMode = .recommended
    private var isStopped = false
    private var hasCommitted = false
    /// A load failed or was cut off, or the content process died: the page isn't what a tab would show.
    private var isBroken = false
    private var isHandedOff = false
    /// Main-frame navigations waiting on a policy decision (and maybe a rules update). Their rules
    /// could land on the content controller after a handoff, behind the tab's back.
    private var pendingMainFrameDecisions = 0

    /// - Parameter profileID: the opener's, whose website data the preview loads with (signed in as
    ///   the tab it came from is).
    init(url: URL, profileID: UUID, blocking: BlockingService, platform: IOSBrowserPlatform, settings: TabSession.ViewSettings,
         layout: PageLayout) {
        self.url = url
        self.blocking = blocking
        self.settings = settings
        self.layout = layout
        let (configuration, contentController) = TabSession.makeConfiguration(profileID: profileID, platform: platform)
        self.contentController = contentController
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        webView.pageZoom = settings.pageZoom
        webView.customUserAgent = TabSession.customUserAgent(for: settings.contentMode)
        layout.apply(to: webView)
        // Nothing plays from a preview. Resumed if it becomes a tab, where the usual rules apply.
        webView.setAllMediaPlaybackSuspended(true)
        // Rules first, as for a tab's first load.
        let host = url.host()?.lowercased()
        Task { [weak self] in
            guard let self else { return }
            await applyBlocking(host: host)
            guard !isStopped else { return }
            webView.load(URLRequest(url: url))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        // A container, so nothing WebKit adds to its own view can cover the spinner.
        let container = UIView()
        container.backgroundColor = .systemBackground
        // Not clipped: UIKit draws the card from this view (clipping it itself), and WebKit only paints
        // what isn't clipped away; the whole page has to be painted for the card's snapshot.
        container.clipsToBounds = false
        container.addSubview(webView)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        container.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        view = container
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !isHandedOff else { return }
        // The page keeps the tab's layout; the card shows the top of it, shrunk to the card's width,
        // from below the status bar the page runs under (above the card's top, which clips it).
        let s = scale
        // Sized unscaled: WebKit takes the page's `svh` and `lvh` from the frame, scale included, and
        // keeps what it got until the size or the insets change, so a page sized by them would reflow
        // as a tab takes it.
        webView.transform = .identity
        webView.bounds = CGRect(origin: .zero, size: pageSize)
        webView.transform = CGAffineTransform(scaleX: s, y: s)
        webView.center = CGPoint(x: pageSize.width * s / 2, y: (pageSize.height / 2 - statusBandHeight) * s)
    }

    /// Stops loading for good. The view itself goes when UIKit releases the preview.
    func stop() {
        guard !isHandedOff else { return }
        isStopped = true
        if webView.isLoading { isBroken = true }
        webView.stopLoading()
    }

    /// Gives up the web view so a tab can adopt it, or nil if the page isn't one a tab should take as
    /// it is: nothing committed yet, a failed, interrupted or crashed load, a page that moved off
    /// http(s), or one that already has back history (a tab's must start at this page). A page still
    /// loading its subresources is fine; the tab carries on with the load.
    ///
    /// - Parameter freezing: leave a snapshot in the card, for a preview still on screen. The card is
    ///   nil unless it's on screen (a tapped preview; menu actions run after it has gone).
    func handoff(freezing: Bool) -> (handoff: LinkPreviewHandoff, card: LinkPreviewCard?)? {
        guard !isHandedOff, !isStopped, hasCommitted, !isBroken, pendingMainFrameDecisions == 0,
              let current = webView.url,
              TabSession.linkKind(for: current) == .page, webView.backForwardList.backList.isEmpty
        else { return nil }
        var card: LinkPreviewCard?
        if freezing, let window = view.window {
            if let (platter, frame) = onScreenPlatter(in: window) {
                // What the menu's card showed, as it was: the page at its full size, with the band the
                // tab's status bar will cover split off. Nil if it couldn't be drawn: the card then
                // shows the host, not a blank page.
                var drawn = false
                let snapshot = UIGraphicsImageRenderer(bounds: webView.bounds).image { _ in
                    drawn = webView.drawHierarchy(in: webView.bounds, afterScreenUpdates: false)
                }
                card = LinkPreviewCard(frame: frame, cornerRadius: cornerRadius(of: platter),
                                       snapshot: drawn ? PageSnapshot(snapshot, band: statusBandHeight, of: webView.bounds.height) : nil,
                                       platter: platter)
            }
            if let frozen = webView.snapshotView(afterScreenUpdates: false) {
                frozen.bounds = webView.bounds
                frozen.transform = webView.transform
                frozen.center = webView.center
                view.insertSubview(frozen, aboveSubview: webView)
            }
        }
        isHandedOff = true
        spinner.stopAnimating()
        webView.navigationDelegate = nil
        // Left where it is (under the frozen snapshot, if any) for its new home to move it straight
        // across: taking it out of the window in between would tell WebKit the page went hidden.
        layout.apply(to: webView)
        let handoff = LinkPreviewHandoff(
            webView: webView, contentController: contentController, appliedHost: appliedHost,
            appliedListsVersion: appliedListsVersion, requestedContentMode: settings.contentMode,
            effectiveContentMode: effectiveContentMode, requestedURL: url
        )
        return (handoff, card)
    }

    /// The top of the page the tab's status bar covers (WebKit lays the page out below it, as in the
    /// tab), which the card leaves out.
    private var statusBandHeight: CGFloat { min(layout.obscuredInsets.top, pageSize.height) }

    private var pageSize: CGSize {
        layout.size.width > 0 && layout.size.height > 0 ? layout.size : view.bounds.size
    }

    private var scale: CGFloat {
        pageSize.width > 0 ? view.bounds.width / pageSize.width : 1
    }

    /// The card the menu shows on screen. UIKit doesn't show this controller's view where it is: it
    /// keeps the view in a transparent container one window-width to the left and draws it, scaled to
    /// fit, into its own card in the menu. So the view's frame says nothing about where the card is;
    /// the card itself has to be found, in the menu's container (iOS 26 and 27:
    /// `_UIContextMenuContainerView`): a view with the preview's shape, on screen, that isn't this
    /// view or inside it. UIKit's card (`_UIContentPlatterView`) is taken when it passes; otherwise the
    /// largest such view. Only frames are read. Nil if there's none: the system's own pop plays.
    ///
    /// Returns the card and its rect in the window as drawn now (mid-spring, for a quick tap).
    private func onScreenPlatter(in window: UIWindow) -> (UIView, CGRect)? {
        let aspect = view.bounds.width / max(view.bounds.height, 1)
        func drawnRect(of candidate: UIView) -> CGRect? {
            let layer = candidate.layer.presentation() ?? candidate.layer
            let rect = layer.convert(layer.bounds, to: window.layer)
            guard rect.width > 60, rect.height > 60, window.bounds.insetBy(dx: -1, dy: -1).contains(rect),
                  abs(rect.width / rect.height - aspect) < aspect * 0.03,
                  candidate !== view, !candidate.isDescendant(of: view) else { return nil }
            return rect
        }
        var byShape: (UIView, CGRect)?
        func search(_ parent: UIView) -> (UIView, CGRect)? {
            for child in parent.subviews where !child.isHidden {
                if let rect = drawnRect(of: child) {
                    if String(describing: type(of: child)).contains("ContentPlatter") { return (child, rect) }
                    if rect.width > (byShape?.1.width ?? 0) { byShape = (child, rect) }
                }
                if let found = search(child) { return found }
            }
            return nil
        }
        for menu in window.subviews where String(describing: type(of: menu)).contains("ContextMenuContainer") {
            if let found = search(menu) { return found }
        }
        return byShape
    }

    /// The card's rounded corners, so the growing card starts in the same shape: the radius of the
    /// first layer in it (masks included) that's the card's own size.
    private func cornerRadius(of platter: UIView) -> CGFloat {
        let size = platter.bounds.size
        var queue = [platter.layer]
        while !queue.isEmpty {
            let layer = queue.removeFirst()
            if layer.cornerRadius > 0, abs(layer.bounds.width - size.width) < 2,
               abs(layer.bounds.height - size.height) < 2 {
                return layer.cornerRadius
            }
            if let mask = layer.mask { queue.append(mask) }
            queue.append(contentsOf: layer.sublayers ?? [])
        }
        return 24
    }

    private func applyBlocking(host: String?) async {
        if let version = await blocking.apply(to: contentController, host: host) {
            appliedHost = host
            appliedListsVersion = version
        }
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = settings.contentMode
        // Only what WebKit loads itself; never another app, and never our own scheme or files.
        guard !isStopped, let url = navigationAction.request.url,
              TabSession.webSchemes.contains(url.scheme?.lowercased() ?? "")
        else { return (.cancel, preferences) }
        if navigationAction.targetFrame?.isMainFrame == true {
            pendingMainFrameDecisions += 1
            defer { pendingMainFrameDecisions -= 1 }
            let host = url.host()?.lowercased()
            if host != appliedHost { await applyBlocking(host: host) }
        }
        return (isStopped || isHandedOff ? .cancel : .allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasCommitted = true
        if let navigation { effectiveContentMode = navigation.effectiveContentMode }
        spinner.stopAnimating()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        isBroken = true
        spinner.stopAnimating()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        isBroken = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isBroken = true
    }
}
