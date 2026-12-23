import CormorantAI
import CormorantCore
import CormorantLiveFolders
import CormorantSync
import Foundation
import Observation
import OSLog

// MARK: - Live folders, on this device
//
// The live folders' definitions are in the state (and sync); what each holds now is fetched here, on
// this device, and kept in a cache file of its own so a relaunch shows the last list at once. One
// GitHub sign-in, in iCloud Keychain, serves every folder and every device.
//
// Refreshing: while the app is active and a live folder is on screen, on a timer (the Mac's every
// minute while any pull request's checks run, else every five; the iPhone's every minute while the
// panel is open); and when the app becomes active, the Mac wakes, or a folder comes on screen, if the
// list is over a minute old. Never while GitHub's allowance is nearly spent, until it resets. A failed
// refresh keeps the last list.
//
// A row's tab is drawn as its row, not among the tabs. When the row goes (merged past its hour, closed,
// out of the folder's filters, hidden), its tab stays drawn in the folder as the row last looked, and
// closes, as in Arc (archived, not kept for Reopen Closed Tab), once the row has been gone a while
// (`goneRowGrace`) as this device has seen it, in answers that hold everything the filters match: a
// search's miss or a filter turned off and on closes nothing. The tab in front in the folder's Space
// is kept as soon as its row is gone (`Tab.keptInLiveFolder`, which syncs, so no device closes it), in
// the folder until it's closed. With sync on, a tab viewed on another device since it was here (whose
// row may be in front there) is only closed once it's gone unviewed `viewedElsewhereGuard`.
//
// Tabs on a GitHub pull request show how its checks stand (a dot on the favicon): from the live
// folder's row when it holds that pull request, else from a lookup that rides along in the folder's
// refresh (the most recently viewed tabs', `GitHubTabChecks.limit` at most). Never a request of their
// own: no live folder on, or no sign-in, no dots.

/// Why the last refresh didn't bring a list, as the UI says it.
public enum LiveFolderProblem: Hashable, Codable, Sendable {
    /// No GitHub sign-in on this device (yet: iCloud Keychain may still bring one).
    case signedOut
    /// The sign-in stopped working (revoked, or the app uninstalled): sign in again.
    case signInExpired
    /// The app can't read something it needs (its installation lost a permission).
    case forbidden
    case singleSignOn(URL?)
    case rateLimited(until: Date?)
    case offline
    case gitHubDown
    /// GitHub's answer changed shape: this build can't read it.
    case responseChanged(String)

    init(_ error: GitHubError) {
        switch error {
        case .unauthorized: self = .signInExpired
        case .forbidden: self = .forbidden
        case .singleSignOnRequired(let url): self = .singleSignOn(url)
        case .rateLimited(let resetAt): self = .rateLimited(until: resetAt)
        case .offline: self = .offline
        case .server: self = .gitHubDown
        case .responseChanged(let message): self = .responseChanged(message)
        }
    }

    /// One sentence for a menu or a Settings row.
    public func explanation(timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        switch self {
        case .signedOut: "Not signed in to GitHub."
        case .signInExpired: "GitHub sign-in expired. Sign in again in Settings."
        case .forbidden: "GitHub won't show these pull requests. Check the app's installation."
        case .singleSignOn: "An organization needs single sign-on first."
        case .rateLimited(let until?):
            "Out of GitHub requests until \(until.formatted(date: .omitted, time: timeStyle)); it refreshes then."
        case .rateLimited(nil): "Out of GitHub requests for now; it refreshes soon."
        case .offline: "Couldn't reach GitHub."
        case .gitHubDown: "GitHub isn't answering right now."
        case .responseChanged: "GitHub's answer changed; this version of Cormorant can't read it."
        }
    }
}

/// What a live folder holds on this device, and how its last refresh went.
public struct LiveFolderStatus: Hashable, Codable, Sendable {
    /// Every pull request the last good refresh found, hidden ones too, most recently updated first.
    public var pullRequests: [GitHubPullRequest] = []
    /// How many each filter matches (those that are off too, for Settings), as of the last good refresh.
    public var counts: [GitHubSearch.Filter: Int] = [:]
    public var lastSuccessAt: Date?
    public var lastAttemptAt: Date?
    /// Why the last attempt failed; nil when it worked.
    public var problem: LiveFolderProblem?
    /// Filters whose search failed or brought only a page, the last time.
    public var incomplete: Set<GitHubSearch.Filter> = []
    /// An organization wants single sign-on before GitHub shows its pull requests, so they're missing.
    public var hidesSingleSignOnOrganizations = false

    public init() {}
}

/// A GitHub sign-in in progress: the code to show, or why it stopped.
public struct GitHubSignIn: Equatable, Sendable {
    public var code: GitHubDeviceCode?
    public var error: GitHubSignInError?
}

/// How often live folders refresh on this platform.
public struct LiveFolderRefreshPolicy: Sendable {
    /// While the app is active and a live folder is on screen: how long between refreshes.
    public var interval: @Sendable (_ checksRunning: Bool) -> Duration
    /// A list older than this is refreshed when the app becomes active or a folder comes on screen.
    public var staleAfter: Duration

    public init(interval: @escaping @Sendable (_ checksRunning: Bool) -> Duration, staleAfter: Duration = .seconds(60)) {
        self.interval = interval
        self.staleAfter = staleAfter
    }

    /// Every minute while checks run, else every five (Mac).
    public static let mac = LiveFolderRefreshPolicy(interval: { $0 ? .seconds(60) : .seconds(300) })
    /// Every minute while the panel is open (iPhone).
    public static let iPhone = LiveFolderRefreshPolicy(interval: { _ in .seconds(60) })
}

@MainActor
@Observable
public final class LiveFolders {
    /// The account signed in on this device: its login once a refresh has said it, else "" while a
    /// token is there; nil with no token.
    public private(set) var login: String?
    /// The accounts and organizations the GitHub App is installed on, as of the last time asked.
    public private(set) var installations: [GitHubOwner] = []
    public private(set) var signIn: GitHubSignIn?
    public private(set) var statuses: [UUID: LiveFolderStatus] = [:]
    public private(set) var refreshing: Set<UUID> = []
    /// How the checks stand on the pull requests open tabs are on that no live folder holds, as of the
    /// last refresh that looked them up (`GitHubTabChecks`).
    public private(set) var tabChecks: [GitHubPullRequestReference: GitHubPullRequest.Checks] = [:]
    /// Pull requests open tabs are on that a lookup found merged. A merge is for good, so these stay
    /// (while a tab is on them) and aren't looked up again.
    public private(set) var tabMerged: Set<GitHubPullRequestReference> = []
    /// Pull requests GitHub didn't answer for in an answer that worked (not found, or not shown to this
    /// account, single sign-on included): not asked about again until the sign-in changes or the app
    /// relaunches, so one can't keep a folder's answer marked as missing an organization's.
    @ObservationIgnored private var unanswerable = Set<GitHubPullRequestReference>()

