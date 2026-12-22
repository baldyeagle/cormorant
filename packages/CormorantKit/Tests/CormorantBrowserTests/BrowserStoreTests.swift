import CormorantCore
import CormorantTestSupport
import Foundation
import Testing
import WebKit
@testable import CormorantBrowser

/// The engine with no window, on a platform that only records what reaches it.
@Suite("Browser engine")
@MainActor
struct BrowserStoreTests {
    @Test func aTypedAddressOpensATabOnItsPage() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, platform, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        #expect(store.tabs.isEmpty)

        let session = try await Self.open(server.url.appending(path: "page"), in: store)
        #expect(store.tabs.count == 1)
        #expect(session.webView.url?.path() == "/page")
        #expect(platform.chromes.count == 1)
        withExtendedLifetime(server) {}
    }

    /// Sites that check for Safari by its version (Google Meet) turn an embedded web view's bare
    /// user agent away.
    @Test func aTabsPageSeesSafarisUserAgent() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)

        let agent = try #require(try await session.webView.evaluateJavaScript("navigator.userAgent") as? String)
        let system = ProcessInfo.processInfo.operatingSystemVersion
        #expect(agent.hasSuffix(" (KHTML, like Gecko) Version/\(system.majorVersion).\(system.minorVersion)"
            + (system.patchVersion > 0 ? ".\(system.patchVersion)" : "") + " Safari/605.1.15"), "\(agent)")
        withExtendedLifetime(server) {}
    }

    @Test func aPagesDialogsGoToTheTabsChromeAndItsAnswersBack() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, platform, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)
        let chrome = try #require(platform.chromes.first)

        chrome.answer = .ok("typed")
        _ = try await session.webView.evaluateJavaScript("alert('one')")
        #expect(try await session.webView.evaluateJavaScript("confirm('two')") as? Bool == true)
        #expect(try await session.webView.evaluateJavaScript("prompt('three')") as? String == "typed")
        chrome.answer = .cancel
        #expect(try await session.webView.evaluateJavaScript("confirm('four')") as? Bool == false)
        #expect(try await session.webView.evaluateJavaScript("prompt('five') === null") as? Bool == true)
        #expect(chrome.dialogs == ["alert: one", "confirm: two", "prompt: three", "confirm: four", "prompt: five"])
        withExtendedLifetime(server) {}
    }

    @Test func theChromeGetsOnlyUIDelegateMethodsTheEngineDoesntImplement() async throws {
        let (store, platform, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let session = try await Self.open(server.url.appending(path: "page"), in: store)
        let chrome = try #require(platform.chromes.first)
        let uiDelegate = try #require(session.webView.uiDelegate as? NSObject)
        let navigationDelegate = try #require(session.webView.navigationDelegate as? NSObject)

        let openPanel = #selector(WKUIDelegate.webView(_:runOpenPanelWith:initiatedByFrame:completionHandler:))
        #expect(uiDelegate.responds(to: openPanel))
        #expect(uiDelegate.forwardingTarget(for: openPanel) as? TestChrome === chrome)

        let alert = #selector(WKUIDelegate.webView(_:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:))
        #expect(uiDelegate.forwardingTarget(for: alert) == nil)

        let redirect = #selector(WKNavigationDelegate.webView(_:didReceiveServerRedirectForProvisionalNavigation:))
        #expect(chrome.responds(to: redirect))
        #expect(!navigationDelegate.responds(to: redirect))
        #expect(navigationDelegate.forwardingTarget(for: redirect) == nil)
        withExtendedLifetime(server) {}
    }

    @Test func reopenClosedTabBringsBackTheLastClosedFirst() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        for path in ["one", "two", "three"] {
            store.newTab()
            _ = try await Self.open(server.url.appending(path: path), in: store)
        }
        let byPath = Dictionary(uniqueKeysWithValues: store.tabs.compactMap { tab in tab.url.map { ($0.path(), tab.id) } })

        store.close(try #require(byPath["/two"]))
        store.close(try #require(byPath["/one"]))
        store.reopenClosedTab()
        #expect(store.activeTab?.url?.path() == "/one")
        store.reopenClosedTab()
        #expect(store.activeTab?.url?.path() == "/two")
        #expect(store.tabs.compactMap { $0.url?.path() }.sorted() == ["/one", "/three", "/two"])
        #expect(store.state.archived.isEmpty)
        withExtendedLifetime(server) {}
    }

    /// A web page opened from the Finder, with Cormorant the app for them.
    @Test func aFileHandedToTheAppOpensInATabOnItsPage() async throws {
        let (store, _, files) = try Self.makeStore(localFiles: true)
        defer { Self.end(store, files: files) }
        await store.launch()
        let page = try Self.writeFile("page.html", "<!doctype html><title>Saved page</title><p>Hello", in: files)

        store.handle(openURL: page)
        try await Self.until("the file loads") { store.activeSession?.webView.title == "Saved page" && store.activeSession?.isLoading == false }
        #expect(store.activeTab?.url?.isFileURL == true)
        #expect(store.state.shared.tabs.isEmpty)

        // Reloading it asks for it again.
        let session = try #require(store.activeSession)
        _ = try await session.webView.evaluateJavaScript("document.title = 'Changed'")
        session.reload()
        try await Self.until("the file reloads") { session.webView.title == "Saved page" && !session.isLoading }
        #expect(session.loadError == nil)
    }

    /// A file's page can't open or read another file beside it: the app was handed only the one.
    @Test func aFilesPageCantGoToAnotherFile() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title>")
        let (store, _, files) = try Self.makeStore(localFiles: true)
        defer { Self.end(store, files: files) }
        await store.launch()
        let other = try Self.writeFile("other.html", "<!doctype html><title>Other</title>", in: files)
        let page = try Self.writeFile("page.html", """
            <!doctype html><title>Saved page</title><a id="other" href="\(other.absoluteString)">Other</a>
            <a id="web" href="\(server.url.appending(path: "web").absoluteString)">Web</a>
            """, in: files)

        store.handle(openURL: page)
        try await Self.until("the file loads") { store.activeSession?.webView.title == "Saved page" && store.activeSession?.isLoading == false }
        let session = try #require(store.activeSession)
        _ = try await session.webView.evaluateJavaScript("document.getElementById('other').click(); true")
        // Decided after the other file's: once the web link's tab is there, so is that answer.
        _ = try await session.webView.evaluateJavaScript("document.getElementById('web').click(); true")
        try await Self.until("the web link opens") { store.tabs.count == 2 }
        // Stays on its page: the tab lets it go only to its own file (WebKit, given only that one, also refuses).
        #expect(session.webView.url?.lastPathComponent == "page.html")
        #expect(session.webView.title == "Saved page")
        withExtendedLifetime(server) {}
    }

    /// A file's tab stays on its file, never syncing: a link or an address typed there opens a tab of
    /// its own. Gone back to from the web, the file would take the tab off every other device.
    @Test func aFilesTabStaysOnItsFile() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title>")
        let (store, _, files) = try Self.makeStore(localFiles: true)
        defer { Self.end(store, files: files) }
        await store.launch()
        let page = try Self.writeFile("page.html", """
            <!doctype html><title>Saved page</title><a id="web" href="\(server.url.appending(path: "linked").absoluteString)">Web</a>
            """, in: files)

        store.handle(openURL: page)
        try await Self.until("the file loads") { store.activeSession?.webView.title == "Saved page" && store.activeSession?.isLoading == false }
        let fileTab = try #require(store.activeTab)
        let session = try #require(store.activeSession)
        _ = try await session.webView.evaluateJavaScript("document.getElementById('web').click(); true")
        try await Self.until("the link opens in a tab of its own") {
            store.activeTab?.id != fileTab.id && store.activeSession?.webView.url?.path() == "/linked"
        }

        store.activate(fileTab.id)
        store.submit(server.url.appending(path: "typed").absoluteString)
        try await Self.until("the address opens in a tab of its own") {
            store.activeTab?.id != fileTab.id && store.activeSession?.webView.url?.path() == "/typed"
        }
        #expect(store.tabs.count == 3)
        #expect(store.tabs.first { $0.id == fileTab.id }?.url?.isFileURL == true)
        #expect(session.webView.url?.lastPathComponent == "page.html")
        #expect(store.state.shared.tabs.map(\.id).contains(fileTab.id) == false)
        withExtendedLifetime(server) {}
    }

    /// A `cormorant://` link may open only a copy the share extension left; anyone can send one.
    @Test func aLinkOpensOnlyTheAppsOwnCopyOfAFile() async throws {
        let (store, _, files) = try Self.makeStore(localFiles: true)
        defer { Self.end(store, files: files) }
        await store.launch()
        let elsewhere = try Self.writeFile("page.html", "<!doctype html><title>Elsewhere</title>", in: files)
        store.handle(openURL: Self.openLink(elsewhere))
        #expect(store.tabs.isEmpty)

        let copy = try Self.writeCopy("<!doctype html><title>Shared page</title>", in: files)
        store.handle(openURL: Self.openLink(copy))
        try await Self.until("the copy loads") { store.activeSession?.webView.title == "Shared page" && store.activeSession?.isLoading == false }
        #expect(store.tabs.count == 1)
    }

    /// The share extension's copy of a file, waiting in the inbox while the app wasn't running, opens
    /// at launch and isn't deleted as a copy no tab is on.
    @Test func aPageSharedWhileTheAppWasClosedOpensAtLaunch() async throws {
        let inbox = SharedInbox(fileURL: URL.temporaryDirectory.appending(path: "cormorant-inbox-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: inbox.fileURL) }
        let (store, _, files) = try Self.makeStore(localFiles: true, inbox: inbox)
        defer { Self.end(store, files: files) }
        let copy = try Self.writeCopy("<!doctype html><title>Shared page</title>", in: files, madeAt: .now.addingTimeInterval(-3600))
        let elsewhere = try Self.writeFile("page.html", "<!doctype html><title>Elsewhere</title>", in: files)
        try inbox.append(OpenRequest(url: elsewhere))
        try inbox.append(OpenRequest(url: copy))

        await store.launch()
        try await Self.until("the copy loads") { store.activeSession?.webView.title == "Shared page" && store.activeSession?.isLoading == false }
        #expect(store.tabs.count == 1)
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
    }

    @Test func aFileIsIgnoredWhereFilesDontOpen() async throws {
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        store.handle(openURL: try Self.writeFile("page.html", "<!doctype html><title>Saved page</title>", in: files))
        #expect(store.tabs.isEmpty)
    }

    @Test func aNewSpaceTakesTheArchiveTimeItWasMadeWithAndIsShown() async throws {
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()

        let reading = try #require(store.createSpace(name: " Reading ", icon: .book, color: .orange,
                                                     archivePolicy: .sevenDays))
        #expect(store.state.activeSpaceID == reading)
        #expect(store.state.space(reading)?.name == "Reading")
        #expect(store.state.space(reading)?.archivePolicy == .sevenDays)

        let work = try #require(store.createSpace(name: "Work", icon: .briefcase, color: .indigo))
        #expect(store.state.space(work)?.archivePolicy == .oneDay)
        #expect(store.createSpace(name: "  ", icon: .house, color: .teal) == nil)
        #expect(store.state.spaces.count == 3)
    }

    @Test func anAddressAnOpenTabIsOnOffersThatTab() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        for path in ["one", "two"] {
            store.newTab()
            _ = try await Self.open(server.url.appending(path: path), in: store)
        }
        let one = try #require(store.tabs.first { $0.url?.path() == "/one" })
        let two = try #require(store.activeTab)

        // Edited, the active tab isn't offered for its own page; another tab is, written as typed.
        #expect(AddressPanel.openTab(on: server.url.appending(path: "two"), in: store) == nil)
        let typed = try #require(URL(string: server.url.absoluteString.replacing("http://", with: "HTTP://") + "one/"))
        #expect(AddressPanel.openTab(on: typed, in: store)?.id == one.id)
        // Composing a new tab, the one it came from is offered too.
        store.newTab()
        #expect(AddressPanel.openTab(on: server.url.appending(path: "two"), in: store)?.id == two.id)
        #expect(AddressPanel.openTab(on: server.url.appending(path: "three"), in: store) == nil)
        withExtendedLifetime(server) {}
    }

    @Test func aDuplicateIsSwitchedToWithItsTabsHistoryAndZoom() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        store.newTab()
        let session = try await Self.open(server.url.appending(path: "one"), in: store)
        store.submit(server.url.appending(path: "two").absoluteString)
        try await Self.until("the second page loads") {
            session.webView.url?.path() == "/two" && !session.isLoading && session.webView.canGoBack
        }
        session.zoomIn()
        #expect(session.pageZoom > 1)
        let original = try #require(store.activeTab)

        let copyID = try #require(store.duplicate(original.id))
        #expect(store.state.activeTabID == copyID)
        #expect(store.tabs.count == 2)
        let copy = try #require(store.activeSession)
        #expect(copy.tabID == copyID && copy !== session)
        try await Self.until("the copy loads with its history") {
            copy.webView.url?.path() == "/two" && !copy.isLoading && copy.webView.canGoBack
        }
        #expect(copy.webView.backForwardList.backItem?.url.path() == "/one")
        #expect(copy.pageZoom == session.pageZoom)
        // The original keeps its own page.
        #expect(session.webView.url?.path() == "/two")
        withExtendedLifetime(server) {}
    }

    /// As a Mac's ⌘-click: the link opens in a background tab and this page stays where it is.
    @Test func aClickTheChromeTakesForANewTabOpensOneBehind() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><a href=\"/next\">Next</a>")
        let (store, platform, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)
        try #require(platform.chromes.first).newTabForClicks = NewTabRequest(inBackground: true)

        _ = try await session.webView.evaluateJavaScript("document.links[0].click(), true")
        // Another tab: followed here instead, this tab would be the one on /next.
        try await Self.until("another tab on /next") {
            store.tabs.contains { $0.id != session.tabID && $0.url?.path() == "/next" }
        }
        #expect(store.activeSession === session)
        #expect(session.webView.url?.path() == "/page")
        withExtendedLifetime(server) {}
    }

    /// Pages opened from one are listed under it, in the order they were opened; a new tab goes first.
    @Test func tabsOpenedFromAPageAreListedUnderIt() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><a href=\"/a\">A</a><a href=\"/b\">B</a>")
        let (store, platform, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        _ = try await Self.open(server.url.appending(path: "first"), in: store)
        store.newTab()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)
        try #require(platform.chromes.last).newTabForClicks = NewTabRequest(inBackground: true)

        for index in 0..<2 {
            _ = try await session.webView.evaluateJavaScript("document.links[\(index)].click(), true")
            try await Self.until("\(index + 1) tabs opened") { store.tabs.count == 3 + index }
        }
        #expect(store.listedTabs.map { $0.url?.path() } == ["/page", "/a", "/b", "/first"])
        // A `target=_blank` link, followed as is, goes under them too.
        platform.chromes.last?.newTabForClicks = nil
        _ = try await session.webView.evaluateJavaScript("""
            const link = Object.assign(document.createElement('a'), {href: '/c', target: '_blank'});
            document.body.append(link); link.click(); true
            """)
        try await Self.until("a tab on /c") { store.tabs.contains { $0.url?.path() == "/c" } }
        #expect(store.listedTabs.map { $0.url?.path() } == ["/page", "/a", "/b", "/c", "/first"])
        store.newTab()
        _ = try await Self.open(server.url.appending(path: "new"), in: store)
        #expect(store.listedTabs.first?.url?.path() == "/new")
        withExtendedLifetime(server) {}
    }

    /// The Mac's: a calendar file is a download like any other, for Finder to open.
    @Test func aCalendarFileIsADownloadWhenTheAppHandsNothingOff() async throws {
        let invite = Data("""
            BEGIN:VCALENDAR\r
            BEGIN:VEVENT\r
            SUMMARY:Launch\r
            DTSTART:20261201T180000Z\r
            END:VEVENT\r
            END:VCALENDAR\r

            """.utf8)
        let server = try FixtureServer(html: "<!doctype html><a href=\"/invite.ics\">Invite</a>",
                                       files: ["/invite.ics": .init(contentType: "text/calendar", body: invite)])
        let (store, _, files) = try Self.makeStore(handoffs: [])
        defer { Self.end(store, files: files) }
        await store.launch()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)

        _ = try await session.webView.evaluateJavaScript("document.links[0].click(), true")
        try await Self.until("invite.ics to download") {
            store.downloads.listed.contains { $0.filename == "invite.ics" && $0.status == .finished }
        }
        #expect(store.calendarImport == nil)
        #expect(store.toast?.message == "Downloaded invite.ics")
        withExtendedLifetime(server) {}
    }

    /// The Mac's: downloads go into a folder other apps download into too, so the list is the browser's
    /// own downloads, kept across a relaunch, each for as long as its file is still there.
    @Test func aSharedDownloadsFolderListsOnlyTheBrowsersOwnDownloads() async throws {
        let server = try FixtureServer(html: "<!doctype html><a href=\"/notes.txt\">Notes</a>",
                                       files: ["/notes.txt": .init(contentType: "text/plain", body: Data("Notes".utf8),
                                                                   headers: ["Content-Disposition": "attachment"])])
        let (store, _, files) = try Self.makeStore(handoffs: [], recordsDownloads: true)
        defer { Self.end(store, files: files) }
        let folder = files.directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try Data("someone else's".utf8).write(to: folder.appending(path: "other.pdf"))
        store.downloads.reload()
        #expect(store.downloads.listed.isEmpty)
        await store.launch()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)

        _ = try await session.webView.evaluateJavaScript("document.links[0].click(), true")
        try await Self.until("notes.txt to download") {
            store.downloads.listed.contains { $0.filename == "notes.txt" && $0.status == .finished }
        }
        #expect(store.downloads.listed.map(\.filename) == ["notes.txt"])
        #expect(try Data(contentsOf: folder.appending(path: "notes.txt")) == Data("Notes".utf8))
        // Nothing of the browser's is left in the folder but the file.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
                == ["notes.txt", "other.pdf"])

        let relaunched = DownloadCenter(directory: folder, handoffs: [], recordURL: Self.downloadRecord(in: files))
        #expect(relaunched.listed.map(\.filename) == ["notes.txt"])
        #expect(relaunched.listed.first?.sourceURL?.path() == "/notes.txt")

        try FileManager.default.removeItem(at: folder.appending(path: "notes.txt"))
        relaunched.reload()
        #expect(relaunched.listed.isEmpty)
        // Gone from the record too: a new file of that name later isn't taken for it.
        try Data("new".utf8).write(to: folder.appending(path: "notes.txt"))
        #expect(DownloadCenter(directory: folder, handoffs: [], recordURL: Self.downloadRecord(in: files)).listed.isEmpty)
        withExtendedLifetime(server) {}
    }

    /// Downloads an earlier version left in a folder of its own move into the shared one, beside what's
    /// there, and are listed.
    @Test func earlierDownloadsMoveIntoTheSharedFolder() throws {
        let directory = URL.temporaryDirectory.appending(path: "cormorant-downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appending(path: "Documents", directoryHint: .isDirectory)
        let folder = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old.appending(path: "Subfolder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appending(path: "report.pdf"))
        try Data("hidden".utf8).write(to: old.appending(path: ".hidden"))
        try Data("theirs".utf8).write(to: folder.appending(path: "report.pdf"))
        let record = directory.appending(path: "downloads.json")

        let downloads = DownloadCenter(directory: folder, handoffs: [], recordURL: record)
        downloads.takeFiles(from: old)

        #expect(downloads.listed.map(\.filename) == ["report (2).pdf"])
        #expect(try Data(contentsOf: folder.appending(path: "report (2).pdf")) == Data("old".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "report.pdf")) == Data("theirs".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: old.path(percentEncoded: false)).sorted() == [".hidden", "Subfolder"])
        #expect(DownloadCenter(directory: folder, handoffs: [], recordURL: record).listed.map(\.filename) == ["report (2).pdf"])
    }

    /// The Mac's chosen download folder: what was downloaded before stays listed where it is, and a
    /// folder that can't be read for now (its access gone, its drive away) hides its files rather than
    /// forgetting them.
    @Test func changingTheDownloadFolderKeepsEarlierDownloadsListed() throws {
        let directory = URL.temporaryDirectory.appending(path: "cormorant-downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        let first = directory.appending(path: "First", directoryHint: .isDirectory)
        let second = directory.appending(path: "Second", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: first.path(percentEncoded: false))
            try? FileManager.default.removeItem(at: directory)
        }
        let old = directory.appending(path: "Old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let record = directory.appending(path: "downloads.json")
        let downloads = DownloadCenter(directory: first, handoffs: [], recordURL: record)
        try Data("a".utf8).write(to: old.appending(path: "a.txt"))
        downloads.takeFiles(from: old)

        downloads.changeDirectory(to: second)
        try Data("b".utf8).write(to: old.appending(path: "b.txt"))
        downloads.takeFiles(from: old)

        #expect(try Data(contentsOf: second.appending(path: "b.txt")) == Data("b".utf8))
        #expect(Set(downloads.listed.map(\.fileURL.lastPathComponent)) == ["a.txt", "b.txt"])
        #expect(Set(DownloadCenter(directory: second, handoffs: [], recordURL: record).listed.map(\.filename)) == ["a.txt", "b.txt"])

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: first.path(percentEncoded: false))
        downloads.reload()
        #expect(downloads.listed.map(\.filename) == ["b.txt"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: first.path(percentEncoded: false))
        downloads.reload()
        #expect(Set(downloads.listed.map(\.filename)) == ["a.txt", "b.txt"])
    }

    /// A file another app puts where a download was, while the browser isn't running, isn't taken for
    /// the download.
    @Test func aNewFileWhereADownloadWasIsntListed() throws {
        let directory = URL.temporaryDirectory.appending(path: "cormorant-downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appending(path: "Old", directoryHint: .isDirectory)
        let folder = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("ours".utf8).write(to: old.appending(path: "invoice.pdf"))
        let record = directory.appending(path: "downloads.json")
        DownloadCenter(directory: folder, handoffs: [], recordURL: record).takeFiles(from: old)

        try FileManager.default.removeItem(at: folder.appending(path: "invoice.pdf"))
        try Data("theirs".utf8).write(to: folder.appending(path: "invoice.pdf"))

        #expect(DownloadCenter(directory: folder, handoffs: [], recordURL: record).listed.isEmpty)
    }

    /// A downloads record that can't be read is set aside, not saved over by the next download.
    @Test func anUnreadableDownloadsRecordIsSetAside() throws {
        let directory = URL.temporaryDirectory.appending(path: "cormorant-downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appending(path: "Old", directoryHint: .isDirectory)
        let folder = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let record = directory.appending(path: "downloads.json")
        try Data("not a record".utf8).write(to: record)

        let downloads = DownloadCenter(directory: folder, handoffs: [], recordURL: record)
        try Data("a".utf8).write(to: old.appending(path: "a.txt"))
        downloads.takeFiles(from: old)

        #expect(downloads.listed.map(\.filename) == ["a.txt"])
        let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
            .filter { $0.hasPrefix("downloads.unreadable-") }
        #expect(aside.count == 1)
        #expect(try Data(contentsOf: directory.appending(path: aside[0])) == Data("not a record".utf8))
    }

    /// Short of memory, the store lets go of the background tabs' pages, keeping the one on screen, any
    /// playing sound, and (unless memory is critical) the last few looked at and any with media paused;
    /// a tab let go of loads its page again when it's shown.
    @Test func shortOfMemoryBackgroundPagesAreLetGoExceptOnesPlaying() async throws {
        // A second of silence, looped: plays without a sound card or anyone hearing it.
        var silence = Data("RIFF".utf8)
        for part: Data in [le(36 + 8000), Data("WAVEfmt ".utf8), le(16), le16(1), le16(1), le(8000), le(8000), le16(1), le16(8),
                           Data("data".utf8), le(8000), Data(repeating: 128, count: 8000)] {
            silence.append(part)
        }
        // No audio element: WebKit calls a page with one that never played "playing".
        let quietPage = FixtureServer.File(contentType: "text/html", body: Data("<!doctype html><title>Quiet</title><p>Quiet".utf8))
        let server = try FixtureServer(html: "<!doctype html><title>Page</title><audio id=a loop src=/silence.wav></audio>",
                                       files: ["/silence.wav": .init(contentType: "audio/wav", body: silence),
                                               "/quiet": quietPage, "/recent": quietPage])
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        let playing = try await Self.open(server.url.appending(path: "playing"), in: store)
        // Not waited on: in a test run the play() promise may never settle.
        _ = try await playing.webView.evaluateJavaScript("document.getElementById('a').play(), true")
        try await Self.untilAsync("the page to play") { await playing.webView.requestMediaPlaybackState() == .playing }
        store.newTab()
        let quiet = try await Self.open(server.url.appending(path: "quiet"), in: store)
        store.newTab()
        let recent = try await Self.open(server.url.appending(path: "recent"), in: store)
        store.newTab()
        let shown = try await Self.open(server.url.appending(path: "shown"), in: store)

        await store.releaseIdleBackgroundWebViews(keepingRecent: 1, keepingPaused: true)
        #expect(store.existingSession(for: quiet.tabID) == nil)
        #expect(store.existingSession(for: recent.tabID) === recent)

        await store.releaseIdleBackgroundWebViews(keepingRecent: 0, keepingPaused: true)
        #expect(store.existingSession(for: recent.tabID) == nil)
        #expect(store.existingSession(for: playing.tabID) === playing)
        #expect(store.existingSession(for: shown.tabID) === shown)

        // Paused, it stays unless memory is critical: rebuilt, it would start over.
        _ = try await playing.webView.evaluateJavaScript("document.getElementById('a').pause(), true")
        try await Self.untilAsync("the page to pause") { await playing.webView.requestMediaPlaybackState() == .paused }
        await store.releaseIdleBackgroundWebViews(keepingRecent: 0, keepingPaused: true)
        #expect(store.existingSession(for: playing.tabID) === playing)
        await store.releaseIdleBackgroundWebViews(keepingRecent: 0, keepingPaused: false)
        #expect(store.existingSession(for: playing.tabID) == nil)
        store.activate(quiet.tabID)
        try await Self.until("the quiet tab's page to load again") {
            store.existingSession(for: quiet.tabID)?.webView.url?.path() == "/quiet"
        }
        withExtendedLifetime(server) {}
    }

    /// A page that changes its own address while the app is in the background has its history written
    /// then: no debounced save is coming for it, as one does while the app is active.
    @Test func anAddressChangedInTheBackgroundLeavesNothingUnsaved() async throws {
        let server = try FixtureServer(html: "<!doctype html><title>Fixture page</title><p>Hello")
        let (store, _, files) = try Self.makeStore()
        defer { Self.end(store, files: files) }
        await store.launch()
        let session = try await Self.open(server.url.appending(path: "page"), in: store)
        store.didEnterBackground()
        try await Self.until("the page's saves to land") { !store.hasUnsavedWork }

        _ = try await session.webView.evaluateJavaScript("history.pushState({}, '', '/moved')")
        try await Self.until("the tab to take the new address") { store.activeTab?.url?.path() == "/moved" }

        try await Self.until("the moved page's history to be written") { !store.hasUnsavedWork }
        withExtendedLifetime(server) {}
    }

    /// The store's own files: a defaults suite and a temporary directory, removed by `end`.
    private struct Files {
        let suite: String
        let directory: URL
    }

    private static func makeStore(handoffs: Set<DownloadHandoff> = [.walletPass, .calendar, .arModel], localFiles: Bool = false,
                                  recordsDownloads: Bool = false, inbox: SharedInbox? = nil) throws
        -> (BrowserStore, TestPlatform, Files) {
        let directory = URL.temporaryDirectory.appending(path: "cormorant-browser-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suite = "dev.baldyeagle.cormorant.browser-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let platform = TestPlatform()
        let store = BrowserStore(
            stateStore: JSONBrowserStateStore(fileURL: directory.appending(path: "state.json")),
            historyStore: TabHistoryStore(directory: directory.appending(path: "History", directoryHint: .isDirectory)),
            blocking: BlockingService(usesFilterLists: false, cacheDirectory: directory.appending(path: "Blocking", directoryHint: .isDirectory),
                                      defaults: defaults),
            settings: AppSettings(defaults: defaults),
            favicons: FaviconStore(directory: directory.appending(path: "Favicons", directoryHint: .isDirectory)),
            browsingHistory: nil,
            searchSuggestions: nil,
            focusFilter: FocusFilterSettings(defaults: defaults, systemFilterSpace: nil),
            inbox: inbox,
            spacesSummary: nil,
            downloads: DownloadCenter(directory: directory.appending(path: "Downloads", directoryHint: .isDirectory), handoffs: handoffs,
                                      recordURL: recordsDownloads ? directory.appending(path: "downloads.json") : nil),
            localFiles: localFiles ? LocalFiles(fileURL: directory.appending(path: "local-files.json"),
                                                copies: directory.appending(path: "Opened Files", directoryHint: .isDirectory)) : nil,
            platform: platform
        )
        return (store, platform, Files(suite: suite, directory: directory))
    }

    /// Where `makeStore(recordsDownloads: true)` keeps its downloads' record.
    private static func downloadRecord(in files: Files) -> URL { files.directory.appending(path: "downloads.json") }

    private static func end(_ store: BrowserStore, files: Files) {
        store.terminateForTesting()
        UserDefaults.standard.removePersistentDomain(forName: files.suite)
        try? FileManager.default.removeItem(at: files.directory)
    }

    /// A file in the store's own directory, as if saved from a browser.
    private static func writeFile(_ name: String, _ html: String, in files: Files) throws -> URL {
        let folder = files.directory.appending(path: "Pages", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(html.utf8).write(to: url)
        return url
    }

    /// A page as the share extension leaves it: in a folder of its own among the store's copies.
    private static func writeCopy(_ html: String, in files: Files, madeAt made: Date = .now) throws -> URL {
        let folder = files.directory.appending(path: "Opened Files").appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.creationDate: made], ofItemAtPath: folder.path(percentEncoded: false))
        let url = folder.appending(path: "page.html")
        try Data(html.utf8).write(to: url)
        return url
    }

    private static func openLink(_ url: URL) -> URL {
        var components = URLComponents(string: "cormorant://open")!
        components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return components.url!
    }

    /// Types `url` into a new tab and waits for its page to load.
    private static func open(_ url: URL, in store: BrowserStore) async throws -> TabSession {
        store.submit(url.absoluteString)
        let deadline = ContinuousClock.now + .seconds(60)
        while store.activeSession?.webView.url == nil || store.activeSession?.isLoading != false {
            guard ContinuousClock.now < deadline else {
                throw LoadTimeout(url: store.activeTab?.url)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(store.activeSession)
    }

    private struct LoadTimeout: Error {
        let url: URL?
    }

    /// `until`, for a condition that has to be awaited.
    private static func untilAsync(_ what: String, _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while await !condition() {
            guard ContinuousClock.now < deadline else { throw TimedOut(what: what) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TimedOut(what: what) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct TimedOut: Error {
        let what: String
    }
}

/// Little-endian bytes, for a WAV header.
private func le(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
private func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
