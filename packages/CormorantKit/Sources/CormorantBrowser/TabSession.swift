import CormorantBlocking
import CormorantCore
import Observation
import OSLog
import WebKit

/// One tab's live `WKWebView` plus the state the browser chrome renders from it.
@MainActor
@Observable
public final class TabSession {
    /// A main-frame load that failed; the browser shows it in place of the page.
    public struct LoadError: Equatable {
        public let message: String
        public let url: URL?
    }

    public let tabID: UUID
    public let webView: WKWebView
    /// The profile whose website data the web view runs on, read from the store it was built with
    /// (`profileID(of:)`). Fixed for the web view's life: a tab whose Space comes to use another
    /// profile gets a new web view (`BrowserStore.releaseSessionsOnOtherProfiles()`).
    public let profileID: UUID

    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    public private(set) var isLoading = false
    public private(set) var progress = 0.0
    /// The color WebKit paints under the page, which is what shows behind the status bar above the
    /// page's top. Nil until a page has committed (before that it's only the web view's own
    /// background), or if the chrome can't read it. Settled: see `pageBackgroundDidChange()`.
    public private(set) var pageBackground: PageBackground?
    /// The first page hasn't drawn yet (`coversFirstPage`): from its load until the page reports its
    /// first contentful paint (`firstPaintScript`), loading stops, or a few seconds after it commits.
    /// WebKit can show a white canvas for a moment before a page's own (dark) styles apply, so the
    /// browser keeps the wash over the page until then (`BrowserStore.showsWash`). Only for the first
    /// page: after that, WebKit keeps the last page up until the next one draws.
    public private(set) var isAwaitingFirstPaint = false
    /// The first page gets the wash (`isAwaitingFirstPaint`). Set by the store for a tab's first web
    /// view this run (a new tab, one restored at launch, a popup), before it loads; not for one rebuilt
    /// after it was let go, which the snapshot taken while it was up covers instead.
    @ObservationIgnored var coversFirstPage = false
    public private(set) var loadError: LoadError?
    /// A navigation in this tab (or its link menu's Download Linked File) became a download; the
    /// store hands it to its `DownloadCenter`.
    @ObservationIgnored var onDownload: ((WKDownload) -> Void)?
    /// Opened by a page (`window.open`, `target=_blank`): if its first load turns out to be a download,
    /// the tab closes again rather than staying blank, as in Safari.
    @ObservationIgnored var closesIfFirstLoadDownloads = false
    /// Current page zoom, one of `zoomSteps`. Per tab, not persisted.
    public private(set) var pageZoom: CGFloat = 1
    /// The content mode the last committed main-frame navigation actually got.
    public private(set) var effectiveContentMode: WKWebpagePreferences.ContentMode = .recommended
    /// Saved back/forward history (from eviction or the last launch) waiting to go back in.
    private(set) var pendingHistory: Any?
    /// Until the history is back in, `canGoBack` reads false.
    public var isRestoringHistory: Bool { pendingHistory != nil }