    public var isSignedIn: Bool { login != nil }

    @ObservationIgnored private let store: BrowserStore
    @ObservationIgnored private let tokens: any GitHubTokenStore
    @ObservationIgnored private let client: GitHubClient
    @ObservationIgnored private let deviceFlow: GitHubDeviceFlow
    @ObservationIgnored private let cacheURL: URL?
    @ObservationIgnored private let policy: LiveFolderRefreshPolicy
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var cacheWrite: Task<Void, Never>?
    @ObservationIgnored private var isAppActive = false
    /// What `appDidBecomeActive` last set off: reading the sign-in again, then refreshing.
    @ObservationIgnored private(set) var activation: Task<Void, Never>?
    /// Goes up with each sign-in and sign-out here: a Keychain read begun before one is out of date.
    @ObservationIgnored private var signInChanges = 0
    /// Live folders on screen now (the Mac's sidebar, the iPhone's open panel), by who shows them.
    @ObservationIgnored private var onScreen: [UUID: Int] = [:]
    /// No refresh before this: GitHub's allowance is (nearly) spent.
    @ObservationIgnored private var holdUntil: Date?
    /// Each repository's stacks as last answered, and when: what every folder's rows take their places
    /// in a stack from (`withStacks`).
    @ObservationIgnored private var stacksKnown: [String: (at: Date, places: [Int: GitHubStack])] = [:]
    /// No stacks asked for before this: GitHub's REST allowance (apart from GraphQL's) is spent.
    @ObservationIgnored private var stacksHoldUntil: Date?
    /// Repositories whose stacks list last failed (one the app can't read, say), and when: not asked
    /// again for `stacksRetryAfter`.
    @ObservationIgnored private var stacksFailedAt: [String: Date] = [:]
    /// Hidden pull requests the last complete answer didn't have, by folder: a second such answer
    /// lets their hides go.
    @ObservationIgnored private var missing: [UUID: Set<String>] = [:]
    /// By folder: rows gone from its list whose tab is still open, as they last looked. The folder
    /// draws those tabs as these rows (`rows(_:)`).
    private var departed: [UUID: [GitHubPullRequest]] = [:]
    /// By folder: when each row (or stack's group) first went, as a complete answer missed it or a
    /// hide here hid it (`goneRowGrace`). In the cache, so a relaunch doesn't start the wait again.
    @ObservationIgnored private var goneSince: [UUID: [String: Date]] = [:]
    /// Gone rows' tabs seen kept (`Tab.keptInLiveFolder`) here, since launch.
    @ObservationIgnored private var keptSeen = Set<UUID>()
    /// Names stacks with a model (`nameStacks`); nil: the rules name them all.
    @ObservationIgnored private let stackNamer: (any StackNamer)?
    /// Stacks asked to be named here, each with what it was asked from: in hand, named, or failed.
    /// Each is asked once a launch, so one the model refuses isn't asked again at every refresh.
    @ObservationIgnored private var namingAsked = Set<String>()
    /// Of those, the ones the model gave no name (`namingAsked`'s keys): such a stack's outgrown name
    /// gives way to the rules', as on a device without the model, since nothing here will rename it.
    private var namingRefused = Set<String>()
    /// The last naming asked for: each waits for the one before, so the model names one at a time.
    @ObservationIgnored private var naming: Task<Void, Never>?

    /// Below this many points left, refreshing waits for the allowance to reset.
    static let reserve = 500

    /// How long a merged pull request stays in its folder, marked merged, before it leaves.
    public static let mergedRowLifetime: TimeInterval = 60 * 60
    /// A stack's name isn't pruned (`pruneStackNames`) for this long after it's made: another device's
    /// list may hold the stack before this one's does.
    public static let stackNameGrace: TimeInterval = 60 * 60

    /// How long a row has to have been gone (missed by complete answers, or hidden) before its tab
    /// closes: long enough for a search's miss to be found again, a filter turned back on, and the
    /// device the tab is in front on to have kept it.
    public static let goneRowGrace: TimeInterval = 10 * 60
    /// With sync on: a gone row's tab viewed on another device since this one is closed here only once
    /// it's been this long unviewed (it may be in front there, where it's kept once that device knows).
    public static let viewedElsewhereGuard: TimeInterval = 60 * 60

    public init(store: BrowserStore, tokens: any GitHubTokenStore = KeychainGitHubTokenStore(),
                transport: any HTTPTransport = URLSessionTransport(), cacheURL: URL? = LiveFolders.defaultCacheURL,
                policy: LiveFolderRefreshPolicy, stackNamer: (any StackNamer)? = nil,
                now: @escaping @Sendable () -> Date = { .now },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.stackNamer = stackNamer
        self.tokens = tokens
        client = GitHubClient(transport: transport, now: now)
        deviceFlow = GitHubDeviceFlow(clientID: GitHubApp.clientID, transport: transport, sleep: sleep)
        self.cacheURL = cacheURL
        self.policy = policy
        self.now = now
        loadCache()
        // Signed in here is a token being here; the cache only remembers the login it had.
        if (try? tokens.token()) == nil { login = nil } else if login == nil { login = "" }
        store.tabsShownAsLiveFolderRows = { [weak self] in self?.tabsShownAsRows ?? [] }
        watchForNewFolders()
        watchStackNaming()
    }

    /// Apple's on-device model, to name stacks with (`stackNamer`).
    public static var onDeviceStackNamer: any StackNamer { OnDeviceStackNamer() }

    public static var defaultCacheURL: URL? {
        URL.applicationSupportDirectory.appending(path: "LiveFolders/cache.json")
    }

    // MARK: What a folder shows

    /// Whether the folder is shown and refreshed here (Settings' GitHub switch, at its levels).
    public func isEnabled(_ folder: LiveFolder) -> Bool {
        guard folder.source.gitHubFilters != nil else { return false }
        return store.resolved(Settings.gitHubLiveFolders, inSpace: folder.spaceID).value
    }

    public func status(_ folderID: UUID) -> LiveFolderStatus { statuses[folderID] ?? LiveFolderStatus() }

    /// The tabs whose rows are drawn on this device now: every enabled folder's shown rows' tabs (and
    /// its stacks' headers'), signed in. The tab lists leave these out; any other row's tab (its row
    /// hidden, gone, or not in this device's list) is listed as an ordinary tab.
    public var tabsShownAsRows: Set<UUID> {
        guard isSignedIn else { return [] }
        var shown = Set<UUID>()
        for folder in store.state.liveFolders where isEnabled(folder) {
            for itemID in Self.itemIDs(rows(folder)) {
                if let tab = store.state.liveFolderTab(folder.id, item: itemID) { shown.insert(tab.id) }
            }
        }
        return shown
    }

