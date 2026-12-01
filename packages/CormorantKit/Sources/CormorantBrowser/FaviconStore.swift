import CormorantCore
import Foundation
import ImageIO
import Observation
import OSLog
import UniformTypeIdentifiers
import WebKit

/// Site icons for the tab switcher and search rows, keyed by `FaviconSelector.hostKey(for:)`.
/// Fetched after a page finishes loading, and for a tab whose page isn't open here (one another
/// device sent) without loading it (`fetchMissing`); kept small on disk, in Application Support
/// (not Caches, which the system empties when storage runs low), until the site leaves the tabs,
/// archive and history (`forgetSites`). All IO and decoding is off the main actor, and every failure
/// just leaves the site without an icon.
@MainActor
@Observable
public final class FaviconStore {
    /// A cached icon older than this is fetched again on the next visit, so a site's new icon shows up.
    static let refreshInterval: TimeInterval = 24 * 60 * 60
    /// After a fetch where nothing usable came back, the host isn't tried again for this long.
    static let failureRetryInterval: TimeInterval = 60 * 60
    /// Declared icons tried per fetch, before `/favicon.ico`.
    static let maxDeclaredAttempts = 4
    nonisolated static let maxPixelSize = 96
    nonisolated static let maxResponseBytes = 512 * 1024
    /// Rejects absurd dimensions before decoding: a small PNG can still expand to gigabytes.
    nonisolated static let maxSourcePixels = 4096
    /// An ICO holds a handful of sizes; anything with more images isn't worth parsing.
    nonisolated static let maxImagesPerFile = 16
    /// A page whose main thread is stuck mustn't hold its host's fetch open.
    static let scriptTimeout: Duration = .seconds(3)
    /// Background fetches (`fetchMissing`) running at once.
    static let maxBackgroundFetches = 4
    /// After a background fetch got nothing, the host isn't tried in the background again for this
    /// long (saved, so a relaunch doesn't ask again). Page loads don't wait for it.
    static let backgroundRetryInterval: TimeInterval = 24 * 60 * 60
    /// A page's HTML is read this far at most, looking for its head.
    nonisolated static let maxPageBytes = 256 * 1024

    /// One observable slot per host, so an icon arriving re-renders only the views showing that host.
    /// Not evicted: at most 96 px each, one per site visited this launch.
    @ObservationIgnored private var slots: [String: Slot] = [:]

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let session: URLSession
    /// Hosts whose disk copy has been looked for (or is being).
    @ObservationIgnored private var diskChecked: Set<String> = []
    /// Earliest time each host may be fetched again; unset until the host's disk copy (if any) is checked.
    @ObservationIgnored private var nextFetch: [String: Date] = [:]
    @ObservationIgnored private var fetching: Set<String> = []
    /// Hosts with an icon on disk, found or written this launch: no background fetch, and no
    /// decoding until a view asks.
    @ObservationIgnored private var onDisk: Set<String> = []
    /// Hosts waiting for a background fetch, first asked first (from `backgroundNext` on), and how
    /// many are running.
    @ObservationIgnored private var backgroundQueue: [(key: String, url: URL)] = []
    @ObservationIgnored private var backgroundNext = 0
    @ObservationIgnored private var backgroundQueued: Set<String> = []
    @ObservationIgnored private var backgroundRunning = 0
    /// After a background fetch got nothing, when it may be tried in the background again
    /// (`backgroundRetryInterval`), saved with `saveFailuresSoon`. A page load doesn't wait for it:
    /// with the page's cookies, it may get what the background one couldn't.
    @ObservationIgnored private var backgroundRetry: [String: Date] = [:]
    @ObservationIgnored private var failuresSave: Task<Void, Never>?
    @ObservationIgnored private var failuresChangedDuringSave = false
    /// Counts `forgetSites` calls, with the sites the last one kept: a background fetch that ends
    /// after its site was forgotten throws its icon away.
    @ObservationIgnored private var forgetCount = 0
    @ObservationIgnored private var keptSites: Set<String> = []
    /// The pages' user agent, for background fetches to send too; saved, for those before any page
    /// has loaded this launch, and looked up once (`backgroundUserAgent`) on a device with none.
    @ObservationIgnored private var userAgent: String?
    @ObservationIgnored private var userAgentLookup: Task<String?, Never>?
    /// The folder made, the old one's icons moved in; what was saved there.
    @ObservationIgnored private let ready: Task<Saved, Never>
    @ObservationIgnored private var appliedSaved = false
    /// For tests on `FixtureServer`: background fetches skip local hosts (a page another device opened
    /// on its own network isn't this one's to probe, and on the iPhone it asks for local network access).
    @ObservationIgnored var backgroundFetchesLocalHosts = false

