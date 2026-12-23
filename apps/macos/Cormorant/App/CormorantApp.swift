import AppKit
import CormorantBrowser
import CormorantCore
import CormorantSync
import SwiftUI

@main
struct CormorantApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Cormorant", id: "browser") {
            BrowserWindow(store: delegate.store, commands: delegate.commands, platform: delegate.platform)
                .task {
                    delegate.store.releasePagesWhenShortOfMemory()
                    await delegate.store.launch()
                    await delegate.didLaunch()
                }
                .onOpenURL { delegate.store.handle(openURL: $0) }
                .environment(delegate.liveFolders)
                .environment(delegate.settingsNavigation)
        }
        .defaultSize(width: 1280, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { BrowserCommands(store: delegate.store, commands: delegate.commands) }

        Settings {
            SettingsWindow(store: delegate.store)
                .environment(delegate.liveFolders)
                .environment(delegate.settingsNavigation)
        }

        // Floats over the browser, where the code goes into GitHub's page.
        Window("Sign In to GitHub", id: GitHubSignInView.windowID) {
            GitHubSignInView(store: delegate.store)
                .environment(delegate.liveFolders)
        }
        .windowResizability(.contentSize)
        .windowLevel(.floating)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        // Opened from the sidebar and Settings, not the Window menu.
        .commandsRemoved()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let platform = MacBrowserPlatform()
    let commands = WindowCommands()
    let settingsNavigation = SettingsNavigation()
    private(set) lazy var store = makeStore()
    /// What the live folders hold on this Mac, refreshed while the app is active and one is on screen.
    private(set) lazy var liveFolders = makeLiveFolders()
    private var sleepObservers: [any NSObjectProtocol] = []
    private var commandBarKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DevBridge.startIfAsked(app: self)
        #endif
        commandBarKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let taken = MainActor.assumeIsolated {
                guard let self else { return false }
                if event.type == .flagsChanged {
                    self.commands.tabSwitcher.modifiersChanged(to: event.modifierFlags)
                    return false
                }
                return self.takeTabSwitcherKey(event) || self.takeEarlyKey(event)
            }
            return taken ? nil : event
        }
        // CloudKit's silent pushes, for sync: no prompt, nothing shown.
        if store.canSync { NSApp.registerForRemoteNotifications() }
        // Waking counts as becoming active (when the app is in front); going to sleep as going away.
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if NSApp.isActive { self?.liveFolders.appDidBecomeActive() } }
            },
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.liveFolders.appDidResignActive() }
            },
        ]
    }

    /// Open Command Bar's key (⌘L, or whatever it's bound to), taken here before the menu item would:
    /// WebKit offers a page a ⌘ key first, and pages keep keys for their own palettes (⇧⌘P in vscode.dev,
    /// github.dev, Colab), where Arc's bar won. Its other shortcuts leave the page first go. Not while a
    /// modal is up, when the menu item wouldn't act either, nor while Settings records a key. A held key
    /// does it once: each repeat would put the bar away and back.
    ///
    /// Capture's too (⇧⌘2): a shifted number's menu key didn't match the press (it beeped), as a shortcut
    /// taken here by its unshifted key always does. And Copy URL's (⇧⌘C), Arc's Supercopy, which a page
    /// could claim (Google Docs' word count) or lose on its way back from the page, so it sometimes
    /// copied nothing.
    private func takeEarlyKey(_ event: NSEvent) -> Bool {
        // Typing passes straight through: a shortcut has ⌘ or ⌃.
        guard !event.modifierFlags.isDisjoint(with: [.command, .control]), !ShortcutRecording.isActive,
              let press = KeyCombo(event), let command = store.settings.keybindings.command(for: press),
              [.openCommandBar, .capture, .copyLink].contains(command) else { return false }
        if event.isARepeat { return true }
        // Over a dialog, nothing: taken, so the menu item doesn't act under it either.
        guard NSApp.modalWindow == nil, NSApp.windows.allSatisfy({ $0.attachedSheet == nil }) else { return true }
        switch command {
        case .capture:
            // Only in the browser window, and only on a page, as the menu item is enabled.
            guard let window = event.window, window === (platform.backgroundStage as? NSView)?.window,
                  commands.canCapture(in: store) else { return false }
            commands.requestCapture()
        case .copyLink:
            guard event.window === (platform.backgroundStage as? NSView)?.window, store.activeTab?.url != nil else { return false }
            store.copyActivePageLink()
            commands.isEditingAddress = false
        default:
            commands.toggleEditingAddress(in: store)
        }
        return true
    }

    /// The Tab Switcher's key (⌃⇥, or whatever it's bound to; ⇧ added goes back), taken before the page
    /// as Open Command Bar's is: it has no menu item, and pages keep ⌃⇥ for their own tabs. Each repeat
    /// of a held key moves on. While the switcher is up every key is its: Escape puts it away, the rest
    /// do nothing until ⌃ is let go. Only in the browser window, never over a dialog or while Settings
    /// records a key.
    private func takeTabSwitcherKey(_ event: NSEvent) -> Bool {
        let switcher = commands.tabSwitcher
        if switcher.isActive, !switcher.holds(event.modifierFlags) {
            // Its keys went up where the app didn't see it: as if let go, and the key goes on.
            switcher.letGo()
            return false
        }
        if switcher.isActive {
            // Escape.
            if event.keyCode == 53 { switcher.cancel() }
            else if let press = KeyCombo(event), let key = store.settings.keybindings.combo(for: .tabSwitcher),
                    press == key || press == key.shifted {
                switcher.press(backwards: press == key.shifted, key: key, store: store)
            }
            return true
        }
        guard !ShortcutRecording.isActive, !event.modifierFlags.isDisjoint(with: [.command, .control]),
              let press = KeyCombo(event), let key = store.settings.keybindings.combo(for: .tabSwitcher),
              press == key || press == key.shifted,
              event.window === (platform.backgroundStage as? NSView)?.window else { return false }
        guard NSApp.modalWindow == nil, event.window?.attachedSheet == nil, store.isLoaded else { return true }
        switcher.press(backwards: press == key.shifted, key: key, store: store)
        return true
    }

    /// The store isn't told when the app goes inactive: a Mac app keeps running behind others, and
    /// the store saves on its own until it quits. Live folders stop refreshing behind other apps.
    func applicationDidBecomeActive(_ notification: Notification) {
        store.didBecomeActive()
        liveFolders.appDidBecomeActive()
    }

    func applicationDidResignActive(_ notification: Notification) {
        commands.tabSwitcher.cancel()
        liveFolders.appDidResignActive()
    }

    /// Once the saved state is in.
    func didLaunch() async {
        #if DEBUG
        await MacLiveFolderDemo.didLaunch(store: store, liveFolders: liveFolders)
        #endif
    }

    private func makeLiveFolders() -> LiveFolders {
        #if DEBUG
        if let demo = MacLiveFolderDemo.liveFolders(store: store) { return demo }
        #endif
        // Stacks named by Apple's on-device model where it's there (`StackNamer`).
        return LiveFolders(store: store, policy: .mac, stackNamer: LiveFolders.onDeviceStackNamer)
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        store.syncNow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store.didEnterBackground()
        Task {
            await platform.finishRunning()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Everything the engine would keep in the app group (the saved state, blocking's lists and
    /// preferences, settings) is given a place of its own: there's no app group, and on a Mac the
    /// group's folder is found even without one, then can't be written. The other default folders are
    /// the sandbox container's.
    private func makeStore() -> BrowserStore {
        #if DEBUG
        // The demo keeps everything of its own beside its state, away from the real app's (which a
        // launch would prune to the demo's tabs: their histories, their icons), and never syncs.
        if let demo = MacLiveFolderDemo.stateURL {
            let folder = demo.deletingLastPathComponent()
            let defaults = UserDefaults(suiteName: "dev.baldyeagle.cormorant.live-folders-demo") ?? .standard
            return BrowserStore(
                stateStore: JSONBrowserStateStore(fileURL: demo),
                historyStore: TabHistoryStore(directory: folder.appending(path: "TabHistory", directoryHint: .isDirectory)),
                blocking: BlockingService(usesFilterLists: false, cacheDirectory: folder.appending(path: "Blocking", directoryHint: .isDirectory),
                                          defaults: defaults),
                settings: AppSettings(defaults: defaults),
                favicons: FaviconStore(directory: folder.appending(path: "Favicons", directoryHint: .isDirectory)),
                browsingHistory: nil,
                searchSuggestions: nil,
                focusFilter: FocusFilterSettings(defaults: defaults, systemFilterSpace: nil),
                inbox: nil,
                spacesSummary: nil,
                downloads: DownloadCenter(directory: folder.appending(path: "Downloads", directoryHint: .isDirectory), handoffs: []),
                syncCloud: nil,
                platform: platform
            )
        }
        #endif
        let stateURL = URL.applicationSupportDirectory.appending(path: "browser-state.json")
        let syncs = CloudKitSyncCloud.isAvailable
        return BrowserStore(
            stateStore: JSONBrowserStateStore(fileURL: stateURL),
            blocking: BlockingService(cacheDirectory: .cachesDirectory.appending(path: "Blocking", directoryHint: .isDirectory),
                                      defaults: .standard),
            settings: AppSettings(defaults: .standard),
            focusFilter: FocusFilterSettings(defaults: .standard, systemFilterSpace: nil),
            inbox: nil,
            spacesSummary: nil,
            downloads: makeDownloads(),
            // Nil in a build with signing off (no iCloud entitlement): sync isn't offered there.
            syncCloud: syncs ? CloudKitSyncCloud() : nil,
            syncFileURL: .applicationSupportDirectory.appending(path: "Sync/sync-state.json"),
            // Web pages opened from the Finder, read again after a relaunch.
            localFiles: LocalFiles(fileURL: .applicationSupportDirectory.appending(path: "local-files.json")),
            platform: platform
        )
    }

    /// Downloads go into the user's Downloads folder or the one chosen in Settings (`DownloadLocation`),
    /// listed from a record of the browser's own, since other apps download there too. Passes, calendar files and
    /// models open from Finder like any download. Earlier versions kept downloads in the container's
    /// Documents folder, which nothing else writes to: what's there moves into Downloads. Only in the
    /// sandbox: a build with signing off has none, and its Documents folder is the user's own.
    private func makeDownloads() -> DownloadCenter {
        let downloads = DownloadCenter(directory: DownloadLocation.folder(), handoffs: [],
                                       recordURL: .applicationSupportDirectory.appending(path: "downloads.json"))
        // Both, to be sure it's the container's Documents and never the user's own.
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
           URL.documentsDirectory.resolvingSymlinksInPath().path(percentEncoded: false).contains("/Library/Containers/") {
            downloads.takeFiles(from: .documentsDirectory)
        }
        return downloads
    }
}

/// What the menu bar and the window share.
@Observable
final class WindowCommands {
    /// ⌃Tab's, while its keys are held.
    let tabSwitcher = TabSwitcher()
    /// The command bar is up editing this tab's address.
    var isEditingAddress = false
    /// Which: Arc's whole command bar over the page (Open Command Bar), or the drop-down from the sidebar's address.
    var addressBarMode: CommandBar.Mode = .editAddress
    var isFinding = false
    /// Find Next and Previous (`backwards`), or nil to put the cursor back in the find field.
    var findRequest = FindRequest(backwards: nil)
    /// File › Capture…: a new one each time it's chosen.
    var captureRequest: UUID?

    /// File › Capture… is enabled: a page is on screen (in a split, in any pane), with no new tab's bar over it.
    func canCapture(in store: BrowserStore) -> Bool {
        guard !store.isComposingNewTab else { return false }
        if store.activeSplit != nil, store.paneSessions.count > 1 {
            return store.paneSessions.contains { store.state.tab($0.tabID)?.url != nil }
        }
        return store.activeTab?.url != nil
    }

    /// File › Capture…: the page dims and waits for a drag; the command bar goes.
    func requestCapture() {
        isEditingAddress = false
        captureRequest = UUID()
    }

    struct FindRequest: Equatable {
        let id = UUID()
        let backwards: Bool?
    }
    var showsSidebar = UserDefaults.standard.object(forKey: "showsSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsSidebar, forKey: "showsSidebar") }
    }
    var sidebarWidth = (UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 264).rounded() {
        didSet { UserDefaults.standard.set(sidebarWidth, forKey: "sidebarWidth") }
    }
    /// New Space or Edit Space, up over the sidebar's bottom row.
    var spaceEditor: SpaceEditorTarget?
    /// Archive or Delete Space, waiting on its confirmation.
    var spaceRemoval: SpaceRemoval?

    /// From the menu bar: the editor hangs off the sidebar, so it comes out first.
    func showSpaceEditor(_ target: SpaceEditorTarget) {
        showsSidebar = true
        spaceEditor = target
    }

    /// The editor for one anchor: whichever `matches` takes, while `presents` (its sidebar is on screen);
    /// cleared once it closes.
    func spaceEditor(_ matches: @escaping (SpaceEditorTarget) -> Bool, presents: Bool) -> Binding<SpaceEditorTarget?> {
        Binding(get: { presents ? self.spaceEditor.flatMap { matches($0) ? $0 : nil } : nil },
                set: { if $0 == nil, let shown = self.spaceEditor, matches(shown) { self.spaceEditor = nil } })
    }

    /// Open Command Bar: the bar on this tab's address, or away again if it's already up on it. Over the
    /// sidebar's drop-down, the whole bar in its place.
    func toggleEditingAddress(in store: BrowserStore) {
        if isEditingAddress, addressBarMode == .command { isEditingAddress = false } else { editAddress(in: store, as: .command) }
    }

    /// With no tab there's no address to edit: a new tab's instead.
    func editAddress(in store: BrowserStore, as mode: CommandBar.Mode = .editAddress) {
        if store.activeTab == nil {
            store.newTab()
        } else {
            store.cancelComposing()
            addressBarMode = mode
            isEditingAddress = true
        }
    }
}

enum SpaceEditorTarget: Hashable, Identifiable {
    case new
    case edit(UUID)

    var id: Self { self }
}

/// Archive or Delete Space's confirmation, its words fixed when asked so they stay put as it closes.
struct SpaceRemoval {
    enum Kind { case archive, delete }

    let spaceID: UUID
    let kind: Kind
    let title: String
    let message: String

    init(_ kind: Kind, _ space: Space, in state: BrowserState) {
        let tabCount = state.tabCount(inSpace: space.id)
        spaceID = space.id
        self.kind = kind
        switch kind {
        case .archive:
            title = "Archive \(space.name)?"
            message = Space.archiveConfirmation(name: space.name, tabCount: tabCount, restoredFrom: "the Library")
        case .delete:
            title = "Delete \(space.name)?"
            message = Space.deleteConfirmation(tabCount: tabCount)
        }
    }
}

struct BrowserCommands: Commands {
    let store: BrowserStore
    let commands: WindowCommands

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // Again, puts the bar away.
            Button("New Tab") {
                if store.isComposingNewTab { store.cancelComposing() } else { store.newTab() }
            }
            .keyboardShortcut(keys.shortcut(.newTab))
            Button("Reopen Closed Tab") { store.reopenClosedTab() }
                .keyboardShortcut(keys.shortcut(.reopenClosedTab))
                .disabled(!store.canReopenClosedTab)
            Button("Duplicate Tab") {
                if let id = store.state.activeTabID { store.duplicate(id) }
            }
            .keyboardShortcut(keys.shortcut(.duplicateTab))
            .disabled(!(store.state.activeTabID.map(store.canDuplicate) ?? false))
            // Shows the key; `AppDelegate.takeEarlyKey` takes it, before a page can.
            Button("Open Command Bar") { commands.toggleEditingAddress(in: store) }
                .keyboardShortcut(keys.shortcut(.openCommandBar))
        }
        CommandGroup(after: .pasteboard) {
            Button(PageCommand.copyURL.title) {
                store.copyActivePageLink()
                commands.isEditingAddress = false
            }
            .keyboardShortcut(keys.shortcut(.copyLink))
            .disabled(store.activeTab?.url == nil)
            Button(PageCommand.copyRawURL.title) {
                store.copyActivePageLink(raw: true)
                commands.isEditingAddress = false
            }
            .keyboardShortcut(keys.shortcut(.copyRawURL))
            .disabled(store.activeTab?.url == nil)
            Button("Paste and Go") {
                guard let pasted = NSPasteboard.general.string(forType: .string) else { return }
                store.submit(pasted)
                commands.isEditingAddress = false
            }
            .keyboardShortcut(keys.shortcut(.pasteAndGo))
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find…") {
                if commands.isFinding { commands.findRequest = .init(backwards: nil) } else { commands.isFinding = true }
            }
            .keyboardShortcut(keys.shortcut(.find))
            Button("Find Next") { find(backwards: false) }
                .keyboardShortcut(keys.shortcut(.findNext))
            Button("Find Previous") { find(backwards: true) }
                .keyboardShortcut(keys.shortcut(.findPrevious))
        }
        CommandGroup(before: .sidebar) {
            Button(commands.showsSidebar ? "Hide Sidebar" : "Show Sidebar") { commands.showsSidebar.toggle() }
                .keyboardShortcut(keys.shortcut(.toggleSidebar))
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") {
                if store.isComposingNewTab {
                    store.cancelComposing()
                } else if let id = store.state.activeTabID {
                    store.close(id)
                }
            }
            .keyboardShortcut(keys.shortcut(.closeTab))
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut(keys.shortcut(.closeWindow))
            Divider()
            // Holding ⌘⇧ and dragging over the page does the same, with no menu.
            // Shows the key; `AppDelegate.takeEarlyKey` takes it.
            Button(KeyCommand.capture.title) { commands.requestCapture() }
                .keyboardShortcut(keys.shortcut(.capture))
                .disabled(!commands.canCapture(in: store))
        }
        CommandMenu("Page") {
            Button("Back") { shownSession?.goBack() }
                .keyboardShortcut(keys.shortcut(.back))
            Button("Forward") { shownSession?.goForward() }
                .keyboardShortcut(keys.shortcut(.forward))
            Button("Reload") { shownSession?.reload() }
                .keyboardShortcut(keys.shortcut(.reload))
            Button("Reload Ignoring Cache") { shownSession?.reload(fromOrigin: true) }
                .keyboardShortcut(keys.shortcut(.reloadIgnoringCache))
            Divider()
            let tab = store.activeTab
            Button(tab?.isPinned == true ? "Unpin Tab" : "Pin Tab") {
                guard let tab else { return }
                if tab.isPinned { store.unpin(tab.id) } else { store.pin(tab.id, place: .list) }
            }
            .keyboardShortcut(keys.shortcut(.pinTab))
            .disabled(store.isComposingNewTab || (tab.map { !$0.isPinned && !store.canPin($0.id) } ?? true))
        }
        CommandMenu("Spaces") {
            ForEach(Array(store.state.shownSpaces.enumerated()), id: \.element.id) { index, space in
                Toggle(space.name, isOn: Binding(get: { space.id == store.state.activeSpaceID },
                                                 set: { _ in store.switchToSpace(space.id) }))
                    .keyboardShortcut(keys.spaceShortcut(at: index))
            }
            Divider()
            Button("New Space…") { commands.showSpaceEditor(.new) }
                .keyboardShortcut(keys.shortcut(.newSpace))
            Button("Edit Space…") { commands.showSpaceEditor(.edit(store.state.activeSpaceID)) }
                .keyboardShortcut(keys.shortcut(.editSpace))
                .disabled(store.state.activeSpace.isIncognito)
        }
    }

    /// Each item's key: its default, or what it's bound to in Settings › Shortcuts.
    private var keys: Keybindings { store.settings.keybindings }

    /// The page stays on screen under ⌘T's bar, so these act on it then too.
    private var shownSession: TabSession? { store.activeSession }

    private func find(backwards: Bool) {
        if commands.isFinding { commands.findRequest = .init(backwards: backwards) } else { commands.isFinding = true }
    }
}
