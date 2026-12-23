import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import CormorantSync
import SwiftUI

@main
struct CormorantApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store: BrowserStore
    @State private var liveFolders: LiveFolders
    @State private var defaultBrowser = Self.makeDefaultBrowser()

    init() {
        let store = Self.makeStore()
        #if DEBUG
        if !Self.isUITesting, !Self.isHostingTests { store.releasePagesWhenShortOfMemory() }
        #else
        store.releasePagesWhenShortOfMemory()
        #endif
        _store = State(initialValue: store)
        _liveFolders = State(initialValue: Self.makeLiveFolders(store: store))
        #if DEBUG
        // Before any window: at launch the keyboard comes up with the search panel, and a probe that
        // started watching later would never see it.
        if Self.isUITesting { KeyboardPresence.start() }
        if Self.isUITesting, ProcessInfo.processInfo.arguments.contains("-uiTestingShowTouches") { TouchMarks.start() }
        #endif
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if Self.isHostingTests {
                // CormorantTests build their own stores and windows; this one stays empty and unloaded.
                Color.clear
            } else {
                browser
            }
            #else
            browser
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            #if DEBUG
            if Self.isHostingTests { return }
            #endif
            switch phase {
            case .active:
                defaultBrowser.didBecomeActive()
                store.didBecomeActive()
                liveFolders.appDidBecomeActive()
            case .inactive:
                store.didBecomeInactive()
                liveFolders.appDidResignActive()
            case .background:
                store.didEnterBackground()
                liveFolders.appDidResignActive()
            @unknown default: break
            }
        }
        .commands { KeyboardCommands(store: store) }
    }

    private var browser: some View {
        BrowserView()
            #if DEBUG
            .overlay(alignment: .topLeading) { if Self.isUITesting { UITestingProbes() } }
            #endif
            .environment(store)
            .environment(liveFolders)
            .environment(defaultBrowser)
            .task {
                await store.launch()
                #if DEBUG
                if Self.isLiveFoldersDemo { await Self.setUpLiveFoldersDemo(store: store, liveFolders: liveFolders) }
                #endif
                // Becoming active may have come before the tabs, and with them the live folders, were loaded.
                Task { await liveFolders.refreshAll(force: false) }
                // CloudKit's silent pushes, for sync: no prompt, nothing shown.
                guard store.canSync else { return }
                delegate.syncFromPush = { [store] in await store.syncAndWait() }
                UIApplication.shared.registerForRemoteNotifications()
            }
            .onOpenURL { url in
                if ["http", "https"].contains(url.scheme?.lowercased()) { defaultBrowser.didReceiveWebURL() }
                store.handle(openURL: url)
            }
            #if DEBUG
            .preferredColorScheme(Self.forcedColorScheme)
            #endif
    }

    #if DEBUG
    static let isUITesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    /// The app is the host of the in-process tests (CormorantTests): XCTest sets these for the app it
    /// injects a test bundle into (which one depends on the Xcode), never for one a UI test launches.
    /// CormorantTests' `TestHostTests` fails if none is set, rather than let the tests run beside a
    /// live browser.
    static let isHostingTests = !isUITesting
        && ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { ProcessInfo.processInfo.environment[$0] != nil }

    /// `-uiTestingAppearance dark|light` (CormorantUITests): `XCUIDevice.appearance` doesn't take on
    /// the iOS 27 simulator, so tests pick the app's appearance (pages' `prefers-color-scheme` too) here.
    private static var forcedColorScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "uiTestingAppearance") {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
    #endif

    private static func makeStore() -> BrowserStore {
        #if DEBUG
        // Hosting CormorantTests: a store that's never launched, on throwaway files, so nothing the
        // tests do reaches the app group or the system.
        if isHostingTests {
            let run = URL.temporaryDirectory.appending(path: "test-host-\(UUID().uuidString)")
            let defaults = UserDefaults(suiteName: "dev.baldyeagle.cormorant.test-host") ?? .standard
            return BrowserStore(
                stateStore: JSONBrowserStateStore(fileURL: run.appendingPathExtension("json")),
                historyStore: TabHistoryStore(directory: run.appending(path: "History")),
                blocking: BlockingService(usesFilterLists: false),
                settings: AppSettings(defaults: defaults),
                favicons: FaviconStore(directory: run.appending(path: "Favicons")),
                browsingHistory: nil,
                searchSuggestions: nil,
                focusFilter: FocusFilterSettings(defaults: defaults, systemFilterSpace: nil),
                inbox: nil,
                spacesSummary: nil,
                platform: IOSBrowserPlatform(checksSafeBrowsing: false)
            )
        }
        // `-uiTesting` launch argument (CormorantUITests): tabs, their history and icons are saved to
        // throwaway files instead of the app group's, settings (the Focus filter's Space too, which
        // tests set themselves) to a throwaway defaults suite, the share extension's inbox and Spaces
        // summary are the run's own, no filter lists are downloaded, compiled or installed, downloads
        // go to the run's own folder, the default-browser status never asks the system (it answers
        // only a few times a year), search engines aren't asked for suggestions unless
        // `-uiTestingSearchSuggestions` says to, pages aren't checked with Safe Browsing (a slow
        // service holds a load back, and a download until it answers: `IOSBrowserPlatform`), and the
        // wash holds still (`SpaceWash`).
        // Each launch starts with no tabs, no icons and default settings, unless
        // `CORMORANT_UI_TESTING_SESSION=<name>` in the environment names files to reuse (relaunch tests).
        if isUITesting {
            let session = ProcessInfo.processInfo.environment["CORMORANT_UI_TESTING_SESSION"]
            let run = URL.temporaryDirectory.appending(path: "ui-testing-\(session ?? UUID().uuidString)")
            // Per named session too, so a test that leaves a setting changed can't reach another's relaunch.
            let suite = "dev.baldyeagle.cormorant.ui-testing" + (session.map { ".\($0)" } ?? "")
            if session == nil {
                UserDefaults.standard.removePersistentDomain(forName: suite)
                // Stacks closed in a live folder (`LiveFolderStack.closedKey`, kept with `AppStorage`).
                for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("liveFolderStackClosed_") {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
            PageFileShare.cache = SharedFileCache(directory: run.appending(path: "Shared Files"))
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            let settings = AppSettings(defaults: defaults)
            // `-uiTestingSearchEngine <template>`: searches go to the test's FixtureServer, not the network.
            if let template = UserDefaults.standard.string(forKey: "uiTestingSearchEngine") {
                settings.searchEngine = SearchEngine(id: AppSettings.customEngineID, name: "Fixture", queryTemplate: template)
            }
            return BrowserStore(
                stateStore: JSONBrowserStateStore(fileURL: run.appendingPathExtension("json")),
                historyStore: TabHistoryStore(directory: run.appending(path: "History")),
                blocking: BlockingService(usesFilterLists: false),
                settings: settings,
                favicons: FaviconStore(directory: run.appending(path: "Favicons")),
                browsingHistory: BrowserStore.openBrowsingHistory(at: run.appending(path: "browsing-history.sqlite")),
                searchSuggestions: ProcessInfo.processInfo.arguments.contains("-uiTestingSearchSuggestions") ? SearchSuggestionClient() : nil,
                focusFilter: FocusFilterSettings(defaults: defaults, systemFilterSpace: nil),
                inbox: SharedInbox(fileURL: run.appending(path: "inbox.json")),
                spacesSummary: SpacesSummaryFile(fileURL: run.appending(path: "spaces-summary.json")),
                downloads: DownloadCenter(directory: run.appending(path: "Downloads")),
                localFiles: LocalFiles(fileURL: run.appending(path: "local-files.json"), copies: run.appending(path: "Opened Files"),
                                       dropOffs: fileDropOffs),
                platform: IOSBrowserPlatform(checksSafeBrowsing: false)
            )
        }
        #endif
        // Shares the app didn't live to finish, and files whose copies were good for the last launch only.
        PageFileShare.cache.pruneAtLaunch()
        return BrowserStore(
            focusFilter: .shared,
            // Nil in the simulator and under tests (no iCloud entitlement): sync isn't offered there.
            syncCloud: CloudKitSyncCloud.isAvailable ? CloudKitSyncCloud() : nil,
            syncFileURL: .applicationSupportDirectory.appending(path: "Sync/sync-state.json"),
            localFiles: LocalFiles(fileURL: .applicationSupportDirectory.appending(path: "local-files.json"),
                                   copies: OpenedFiles.directory() ?? .applicationSupportDirectory.appending(path: "Opened Files"),
                                   dropOffs: fileDropOffs),
            platform: IOSBrowserPlatform()
        )
    }

    /// Where iOS leaves a copy of a file opened in Cormorant when the other app can't hand over the
    /// original (a Mail attachment): the Documents folder's Inbox, or in newer iOS a folder in tmp.
    /// Moved out at once (`LocalFiles`): Documents is the downloads folder the Files app shows.
    private static var fileDropOffs: [URL] {
        [URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory),
         URL.temporaryDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "dev.baldyeagle.cormorant")-Inbox", directoryHint: .isDirectory)]
    }

    /// Live folders' rows, fetched on this device. Under tests nothing reaches GitHub, the Keychain or
    /// the cache file; `-liveFoldersDemo` (with `-uiTesting`) answers like GitHub with made-up pull requests.
    private static func makeLiveFolders(store: BrowserStore) -> LiveFolders {
        #if DEBUG
        if isLiveFoldersDemo { return .demo(store: store, policy: .iPhone) }
        if isUITesting || isHostingTests {
            return LiveFolders(store: store, tokens: MemoryGitHubTokenStore(), cacheURL: nil, policy: .iPhone)
        }
        #endif
        // Stacks named by Apple's on-device model where it's there (`StackNamer`).
        return LiveFolders(store: store, policy: .iPhone, stackNamer: LiveFolders.onDeviceStackNamer)
    }

    #if DEBUG
    /// `-liveFoldersDemo`, with `-uiTesting` only (it adds a live folder to the state): a signed-in
    /// pretend GitHub (`DemoGitHubTransport`), for screenshots and the UI smoke test.
    static let isLiveFoldersDemo = isUITesting && ProcessInfo.processInfo.arguments.contains("-liveFoldersDemo")

    /// The Pull Requests folder in the active Space, showing the demo's five pull requests (one of
    /// each kind), refreshed before the switcher can show it. With `-liveFoldersDemoTabs`, also tabs on
    /// three real pull requests the folder doesn't hold, whose favicons show the checks dot.
    private static func setUpLiveFoldersDemo(store: BrowserStore, liveFolders: LiveFolders) async {
        if store.state.gitHubLiveFolder == nil, let folder = store.addGitHubLiveFolder(inSpace: store.state.activeSpaceID) {
            var filters = GitHubPullRequestFilters.default
            filters.repositories = ["octocat/cormorant"]
            store.setGitHubFilters(folder.id, filters)
        }
        if ProcessInfo.processInfo.arguments.contains("-liveFoldersDemoTabs") { store.openLiveFolderDemoTabs() }
        await liveFolders.refreshInstallations()
        await liveFolders.refreshAll(force: true)
    }
    #endif

    private static func makeDefaultBrowser() -> DefaultBrowserStatus {
        #if DEBUG
        if isUITesting || isHostingTests { return DefaultBrowserStatus(isLive: false) }
        #endif
        return DefaultBrowserStatus()
    }
}

/// A hardware keyboard's shortcuts, on the iPhone and the iPad. Their own `Commands`, so a change to
/// what they read (the state, on every page load) redraws them and not the whole scene.
struct KeyboardCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Reopen Closed Tab") { store.reopenClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!store.canReopenClosedTab)
        }
    }
}