    @ObservationIgnored var onPageChange: ((URL?, String) -> Void)?
    /// A page arrived: a main-frame navigation committed, or the page changed its own address
    /// (`pushState`, a fragment). Not repeated for the same page twice in a row (reloads, fragments).
    /// `typed`: the page a load marked with `nextLoadIsTyped` brought.
    @ObservationIgnored var onVisit: ((_ url: URL, _ title: String, _ typed: Bool) -> Void)?
    /// The current page's title changed to something non-empty.
    @ObservationIgnored var onTitleChange: ((URL, String) -> Void)?
    /// The next `load(_:)` comes from the address field (for a new tab, its first load).
    @ObservationIgnored var nextLoadIsTyped = false
    /// That load's navigation, until it commits or fails. Tied to the navigation itself, so an older
    /// load's late cancellation doesn't clear it, and a load that never starts one (a fragment on
    /// the page already showing) doesn't hand it to the next link.
    @ObservationIgnored private var typedNavigation: WKNavigation?
    /// The last page `onVisit` reported (or `assumeVisited` took as read), by `BrowsingHistory.key(for:)`.
    @ObservationIgnored private var lastVisitKey: String?
    /// That page's address as it was reported, for its title.
    @ObservationIgnored private var lastVisitURL: URL?
    @ObservationIgnored var onPageLoaded: (() -> Void)?
    /// `window.open` / `target=_blank`: return a web view built from the configuration, or nil.
    @ObservationIgnored var onCreateWebView: ((WKWebViewConfiguration, WKNavigationAction) -> WKWebView?)?
    /// A link from the long-press menu, to open in a new tab (switched to unless `inBackground`),
    /// adopting the menu's preview web view when there is a `handoff`. Returns false if no tab opened.
    @ObservationIgnored public internal(set) var onOpenInNewTab: ((_ url: URL, _ inBackground: Bool, _ handoff: LinkPreviewHandoff?) -> Bool)?
    /// The Spaces other than this tab's that the long-press menu's Open in Space lists; none with only
    /// one Space.
    @ObservationIgnored public internal(set) var spacesToOpenLinksIn: (() -> [LinkSpaceOption])?
    /// A link from the long-press menu, to open in a background tab in another Space, adopting the
    /// preview's web view when there is a `handoff`. Returns false if no tab opened.
    @ObservationIgnored public internal(set) var onOpenInSpace: ((_ url: URL, _ spaceID: UUID, _ handoff: LinkPreviewHandoff?) -> Bool)?
    /// A link from the long-press menu, to open in a new Incognito tab, switched to. Returns false if
    /// no tab opened.
    @ObservationIgnored public internal(set) var onOpenInIncognito: ((URL) -> Bool)?
    /// Opens a link as a pane beside this tab, focused (`BrowserStore.openLinkInSplit`). False if it couldn't.
    @ObservationIgnored public internal(set) var onOpenInSplit: ((URL) -> Bool)?
    /// Whether a link from this tab could open as a pane beside it (`BrowserStore.canAddPane(beside:)`).
    @ObservationIgnored public internal(set) var canOpenLinkInSplit: (() -> Bool)?
    /// Until then, the next window the page asks WebKit for (its link menu's new-window item, chosen as
    /// Open Link in Split View) opens as a pane beside this tab rather than a tab of its own.
    @ObservationIgnored public var nextChildOpensInSplitUntil: Date?
    /// The sunglasses picked for Incognito, for the long-press menu's Open in Incognito.
    @ObservationIgnored public internal(set) var incognitoIcon: (() -> IncognitoIcon)?
    /// The page called `window.close()`.
    @ObservationIgnored var onClose: (() -> Void)?
    /// Takes away a tab a page opened only for a download (`closesIfFirstLoadDownloads`), unarchived.
    @ObservationIgnored var onDropForDownload: (() -> Void)?
    public var chrome: any TabChrome { coordinator.chrome }
    @ObservationIgnored var onProcessTerminated: (() -> Void)?
    /// The session, and with it its web view, is gone: nothing of it holds its profile's website data
    /// any more. Called on the main actor, before the web view itself is released; see `deinit`.
    @ObservationIgnored var onRelease: (() -> Void)?
    /// This tab is the one on screen. Off screen (including loading on the background stage), a page
    /// can't put up dialogs.
    @ObservationIgnored private(set) var isActiveTab = false
    /// On screen as a pane of the split in front without being its focused one (`BrowserStore.paneSessions`).
    @ObservationIgnored private(set) var isShownAsPane = false
    /// Sites on this tab asking for a username and password, for the app's sign-in sheet.
    public let signIns = SiteSignIns()
    /// Media is held while the tab loads unseen in the background; released when it's first shown.
    @ObservationIgnored private(set) var isMediaSuspendedUntilShown = false

    @ObservationIgnored public let blocking: BlockingService
    @ObservationIgnored private let contentController: WKUserContentController
    /// Made once the session exists, which its chrome is made with.
    @ObservationIgnored private var coordinator: WebViewCoordinator!
    @ObservationIgnored private let firstPaintHandler = FirstPaintHandler()
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// Host and lists version the current rules were applied for; nil until the first successful apply.
    @ObservationIgnored private var appliedHost: String?
    @ObservationIgnored private var appliedListsVersion: Int?
    /// Serializes rule applications so a slow one can't land after a newer one.
    @ObservationIgnored private var applyTask: Task<Int?, Never>?
    /// The web content process died while this tab wasn't on screen; reload when it is.
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var crashReloads: [Date] = []
    @ObservationIgnored private var lastRequestedURL: URL?
    /// Where the app keeps leave to read files opened in tabs.
    @ObservationIgnored var localFiles: LocalFiles?
    /// Leave to read the file this tab last loaded (`load(_:)`), held while it may be on screen:
    /// reloading it, or going back to it, asks WebKit for it again.
    @ObservationIgnored private var fileAccess: LocalFiles.Access?
    @ObservationIgnored private var hasCommittedPage = false
    /// The pages this tab loaded that were files, by address (without its fragment) rather than "the
    /// current page": going back to one from WebKit's page cache asks for no policy, so nothing would
    /// say it changed.
    private var fileDocuments: [URL: PageFile] = [:]
    /// Whether the main-frame navigation under way is a GET: a file a form posted for can't be fetched
    /// again by its address, so Share sends the link.
    @ObservationIgnored private var mainFrameIsGET = true
    @ObservationIgnored private var pageBackgroundTask: Task<Void, Never>?
    /// Takes the wash down if the page hasn't drawn in time (`awaitFirstPaint()`, `navigationDidCommit(_:)`).
    @ObservationIgnored private var firstPaintDeadline: Task<Void, Never>?
    /// Asked of WebKit for every navigation in this tab. Per tab, not persisted.
    @ObservationIgnored private(set) var requestedContentMode: WKWebpagePreferences.ContentMode = .recommended {
        didSet { webView.customUserAgent = Self.customUserAgent(for: requestedContentMode) }
    }