    /// The items a tab can be the row's for among `rows`: each pull request, and each stack's group.
    static func itemIDs(_ rows: [GitHubPullRequest]) -> Set<String> {
        Set(LiveFolderItem.items(rows, names: [], naming: .titles).flatMap { item in
            switch item {
            case .pullRequest(let pullRequest): [pullRequest.id]
            case .stack(let stack): [stack.id] + stack.pullRequests.map(\.id)
            }
        })
    }

    /// What the folder lists: its rows, with stacks drawn as groups (`LiveFolderItem.items`).
    public func items(_ folder: LiveFolder) -> [LiveFolderItem] {
        let canName = canNameStacks
        let refused = namingRefused
        return LiveFolderItem.items(rows(folder), names: folder.stackNames, naming: stackNaming(folder)) { nameID, fingerprints in
            canName && !refused.contains(Self.namingKey(folder.id, nameID, fingerprints))
        }
    }

    /// What the folder's stacks are called here (Settings' Stack Names, at its levels).
    public func stackNaming(_ folder: LiveFolder) -> StackNaming {
        store.resolved(Settings.stackNames, inSpace: folder.spaceID).value
    }

    /// Whether this device can name stacks with Apple Intelligence now, and if not, why. No namer (a
    /// demo, a test): as a device that can't.
    public var stackNamingAvailability: StackNamerAvailability { stackNamer?.availability ?? .notEligible }

    /// Whether this device can name stacks with Apple Intelligence now (it's on, its model ready).
    public var canNameStacks: Bool { stackNamingAvailability == .available }

    /// The pull requests the folder shows: the last good list, less the hidden ones and those merged
    /// over `mergedRowLifetime` ago; and, as they last looked, those gone from it whose tab is open.
    public func rows(_ folder: LiveFolder) -> [GitHubPullRequest] {
        let listed = listedRows(folder)
        let gone = goneRows(folder, listed: listed)
        guard !gone.isEmpty else { return listed }
        return (listed + gone).sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    }

    /// The folder's gone rows whose tab is open: as the last list had them, else as they were when they
    /// left it. Each alone, not in a stack's group (whose others may be gone). A tab whose row this
    /// device never listed isn't one: it's listed among the tabs.
    private func goneRows(_ folder: LiveFolder, listed: [GitHubPullRequest]) -> [GitHubPullRequest] {
        let listedIDs = Self.itemIDs(listed)
        let open = store.state.tabs.compactMap { tab in
            tab.liveFolderID == folder.id ? tab.liveFolderItemID.flatMap { listedIDs.contains($0) ? nil : $0 } : nil
        }
        guard !open.isEmpty else { return [] }
        let known = Dictionary((status(folder.id).pullRequests + (departed[folder.id] ?? [])).map { ($0.id, $0) }) { first, _ in first }
        return open.compactMap { item in
            guard var row = known[item] else { return nil }
            row.stack = nil
            return row
        }
    }

    /// The rows from the folder's list: `rows(_:)` less the gone ones (Settings' count of what it holds).
    public func listedRows(_ folder: LiveFolder) -> [GitHubPullRequest] {
        let now = now()
        return status(folder.id).pullRequests.filter { pullRequest in
            Self.isRecent(pullRequest, now: now)
                && !folder.hidden.contains { $0.id == pullRequest.id && Self.hides($0, pullRequest, now: now) }
        }
    }

    /// Open, or merged within `mergedRowLifetime`.
    static func isRecent(_ pullRequest: GitHubPullRequest, now: Date) -> Bool {
        pullRequest.mergedAt.map { now.timeIntervalSince($0) < mergedRowLifetime } ?? true
    }

    /// A refresh's rows: the open pull requests it found, and those merged a short while ago, whether
    /// the search still found them (its index lags) or they left it and the folder held them before
    /// (`before`) under a filter it still has (`filters`). A merged one keeps the place and look it had
    /// while open.
    static func rows(after results: GitHubPullRequestResults, before: [GitHubPullRequest],
                     filters: Set<GitHubSearch.Filter>, now: Date) -> [GitHubPullRequest] {
        let beforeByID = Dictionary(before.map { ($0.id, $0) }) { first, _ in first }
        var rows = results.pullRequests.map { found in
            guard let mergedAt = found.mergedAt, var held = beforeByID[found.id] else { return found }
            held.mergedAt = mergedAt
            return held
        }
        let found = Set(rows.map(\.id))
        for var held in before where !found.contains(held.id) && !held.matched.isDisjoint(with: filters) {
            // Once merged, always merged: a later answer that doesn't say so (unread) changes nothing.
            guard let mergedAt = results.mergedAt[held.id] ?? held.mergedAt else { continue }
            held.mergedAt = mergedAt
            rows.append(held)
        }
        return rows.filter { isRecent($0, now: now) }.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    }

    /// The folder's hidden pull requests that are still hidden, each with what it last looked like
    /// (nil when the last list didn't have it).
    public func hiddenRows(_ folder: LiveFolder) -> [(hidden: HiddenPullRequest, pullRequest: GitHubPullRequest?)] {
        let now = now()
        let byID = Dictionary(status(folder.id).pullRequests.map { ($0.id, $0) }) { first, _ in first }
        return folder.hidden.compactMap { hidden in
            let pullRequest = byID[hidden.id]
            if let pullRequest, !Self.hides(hidden, pullRequest, now: now) { return nil }
            if pullRequest == nil, let until = hidden.until, now >= until { return nil }
            return (hidden, pullRequest)
        }
    }

    /// How the checks stand on the pull request a tab's page is on (a dot on its favicon): nil for any
    /// other page, one with no checks, with no live folder on or no GitHub sign-in here, or once no
    /// folder has refreshed in 15 minutes (the dot would be old news; the folder's header says so).
    /// `at`: now, for a view that asks again as time passes.
    public func checks(forTabAt url: URL?, at date: Date? = nil) -> GitHubPullRequest.Checks? {
        // Reads nothing observed for any other page, so a refresh never redraws its tab.
        guard GitHubPullRequestReference(url: url) != nil, isSignedIn else { return nil }
        let folders = store.state.liveFolders.filter(isEnabled)
        guard folders.contains(where: { !isOld($0.id, at: date) && status($0.id).lastSuccessAt != nil }) else { return nil }
        // A merged row's checks are from before it merged: its tab's are looked up instead.
        return GitHubTabChecks.checks(for: url, pullRequests: folders.flatMap { status($0.id).pullRequests.filter { !$0.isMerged } },
                                      lookedUp: tabChecks)
    }

