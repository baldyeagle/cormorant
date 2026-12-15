import CormorantCore
import CormorantLiveFolders
import Foundation

/// What a panel for typing an address or search lists and does, whatever draws it: the iPhone's
/// search panel, the Mac's command bar.
public enum AddressPanel {
    /// History and engine results for some typed text (`text`).
    public struct Lookup: Equatable, Sendable {
        public var text = ""
        public var pages: [HistoryEntry] = []
        public var pastSearches: [String] = []
        public var engineSuggestions: [String] = []

        public init(text: String = "", pages: [HistoryEntry] = [], pastSearches: [String] = [],
                    engineSuggestions: [String] = []) {
            self.text = text
            self.pages = pages
            self.pastSearches = pastSearches
            self.engineSuggestions = engineSuggestions
        }
    }

    public struct Shown {
        /// Search Tabs only: how many tabs, and how many match.
        public var tabsHeader = ""
        /// Composing a new tab, before anything is typed: the Space's pins and pinned folders, in the
        /// switcher's order (tiles, then the pinned list). For typed text, the pinned folders whose
        /// names it matches, and no pins (they're found as open tabs).
        public var pinItems: [SidebarItem] = []
        /// With `pinItems`, after them: the Space's live folders that show here (for typed text, those
        /// whose names it matches).
        public var liveFolders: [LiveFolder] = []
        public var openTabs: [Tab] = []
        /// Typed text that matches pull requests in a live folder's rows, by title, repository, author
        /// or number: already on the device, so no request to GitHub.
        public var pullRequests: [PullRequestMatch] = []
        public var pages: [HistoryEntry] = []
        public var closed: [ArchivedTab] = []
        public var searches: [SearchSuggestion] = []
        /// Incognito before anything is typed: says what it keeps (nothing).
        public var incognitoNote = false

        /// `pinItems`' pins on their own, without the folders.
        public var pins: [Tab] {
            pinItems.compactMap { if case .tab(let tab) = $0 { tab } else { nil } }
        }

        /// Nothing to list. Search Tabs always has its line, "0 matches" included.
        public var isEmpty: Bool {
            tabsHeader.isEmpty && pinItems.isEmpty && liveFolders.isEmpty && openTabs.isEmpty && pullRequests.isEmpty
                && pages.isEmpty && closed.isEmpty && searches.isEmpty && !incognitoNote
        }
    }

    /// A pull request the typed text matches, with the live folder whose row it is.
    public struct PullRequestMatch: Identifiable {
        public var pullRequest: GitHubPullRequest
        public var folder: LiveFolder
        public var id: String { "\(folder.id):\(pullRequest.id)" }
    }

    /// Typing pauses this long before the engine is asked, so a quick word is one request, not five.
    static let engineDelay: Duration = .milliseconds(150)

