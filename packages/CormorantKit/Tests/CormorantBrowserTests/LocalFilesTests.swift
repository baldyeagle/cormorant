import Foundation
import Testing
@testable import CormorantBrowser

@Suite("Opened files")
@MainActor
struct LocalFilesTests {
    @Test func leaveToReadAFileOutlastsARelaunch() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appending(path: "page.html")
        try Data("<title>Page</title>".utf8).write(to: page)
        let store = folder.appending(path: "local-files.json")

        #expect(LocalFiles(fileURL: store).remember(page) == page)
        let relaunched = LocalFiles(fileURL: store)
        #expect(relaunched.isKnown(page))
        // A part of the page is still the page.
        #expect(relaunched.isKnown(URL(string: page.absoluteString + "#part")!))
        let access = try #require(relaunched.open(page))
        #expect(access.url.standardizedFileURL.path == page.standardizedFileURL.path)
    }

    @Test func aFileNoTabIsOnIsLetGo() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = folder.appending(path: "kept.html")
        let gone = folder.appending(path: "gone.html")
        for url in [kept, gone] { try Data().write(to: url) }
        let store = folder.appending(path: "local-files.json")
        let files = LocalFiles(fileURL: store)
        files.remember(kept)
        files.remember(gone)

        files.keep(only: [kept, URL(string: "https://example.com")!])
        let relaunched = LocalFiles(fileURL: store)
        #expect(relaunched.isKnown(kept))
        #expect(!relaunched.isKnown(gone))
        #expect(relaunched.open(gone) == nil)
    }

    @Test func onlyAFileIsKept() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = LocalFiles(fileURL: folder.appending(path: "local-files.json"))
        #expect(files.remember(URL(string: "https://example.com/page.html")!) == nil)
        #expect(files.remember(folder) == nil)
        #expect(files.remember(folder.appending(path: "missing.html")) == nil)
    }

    /// A tab saved on where the file was still opens it, and so does one saved on where it is now.
    @Test func aMovedFileIsFoundFromWhereItWas() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appending(path: "page.html")
        let moved = folder.appending(path: "moved.html")
        try Data("<title>Page</title>".utf8).write(to: page)
        let files = LocalFiles(fileURL: folder.appending(path: "local-files.json"))
        files.remember(page)
        try FileManager.default.moveItem(at: page, to: moved)

        let access = try #require(files.open(page))
        #expect(LocalFiles.key(for: access.url) == LocalFiles.key(for: moved))
        #expect(files.isKnown(page))
        #expect(files.isKnown(moved))
        files.keep(only: [moved])
        #expect(!files.isKnown(page))
        #expect(files.open(moved) != nil)
    }

    /// iOS leaves a copy of a file the other app can't hand over in the app's Inbox; it becomes the
    /// app's own, and goes once no tab is on it.
    @Test func aCopyLeftForTheAppIsItsOwnUntilNoTabIsOnIt() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = folder.appending(path: "Inbox", directoryHint: .isDirectory)
        let copies = folder.appending(path: "Opened Files", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let left = inbox.appending(path: "page.html")
        let other = inbox.appending(path: "other.html")
        for url in [left, other] { try Data("<title>Page</title>".utf8).write(to: url) }
        let files = LocalFiles(fileURL: folder.appending(path: "local-files.json"), copies: copies, dropOffs: [inbox])

        let copy = try #require(files.remember(left))
        #expect(copy.lastPathComponent == "page.html")
        #expect(files.isCopy(copy))
        #expect(!FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))
        #expect(files.open(copy) != nil)
        let otherCopy = try #require(files.remember(other))
        #expect(!files.isCopy(folder.appending(path: "local-files.json")))

        // Just made, a copy stays: the share extension may have left it with its request not yet read.
        files.keep(only: [copy])
        #expect(FileManager.default.fileExists(atPath: otherCopy.path(percentEncoded: false)))
        files.keep(only: [copy], now: .now.addingTimeInterval(3600))
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: otherCopy.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: otherCopy.deletingLastPathComponent().path(percentEncoded: false)))
    }

    private static func folder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "cormorant-local-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