    /// The mark on the favicon of a tab on `url`: purple once its pull request has merged (a merged
    /// row, or a lookup that found it so), else how its checks stand (`checks(forTabAt:at:)`).
    public func tabMark(forTabAt url: URL?, at date: Date? = nil) -> LiveFolderWording.ChecksMark? {
        isMerged(url, at: date) ? .merged : LiveFolderWording.checksMark(checks(forTabAt: url, at: date))
    }

    /// Under the same conditions as checks (signed in, a folder refreshed in the last 15 minutes): the
    /// pull request `url` is on merged, as a folder's row or a lookup found.
    private func isMerged(_ url: URL?, at date: Date?) -> Bool {
        guard let reference = GitHubPullRequestReference(url: url), isSignedIn else { return false }
        let folders = store.state.liveFolders.filter(isEnabled)
        guard folders.contains(where: { !isOld($0.id, at: date) && status($0.id).lastSuccessAt != nil }) else { return false }
        // A merge is for good: a merged row says so past its hour too, until a refresh drops it.
        if folders.contains(where: { self.status($0.id).pullRequests.contains { $0.isMerged && $0.reference == reference } }) {
            return true
        }
        return tabMerged.contains(reference)
    }

    /// The pull requests the folder's refresh looks up for tabs (`GitHubTabChecks.lookups`); nil for
    /// any folder but the first enabled one, whose refresh alone carries them.
    func tabLookups(carriedBy folderID: UUID) -> [GitHubPullRequestReference]? {
        let folders = store.state.liveFolders.filter(isEnabled)
        guard folders.first?.id == folderID else { return nil }
        let known = Set(folders.flatMap { status($0.id).pullRequests.filter { !$0.isMerged }.compactMap(\.reference) })
        return GitHubTabChecks.lookups(tabs: store.state.tabs, known: known.union(unanswerable).union(tabMerged))
    }

    /// Forgets what tabs' lookups found: the sign-in went or changed.
    private func forgetTabChecks() {
        tabChecks = [:]
        tabMerged = []
        unanswerable = []
        stacksKnown = [:]
        stacksHoldUntil = nil
        stacksFailedAt = [:]
    }

    /// The last good refresh is over 15 minutes old (or there never was one): the folder's header says
    /// how old.
    public func isOld(_ folderID: UUID, at date: Date? = nil) -> Bool {
        guard let last = status(folderID).lastSuccessAt else { return statuses[folderID]?.lastAttemptAt != nil }
        return (date ?? now()).timeIntervalSince(last) > 15 * 60
    }

    static func hides(_ hidden: HiddenPullRequest, _ pullRequest: GitHubPullRequest, now: Date) -> Bool {
        hidden.hides(headCommit: pullRequest.headCommit, lastReviewAt: pullRequest.lastReviewAt,
                     isWaitingOnMyReview: pullRequest.isWaitingOnMyReview, now: now)
    }

    // MARK: Hiding

    public func hide(_ pullRequest: GitHubPullRequest, in folderID: UUID, for duration: HideDuration) {
        let now = now()
        store.hide(HiddenPullRequest(id: pullRequest.id, until: duration.until(from: now), headCommit: pullRequest.headCommit,
                                     lastReviewAt: pullRequest.lastReviewAt,
                                     wasWaitingOnMyReview: pullRequest.isWaitingOnMyReview, hiddenAt: now),
                   inLiveFolder: folderID)
        // Hidden here, by hand: its tab goes now (or, in front, is kept).
        settleTabs(folderID, hiddenHere: pullRequest.id)
    }

    public func unhide(_ pullRequestID: String, in folderID: UUID) {
        store.unhide(pullRequestID, inLiveFolder: folderID)
        settleTabs(folderID)
    }

    // MARK: Signing in

    /// Starts GitHub's device sign-in: `signIn.code` is what to show the user, at
    /// `GitHubDeviceFlow.verificationURL`. Ends signed in, or with `signIn.error`.
    public func startSignIn() {
        signInTask?.cancel()
        signIn = GitHubSignIn()
        signInTask = Task { [weak self, deviceFlow] in
            do {
                let code = try await deviceFlow.start()
                self?.signIn?.code = code
                let token = try await deviceFlow.token(for: code)
                guard let self, !Task.isCancelled else { return }
                do {
                    try tokens.save(token)
                } catch {
                    signIn?.error = .failed("The sign-in couldn't be kept in the Keychain: \(error.localizedDescription)")
                    return
                }
                signInChanges += 1
                signIn = nil
                login = ""
                forgetTabChecks()
                await refreshInstallations()
                await refreshAll(force: true)
            } catch is CancellationError {
            } catch let error as GitHubSignInError {
                self?.signIn?.error = error
            } catch {
                self?.signIn?.error = .failed(error.localizedDescription)
            }
        }
    }