    /// What the panel lists for `query` (the typed text; nil for none), with `lookup` the latest
    /// history and engine results. Open tabs are the active Space's, or with `tabsFromEverySpace`
    /// those of every Space but archived ones and Incognito (from Incognito, only its own).
    /// `liveFolders` (signed in, a folder's switch on) adds the active Space's live folders to a new
    /// tab's pins and, for typed text, the pull requests it matches. Typed text also finds the active
    /// Space's pinned and live folders by name.
    public static func shown(for query: String?, lookup: Lookup, in store: BrowserStore,
                             liveFolders: LiveFolders? = nil, tabsFromEverySpace: Bool = false) -> Shown {
        if store.isSearchingTabs {
            let search = TabSearch(tabs: store.tabs, query: query)
            return Shown(tabsHeader: search.header, openTabs: search.tabs)
        }
        // Only the typed text, searched for: no history, tabs or suggestions.
        if store.searchesPrivately {
            guard let query else { return Shown(incognitoNote: true) }
            return Shown(searches: AddressSuggestions(text: query, engine: store.settings.searchEngine, openTabs: [], archived: [],
                                                      pages: [], pastSearches: [], engineSuggestions: []).searches)
        }
        let tabs = tabsFromEverySpace ? tabsOfEverySpace(in: store) : store.tabs
        let candidates = AddressSuggestions.openTabCandidates(tabs, activeTabID: store.state.activeTabID,
                                                              composingNewTab: store.isComposingNewTab)
        let closed = store.state.archived(reopeningIn: store.state.activeSpaceID)
        guard let query else {
            // Most recently closed first.
            let recentlyClosed = closed.sorted { $0.archivedAt > $1.archivedAt }
            // A new tab's panel starts with the Space's pins and pinned folders (tiles, then the pinned
            // list), then its live folders: none of their tabs are listed again as open tabs.
            guard store.isComposingNewTab || store.activeTab == nil else {
                return Shown(openTabs: Array(candidates.prefix(rowLimit)), closed: Array(recentlyClosed.prefix(rowLimit)))
            }
            let pinItems = store.pinRow
            let shownLiveFolders = Self.shownLiveFolders(in: store, liveFolders)
            var shownElsewhere = Set(pinItems.flatMap(\.tabs).map(\.id))
            if !shownLiveFolders.isEmpty { shownElsewhere.formUnion(store.tabsShownAsLiveFolderRows()) }
            let openTabs = candidates.filter { !shownElsewhere.contains($0.id) }
            return Shown(pinItems: pinItems, liveFolders: shownLiveFolders, openTabs: Array(openTabs.prefix(rowLimit)),
                         closed: Array(recentlyClosed.prefix(rowLimit)))
        }
        // Until this query's own results arrive, the last ones that still fit it stand in, so rows
        // don't blink out and back on every key.
        let current = lookup.text == query
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let suggestions = AddressSuggestions(
            text: query,
            engine: store.settings.searchEngine,
            openTabs: candidates,
            archived: closed,
            pages: current ? lookup.pages
                : lookup.pages.filter { AddressSuggestions.matches(query, title: $0.title, url: $0.url) },
            pastSearches: current ? lookup.pastSearches
                : lookup.pastSearches.filter { search in words.allSatisfy { search.lowercased().contains($0) } },
            engineSuggestions: current ? lookup.engineSuggestions
                : lookup.engineSuggestions.filter { $0.lowercased().hasPrefix(query.lowercased()) }
        )
        // A pull request whose tab is already listed is found as that tab.
        let listed = Set(suggestions.openTabs.map(\.id))
        let pullRequests = liveFolders.map { pullRequests(matching: query, in: $0, store: store) }?
            .filter { match in
                store.state.liveFolderTab(match.folder.id, item: match.pullRequest.id).map { !listed.contains($0.id) } ?? true
            } ?? []
        // A new tab's panel finds the Space's folders by name: opening one lists what's in it, as before
        // anything's typed. Not while editing a tab's address.
        let findsFolders = store.isComposingNewTab || store.activeTab == nil
        let folders = !findsFolders ? [] : store.pinRow.filter { item in
            if case .folder(let folder, _) = item { matches(query, folderNamed: folder.name) } else { false }
        }
        let matchingLiveFolders = !findsFolders ? [] : Self.shownLiveFolders(in: store, liveFolders).filter { folder in
            matches(query, folderNamed: folder.name) || folder.source.gitHubFilters != nil && matches(query, folderNamed: "GitHub")
        }
        return Shown(pinItems: folders, liveFolders: matchingLiveFolders,
                     openTabs: suggestions.openTabs, pullRequests: Array(pullRequests.prefix(pullRequestLimit)),
                     pages: suggestions.pages, closed: suggestions.closed, searches: suggestions.searches)
    }

    /// The active Space's live folders that show (with `liveFolders`, their switch on).
    private static func shownLiveFolders(in store: BrowserStore, _ liveFolders: LiveFolders?) -> [LiveFolder] {
        liveFolders.map { service in store.activeLiveFolders.filter { service.isEnabled($0) } } ?? []
    }

    /// Every word of `query` starts a word of a folder's name, ignoring case: "pull", "req" and
    /// "pull requests" all find Pull Requests; "e" doesn't.
    public nonisolated static func matches(_ query: String, folderNamed name: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let nameWords = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        return !words.isEmpty && words.allSatisfy { word in nameWords.contains { $0.hasPrefix(word) } }
    }

    /// The tabs the open folder (`openFolderID`, when it's listed in `shown`) shows as its own rows:
    /// a pinned folder's tabs, or the tabs of a live folder's pull requests and stacks. Listed again as
    /// open tabs, they'd be there twice.
    public static func tabsInOpenFolder(_ openFolderID: UUID?, shown: Shown, in store: BrowserStore,
                                        liveFolders: LiveFolders?) -> Set<UUID> {
        guard let openFolderID else { return [] }
        if let item = shown.pinItems.first(where: { $0.id == openFolderID }) { return Set(item.tabs.map(\.id)) }
        guard let folder = shown.liveFolders.first(where: { $0.id == openFolderID }), let liveFolders,
              liveFolders.isSignedIn else { return [] }
        let itemIDs = liveFolders.items(folder).flatMap { item -> [String] in
            switch item {
            case .pullRequest(let pullRequest): [pullRequest.id]
            case .stack(let stack): [stack.id] + stack.pullRequests.map(\.id)
            }
        }
        return Set(itemIDs.compactMap { store.state.liveFolderTab(folder.id, item: $0)?.id })
    }

