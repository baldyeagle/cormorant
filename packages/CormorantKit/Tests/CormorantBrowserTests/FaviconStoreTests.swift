import CormorantCore
import CormorantTestSupport
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CormorantBrowser

/// Where icons are kept, and icons for sites whose pages aren't open here (`fetchMissing`).
@Suite("Favicon store")
@MainActor
struct FaviconStoreTests {
    let folder = URL.temporaryDirectory.appending(path: "cormorant-favicons-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func iconsInTheOldFolderMoveToTheNewOneOutOfBackups() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let legacy = folder.appending(path: "Caches/Favicons", directoryHint: .isDirectory)
        let directory = folder.appending(path: "Application Support/Favicons", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.png().write(to: legacy.appending(path: "example.com.png"))
        // One the new folder has already isn't replaced by the old copy.
        let newer = Self.png(red: 1)
        try newer.write(to: directory.appending(path: "newer.org.png"))
        try Self.png().write(to: legacy.appending(path: "newer.org.png"))

        let store = FaviconStore(directory: directory, movingFrom: legacy)
        let page = try #require(URL(string: "https://www.example.com/a"))
        try await Self.until("the moved icon") { store.icon(for: page) != nil }
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "example.com.png").path))
        #expect(try Data(contentsOf: directory.appending(path: "newer.org.png")) == newer)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    /// The front page is read for its icon links, never the tab's own page (its GET could spend a
    /// one-time link), and nothing is loaded in a web view.
    @Test func aSiteNotOpenHereGetsItsIconFromItsFrontPage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try FixtureServer(html: """
            <!doctype html><head>
            <!-- <link rel="icon" href="/commented.png"> -->
            <script>const s = '<link rel="icon" href="/scripted.png">'</script>
            <link rel="icon" sizes="32x32" href="/icon.png?v=1&amp;x=2">
            </head><body><link rel="icon" href="/body.png">
            """, files: ["/icon.png?v=1&x=2": .init(contentType: "image/png", body: Self.png())])
        let store = FaviconStore(directory: folder)
        store.backgroundFetchesLocalHosts = true
        let tab = server.url.appending(path: "confirm").appending(queryItems: [URLQueryItem(name: "token", value: "1")])

        store.fetchMissing(for: [tab])
        try await Self.until("the icon (\(server.requestLog))") { store.icon(for: tab) != nil }
        #expect(server.requestCount(for: "/") == 1)
        #expect(server.requestCount(for: "/icon.png?v=1&x=2") == 1)
        #expect(server.requestCount(for: "/confirm?token=1") == 0)
        #expect(server.requestCount(for: "/commented.png") + server.requestCount(for: "/scripted.png")
            + server.requestCount(for: "/body.png") == 0)

        // Dated a refresh ago, so the first time the page is opened its own icon replaces it.
        let modified = try folder.appending(path: "http%3A127.0.0.1.png")
            .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(try #require(modified) <= .now.addingTimeInterval(-FaviconStore.refreshInterval + 60))

        // Kept, so a relaunch finds it without asking the site.
        let relaunched = FaviconStore(directory: folder)
        relaunched.backgroundFetchesLocalHosts = true
        relaunched.fetchMissing(for: [tab])
        try await Self.until("the saved icon") { relaunched.icon(for: tab) != nil }
        try await Self.until("the check to finish") { !relaunched.isFetchingInBackground }
        #expect(server.requestCount(for: "/") == 1)
        withExtendedLifetime(server) {}
    }

    @Test func aSiteWithNoIconIsNotAskedAgainInTheBackgroundForAWhile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Every path answers with this page, `/favicon.ico` too: no image anywhere.
        let server = try FixtureServer(html: "<!doctype html><title>No icon</title>")
        let store = FaviconStore(directory: folder)
        store.backgroundFetchesLocalHosts = true
        let page = server.url.appending(path: "a")

        store.fetchMissing(for: [page])
        try await Self.until("the fetch to give up") { !store.isFetchingInBackground }
        #expect(store.icon(for: page) == nil)
        #expect(server.requestCount(for: "/") == 1)
        #expect(server.requestCount(for: "/favicon.ico") == 1)

        store.fetchMissing(for: [page])
        #expect(!store.isFetchingInBackground)
        #expect(server.requestCount(for: "/") == 1)

        // Nor after a relaunch.
        try await Self.until("the failure to be saved") { !store.isSavingFailures }
        let relaunched = FaviconStore(directory: folder)
        relaunched.backgroundFetchesLocalHosts = true
        relaunched.fetchMissing(for: [page])
        try await Self.until("the saved failure to be read") { !relaunched.isFetchingInBackground }
        #expect(server.requestCount(for: "/") == 1)
        withExtendedLifetime(server) {}
    }

    /// History or the archive cleared while a site's icon was on its way: it isn't kept.
    @Test func aForgottenSitesIconIsNotKeptWhenItsFetchEnds() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try FixtureServer(html: #"<link rel="icon" href="/icon.png">"#, holds: ["/"],
                                       files: ["/icon.png": .init(contentType: "image/png", body: Self.png())])
        let store = FaviconStore(directory: folder)
        store.backgroundFetchesLocalHosts = true
        let page = server.url.appending(path: "a")

        store.fetchMissing(for: [page])
        try await Self.until("the front page to be asked for") { server.requestCount(for: "/") == 1 }
        store.forgetSites(except: [])
        server.release("/")
        try await Self.until("the fetch to end (\(server.requestLog))") { !store.isFetchingInBackground }
        #expect(server.requestCount(for: "/icon.png") == 1)
        #expect(store.icon(for: page) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "http%3A127.0.0.1.png").path))
        withExtendedLifetime(server) {}
    }

    /// A page another device opened on its own network isn't this one's to probe.
    @Test func localHostsAreNotFetchedInTheBackground() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try FixtureServer(html: "<!doctype html><title>Local</title>")
        let store = FaviconStore(directory: folder)
        store.fetchMissing(for: [server.url.appending(path: "a"), try #require(URL(string: "http://printer.local/"))])
        #expect(!store.isFetchingInBackground)
        #expect(server.requestCount(for: "/") == 0)
        withExtendedLifetime(server) {}
    }

    // MARK: Helpers

    /// An icon's look is worked out from the icon the store has, and is there once the icon is.
    @Test func anIconsLookComesWithIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.png().write(to: folder.appending(path: "example.com.png"))
        let store = FaviconStore(directory: folder)
        let page = try #require(URL(string: "https://example.com/a"))
        #expect(store.look(for: page) == nil)
        try await Self.until("the icon") { store.icon(for: page) != nil }
        let icon = try #require(store.icon(for: page))
        let look = try #require(store.look(for: page))
        #expect(look == IconLook(image: icon))
        // `png()` is a purple square.
        #expect(look.colors != nil)
        #expect(store.look(for: URL(string: "https://elsewhere.org")) == nil)
    }

    static func png(red: CGFloat = 0.5) -> Data {
        let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: red, green: 0.2, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func until(_ what: @autoclosure () -> String, _ check: () -> Bool,
                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !check() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(what())", sourceLocation: sourceLocation)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
