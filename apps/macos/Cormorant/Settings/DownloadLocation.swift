import AppKit
import CormorantBrowser
import OSLog

/// Where downloads go on this Mac: the user's Downloads folder, or one chosen in Settings › General.
/// A chosen folder is kept as a security-scoped bookmark (the sandbox lets the app into it only while
/// that's open), so it's still ours after a relaunch; if it can't be found then (deleted, on a drive
/// that isn't plugged in), downloads go to Downloads, and the choice is kept for when it's back.
enum DownloadLocation {
    private static let bookmarkKey = "downloadFolderBookmark"

    /// The user's Downloads folder, by its real path (the sandbox's is a link to it).
    static let downloadsFolder = URL.downloadsDirectory.resolvingSymlinksInPath()

    /// Chosen folders the app has opened this run. None is closed before the app quits: a download
    /// started in one may still be finishing there, and earlier downloads in it stay listed.
    private static var openFolders: Set<URL> = []

    /// A folder is chosen but couldn't be used at launch: its name, for Settings to say so.
    private(set) static var missingFolderName: String?

    /// Where downloads go now: the chosen folder, opened, or else Downloads.
    static func folder() -> URL {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return downloadsFolder }
        // Never mounts a server or asks to connect to one: this runs while the app launches.
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        var isStale = false
        // A plain bookmark (`bookmark(for:)`'s fallback) won't resolve as a scoped one.
        let resolved = (try? URL(resolvingBookmarkData: data, options: options.union(.withSecurityScope), bookmarkDataIsStale: &isStale))
            ?? (try? URL(resolvingBookmarkData: data, options: options, bookmarkDataIsStale: &isStale))
        guard let url = resolved, open(url) else {
            missingFolderName = (URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: data)?.name) ?? "The chosen folder"
            Logger.app.notice("The chosen download folder can't be used; using Downloads")
            return downloadsFolder
        }
        if isStale, let fresh = bookmark(for: url) { UserDefaults.standard.set(fresh, forKey: bookmarkKey) }
        return url
    }

    /// Asks for a folder, then sends downloads there. Choosing Downloads itself is the same as `reset`.
    static func choose(for downloads: DownloadCenter) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where downloads are saved."
        panel.directoryURL = downloads.directory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.resolvingSymlinksInPath().standardizedFileURL == downloadsFolder.standardizedFileURL {
            return reset(for: downloads)
        }
        guard let data = bookmark(for: url) else { return }
        guard open(url) else {
            Logger.app.error("Couldn't open the chosen download folder")
            return
        }
        UserDefaults.standard.set(data, forKey: bookmarkKey)
        missingFolderName = nil
        downloads.changeDirectory(to: url)
    }

    /// Back to the Downloads folder.
    static func reset(for downloads: DownloadCenter) {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        missingFolderName = nil
        downloads.changeDirectory(to: downloadsFolder)
    }

    /// Opens `url` for the sandbox (once a run) and says whether downloads can be written there.
    private static func open(_ url: URL) -> Bool {
        if !openFolders.contains(url), url.startAccessingSecurityScopedResource() { openFolders.insert(url) }
        return FileManager.default.isWritableFile(atPath: url.path(percentEncoded: false))
    }

    /// A security-scoped bookmark, or a plain one in a build with no sandbox (signing off).
    private static func bookmark(for url: URL) -> Data? {
        do {
            return try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: [.nameKey], relativeTo: nil)
        } catch {
            Logger.app.error("Couldn't keep the download folder: \(error.localizedDescription, privacy: .public)")
            return try? url.bookmarkData(options: [], includingResourceValuesForKeys: [.nameKey], relativeTo: nil)
        }
    }
}