    nonisolated private static let log = Logger(subsystem: "dev.baldyeagle.cormorant", category: "favicons")
    /// Reads every `<link>` whose rel mentions an icon. Runs in the client world, so the page's own
    /// scripts (a patched `Array.from`, a hostile `querySelectorAll`) can't interfere or see it.
    private static let linksScript = """
        const links = Array.from(document.querySelectorAll('link[rel][href]'))
            .filter(l => l.rel.toLowerCase().includes('icon'))
            .slice(0, 32)
            .map(l => ({ href: l.href, rel: l.rel, sizes: l.getAttribute('sizes'), type: l.getAttribute('type') }));
        return { links, userAgent: navigator.userAgent };
        """

    /// The icons' folder unless told otherwise. Not backed up: they come back from the sites.
    public static var defaultDirectory: URL {
        .applicationSupportDirectory.appending(path: "Favicons", directoryHint: .isDirectory)
    }

    /// Where icons were kept before, which the system could empty at any time.
    static var legacyDirectory: URL {
        .cachesDirectory.appending(path: "Favicons", directoryHint: .isDirectory)
    }

    /// `directory` nil: `defaultDirectory`, with any icons left in `legacyDirectory` moved in. A
    /// folder given (tests) takes icons from `movingFrom` only.
    public init(directory: URL? = nil, movingFrom legacy: URL? = nil) {
        let directory = directory ?? Self.defaultDirectory
        let legacy = legacy ?? (directory == Self.defaultDirectory ? Self.legacyDirectory : nil)
        self.directory = directory
        ready = Task { await Self.prepare(directory, movingFrom: legacy) }
        // Ephemeral with no cookies or cache: an icon fetch must not carry or set the user's session.
        // Only where that met a sign-in does the page itself fetch its own icon (`downloadThroughPage`).
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration)
    }

    /// The icon for `url`'s site, if one is known. Read from a view body: the first ask for a host
    /// starts a disk lookup, and the view re-renders when it (or a later fetch) lands.
    public func icon(for url: URL?) -> CGImage? {
        guard let url, let key = FaviconSelector.hostKey(for: url) else { return nil }
        if diskChecked.insert(key).inserted {
            Task { await loadFromDisk(key) }
        }
        return slot(for: key).image
    }

    /// `icon(for:)` shrunk to `pixels` on its longer side, for a view to draw at its own size. Left
    /// to the screen, a 96 px icon drawn at 16 skips most of its pixels and comes out broken up.
    public func icon(for url: URL?, pixels: Int) -> CGImage? {
        guard let image = icon(for: url), let key = url.flatMap(FaviconSelector.hostKey(for:)) else { return nil }
        let slot = slot(for: key)
        if let sized = slot.sized[pixels] { return sized }
        let sized = Self.shrunk(image, to: pixels) ?? image
        slot.sized[pixels] = sized
        return sized
    }

    /// What `icon(for:)` says about drawing it and the tile around it (`IconLook`), worked out once
    /// per icon.
    public func look(for url: URL?) -> IconLook? {
        guard let image = icon(for: url), let key = url.flatMap(FaviconSelector.hostKey(for:)) else { return nil }
        let slot = slot(for: key)
        if let look = slot.look { return look }
        let look = IconLook(image: image)
        slot.look = look
        return look
    }

    nonisolated static func shrunk(_ image: CGImage, to pixels: Int) -> CGImage? {
        let longer = max(image.width, image.height)
        guard pixels > 0, longer > pixels,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: max(1, image.width * pixels / longer),
                                      height: max(1, image.height * pixels / longer), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }

    /// Whether `url`'s site's icon is being fetched now (for tests to wait on).
    func isFetching(_ url: URL) -> Bool {
        FaviconSelector.hostKey(for: url).map(fetching.contains) ?? false
    }

    /// Call when a main-frame load finishes. Fetches the site's icon unless a recent one is cached.
    func pageDidLoad(in webView: WKWebView) {
        guard let pageURL = webView.url, ["http", "https"].contains(pageURL.scheme?.lowercased() ?? ""),
              let key = FaviconSelector.hostKey(for: pageURL), !fetching.contains(key)
        else { return }
        if let next = nextFetch[key], next > .now { return }
        fetching.insert(key)
        // Weak: a closed tab's web view (and its page, audio and all) must not outlive the tab while
        // icons download.
        Task { [weak webView] in
            defer { fetching.remove(key) }
            if nextFetch[key] == nil, let modified = await loadFromDisk(key),
               modified.addingTimeInterval(Self.refreshInterval) > .now {
                return
            }
            // Scoped so the web view is released before the downloads start.
            let page: PageInfo? = if let webView { await pageInfo(in: webView, key: key) } else { nil }
            guard let page else { return } // Script failed or the tab went away; the next load retries.
            noteUserAgent(page.userAgent)
            // A page can declare dozens of dead links; at 10 s each, cap the attempts but keep the fallback.
            let ranked = FaviconSelector.best(from: page.candidates, pageURL: pageURL)
            let urls = ranked.dropLast().prefix(Self.maxDeclaredAttempts) + ranked.suffix(1)
            let request = Request(userAgent: page.userAgent, pageHost: pageURL.host()?.lowercased())
            let result = await Self.download(Array(urls), session: session, request: request, to: file(for: key))
            if let image = result.image {
                store(image, for: key)
                nextFetch[key] = .now.addingTimeInterval(Self.refreshInterval)
            } else if !result.signInURLs.isEmpty {
                // Behind a sign-in (Cloudflare Access, say), where a request without the page's cookies
                // gets only the sign-in page: the page fetches those itself. Weak: a tab closed meanwhile
                // doesn't wait on it. (Cached by host like any icon, so a Space on another profile shows
                // it too.)
                if let image = await downloadThroughPage(result.signInURLs, in: { [weak webView] in webView }, key: key) {
                    store(image, for: key)
                    nextFetch[key] = .now.addingTimeInterval(Self.refreshInterval)
                } else {
                    // Likely signed out: the next load, signed in by then, tries again.
                    nextFetch.removeValue(forKey: key)
                }
            } else {
                Self.log.debug("No usable icon for \(key, privacy: .private)")
                nextFetch[key] = .now.addingTimeInterval(Self.failureRetryInterval)
            }
        }
    }

    /// Drops every cached icon (memory and disk) except those for `urls`' sites, so the cache stops
    /// recording where the user has been. Background fetches for the others stop, and any that ends
    /// after this keeps nothing.
    func forgetSites(except urls: [URL]) {
        let keep = Set(urls.compactMap(FaviconSelector.hostKey(for:)))
        for key in slots.keys where !keep.contains(key) { slots[key]?.image = nil }
        diskChecked = diskChecked.intersection(keep)
        onDisk = onDisk.intersection(keep)
        nextFetch = nextFetch.filter { keep.contains($0.key) }
        backgroundRetry = backgroundRetry.filter { keep.contains($0.key) }
        saveFailuresSoon()
        backgroundQueue = backgroundQueue[backgroundNext...].filter { keep.contains($0.key) }
        backgroundNext = 0
        backgroundQueued = backgroundQueued.intersection(keep)
        forgetCount += 1
        keptSites = keep
        let keepFiles = Set(keep.map { file(for: $0).lastPathComponent })
        let directory = directory
        let ready = ready
        Task {
            _ = await ready.value
            await Self.deleteIcons(in: directory, except: keepFiles)
        }
    }

    /// Fetches the icon of each of `urls`' sites that has none here, without loading the page: for
    /// tabs another device sent, and ones whose icon this device lost. The site's front page (never
    /// the tab's own page: a GET can spend a one-time link) is read for its icon links, without
    /// cookies, and the best is downloaded as after a page load. In the order given, a few at a time.
    /// A site with an icon on disk isn't fetched (page loads refresh those); one that got nothing
    /// isn't tried again in the background for `backgroundRetryInterval`; local hosts, by name or by
    /// address, are skipped.
    func fetchMissing(for urls: [URL]) {
        let now = Date.now
        for url in urls {
            guard let key = FaviconSelector.hostKey(for: url), !backgroundQueued.contains(key), !onDisk.contains(key),
                  slots[key]?.image == nil, !fetching.contains(key), (backgroundRetry[key] ?? .distantPast) <= now,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(),
                  backgroundFetchesLocalHosts || !FaviconSelector.isLocal(host: host)
            else { continue }
            backgroundQueued.insert(key)
            backgroundQueue.append((key, url))
        }
        startBackgroundFetches()
    }

    /// Whether a background fetch is waiting or running (for tests to wait on).
    var isFetchingInBackground: Bool { backgroundNext < backgroundQueue.count || backgroundRunning > 0 }

    /// Whether failed background fetches are waiting to be saved (for tests to wait on).
    var isSavingFailures: Bool { failuresSave != nil }

    // MARK: Private

    private func startBackgroundFetches() {
        while backgroundRunning < Self.maxBackgroundFetches, backgroundNext < backgroundQueue.count {
            let (key, url) = backgroundQueue[backgroundNext]
            backgroundNext += 1
            if backgroundNext == backgroundQueue.count {
                backgroundQueue.removeAll()
                backgroundNext = 0
            }
            backgroundRunning += 1
            Task {
                await fetchInBackground(key, from: url)
                backgroundRunning -= 1
                backgroundQueued.remove(key)
                startBackgroundFetches()
            }
        }
    }

    private func fetchInBackground(_ key: String, from url: URL) async {
        let forgets = forgetCount
        applySaved(await ready.value)
        if let retry = backgroundRetry[key], retry > .now { return }
        let file = file(for: key)
        guard slot(for: key).image == nil, !fetching.contains(key), let root = FaviconSelector.webOrigin(of: url),
              let host = root.host()?.lowercased()
        else { return }
        // Found on disk: nothing to fetch, and nothing decoded until a view shows it.
        if await Self.exists(file) {
            onDisk.insert(key)
            return
        }
        if !backgroundFetchesLocalHosts, await Self.resolvesToLocal(host) { return }
        let request = Request(userAgent: await backgroundUserAgent(), pageHost: host)
        // Its icon links if the front page is the site's own (a redirect elsewhere isn't followed);
        // without them, just `/favicon.ico`, which many sites serve to anyone.
        var pageURL = root
        var candidates: [FaviconCandidate] = []
        switch await Self.frontPage(root, site: key, session: session, request: request) {
        case .page(let url, let links):
            pageURL = url
            candidates = links
        case .none:
            break
        case .unreachable:
            return // Offline, say: not the site's fault, so not held against it.
        }
        let ranked = FaviconSelector.best(from: candidates, pageURL: pageURL)
        let urls = ranked.dropLast().prefix(Self.maxDeclaredAttempts) + ranked.suffix(1)
        // A page load may have brought one meanwhile, or be fetching it now.
        guard slot(for: key).image == nil, !fetching.contains(key) else { return }
        let result = await Self.download(Array(urls), session: session, request: request, to: file)
        if forgetCount != forgets, !keptSites.contains(key) {
            // Its site was forgotten (history or archive cleared) while this ran.
            await Self.delete(file)
            return
        }
        if let image = result.image {
            // Dated a refresh ago, so the first page load gets the page's own icon, with its cookies.
            await Self.backdate(file, by: Self.refreshInterval)
            onDisk.insert(key)
            if slot(for: key).image == nil { store(image, for: key) }
        } else {
            Self.log.debug("No icon in the background for \(key, privacy: .private)")
            backgroundRetry[key] = .now.addingTimeInterval(Self.backgroundRetryInterval)
            saveFailuresSoon()
        }
    }

    /// What was saved last launch, taken in once.
    private func applySaved(_ saved: Saved) {
        guard !appliedSaved else { return }
        appliedSaved = true
        // Not one saved before pages ended theirs as Safari does (`SafariUserAgent`).
        if userAgent == nil, saved.userAgent?.contains(" Safari/") == true { userAgent = saved.userAgent }
        backgroundRetry.merge(saved.failures) { current, _ in current }
    }

    /// The pages' user agent; on a device that has loaded none yet, a blank web view's (the same,
    /// with no page), so a background fetch doesn't announce the app.
    private func backgroundUserAgent() async -> String? {
        if let userAgent { return userAgent }
        let lookup = userAgentLookup ?? Task {
            let configuration = WKWebViewConfiguration()
            configuration.applicationNameForUserAgent = TabSession.applicationNameForUserAgent
            return try? await WKWebView(frame: .zero, configuration: configuration)
                .evaluateJavaScript("navigator.userAgent") as? String
        }
        userAgentLookup = lookup
        let agent = await lookup.value
        noteUserAgent(agent)
        return userAgent
    }

    /// Saves the hosts held back from background fetches, a moment after the last change.
    private func saveFailuresSoon() {
        guard failuresSave == nil else {
            failuresChangedDuringSave = true
            return
        }
        failuresChangedDuringSave = false
        failuresSave = Task {
            try? await Task.sleep(for: .seconds(1))
            let now = Date.now
            let pending = backgroundRetry.filter { $0.value > now }.mapValues(\.timeIntervalSinceReferenceDate)
            if let data = try? JSONEncoder().encode(pending) { await Self.write(data, to: failuresFile) }
            failuresSave = nil
            // A change made while this waited or wrote may not be in it.
            if failuresChangedDuringSave { saveFailuresSoon() }
        }
    }

    private var failuresFile: URL { directory.appending(path: "background-failures.json", directoryHint: .notDirectory) }

    private enum FrontPage {
        case page(URL, [FaviconCandidate])
        /// No HTML from the site itself: an error status, a redirect off the site, another type.
        case none
        /// No answer at all: offline, timed out, the connection lost.
        case unreachable
    }

    /// The front page's icon links and where it ended up (redirects on `site` only). Read up to its
    /// `</head>`, at most `maxPageBytes`.
    @concurrent
    nonisolated private static func frontPage(
        _ url: URL, site: String, session: URLSession, request: Request
    ) async -> FrontPage {
        var urlRequest = URLRequest(url: url)
        if let userAgent = request.userAgent { urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        urlRequest.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let guardian = RedirectGuard(pageHost: request.pageHost, site: site)
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: guardian)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let finalURL = http.url,
                  ["text/html", "application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? "")
            else { return .none }
            var data = Data()
            var checked = 0
            let headEnd = [Data("</head".utf8), Data("</HEAD".utf8)]
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxPageBytes { break }
                // Every 4 KB, whether the head has ended (looking back a little, for a tag split across).
                if data.count - checked >= 4096 {
                    let recent = data[max(0, checked - 16)...]
                    if headEnd.contains(where: { recent.range(of: $0) != nil }) { break }
                    checked = data.count
                }
            }
            let html = String(decoding: data, as: UTF8.self)
            return .page(finalURL, FaviconSelector.links(inHTML: html, baseURL: finalURL))
        } catch let error as URLError where Self.unreachableCodes.contains(error.code) {
            return .unreachable
        } catch {
            log.debug("Front page fetch failed: \(error.localizedDescription, privacy: .public)")
            return .none
        }
    }

    nonisolated private static let unreachableCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cancelled, .dataNotAllowed,
        .internationalRoamingOff, .callIsActive, .cannotLoadFromNetwork,
    ]

    /// Whether `host` resolves to a local address (a VPN's or a home network's own name for a box
    /// there), looked up off the cooperative pool since `getaddrinfo` blocks.
    nonisolated private static func resolvesToLocal(_ host: String) async -> Bool {
        if FaviconSelector.isLocal(host: host) { return true }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var list: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &list) == 0 else {
                    continuation.resume(returning: false)
                    return
                }
                defer { freeaddrinfo(list) }
                var local = false
                var cursor = list
                while let info = cursor?.pointee, !local {
                    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let address = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                        // A link-local address comes with its interface ("fe80::1%en0").
                        local = FaviconSelector.isLocal(host: String(address.split(separator: "%").first ?? ""))
                    }
                    cursor = info.ai_next
                }
                continuation.resume(returning: local)
            }
        }
    }

    /// Loads the host's disk copy into memory (unless a fresher icon got there first) and returns
    /// its modification date, or nil when there's no usable copy.
    @discardableResult
    private func loadFromDisk(_ key: String) async -> Date? {
        diskChecked.insert(key)
        _ = await ready.value
        guard let cached = await Self.readCached(file(for: key)) else { return nil }
        if slot(for: key).image == nil { store(cached.image, for: key) }
        if nextFetch[key] == nil { nextFetch[key] = cached.modified.addingTimeInterval(Self.refreshInterval) }
        return cached.modified
    }

    private func store(_ image: CGImage, for key: String) {
        slot(for: key).image = image
    }

    private func slot(for key: String) -> Slot {
        if let slot = slots[key] { return slot }
        let slot = Slot()
        slots[key] = slot
        return slot
    }

    private struct PageInfo: Sendable {
        let candidates: [FaviconCandidate]
        let userAgent: String?

        /// From `linksScript`'s result; nil if it isn't the expected shape.
        init?(_ value: Any?) {
            guard let result = value as? [String: Any] else { return nil }
            let links = result["links"] as? [[String: Any]] ?? []
            candidates = links.compactMap { link in
                guard let href = link["href"] as? String, let url = URL(string: href),
                      let rel = link["rel"] as? String else { return nil }
                return FaviconCandidate(url: url, rel: rel, sizes: link["sizes"] as? String, type: link["type"] as? String)
            }
            userAgent = result["userAgent"] as? String
        }
    }

    /// Remembers the pages' user agent, saved for next launch when it changes.
    private func noteUserAgent(_ agent: String?) {
        guard let agent, !agent.isEmpty, agent != userAgent else { return }
        userAgent = agent
        let file = userAgentFile
        Task { await Self.write(Data(agent.utf8), to: file) }
    }

    private var userAgentFile: URL { directory.appending(path: "user-agent.txt", directoryHint: .notDirectory) }

    /// The page's icon links and user agent, or nil if the script fails, takes longer than
    /// `scriptTimeout` (WebKit has no timeout of its own for a page stuck in a loop), or the page
    /// has moved to another site by the time it answers.
    private func pageInfo(in webView: WKWebView, key: String) async -> PageInfo? {
        let page: PageInfo? = await withCheckedContinuation { continuation in
            let reply = Reply<PageInfo>(continuation)
            webView.callAsyncJavaScript(Self.linksScript, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value): reply.resume(PageInfo(value))
                case .failure(let error):
                    Self.log.debug("Reading icon links failed: \(error.localizedDescription, privacy: .public)")
                    reply.resume(nil)
                }
            }
            Task {
                try? await Task.sleep(for: Self.scriptTimeout)
                reply.resume(nil)
            }
        }
        return webView.url.flatMap(FaviconSelector.hostKey(for:)) == key ? page : nil
    }

    /// Resumes its continuation once, with whichever of the script and the timeout finishes first.
    private final class Reply<Value: Sendable> {
        private var continuation: CheckedContinuation<Value?, Never>?

        init(_ continuation: CheckedContinuation<Value?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: Value?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    /// Fetches the icon in the page itself, so with its sign-in, where a fetch without it met one
    /// (`download`'s `signInURLs`): only `urls` on the page's own origin, which the page could fetch
    /// anyway, and only an answer from that origin (a redirect to a sign-in page elsewhere isn't
    /// one). The bytes are decoded here, as `download`'s are. Nil if none of them gives an icon, the
    /// tab has gone, or the page has moved to another site meanwhile. The web view is looked up again
    /// for each URL, so a closed tab's is held at most for one fetch.
    private func downloadThroughPage(_ urls: [URL], in webView: () -> WKWebView?, key: String) async -> CGImage? {
        for url in urls {
            guard let webView = webView(), let pageURL = webView.url,
                  FaviconSelector.hostKey(for: pageURL) == key else { return nil }
            guard FaviconSelector.sameOrigin(url, pageURL) else { continue }
            let encoded: String? = await withCheckedContinuation { continuation in
                let reply = Reply<String>(continuation)
                webView.callAsyncJavaScript(Self.pageFetchScript,
                                            arguments: ["href": url.absoluteString, "max": Self.maxResponseBytes],
                                            in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value): reply.resume(value as? String)
                    case .failure(let error):
                        Self.log.debug("Fetching an icon in the page failed: \(error.localizedDescription, privacy: .public)")
                        reply.resume(nil)
                    }
                }
                Task {
                    try? await Task.sleep(for: .seconds(10))
                    reply.resume(nil)
                }
            }
            guard let encoded, let image = await Self.keep(base64: encoded, as: file(for: key)) else { continue }
            return image
        }
        return nil
    }

    /// `href` fetched by the page, as base64, or null for an error, a redirect off the page's origin, or
    /// more than `max` bytes (read as it streams, and stopped there). Given up after 8 s, inside the
    /// caller's 10. In the client world, like `linksScript`, out of the page's scripts' reach.
    private static let pageFetchScript = """
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 8000);
        try {
            const response = await fetch(href, { credentials: 'same-origin', cache: 'no-cache', signal: controller.signal });
            if (!response.ok || !response.body || new URL(response.url).origin !== location.origin
                || Number(response.headers.get('content-length') || 0) > max) {
                controller.abort();
                return null;
            }
            const reader = response.body.getReader();
            const chunks = [];
            let size = 0;
            for (;;) {
                const { done, value } = await reader.read();
                if (done) break;
                size += value.length;
                if (size > max) { controller.abort(); return null; }
                chunks.push(value);
            }
            let binary = '';
            for (const chunk of chunks) {
                for (let i = 0; i < chunk.length; i += 0x8000) {
                    binary += String.fromCharCode.apply(null, chunk.subarray(i, i + 0x8000));
                }
            }
            return btoa(binary);
        } catch {
            return null;
        } finally {
            clearTimeout(timer);
        }
        """

    private func file(for key: String) -> URL {
        // Host keys are already lowercase; anything outside a DNS name's characters is escaped.
        let safe = key.addingPercentEncoding(withAllowedCharacters: Self.fileNameAllowed) ?? "_"
        return directory.appending(path: "\(safe).png", directoryHint: .notDirectory)
    }

    private static let fileNameAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.")

    private struct CachedIcon: Sendable {
        let image: CGImage
        let modified: Date
    }

    /// Every icon in `directory` but those named in `keep` (other files, the user agent, stay).
    @concurrent
    nonisolated private static func deleteIcons(in directory: URL, except keep: Set<String>) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "png" && !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Makes `directory` (kept out of backups) and moves into it any icon in `legacy` it doesn't
    /// have, then removes `legacy`. Returns the saved user agent.
    @concurrent
    nonisolated private static func prepare(_ directory: URL, movingFrom legacy: URL?) async -> Saved {
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        } catch {
            log.error("Preparing the icon folder failed: \(error.localizedDescription, privacy: .public)")
        }
        if let legacy, legacy.standardizedFileURL != directory.standardizedFileURL,
           let old = try? files.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil) {
            for file in old where file.pathExtension == "png" {
                let destination = directory.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
                if files.fileExists(atPath: destination.path) {
                    try? files.removeItem(at: file)
                } else {
                    try? files.moveItem(at: file, to: destination)
                }
            }
            // Only the icons were ours to move; anything else keeps the folder.
            if (try? files.contentsOfDirectory(atPath: legacy.path))?.isEmpty == true { try? files.removeItem(at: legacy) }
        }
        let agent = (try? Data(contentsOf: directory.appending(path: "user-agent.txt", directoryHint: .notDirectory)))
            .map { String(decoding: $0, as: UTF8.self) }
        let failures = (try? Data(contentsOf: directory.appending(path: "background-failures.json", directoryHint: .notDirectory)))
            .flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        return Saved(userAgent: agent?.isEmpty == false ? agent : nil,
                     failures: failures.mapValues(Date.init(timeIntervalSinceReferenceDate:)))
    }

    /// What `prepare` found saved in the folder.
    private struct Saved: Sendable {
        let userAgent: String?
        /// When each host held back from background fetches may be tried again.
        let failures: [String: Date]
    }

    @concurrent
    nonisolated private static func exists(_ file: URL) async -> Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    @concurrent
    nonisolated private static func delete(_ file: URL) async {
        try? FileManager.default.removeItem(at: file)
    }

    /// Sets `file`'s modification date `interval` in the past.
    @concurrent
    nonisolated private static func backdate(_ file: URL, by interval: TimeInterval) async {
        try? FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-interval)],
                                               ofItemAtPath: file.path)
    }

    @concurrent
    nonisolated private static func write(_ data: Data, to file: URL) async {
        try? data.write(to: file, options: .atomic)
    }

    @concurrent
    nonisolated private static func readCached(_ file: URL) async -> CachedIcon? {
        guard let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return CachedIcon(image: image, modified: modified)
    }

    /// Tries `urls` in order; the first that downloads and decodes is scaled down, written to `file`
    /// and returned.
    @concurrent
    ///
    /// `signInURLs` are the ones that met a sign-in instead: a 401 or 403, or a redirect to an HTML page.
    nonisolated private static func download(
        _ urls: [URL], session: URLSession, request: Request, to file: URL
    ) async -> (image: CGImage?, signInURLs: [URL]) {
        var signInURLs: [URL] = []
        for url in urls {
            guard !Task.isCancelled else { break }
            let fetched = await fetch(url, session: session, request: request)
            if fetched.metSignIn { signInURLs.append(url) }
            guard let data = fetched.data, let image = await keep(data, as: file) else { continue }
            return (image, [])
        }
        return (nil, signInURLs)
    }

    @concurrent
    nonisolated private static func keep(base64: String, as file: URL) async -> CGImage? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return await keep(data, as: file)
    }

    /// Decodes `data` as an icon (`thumbnail`), writes it to `file` and returns it; nil if it isn't one.
    @concurrent
    nonisolated private static func keep(_ data: Data, as file: URL) async -> CGImage? {
        guard let icon = thumbnail(from: data) else { return nil }
        if let png = pngData(icon) {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try png.write(to: file, options: .atomic)
            } catch {
                log.debug("Caching icon failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return icon
    }

    /// The body of a 2xx response no larger than `maxResponseBytes`, else nil; `metSignIn` when the
    /// answer was a 401 or 403, or a redirect to an HTML page (a sign-in page, by the look of it).
    nonisolated private static func fetch(_ url: URL, session: URLSession, request: Request) async -> (data: Data?, metSignIn: Bool) {
        var urlRequest = URLRequest(url: url)
        // The page's own user agent, so the fetch doesn't single the browser out.
        if let userAgent = request.userAgent { urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: RedirectGuard(pageHost: request.pageHost))
            guard let http = response as? HTTPURLResponse else { return (nil, false) }
            let metSignIn = http.statusCode == 401 || http.statusCode == 403
                || (http.url != url && http.mimeType?.lowercased() == "text/html")
            guard !metSignIn, (200..<300).contains(http.statusCode),
                  http.expectedContentLength <= Int64(maxResponseBytes)
            else { return (nil, metSignIn) }
            var data = Data()
            data.reserveCapacity(http.expectedContentLength > 0 ? Int(http.expectedContentLength) : 16 * 1024)
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxResponseBytes { return (nil, false) }
            }
            return (data, false)
        } catch {
            log.debug("Icon fetch failed: \(error.localizedDescription, privacy: .public)")
            return (nil, false)
        }
    }

    /// Decodes the largest image in `data` (an ICO holds several sizes) and scales it to fit
    /// `maxPixelSize`, keeping its aspect ratio.
    nonisolated private static func thumbnail(from data: Data) -> CGImage? {
        // Decoded here, in the app rather than WebKit's sandboxed web process, so only the plain
        // formats icons come in reach ImageIO, checked by their bytes before it parses anything.
        guard imageSignatures.contains(where: { data.starts(with: $0) }),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type),
              CGImageSourceGetCount(source) <= maxImagesPerFile
        else { return nil }
        var best: (index: Int, width: Int, height: Int)?
        for index in 0..<CGImageSourceGetCount(source) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int
            else { continue }
            if width > best?.width ?? 0 { best = (index, width, height) }
        }
        guard let best, best.width <= maxSourcePixels, best.height <= maxSourcePixels else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, best.index, options as CFDictionary),
              image.width >= 8, image.height >= 8 // 1x1 tracking pixels and blank placeholders
        else { return nil }
        return image
    }

    /// PNG, ICO, JPEG and GIF.
    nonisolated private static let imageSignatures: [[UInt8]] = [
        [0x89, 0x50, 0x4E, 0x47], [0x00, 0x00, 0x01, 0x00], [0xFF, 0xD8, 0xFF], [0x47, 0x49, 0x46, 0x38],
    ]
    nonisolated private static let allowedTypes: Set<String> = [
        UTType.png.identifier, UTType.ico.identifier, UTType.jpeg.identifier, UTType.gif.identifier,
    ]

    nonisolated private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    @Observable
    fileprivate final class Slot {
        var image: CGImage? {
            didSet {
                sized = [:]
                look = nil
            }
        }
        @ObservationIgnored var sized: [Int: CGImage] = [:]
        @ObservationIgnored var look: IconLook?
    }

    private struct Request: Sendable {
        let userAgent: String?
        let pageHost: String?
    }

    /// Refuses redirects into the local network (unless the page itself is there) and from https
    /// down to http: a page could otherwise launder either through a public icon URL.
    nonisolated private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        let pageHost: String?
        /// A host key (`FaviconSelector.hostKey`): redirects leave neither it nor its subdomains.
        let site: String?

        init(pageHost: String?, site: String? = nil) {
            self.pageHost = pageHost
            self.site = site
        }

        // The completion-handler form: the async one crashes the Swift 6.4 compiler in an @objc thunk.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(allows(request.url, from: task.originalRequest?.url) ? request : nil)
        }

        private func allows(_ url: URL?, from original: URL?) -> Bool {
            guard let url, let host = url.host()?.lowercased() else { return false }
            if host != pageHost, FaviconSelector.isLocal(host: host) { return false }
            if let site, let key = FaviconSelector.hostKey(for: url) {
                // Same scheme kind as the key ("http:" prefix or none), and its host or a subdomain.
                let isHTTP = site.hasPrefix("http:")
                let siteHost = isHTTP ? String(site.dropFirst(5)) : site
                let keyHost = key.hasPrefix("http:") ? String(key.dropFirst(5)) : key
                guard key.hasPrefix("http:") == isHTTP, keyHost == siteHost || keyHost.hasSuffix("." + siteHost)
                else { return false }
            }
            return original?.scheme?.lowercased() != "https" || url.scheme?.lowercased() == "https"
        }
    }
}
