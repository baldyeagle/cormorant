import CormorantCore
import Foundation
import OSLog

/// Files on this device opened in tabs (a web page opened from the Finder or the Files app, or shared
/// to Cormorant), and the app's lasting leave to read each. A sandboxed app may read a file it's handed
/// only until it quits, so each is kept as a security-scoped bookmark, through which the tab reads it
/// again after a relaunch. Kept in a file of its own, never in the state: a file's tab doesn't sync
/// (`BrowserState.isShared`), and no other device could open it.
///
/// A file handed over as a copy (iOS leaves one in the app's Inbox folders when the other app can't
/// share the original; the share extension leaves one in `OpenedFiles`) becomes the app's own: moved
/// into `copies` if it isn't there yet, and deleted once no tab is on it.
public final class LocalFiles {
    private let fileURL: URL
    /// The app's own copies of files it was handed, each in a folder of its own.
    private let copies: URL?
    /// Where others leave a copy for the app.
    private let dropOffs: [URL]
    /// Each file's bookmark, by its path (`key(for:)`).
    private var bookmarks: [String: Data]

    public init(fileURL: URL, copies: URL? = nil, dropOffs: [URL] = []) {
        self.fileURL = fileURL
        self.copies = copies
        self.dropOffs = dropOffs
        bookmarks = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }

    /// Keeps leave to read `url`, a file the app was just handed, and returns where its tab opens it:
    /// the file itself, or the app's copy of one left in a drop-off folder. Nil if it isn't a file that
    /// can be read, or no leave could be kept.
    public func remember(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        // A file opened in place on iOS is readable only while its access is started.
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        var target = url
        if Self.isInside(url, anyOf: dropOffs) {
            guard let copy = adopt(url) else { return nil }
            target = copy
        }
        do {
            bookmarks[Self.key(for: target)] = try target.bookmarkData(options: Self.bookmarkOptions, includingResourceValuesForKeys: nil,
                                                                       relativeTo: nil)
        } catch {
            Logger.app.error("Couldn't keep access to an opened file: \(error, privacy: .public)")
            return nil
        }
        save()
        return target
    }

    /// Whether `url` is one of the app's own copies: the only files a `cormorant://` link or the share
    /// extension's inbox may open, which anyone could otherwise point at the app's private files.
    public func isCopy(_ url: URL) -> Bool {
        guard url.isFileURL, let copies else { return false }
        return Self.isInside(url, anyOf: [copies])
    }

    /// Whether `url` is a file the app was handed and still has leave to read.
    public func isKnown(_ url: URL) -> Bool { url.isFileURL && bookmarks[Self.key(for: url)] != nil }

    /// Starts reading `url` through its bookmark, until the returned access is let go. Nil if the app
    /// was never handed it or it can't be found anymore. The access's URL is where the file is now,
    /// if it has moved since.
    public func open(_ url: URL) -> Access? {
        let key = Self.key(for: url)
        guard url.isFileURL, let bookmark = bookmarks[key] else { return nil }
        var isStale = false
        let resolved: URL
        do {
            resolved = try URL(resolvingBookmarkData: bookmark, options: Self.resolutionOptions, relativeTo: nil,
                               bookmarkDataIsStale: &isStale)
        } catch {
            Logger.app.notice("An opened file can't be found anymore: \(error, privacy: .public)")
            return nil
        }
        let access = Access(url: resolved)
        let movedTo = Self.key(for: resolved)
        if isStale || movedTo != key, let fresh = try? resolved.bookmarkData(options: Self.bookmarkOptions,
                                                                              includingResourceValuesForKeys: nil, relativeTo: nil) {
            // Under the path the tab was saved with as well as the new one: the tab may not be saved on
            // the new path before the app quits, and `keep(only:)` lets go of whichever no tab is on.
            bookmarks[key] = fresh
            bookmarks[movedTo] = fresh
            save()
        }
        return access
    }

    /// Lets go of leave to read every file but `urls` (the files tabs are on), and deletes the app's
    /// copies of the others.
    public func keep(only urls: some Sequence<URL>, now: Date = .now) {
        let kept = Set(urls.filter(\.isFileURL).map(Self.key(for:)))
        let remaining = bookmarks.filter { kept.contains($0.key) }
        if remaining.count != bookmarks.count {
            bookmarks = remaining
            save()
        }
        deleteCopies(keeping: kept, now: now)
    }

    /// Leave to read one file, while this is held.
    nonisolated public final class Access: Sendable {
        /// Where the file is now.
        public let url: URL
        private let isScoped: Bool

        init(url: URL) {
            self.url = url
            isScoped = url.startAccessingSecurityScopedResource()
        }

        deinit {
            if isScoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// A file's path, without a query or fragment (`#section` is still the same file).
    static func key(for url: URL) -> String {
        url.standardizedFileURL.path(percentEncoded: false)
    }

    private static func isInside(_ url: URL, anyOf folders: [URL]) -> Bool {
        let path = key(for: url)
        return folders.contains { path.hasPrefix(key(for: $0).trimmingSuffix("/") + "/") }
    }

    /// Moves a file left in a drop-off folder into a folder of its own in `copies`, keeping its name.
    private func adopt(_ url: URL) -> URL? {
        guard let copies else { return nil }
        let copy = copies.appending(path: UUID().uuidString, directoryHint: .isDirectory).appending(path: url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: copy)
            return copy
        } catch {
            Logger.app.error("Couldn't keep a copy of an opened file: \(error, privacy: .public)")
            return nil
        }
    }

    /// Each copy's folder that holds no kept file. One made in the last few minutes stays: the share
    /// extension may have just left it, with its request not yet in the inbox the app reads.
    private func deleteCopies(keeping kept: Set<String>, now: Date) {
        guard let copies else { return }
        let fileManager = FileManager.default
        let folders = (try? fileManager.contentsOfDirectory(at: copies, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let recently = now.addingTimeInterval(-10 * 60)
        for folder in folders {
            let files = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            guard !files.contains(where: { kept.contains(Self.key(for: $0)) }) else { continue }
            let made = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            guard made < recently else { continue }
            try? fileManager.removeItem(at: folder)
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(bookmarks).write(to: fileURL, options: .atomic)
        } catch {
            Logger.app.error("Couldn't save access to opened files: \(error, privacy: .public)")
        }
    }

    #if os(macOS)
    private static let bookmarkOptions: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
    /// Not mounting a disk or share that's gone: the tab would wait on it, the app with it.
    private static let resolutionOptions: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
    #else
    private static let bookmarkOptions: URL.BookmarkCreationOptions = []
    private static let resolutionOptions: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    #endif
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