    /// The pull requests `query` matches in every live folder that shows (its switch on), in each
    /// folder's order. Not an archived Space's: choosing one would bring the Space back.
    static func pullRequests(matching query: String, in liveFolders: LiveFolders, store: BrowserStore) -> [PullRequestMatch] {
        guard liveFolders.isSignedIn else { return [] }
        let shown = store.state.liveFolders.filter {
            liveFolders.isEnabled($0) && store.state.space($0.spaceID)?.isArchived != true
        }
        return shown.flatMap { folder in
            liveFolders.rows(folder).filter { matches(query, $0) }.map { PullRequestMatch(pullRequest: $0, folder: folder) }
        }
    }

    /// Every word of `query` is in the pull request's title, `owner/repo` or author (ignoring case),
    /// or is its `#number` exactly: "fee", "cormorant #67" and "dependabot astro" all find theirs, and
    /// "#1" finds #1, not #12.
    public nonisolated static func matches(_ query: String, _ pullRequest: GitHubPullRequest) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return false }
        let text = [pullRequest.title, pullRequest.repository, pullRequest.author ?? ""].joined(separator: " ").lowercased()
        return words.allSatisfy { word in
            word.hasPrefix("#") && word.count > 1 ? word == "#\(pullRequest.number)" : text.contains(word)
        }
    }

    /// History matches for `query` at once, then (for a search, not an address) the engine's
    /// suggestions after a pause, each handed to `update`. `previous` is what's shown now, whose
    /// engine suggestions that still fit stay until new ones come. Stops when its task is cancelled,
    /// as it is by the next key.
    public static func lookUp(_ query: String, after previous: Lookup, in store: BrowserStore,
                              update: (Lookup) -> Void) async {
        var found = await historyLookup(for: query, in: store)
        guard !Task.isCancelled else { return }
        found.engineSuggestions = previous.engineSuggestions.filter { $0.lowercased().hasPrefix(query.lowercased()) }
        update(found)

        let engine = store.settings.searchEngine
        guard store.settings.searchSuggestions, let client = store.searchSuggestions, engine.offersSuggestions,
              SearchSuggestionClient.mayAsk(about: query, engine: engine) else {
            found.engineSuggestions = []
            update(found)
            return
        }
        try? await Task.sleep(for: engineDelay)
        guard !Task.isCancelled else { return }
        found.engineSuggestions = await client.suggestions(for: query, from: engine)
        guard !Task.isCancelled else { return }
        update(found)
    }

    /// History's pages and earlier searches matching `query`, in the active Space's profile: a lookup
    /// without the engine's suggestions.
    public static func historyLookup(for query: String, in store: BrowserStore) async -> Lookup {
        let history = store.browsingHistory, profile = store.activeProfileID
        let pages = await history?.pages(matching: query, profile: profile) ?? []
        let pastSearches = await history?.searches(matching: query, profile: profile) ?? []
        return Lookup(text: query, pages: pages, pastSearches: pastSearches)
    }

    /// The open tab already on the page `url` (as history matches pages: no scheme, `www.` or trailing
    /// slash), to switch to rather than open it again. Not the tab whose address is being edited.
    public static func openTab(on url: URL, in store: BrowserStore, tabsFromEverySpace: Bool = false) -> Tab? {
        guard let key = BrowsingHistory.key(for: url) else { return nil }
        let tabs = tabsFromEverySpace ? tabsOfEverySpace(in: store) : store.tabs
        return AddressSuggestions.openTabCandidates(tabs, activeTabID: store.state.activeTabID,
                                                    composingNewTab: store.isComposingNewTab)
            .first { $0.url.flatMap(BrowsingHistory.key(for:)) == key }
    }

    /// Return with `text` in the field, the panel listing `shown`.
    public static func submit(_ text: String, shown: Shown, in store: BrowserStore) {
        if store.isSearchingTabs {
            // The best match; with none, the text is searched for in a new tab instead.
            if let tab = shown.openTabs.first {
                if tab.id != store.state.activeTabID { store.activate(tab.id) }
            } else {
                store.submit(text, inNewTab: true)
            }
        } else {
            store.submit(text)
        }
    }

    private static let rowLimit = 6
    private static let pullRequestLimit = 4

    /// The tabs of every Space but archived ones (choosing one would bring its Space back),
    /// most recently viewed first; from Incognito, only its own.
    private static func tabsOfEverySpace(in store: BrowserStore) -> [Tab] {
        let inIncognito = store.state.activeSpaceID == Space.incognitoID
        return store.state.tabs
            .filter { $0.isIncognito == inIncognito && store.state.space($0.spaceID)?.isArchived != true }
            .sorted { $0.lastViewedAt > $1.lastViewedAt }
    }
}