    public func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signIn = nil
    }

    /// Forgets the GitHub sign-in on every device (it's in iCloud Keychain) and what the folders held.
    /// The folders and their filters stay.
    public func signOut() {
        cancelSignIn()
        try? tokens.delete(ifStill: nil)
        signInChanges += 1
        login = nil
        installations = []
        statuses = [:]
        departed = [:]
        goneSince = [:]
        keptSeen = []
        forgetTabChecks()
        saveCache()
    }

    /// Asks GitHub where the app is installed (Settings' accounts and organizations), and who's signed
    /// in when that isn't known yet (a sign-in iCloud Keychain brought, before any folder refreshed).
    public func refreshInstallations() async {
        let changes = signInChanges
        guard let token = await currentToken(), changes == signInChanges else { return }
        if login?.isEmpty != false, let name = try? await client.login(token: token.accessToken),
           await isStill(token, since: changes) {
            login = name
        }
        if let owners = try? await client.installations(token: token.accessToken), await isStill(token, since: changes) {
            installations = owners
        }
        saveCache()
    }

    // MARK: Refreshing

    /// The app became active (iPhone: came to the front; Mac: active, or the Mac woke). Refreshes
    /// lists over a minute old and starts the timer if a folder is on screen.
    public func appDidBecomeActive() {
        isAppActive = true
        restartTimer()
        activation = Task { [weak self] in
            // iCloud Keychain may have brought (or taken) a sign-in since. Unless one was made or
            // undone here while it was read: then what was read is out of date, and what's shown isn't.
            guard let self else { return }
            let changes = signInChanges
            let hasToken = await currentToken() != nil
            if changes == signInChanges {
                if hasToken, login == nil { login = "" } else if !hasToken, login != nil { login = nil }
                if !hasToken, !tabChecks.isEmpty || !unanswerable.isEmpty {
                    forgetTabChecks()
                    saveCache()
                }
                if hasToken, login == "" || installations.isEmpty { Task { await refreshInstallations() } }
            }
            await refreshAll(force: false)
        }
    }

    public func appDidResignActive() {
        isAppActive = false
        restartTimer()
    }

    /// A live folder came on screen (`showing`) or went (the Mac's sidebar hidden, the iPhone's panel
    /// closed). On screen, a list over a minute old refreshes and the timer runs.
    public func setOnScreen(_ folderID: UUID, _ showing: Bool) {
        onScreen[folderID, default: 0] += showing ? 1 : -1
        if onScreen[folderID, default: 0] <= 0 { onScreen[folderID] = nil }
        if showing { Task { await refresh(folderID, force: false) } }
        restartTimer()
    }

    /// At most this many repositories' stacks are asked for in a refresh.
    static let stackRepositoryLimit = 10
    /// A repository's stacks this recent aren't asked for again: every folder (and a refresh of all of
    /// them) shares one answer, and a refresh a minute later asks again.
    static let stacksFreshFor: TimeInterval = 50
    /// A repository whose list failed isn't asked again for this long.
    static let stacksRetryAfter: TimeInterval = 5 * 60

    /// `results`, each open pull request given its place in its stack, from its repository's stacks
    /// list (REST, a request per repository, all at once, after GraphQL's answer). A repository whose
    /// list isn't asked for or doesn't come back keeps its last answer, else the places its pull
    /// requests had (`before`): a missed answer doesn't take the marks away.
    private func withStacks(_ results: GitHubPullRequestResults, before: [GitHubPullRequest],
                            token: GitHubToken, since changes: Int) async -> GitHubPullRequestResults {
        var seen = Set<String>()
        let repositories = results.pullRequests.filter { !$0.isMerged }.map(\.repository).filter { seen.insert($0).inserted }
        let now = now()
        let held = stacksHoldUntil.map { now < $0 } ?? false
        // Those never answered first, then the longest ago, so past the limit every one has its turn.
        let asking = held ? [] : Array(repositories.filter { repository in
            if let failed = stacksFailedAt[repository], now.timeIntervalSince(failed) < Self.stacksRetryAfter { return false }
            return stacksKnown[repository].map { now.timeIntervalSince($0.at) >= Self.stacksFreshFor } ?? true
        }.sorted { (stacksKnown[$0]?.at ?? .distantPast) < (stacksKnown[$1]?.at ?? .distantPast) }
         .prefix(Self.stackRepositoryLimit))
        let client = client
        // A task each, all under way at once, then each awaited, rather than a task group: Swift 6.4.2
        // miscompiles (-O only, so never under `swift test`) a group child that returns a tuple built
        // with `try await` inside it, as this did, crashing the Mac's Release build at launch
        // (2026-12-14: `completeFuture` / `TaskGroup::offer`, pure virtual call or null pointer).
        let priority = Task.currentPriority
        let tasks = asking.map { repository in
            (repository, Task.detached(priority: priority) { () -> Result<[Int: GitHubStack], any Error> in
                do { return .success(try await client.stacks(in: repository, token: token.accessToken)) } catch { return .failure(error) }
            })
        }
        var answers: [(String, Result<[Int: GitHubStack], any Error>)] = []
        await withTaskCancellationHandler {
            for (repository, task) in tasks { answers.append((repository, await task.value)) }
        } onCancel: {
            for (_, task) in tasks { task.cancel() }
        }
        // Signed out, or in as someone else, meanwhile: these answers were for the old account.
        guard await isStill(token, since: changes) else { return results }
        for (repository, answer) in answers {
            switch answer {
            case .success(let places):
                stacksKnown[repository] = (self.now(), places)
                stacksFailedAt[repository] = nil
            case .failure(is CancellationError): break
            case .failure(let error):
                Logger.app.notice("Stacks in \(repository, privacy: .public): \(String(describing: error), privacy: .public)")
                if case GitHubError.rateLimited(let resetAt) = error {
                    let until = GitHubClient.clamped(resetAt ?? self.now().addingTimeInterval(15 * 60), now: self.now())
                    stacksHoldUntil = max(stacksHoldUntil ?? until, until)
                } else {
                    stacksFailedAt[repository] = self.now()
                }
            }
        }
        let earlier = Dictionary(before.map { ($0.id, $0.stack) }, uniquingKeysWith: { first, _ in first })
        var results = results
        for index in results.pullRequests.indices where !results.pullRequests[index].isMerged {
            let pullRequest = results.pullRequests[index]
            results.pullRequests[index].stack = if let known = stacksKnown[pullRequest.repository] {
                known.places[pullRequest.number]
            } else {
                earlier[pullRequest.id] ?? nil
            }
        }
        return results
    }

    /// Refreshes every enabled live folder; `force` even if the list is fresh (Refresh in a menu).
    public func refreshAll(force: Bool) async {
        for folder in store.state.liveFolders { await refresh(folder.id, force: force) }
    }

    /// Refreshes the folder. `force`: whatever its age (Refresh in a menu, a change of filters); else
    /// only a list over a minute old. Never one already refreshing, a disabled folder, or while
    /// GitHub's allowance waits to reset. A folder whose filters change while it refreshes is refreshed
    /// again for its new ones; one signed out of meanwhile keeps nothing from the answer.
    public func refresh(_ folderID: UUID, force: Bool) async {
        guard let folder = store.state.liveFolder(folderID), isEnabled(folder),
              let filters = folder.source.gitHubFilters, !refreshing.contains(folderID) else { return }
        let now = now()
        if let holdUntil, now < holdUntil { return }
        if !force, let last = status(folderID).lastSuccessAt, now.timeIntervalSince(last) < policy.staleAfter.timeInterval { return }
        refreshing.insert(folderID)
        let changes = signInChanges
        guard let token = await currentToken(), changes == signInChanges else {
            refreshing.remove(folderID)
            if changes == signInChanges {
                statuses[folderID, default: LiveFolderStatus()].problem = .signedOut
            } else {
                // Signed in or out while the Keychain was read: what was read is out of date, and the
                // sign-in's own refresh passed this folder by, it being this one's.
                await refresh(folderID, force: true)
            }
            return
        }
        let counting: [GitHubSearch.Filter] = [.createdByMe, .reviewRequestedOfMe, .repositories]
            + installations.map { .owner($0) }
        var status = self.status(folderID)
        status.lastAttemptAt = now
        let lookups = tabLookups(carriedBy: folderID)
        var answer: GitHubPullRequestResults?
        do {
            // What it held last time is followed by ID, so one that's merged since is known to have.
            let following = status.pullRequests.map(\.id)
            do {
                answer = try await client.pullRequests(for: filters, alsoCounting: counting, checking: lookups ?? [],
                                                       following: following, token: token.accessToken)
            } catch GitHubError.responseChanged where !following.isEmpty {
                // Should GitHub refuse the followed IDs whole, it costs them, not the folder (which would
                // follow the same IDs, and fail the same way, every time).
                answer = try await client.pullRequests(for: filters, alsoCounting: counting, checking: lookups ?? [],
                                                       token: token.accessToken)
            }
            if let found = answer, await isStill(token, since: changes) {
                answer = await withStacks(found, before: status.pullRequests, token: token, since: changes)
            }
        } catch let error as GitHubError {
            status.problem = LiveFolderProblem(error)
            if case .rateLimited(let resetAt) = error {
                holdUntil = GitHubClient.clamped(resetAt ?? self.now().addingTimeInterval(15 * 60), now: self.now())
            }
        } catch {
            // Cancelled: nothing learned.
            refreshing.remove(folderID)
            return
        }
        // Signed out (or in as someone else) while it ran: nothing of this answer is kept. Still
        // refreshing until that's known, so no second refresh starts meanwhile.
        let stillSignedIn = await isStill(token, since: changes)
        refreshing.remove(folderID)
        guard stillSignedIn else { return }
        // The folder changed while the request ran: the answer was for its old filters.
        guard let current = store.state.liveFolder(folderID), current.source == folder.source else {
            if store.state.liveFolder(folderID) != nil { await refresh(folderID, force: true) }
            return
        }
        let rowsBefore = store.state.liveFolders.filter(isEnabled).flatMap { self.status($0.id).pullRequests }
        let listBefore = status.pullRequests
        let leftOutSingleSignOnBefore = status.hidesSingleSignOnOrganizations
        var complete = false
        // Complete enough to time gone rows: also an answer that leaves out only an organization that
        // wants single sign-on, as the last one did (else that folder's tabs would never close).
        var completeForGoneRows = false
        if let results = answer {
            if let login = results.login { self.login = login }
            status.pullRequests = Self.rows(after: results, before: status.pullRequests,
                                            filters: Set(filters.searches.map(\.filter)), now: self.now())
            status.counts = results.counts
            status.lastSuccessAt = self.now()
            status.problem = nil
            status.incomplete = results.failed.union(results.truncated)
            // GitHub says some organization's results were left out, for the whole answer: when a tab's
            // lookup went unanswered too, it may be that one's, so the folder keeps what it said last
            // (and the lookup isn't asked again). Either way this answer isn't complete.
            let unanswered = Set(lookups ?? []).subtracting(results.lookedUp)
            if !(results.hidesSingleSignOnOrganizations && !unanswered.isEmpty) {
                status.hidesSingleSignOnOrganizations = results.hidesSingleSignOnOrganizations
            }
            if let rateLimit = results.rateLimit, rateLimit.remaining < Self.reserve {
                holdUntil = GitHubClient.clamped(rateLimit.resetAt, now: self.now())
            }
            // Only an answer that holds everything the filters match can say a hidden pull request is gone.
            complete = !filters.searches.isEmpty && status.incomplete.isEmpty && results.skipped == 0
                && !results.hidesSingleSignOnOrganizations
            completeForGoneRows = complete || filters.searches.isEmpty
                || (status.incomplete.isEmpty && results.skipped == 0 && leftOutSingleSignOnBefore)
            pruneHidden(folderID, found: status.pullRequests, complete: complete)
            pruneStackNames(folderID, found: status.pullRequests, complete: complete, since: now)
        }
        statuses[folderID] = status
        if answer != nil {
            // A folder with no filters holds nothing: every row is gone, as surely as a complete answer says.
            noteGoneRows(current, before: listBefore, complete: completeForGoneRows)
            settleTabs(folderID)
            nameStacks(folderID)
        }
        if let results = answer, let lookups {
            unanswerable.formUnion(Set(lookups).subtracting(results.lookedUp))
            tabChecks = GitHubTabChecks.afterRefresh(
                asked: lookups, checks: results.checks, rowsBefore: rowsBefore,
                // Merged rows count as held: their checks from before aren't carried to their tabs, which
                // are looked up next time (`tabLookups`).
                rowsNow: store.state.liveFolders.filter(isEnabled).flatMap { self.status($0.id).pullRequests },
                tabs: store.state.tabs)
            let open = Set(store.state.tabs.filter { !$0.isIncognito }.compactMap { GitHubPullRequestReference(url: $0.url) })
            tabMerged = tabMerged.union(results.merged.intersection(lookups)).intersection(open)
        }
        saveCache()
        restartTimer()
    }

    /// After an answer: rows that left the list (any answer) are kept as they last looked, for their tabs
    /// (`departed`); and the items of the folder's open tabs (rows, stacks' groups) it doesn't draw from
    /// its list after a complete answer (gone from it, hidden, merged over an hour ago) are timed from
    /// when it first didn't (`goneSince`). One drawn from the list again is neither.
    private func noteGoneRows(_ folder: LiveFolder, before: [GitHubPullRequest], complete: Bool) {
        let folderID = folder.id
        let now = now()
        let after = status(folderID).pullRequests
        let listed = Set(after.map(\.id))
        var departed = (self.departed[folderID] ?? []).filter { !listed.contains($0.id) }
        for row in before where !listed.contains(row.id) {
            departed.removeAll { $0.id == row.id }
            departed.append(row)
        }
        let listedItems = Self.itemIDs(listedRows(folder))
        var since = (goneSince[folderID] ?? [:]).filter { !listedItems.contains($0.key) }
        if complete {
            let open = Set(store.state.tabs.compactMap { $0.liveFolderID == folderID ? $0.liveFolderItemID : nil })
            for item in open.subtracting(listedItems) where since[item] == nil { since[item] = now }
        }
        // Only when it changed: the folder's views redraw on it.
        let kept = departed.isEmpty ? nil : departed
        if self.departed[folderID] != kept { self.departed[folderID] = kept }
        goneSince[folderID] = since.isEmpty ? nil : since
    }

    /// The folder's gone rows' tabs (`goneRows`), and its gone stacks' groups': the one in front in the
    /// folder's Space is kept at once (`Tab.keptInLiveFolder`; a group's, which can't be drawn, is an
    /// ordinary tab again), and a kept tab stays until it's closed. Any other closes once its row has
    /// been gone `goneRowGrace` (missed by complete answers, or hidden, as seen here; at once when
    /// hidden here, `hiddenHere`), archived as an archived tab is, not kept for Reopen Closed Tab. With
    /// sync on, not one viewed on another device since it was here, until it's gone unviewed
    /// `viewedElsewhereGuard`. A tab whose row is listed again is the row's, kept no more. Then what's
    /// kept of gone rows is only what an open tab still needs.
    private func settleTabs(_ folderID: UUID, hiddenHere: String? = nil) {
        defer { saveCache() }
        guard isSignedIn, let folder = store.state.liveFolder(folderID), isEnabled(folder) else { return }
        let now = now()
        let listed = listedRows(folder)
        let listedIDs = Self.itemIDs(listed)
        let gone = Set(goneRows(folder, listed: listed).map(\.id))
        let front = folder.spaceID == store.state.activeSpaceID ? store.state.activeTabID
            : store.state.tabToShow(inSpace: folder.spaceID)
        let known = Dictionary(status(folderID).pullRequests.map { ($0.id, $0) }) { first, _ in first }
        let syncing = store.sync?.isOn == true
        var since = goneSince[folderID] ?? [:]
        var change = BrowserStore.LiveFolderTabChange()
        for tab in store.state.tabs where tab.liveFolderID == folderID {
            guard let item = tab.liveFolderItemID else { continue }
            if listedIDs.contains(item) {
                if tab.keptInLiveFolder { change.unkeeping.append(tab.id) }
                continue
            }
            if tab.keptInLiveFolder {
                keptSeen.insert(tab.id)
                continue
            }
            // Kept, then let go elsewhere (its row listed there a moment): its wait starts again here.
            if keptSeen.remove(tab.id) != nil { since[item] = now }
            let isStack = item.hasPrefix(LiveFolderStack.itemIDPrefix)
            // A row this device never listed: its tab is an ordinary one here, left alone. A stack's
            // group only once a complete answer here hasn't had it.
            guard isStack ? since[item] != nil : gone.contains(item) else { continue }
            // Hidden: timed from when this device first saw it hidden (a hide from before this build
            // too), or now when hidden here.
            let isHidden = folder.hidden.contains { hidden in
                hidden.id == item && known[item].map { Self.hides(hidden, $0, now: now) } == true
            }
            if isHidden, since[item] == nil { since[item] = now }
            if tab.id == front {
                if isStack { change.releasing.append(tab.id) } else { change.keeping.append(tab.id) }
                continue
            }
            let goneFor = since[item].map { now.timeIntervalSince($0) } ?? 0
            guard item == hiddenHere || goneFor >= Self.goneRowGrace else { continue }
            guard Self.mayClose(lastViewedAt: tab.lastViewedAt, viewedHere: store.lastViewedHere[tab.id],
                                syncing: syncing, now: now) else { continue }
            change.closing.append(tab.id)
        }
        goneSince[folderID] = since.isEmpty ? nil : since
        store.changeLiveFolderTabs(change)
        // Only rows an open tab is still on.
        let open = Set(store.state.tabs.compactMap { $0.liveFolderID == folderID ? $0.liveFolderItemID : nil })
        let stillNeeded = departed[folderID]?.filter { open.contains($0.id) }
        if departed[folderID] != stillNeeded { departed[folderID] = stillNeeded?.isEmpty == true ? nil : stillNeeded }
        goneSince[folderID] = goneSince[folderID]?.filter { open.contains($0.key) }
    }

    /// Whether a gone row's tab, not in front here, may close here: always without sync; with it, when it
    /// was last viewed here (`viewedHere`, its `lastViewedAt` then, is as late), else once it's gone
    /// unviewed `viewedElsewhereGuard` (it may be in front on the device that viewed it).
    static func mayClose(lastViewedAt: Date, viewedHere: Date?, syncing: Bool, now: Date) -> Bool {
        guard syncing else { return true }
        if let viewedHere, viewedHere >= lastViewedAt { return true }
        return now.timeIntervalSince(lastViewedAt) >= viewedElsewhereGuard
    }

    /// Drops hides past their time or ended by new activity; and, after two complete answers in a row
    /// without its pull request (merged or closed: GitHub's search can miss one now and then), a hide
    /// for one that's gone.
    private func pruneHidden(_ folderID: UUID, found: [GitHubPullRequest], complete: Bool) {
        let now = now()
        let byID = Dictionary(found.map { ($0.id, $0) }) { first, _ in first }
        let missedBefore = missing[folderID] ?? []
        var missedNow = Set<String>()
        store.pruneHidden(inLiveFolder: folderID) { hidden in
            if let until = hidden.until, now >= until { return false }
            if let pullRequest = byID[hidden.id] { return Self.hides(hidden, pullRequest, now: now) }
            guard complete else { return true }
            missedNow.insert(hidden.id)
            return !missedBefore.contains(hidden.id)
        }
        if complete { missing[folderID] = missedNow }
    }

    // MARK: Stacks' names

    /// Whether this device names the folder's stacks now.
    private func namesStacks(_ folderID: UUID) -> Bool {
        guard let namer = stackNamer, let folder = store.state.liveFolder(folderID) else { return false }
        return isEnabled(folder) && isSignedIn && stackNaming(folder) == .appleIntelligence && namer.isAvailable
    }

    /// `namingAsked`'s and `namingRefused`'s key for a stack as it is.
    private static func namingKey(_ folderID: UUID, _ nameID: String, _ fingerprints: [String]) -> String {
        "\(folderID.uuidString)|\(nameID)|\(fingerprints.sorted().joined(separator: ","))"
    }

    /// Asks the model to name each of the folder's stacks that wants a name: one with none, or showing
    /// a pull request its name wasn't made from (`StackName.isOutdated`). Not with no model, or one not
    /// ready: the synced name, else the rules', stands, and this device writes none.
    private func nameStacks(_ folderID: UUID) {
        guard namesStacks(folderID), let namer = stackNamer, let folder = store.state.liveFolder(folderID) else { return }
        for case .stack(let stack) in items(folder) {
            let fingerprints = stack.fingerprints
            if let named = folder.stackNames.first(where: { $0.id == stack.nameID }), !named.isOutdated(by: fingerprints) {
                continue
            }
            let asked = Self.namingKey(folderID, stack.nameID, fingerprints)
            guard namingAsked.insert(asked).inserted else { continue }
            let request = stack.namingRequest
            let nameID = stack.nameID
            let previous = naming
            naming = Task { [weak self] in
                await previous?.value
                // Changed while it waited its turn (From Titles picked, GitHub off, signed out): not asked.
                guard self?.namesStacks(folderID) == true else {
                    self?.namingAsked.remove(asked)
                    return
                }
                let name: String?
                do {
                    name = try await namer.name(request)
                } catch {
                    // It may pass (busy, rate-limited, sent to the background): asked again next refresh.
                    Logger.app.notice("Naming a stack: \(String(describing: error), privacy: .public)")
                    self?.namingAsked.remove(asked)
                    return
                }
                guard let name else {
                    self?.namingRefused.insert(asked)
                    return
                }
                self?.keep(name, forStack: nameID, madeFrom: fingerprints, inLiveFolder: folderID)
            }
        }
    }

    /// Gives the stack the name the model made, if the stack shows nothing the name wasn't made from
    /// (else its next refresh asks again: one that only lost a pull request meanwhile is still named)
    /// and no other device has named it since.
    private func keep(_ name: String, forStack nameID: String, madeFrom fingerprints: [String], inLiveFolder folderID: UUID) {
        // Changed while the model was at work: the name isn't wanted, here or on other devices.
        guard namesStacks(folderID), let folder = store.state.liveFolder(folderID) else { return }
        let stack = items(folder).lazy.compactMap { item -> LiveFolderStack? in
            if case .stack(let stack) = item, stack.nameID == nameID { stack } else { nil }
        }.first
        let made = StackName(id: nameID, name: name, madeFrom: fingerprints.sorted(), namedAt: now())
        guard let stack, !made.isOutdated(by: stack.fingerprints) else { return }
        if let named = folder.stackNames.first(where: { $0.id == nameID }), !named.isOutdated(by: stack.fingerprints) { return }
        store.setStackName(made, inLiveFolder: folderID)
    }

    /// After a complete answer: drops the names of stacks none of the folder's pull requests is in any
    /// more, but for one named in the last `stackNameGrace`, and one in a repository with pull requests
    /// in the folder whose stacks this refresh (begun `since`) didn't hear: a row there with no stack may
    /// only be one whose place isn't known (its list failed, or waits its turn, or none was asked).
    private func pruneStackNames(_ folderID: UUID, found: [GitHubPullRequest], complete: Bool, since: Date) {
        guard complete else { return }
        let stacks = Set(found.compactMap { pullRequest in
            pullRequest.stack?.number.map { StackName.id(repository: pullRequest.repository, number: $0) }
        })
        let unheard = Set(found.map(\.repository).filter { repository in
            stacksKnown[repository].map { since.timeIntervalSince($0.at) > Self.stacksFreshFor } ?? true
        })
        let now = now()
        store.pruneStackNames(inLiveFolder: folderID) { name in
            stacks.contains(name.id) || now.timeIntervalSince(name.namedAt) < Self.stackNameGrace
                || unheard.contains(name.repository)
        }
    }

    /// Waits for the namings asked for so far (tests).
    func stacksNamed() async { await naming?.value }

    /// How many stacks have been asked to be named, in hand or done (tests).
    var stacksAskedToName: Int { namingAsked.count }

    /// Sleeps until the next refresh is due, then starts it apart from the timer, so restarting the
    /// timer (a folder coming on screen, the app going inactive) never cancels a request under way.
    private func restartTimer() {
        timer?.cancel()
        timer = nil
        let shown = onScreen.keys.filter { id in store.state.liveFolder(id).map(isEnabled) ?? false }
        guard isAppActive, !shown.isEmpty else { return }
        let checksRunning = shown.contains { id in
            status(id).pullRequests.contains { !$0.isMerged && ($0.checks == .pending || $0.checks == .expected) }
        }
        let interval = policy.interval(checksRunning)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: interval) } catch { return }
            guard let self else { return }
            Task { [weak self] in
                for id in shown { await self?.refresh(id, force: true) }
                self?.restartTimer()
            }
        }
    }

    /// A folder whose Stack Names comes to be Apple Intelligence (picked, Reset, or from another device)
    /// has its stacks named then, not at its next refresh. Not watched with no model to name them.
    private func watchStackNaming() {
        guard stackNamer != nil else { return }
        let wereNamed = Set(store.state.liveFolders.filter { stackNaming($0) == .appleIntelligence }.map(\.id))
        withObservationTracking {
            for folder in store.state.liveFolders { _ = stackNaming(folder) }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for folder in store.state.liveFolders where !wereNamed.contains(folder.id) && stackNaming(folder) == .appleIntelligence {
                    nameStacks(folder.id)
                }
                watchStackNaming()
            }
        }
    }

    /// A live folder that turns up (made here, or brought by sync from another device) is fetched for
    /// at once, rather than at the next foreground or once its panel is opened.
    private func watchForNewFolders() {
        let known = Set(store.state.liveFolders.map(\.id))
        withObservationTracking {
            _ = store.state.liveFolders
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for folder in store.state.liveFolders where !known.contains(folder.id) {
                    Task { await self.refresh(folder.id, force: false) }
                }
                watchForNewFolders()
            }
        }
    }

    /// The sign-in as the Keychain has it now (iCloud Keychain may have brought or taken one), read off
    /// the main thread: a Keychain read waits on another process, which may be slow to answer.
    private func currentToken() async -> GitHubToken? {
        await Task.detached { [tokens] in try? tokens.token() }.value
    }

    /// Whether `token` is still the sign-in, and no sign-in or sign-out was made here since `changes`
    /// (`signInChanges`): a read the Keychain began before one may answer with what was there before.
    private func isStill(_ token: GitHubToken, since changes: Int) async -> Bool {
        let current = await currentToken()
        return changes == signInChanges && current == token
    }

    // MARK: Cache

    private nonisolated struct Cache: Codable {
        var login: String?
        var installations: [GitHubOwner]
        var statuses: [UUID: LiveFolderStatus]
        var tabChecks: [GitHubPullRequestReference: GitHubPullRequest.Checks]?
        var tabMerged: Set<GitHubPullRequestReference>?
        var departed: [UUID: [GitHubPullRequest]]?
        var goneSince: [UUID: [String: Date]]?
    }

    private func loadCache() {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        login = cache.login
        installations = cache.installations
        statuses = cache.statuses
        tabChecks = cache.tabChecks ?? [:]
        tabMerged = cache.tabMerged ?? []
        departed = cache.departed ?? [:]
        goneSince = cache.goneSince ?? [:]
    }

    private func saveCache() {
        guard let cacheURL else { return }
        let liveIDs = Set(store.state.liveFolders.map(\.id))
        let cache = Cache(login: login, installations: installations, statuses: statuses.filter { liveIDs.contains($0.key) },
                          tabChecks: tabChecks, tabMerged: tabMerged,
                          departed: departed.filter { liveIDs.contains($0.key) },
                          goneSince: goneSince.filter { liveIDs.contains($0.key) })
        guard let data = try? JSONEncoder().encode(cache) else { return }
        let previous = cacheWrite
        cacheWrite = Task.detached(priority: .utility) {
            await previous?.value
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Waits for cache writes (tests).
    public func cacheWritten() async { await cacheWrite?.value }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