    /// Safari's page zoom steps.
    static let zoomSteps: [CGFloat] = [0.5, 0.75, 0.85, 1, 1.15, 1.25, 1.5, 1.75, 2, 2.5, 3]
    private static let crashReloadLimit = 3
    private static let crashReloadWindow: TimeInterval = 5 * 60
    /// Tells the app when the page first draws something (text, an image): a frame after its first
    /// contentful paint, so that frame is on screen. In the app's own script world, out of the page's
    /// reach, and added per session rather than in `makeConfiguration`: it needs the session's handler.
    private static let firstPaintScript = WKUserScript(source: """
        (() => {
          let sent = false
          const report = () => {
            if (sent) return
            sent = true
            requestAnimationFrame(() => webkit.messageHandlers.firstPaint.postMessage(null))
          }
          try {
            new PerformanceObserver((list) => {
              if (list.getEntries().some((entry) => entry.name === 'first-contentful-paint')) report()
            }).observe({ type: 'paint', buffered: true })
          } catch {}
        })()
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    /// Schemes WebKit loads itself. Anything else belongs to another app.
    public static let webSchemes: Set<String> = ["http", "https", "about", "blob", "data", "javascript"]
    /// Never acted on from inside a page: our own scheme (pages must not drive the app) and local files.
    public static let refusedSchemes: Set<String> = ["cormorant", "file"]

    /// Pages see Safari's user agent (`SafariUserAgent`), not an embedded web view's: sites like
    /// Google Meet turn the bare one away.
    public static let applicationNameForUserAgent: String = {
        #if os(iOS)
        SafariUserAgent.applicationName(system: ProcessInfo.processInfo.operatingSystemVersion, mobile: true)
        #else
        SafariUserAgent.applicationName(system: ProcessInfo.processInfo.operatingSystemVersion, mobile: false)
        #endif
    }()

    /// The user agent a web view asking WebKit for `mode` sets (`WKWebView.customUserAgent`), nil for
    /// WebKit's own. WebKit ends a desktop layout's with `applicationNameForUserAgent` too, which on an
    /// iPhone is mobile Safari's ending, so asking for the desktop site sends a Mac's Safari's whole.
    /// Not yet right on an iPad, where WebKit gives `.recommended` the desktop layout and so a Mac's
    /// start with mobile Safari's ending.
    public static func customUserAgent(for mode: WKWebpagePreferences.ContentMode) -> String? {
        #if os(iOS)
        mode == .desktop ? SafariUserAgent.desktop(system: ProcessInfo.processInfo.operatingSystemVersion) : nil
        #else
        nil
        #endif
    }

    /// A tab's web view configuration, on `profileID`'s website data. Link previews are built from it
    /// too (on their opener's profile), so a preview's web view can become a tab
    /// (`init(tabID:blocking:adopting:)`) with nothing configured differently.
    /// Configuration-level settings, user scripts included, belong here; anything that needs the
    /// session (script message handlers) goes in `init(tabID:blocking:webView:contentController:)`.
    /// Each web view gets its own content controller, so rules applied to one never touch another.
    public static func makeConfiguration(profileID: UUID, platform: any BrowserPlatform)
        -> (WKWebViewConfiguration, WKUserContentController) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore(for: profileID)
        configuration.applicationNameForUserAgent = applicationNameForUserAgent
        platform.configure(configuration)
        let contentController = WKUserContentController()
        addPageScripts(to: contentController)
        configuration.userContentController = contentController
        return (configuration, contentController)
    }

    /// Scripts every page runs, whatever made its web view (`makeConfiguration`, or WebKit for
    /// `window.open`). Not those that need the session: `init(tabID:blocking:webView:contentController:)`.
    private static func addPageScripts(to contentController: WKUserContentController) {
        contentController.addUserScript(CopyCommandScript.userScript)
    }

    /// The website data a profile's web views run on. The default profile has the app's default
    /// store, as every tab did before profiles, so nobody is signed out; Incognito has one kept in
    /// memory (`IncognitoData`); every other profile has its own persistent store, identified by the
    /// profile's ID. Not cached: a store can only be removed (`WKWebsiteDataStore.remove(forIdentifier:)`)
    /// once nothing holds it.
    static func dataStore(for profileID: UUID) -> WKWebsiteDataStore {
        switch profileID {
        case Profile.defaultID: .default()
        case Profile.incognitoID: IncognitoData.store
        default: WKWebsiteDataStore(forIdentifier: profileID)
        }
    }

    /// The profile `store` belongs to: Incognito for one kept in memory, else its identifier, or the
    /// default profile for the default store.
    public static func profileID(of store: WKWebsiteDataStore) -> UUID {
        store.isPersistent ? store.identifier ?? Profile.defaultID : Profile.incognitoID
    }

    /// The tab is in Incognito: nothing of its pages is kept (history, icons, its back/forward list).
    public var isIncognito: Bool { profileID == Profile.incognitoID }

    /// - Parameters:
    ///   - profileID: whose website data a new web view runs on.
    ///   - configuration: supplied by WebKit for `window.open`; the new view must be built from it,
    ///     and runs on its opener's website data whatever `profileID` says.
    convenience init(tabID: UUID, profileID: UUID, blocking: BlockingService,
                     configuration supplied: WKWebViewConfiguration? = nil, platform: any BrowserPlatform,
                     chrome: (TabSession) -> any TabChrome) {
        let configuration: WKWebViewConfiguration
        let contentController: WKUserContentController
        if let supplied {
            configuration = supplied
            contentController = WKUserContentController()
            Self.addPageScripts(to: contentController)
            configuration.userContentController = contentController
        } else {
            (configuration, contentController) = Self.makeConfiguration(profileID: profileID, platform: platform)
        }
        #if os(macOS)
        let webView = PageWebView(frame: .zero, configuration: configuration)
        #else
        let webView = WKWebView(frame: .zero, configuration: configuration)
        #endif
        self.init(tabID: tabID, blocking: blocking, webView: webView, contentController: contentController, chrome: chrome)
    }

    /// A tab that takes over a link preview's web view, page and all (see `LinkPreviewHandoff`).
    convenience init(tabID: UUID, blocking: BlockingService, adopting handoff: LinkPreviewHandoff,
                     chrome: (TabSession) -> any TabChrome) {
        self.init(tabID: tabID, blocking: blocking, webView: handoff.webView, contentController: handoff.contentController,
                  chrome: chrome)
        appliedHost = handoff.appliedHost
        appliedListsVersion = handoff.appliedListsVersion
        requestedContentMode = handoff.requestedContentMode
        // Its didSet doesn't run in an initializer of this class.
        webView.customUserAgent = Self.customUserAgent(for: requestedContentMode)
        effectiveContentMode = handoff.effectiveContentMode
        pageZoom = webView.pageZoom
        lastRequestedURL = handoff.requestedURL
        // Suspended while it was a preview; a tab plays media under the usual rules.
        webView.setAllMediaPlaybackSuspended(false)
        // Already committed, so no commit will say so; its color is the page's own already.
        hasCommittedPage = webView.url != nil
        if hasCommittedPage {
            pageBackground = self.chrome.pageBackground()
        }
    }

    private init(tabID: UUID, blocking: BlockingService, webView: WKWebView, contentController: WKUserContentController,
                 chrome makeChrome: (TabSession) -> any TabChrome) {
        self.tabID = tabID
        self.blocking = blocking
        self.webView = webView
        profileID = Self.profileID(of: webView.configuration.websiteDataStore)
        self.contentController = contentController
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        #if DEBUG
        webView.isInspectable = true
        #endif
        coordinator = WebViewCoordinator(session: self, chrome: makeChrome(self))
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        firstPaintHandler.session = self
        contentController.addUserScript(Self.firstPaintScript)
        contentController.add(firstPaintHandler, contentWorld: .defaultClient, name: "firstPaint")
        observe()
    }

    /// The browser can let go of a session while a view still shows it (the caret sheet, under
    /// Settings, keeps the one it opened with until Settings closes), so a deleted profile's data
    /// store waits for this rather than a guess at how long that takes.
    isolated deinit {
        onRelease?()
    }

    /// Installs blocking rules, then performs the tab's first load: restoring saved back/forward
    /// history if there is any, else loading `url`.
    func start(loading url: URL?, restoring interactionState: Any? = nil) {
        // A file's page opens anew: restored history would ask for it without leave to read it.
        let interactionState = url?.isFileURL == true ? nil : interactionState
        let host = url?.host()?.lowercased()
        pendingHistory = interactionState
        // A reload after a content-process crash (which clears `webView.url`) needs it, history or not.
        lastRequestedURL = url
        if url != nil { awaitFirstPaint() }
        Task {
            defer { pendingHistory = nil }
            await applyBlocking(host: host)
            guard webView.url == nil, !webView.isLoading else { return }
            if let interactionState {
                webView.interactionState = interactionState
            }
            // No history, or WebKit rejected it (saved by another WebKit version): just the page. Or
            // the tab moved on after its history was saved (the app was killed without going inactive):
            // its newer page goes on top.
            if let url, webView.backForwardList.currentItem?.url != url {
                load(url)
            }
        }
    }

    /// Installs already-compiled rules synchronously, for a web view WebKit is about to navigate itself.
    func installCachedBlocking(for url: URL?) {
        let host = url?.host()?.lowercased()
        let cached = blocking.cachedLists(for: host)
        contentController.removeAllContentRuleLists()
        for list in cached.lists { contentController.add(list) }
        appliedHost = host
        appliedListsVersion = cached.version
    }

    public func load(_ url: URL) {
        signIns.userDidNavigate()
        lastRequestedURL = url
        let navigation: WKNavigation?
        if url.isFileURL {
            // Only a file the app was handed (`LocalFiles`), and only it: the folder it's in may not be
            // readable (the sandbox gives the file alone), and a page mustn't read what's beside it.
            guard let access = localFiles?.open(url) else {
                stopAwaitingFirstPaint()
                loadError = LoadError(message: "Cormorant can't open this file anymore. Open it again from the Finder.", url: url)
                return
            }
            fileAccess = access
            awaitFirstPaint()
            navigation = webView.loadFileURL(access.url, allowingReadAccessTo: access.url)
        } else {
            awaitFirstPaint()
            navigation = webView.load(URLRequest(url: url))
        }
        typedNavigation = nextLoadIsTyped ? navigation : nil
        nextLoadIsTyped = false
    }

    public func goBack() { webView.goBack() }
    public func goForward() { webView.goForward() }

    /// The pages Back would step through, nearest first. Not observed: a view reading it re-renders
    /// only for what else it reads (the caret sheet's row also reads the URL, `canGoBack` and
    /// `isLoading`, so its list can trail a page's own navigation until that load finishes).
    public var backHistory: [WKBackForwardListItem] { webView.backForwardList.backList.reversed() }
    /// The pages Forward would step through, nearest first.
    public var forwardHistory: [WKBackForwardListItem] { webView.backForwardList.forwardList }

    /// Jumps straight to a page in the tab's history (the Back / Forward long-press menu).
    public func go(to item: WKBackForwardListItem) { webView.go(to: item) }

    public func reloadOrStop() {
        if isLoading { webView.stopLoading() } else { reload() }
    }

    // MARK: Page actions

    public var canZoomIn: Bool { pageZoom < Self.zoomSteps[Self.zoomSteps.count - 1] - 0.001 }
    public var canZoomOut: Bool { pageZoom > Self.zoomSteps[0] + 0.001 }

    public func zoomIn() {
        if let next = Self.zoomSteps.first(where: { $0 > pageZoom + 0.001 }) { setPageZoom(next) }
    }

    public func zoomOut() {
        if let previous = Self.zoomSteps.last(where: { $0 < pageZoom - 0.001 }) { setPageZoom(previous) }
    }

    public func resetZoom() { setPageZoom(1) }

    private func setPageZoom(_ zoom: CGFloat) {
        pageZoom = zoom
        webView.pageZoom = zoom
    }

    /// The page is showing its desktop layout (as committed, not just requested).
    public var isDesktopSite: Bool { effectiveContentMode == .desktop }

    /// Asks for the other layout for the rest of this tab's life and reloads.
    /// Like Safari, goes back to the URL the page was first requested at, so a user-agent
    /// redirect (`example.com` to `m.example.com`) is undone rather than reloaded.
    /// Only a change of site counts: other redirects (http to https, adding `www.`) and `replaceState`
    /// would load a stale URL or add a duplicate history entry, so those just reload.
    public func toggleDesktopSite() {
        requestedContentMode = isDesktopSite ? .mobile : .desktop
        let site = { (url: URL?) in url?.host().map(BlockingPreferences.normalize(host:)) }
        if let initial = webView.backForwardList.currentItem?.initialURL, site(initial) != site(webView.url) {
            load(initial)
        } else {
            reload()
        }
    }

    /// Zoom and requested layout, carried over to a rebuilt web view or a popup from this tab.
    public struct ViewSettings {
        public let pageZoom: CGFloat
        public let contentMode: WKWebpagePreferences.ContentMode
    }

    public var viewSettings: ViewSettings {
        ViewSettings(pageZoom: pageZoom, contentMode: requestedContentMode)
    }

    /// Call before the first navigation, so it already gets the requested layout.
    public func apply(_ settings: ViewSettings) {
        requestedContentMode = settings.contentMode
        setPageZoom(settings.pageZoom)
    }

    /// Re-applies rules for the current host after a preferences or list change.
    func reapplyBlocking(reload: Bool) {
        let host = webView.url?.host()?.lowercased()
        Task {
            await applyBlocking(host: host)
            if reload { self.reload() }
        }
    }

    /// Clears the error view and loads the failed URL again.
    public func retry() {
        let url = loadError?.url
        loadError = nil
        // A page restored from history that failed to come back is reloaded in place; loading it
        // would add a second back entry for it.
        if let url, webView.backForwardList.currentItem?.url != url { load(url) } else { reload() }
    }

    /// Call when this tab becomes the one on screen.
    func didBecomeActiveTab() {
        isActiveTab = true
        if isMediaSuspendedUntilShown {
            isMediaSuspendedUntilShown = false
            webView.setAllMediaPlaybackSuspended(false)
        }
        chrome.tabDidBecomeActive()
        signIns.tabDidBecomeActive()
        if needsReload { recoverFromCrash() }
    }

    /// The browser has let go of this session (`BrowserStore.releaseWebView`): its page stops loading
    /// and playing, and reports nothing more to the tab, in case a view holds it a while longer.
    /// `onRelease` stays, to say when it's finally gone, and `onDownload`, so a download it started
    /// just before (Download Linked File answers later) is still tracked.
    func detach() {
        webView.stopLoading()
        webView.setAllMediaPlaybackSuspended(true)
        onPageChange = nil
        onVisit = nil
        onTitleChange = nil
        onPageLoaded = nil
        onCreateWebView = nil
        onOpenInNewTab = nil
        onOpenInSplit = nil
        canOpenLinkInSplit = nil
        spacesToOpenLinksIn = nil
        onOpenInSpace = nil
        onOpenInIncognito = nil
        onClose = nil
        onDropForDownload = nil
        onProcessTerminated = nil
        signIns.detach()
        chrome.sessionDidDetach()
    }

    /// For a tab loading in the background: nothing plays (or is heard) until it's shown.
    func suspendMediaUntilShown() {
        guard !isActiveTab, !isShownAsPane, !isMediaSuspendedUntilShown else { return }
        isMediaSuspendedUntilShown = true
        webView.setAllMediaPlaybackSuspended(true)
    }

    /// Call when it shows as a pane of the split in front (true) without being its focused one, or stops
    /// (false). Its page plays and can put up dialogs, as the tab in front's does.
    func setShownAsPane(_ shown: Bool) {
        guard shown != isShownAsPane else { return }
        isShownAsPane = shown
        guard shown else { return }
        if isMediaSuspendedUntilShown {
            isMediaSuspendedUntilShown = false
            webView.setAllMediaPlaybackSuspended(false)
        }
        if needsReload { recoverFromCrash() }
    }

    /// Call when another tab takes the screen.
    func didResignActiveTab() {
        isActiveTab = false
        chrome.tabDidResignActive()
        signIns.tabDidResignActive()
    }

    // MARK: Called by the coordinator

    func policy(for action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.targetFrame?.isMainFrame == true {
            mainFrameIsGET = (action.request.httpMethod ?? "GET").uppercased() == "GET"
        }
        guard let url = action.request.url else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        // The file this tab opened, again: a reload, Back to it, a link to a part of it.
        if scheme == "file", let fileAccess, LocalFiles.key(for: url) == LocalFiles.key(for: fileAccess.url) {
            return .allow
        }
        if Self.refusedSchemes.contains(scheme) {
            Logger.app.notice("Cancelled in-page navigation to \(scheme, privacy: .public): URL")
            return .cancel
        }
        if !Self.webSchemes.contains(scheme) {
            handleExternal(url, action: action)
            return .cancel
        }
        // `<a download>`: saved, whatever the response would have been.
        if action.shouldPerformDownload { return .download }
        // In any frame, a `target=_blank` link's (no target frame) too: cancelled here, it opens no window.
        if action.navigationType == .linkActivated, let request = chrome.newTab(for: action),
           onOpenInNewTab?(url, request.inBackground, nil) == true {
            return .cancel
        }
        // A file's tab stays on its file: a page it goes to opens in a tab of its own. On the web the
        // tab would sync, and Back to the file would then take it off every other device.
        if fileAccess != nil, action.targetFrame?.isMainFrame == true {
            if scheme == "http" || scheme == "https" { _ = onOpenInNewTab?(url, false, nil) }
            return .cancel
        }
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        let host = url.host()?.lowercased()
        // A re-apply may be in flight (toggle, list change) and may have been started with the
        // previous page's host; wait for it, then re-check against this navigation's host.
        _ = await applyTask?.value
        if host != appliedHost || appliedListsVersion != blocking.listsVersion {
            await applyBlocking(host: host)
        }
        return .allow
    }

    /// What the server says to save (`Content-Disposition: attachment`) is saved, in a frame too (a
    /// common way to start one). In the page itself, so is what WebKit can't show, and a pass,
    /// calendar file or AR model even where WebKit could show it (as text), for its system viewer.
    /// Not in a frame (an ad's, a tracker's), not an empty response (204, 205: nothing to show or
    /// save), and not an error page, which shows as WebKit shows it.
    func policy(for response: WKNavigationResponse) -> WKNavigationResponsePolicy {
        let status = (response.response as? HTTPURLResponse)?.statusCode
        if status == 204 || status == 205 { return .allow }
        if Self.isAttachment(response.response) { return .download }
        guard response.isForMainFrame else { return .allow }
        let url = response.response.url
        guard (status ?? 200) < 400 else {
            remember(nil, at: url)
            return .allow
        }
        let handoff = DownloadHandoff(mimeType: response.response.mimeType, filename: response.response.suggestedFilename ?? "")
        guard response.canShowMIMEType, handoff == nil else { return .download }
        let http = response.response as? HTTPURLResponse
        let file = url.flatMap {
            PageFile(url: $0, mimeType: response.response.mimeType, suggestedFilename: response.response.suggestedFilename,
                     version: PageFile.version(etag: http?.value(forHTTPHeaderField: "ETag"),
                                               lastModified: http?.value(forHTTPHeaderField: "Last-Modified")),
                     expectedLength: response.response.expectedContentLength)
        }
        remember(mainFrameIsGET ? file : nil, at: url)
        return .allow
    }

    /// The page on screen, if it is a file WebKit shows (a PDF, an image): Share hands over the file.
    public var shownFile: PageFile? {
        webView.url.flatMap { fileDocuments[Self.withoutFragment($0)] }
    }

    private func remember(_ file: PageFile?, at url: URL?) {
        guard let url = url.map(Self.withoutFragment) else { return }
        if file != nil, fileDocuments[url] == nil, fileDocuments.count >= 32 {
            fileDocuments.removeAll() // A tab with that many files open in turn: Share falls back to the link.
        }
        fileDocuments[url] = file
    }

    /// WebKit keeps a fragment from before a redirect, and `#page=2` doesn't make it another file.
    private static func withoutFragment(_ url: URL) -> URL {
        guard url.fragment != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        return parts.url ?? url
    }

    static func isAttachment(_ response: URLResponse) -> Bool {
        DownloadHandoff.isAttachment(contentDisposition: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition"))
    }

    /// A navigation became `download`.
    func navigationDidBecomeDownload(_ download: WKDownload) {
        onDownload?(download)
        // Nothing to show in a tab a page opened only for this: it goes, as Safari's does.
        if closesIfFirstLoadDownloads, !hasCommittedPage, webView.backForwardList.currentItem == nil {
            // Not from inside WebKit's callback, which the closing tab's web view is still in.
            Task { @MainActor [weak self] in self?.onDropForDownload?() }
        }
    }

    /// Download Linked File, from the link menu.
    public func downloadLinkedFile(_ url: URL) {
        webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
            self?.onDownload?(download)
        }
    }

    func createWebView(configuration: WKWebViewConfiguration, for action: WKNavigationAction) -> WKWebView? {
        if let url = action.request.url, let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
           !Self.webSchemes.contains(scheme) {
            nextChildOpensInSplitUntil = nil
            if !Self.refusedSchemes.contains(scheme) { handleExternal(url, action: action) }
            return nil
        }
        return onCreateWebView?(configuration, action)
    }

    func navigationDidStart() {
        loadError = nil
    }

    func navigationDidFail(_ navigation: WKNavigation?, error: any Error) {
        if let navigation, navigation === typedNavigation { typedNavigation = nil }
        let error = error as NSError
        // Cancelled (a newer navigation replaced this one) and "frame load interrupted" (we cancelled
        // it ourselves: downloads, other apps) aren't failures the user needs to see.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", [102, 204].contains(error.code) { return }
        let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url ?? lastRequestedURL
        loadError = LoadError(message: error.localizedDescription, url: url)
    }

    func navigationDidCommit(_ navigation: WKNavigation) {
        effectiveContentMode = navigation.effectiveContentMode
        hasCommittedPage = true
        // A page can draw without a contentful paint (a canvas) while its load never ends (a request
        // that hangs): it's not left under the wash, where taps still reach it, for long.
        if isAwaitingFirstPaint { stopAwaitingFirstPaint(after: .seconds(3)) }
        pageBackgroundDidChange()
        // Consumed even when the page doesn't count as a new visit (the address of the page already
        // showing), so it doesn't carry over to the next link.
        let typed = navigation === typedNavigation
        if typed { typedNavigation = nil }
        reportVisit(typed: typed)
    }

    private func reportVisit(typed: Bool = false) {
        guard let url = webView.url, let key = BrowsingHistory.key(for: url), key != lastVisitKey else { return }
        lastVisitKey = key
        lastVisitURL = url
        onVisit?(url, webView.title ?? "", typed)
    }

    /// `url` was already counted (or is a page coming back, not a visit: a tab restored at launch or
    /// rebuilt after its web view was let go), so its arrival isn't reported again.
    func assumeVisited(_ url: URL?) {
        lastVisitKey = url.flatMap(BrowsingHistory.key(for:))
        lastVisitURL = url
    }

    func pageDidFinishLoading() { onPageLoaded?() }
    func pageDidRequestClose() { onClose?() }

    /// The page drew its first text or image (`firstPaintScript`).
    func pageDidPaint() { stopAwaitingFirstPaint() }

    func webContentProcessDidTerminate() {
        Logger.app.error("Web content process terminated for tab \(self.tabID, privacy: .public)")
        needsReload = true
        onProcessTerminated?()
    }

    /// Reloads after a content-process crash, at most `crashReloadLimit` times per `crashReloadWindow`;
    /// past that the error view offers a manual retry instead of looping.
    func recoverFromCrash() {
        guard needsReload else { return }
        needsReload = false
        let now = Date.now
        crashReloads.removeAll { now.timeIntervalSince($0) > Self.crashReloadWindow }
        guard crashReloads.count < Self.crashReloadLimit else {
            loadError = LoadError(message: "This page stopped working several times.", url: webView.url ?? lastRequestedURL)
            return
        }
        crashReloads.append(now)
        reload()
    }

    /// - Parameter fromOrigin: everything fetched again from the server, nothing from the cache
    ///   (a hard reload).
    public func reload(fromOrigin: Bool = false) {
        // The first page again after it failed or was stopped: covered as it was the first time.
        awaitFirstPaint()
        // After a content-process crash `url` is nil but the history survives: reloading its current
        // item keeps the tab where it was, where loading `lastRequestedURL` would add an entry.
        if webView.url != nil || webView.backForwardList.currentItem != nil {
            if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        } else if let lastRequestedURL {
            load(lastRequestedURL)
        }
    }

    // MARK: Private

    @discardableResult
    private func applyBlocking(host: String?) async -> Bool {
        let previous = applyTask
        let task = Task { [blocking, contentController] in
            _ = await previous?.value
            return await blocking.apply(to: contentController, host: host)
        }
        applyTask = task
        guard let version = await task.value else { return false }
        appliedHost = host
        appliedListsVersion = version
        return true
    }

    /// Other apps only open from a tap on a link, and only after the user confirms.
    private func handleExternal(_ url: URL, action: WKNavigationAction) {
        guard action.navigationType == .linkActivated else {
            Logger.app.notice("Cancelled non-user navigation to \(url.scheme ?? "", privacy: .public): URL")
            return
        }
        confirmOpeningInOtherApp(url)
    }

    /// Asks before handing `url` to the app that owns its scheme.
    public func confirmOpeningInOtherApp(_ url: URL) {
        present(.openInOtherApp(url, appName: Self.appName(for: url)))
    }

    /// Puts up `dialog` over this tab, if it's the one on screen (a background tab loading on the stage
    /// is in the window, but its dialogs mustn't appear). Returns false if it wasn't put up.
    @discardableResult
    public func present(_ dialog: PageDialog) -> Bool {
        (isActiveTab || isShownAsPane) && chrome.present(dialog)
    }

    private static func appName(for url: URL) -> String {
        switch url.scheme?.lowercased() {
        case "mailto": "Mail"
        case "tel": "Phone"
        case "sms": "Messages"
        case "facetime", "facetime-audio": "FaceTime"
        case "itms-apps", "itms-appss": "App Store"
        case "maps": "Maps"
        case let scheme?: url.host().flatMap { $0.isEmpty ? nil : "\(scheme) (\($0))" } ?? scheme
        case nil: "another app"
        }
    }

    private func observe() {
        // WKWebView posts these KVO changes on the main thread.
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.canGoBack = web.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.canGoForward = web.canGoForward }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.loadingDidChange(web.isLoading) }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.progress = web.estimatedProgress }
            },
            webView.observe(\.url, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    self?.onPageChange?(web.url, web.title ?? "")
                    // The address also changes when a navigation starts, before anything has loaded;
                    // that one reports at commit. One that changes with nothing loading by the next
                    // turn is the page moving itself (`pushState`).
                    let url = web.url
                    Task { [weak self] in
                        guard let self, !self.webView.isLoading, self.webView.url == url else { return }
                        self.reportVisit()
                    }
                }
            },
            webView.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.pageBackgroundDidChange() }
            },
            webView.observe(\.title, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    self?.onPageChange?(web.url, web.title ?? "")
                    // For the page last counted, not `web.url`: mid-navigation that's already the next
                    // page's address while the title is still this one's.
                    if let self, let url = self.lastVisitURL,
                       web.url.flatMap(BrowsingHistory.key(for:)) == self.lastVisitKey,
                       let title = web.title, !title.isEmpty {
                        self.onTitleChange?(url, title)
                    }
                }
            },
        ]
    }

    /// Puts the wash up for the first page's load, if this session covers it (`coversFirstPage`) and
    /// nothing has committed yet: from its own loads, and from the store for a popup, which WebKit
    /// loads itself. Comes down without a page if no load gets going (a popup its opener never
    /// navigates): nothing loading a moment later means nothing is coming.
    func awaitFirstPaint() {
        guard coversFirstPage, !hasCommittedPage else { return }
        isAwaitingFirstPaint = true
        firstPaintDeadline?.cancel()
        firstPaintDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, !webView.isLoading, !hasCommittedPage else { return }
            stopAwaitingFirstPaint()
        }
    }

    /// Takes the wash down, now or `after` a while (unless something else does first).
    private func stopAwaitingFirstPaint(after delay: Duration? = nil) {
        firstPaintDeadline?.cancel()
        guard let delay else {
            if isAwaitingFirstPaint { isAwaitingFirstPaint = false }
            return
        }
        firstPaintDeadline = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            stopAwaitingFirstPaint()
        }
    }

    /// Loading stopped (finished, failed, cancelled, a download) without the page saying it drew, as a
    /// page with nothing contentful never will: the wash goes after a moment for the last paint, unless
    /// another load has started by then.
    private func loadingDidChange(_ isLoading: Bool) {
        self.isLoading = isLoading
        guard !isLoading, isAwaitingFirstPaint else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !webView.isLoading else { return }
            stopAwaitingFirstPaint()
        }
    }

    /// Takes WebKit's under-page color once it has held for a moment. Around a load WebKit passes
    /// through a placeholder (white) for ~100 ms before the page's own, which would flip the status
    /// bar's style and flash the iPhone Duo's status-bar column.
    public func pageBackgroundDidChange() {
        pageBackgroundTask?.cancel()
        pageBackgroundTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, hasCommittedPage else { return }
            let background = chrome.pageBackground()
            if background != pageBackground { pageBackground = background }
        }
    }
}

/// Receives `firstPaintScript`'s message for its session. Held weakly: the content controller keeps
/// its handlers for the web view's life.
private final class FirstPaintHandler: NSObject, WKScriptMessageHandler {
    weak var session: TabSession?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        session?.pageDidPaint()
    }
}
