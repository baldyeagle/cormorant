#if DEBUG
import AppKit
import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import Foundation
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// Debug builds only, launched with `-liveFoldersDemo`: live folders against a pretend GitHub (the
/// approved mockup's pull requests), with tabs kept in a file of their own in the temporary folder
/// and no sync. The first launch makes the Space in front an indigo "Workspace" with the GitHub folder
/// in it. Also:
/// - `-liveFoldersDemoSignedOut`: starts signed out (signing in then works).
/// - `-liveFoldersDemoSlowSignIn`: signing in waits on GitHub until cancelled, so the code stays up.
/// - `-liveFoldersDemoOld`: the last good refresh was three hours ago, and GitHub is now out of requests.
/// - `-liveFoldersDemoShowSignIn`: puts the sign-in window up at launch (for a picture of it, where the
///   app can't be clicked).
/// - `-liveFoldersDemoShowSettings`: puts Settings' Live Folders page up at launch, in a window of its
///   own (for a picture of it, where the app can't be clicked).
/// - `-liveFoldersDemoPrintPictures`: a few seconds after launch, prints a PNG of each of its windows
///   to standard output, base64 between `PICTURE <title>` and `END PICTURE` lines (no Screen Recording).
/// - `-liveFoldersDemoTabs`: opens tabs on three real pull requests the folder doesn't hold, whose
///   favicons show the checks dot (running, failed, passed), and refreshes the folder for them.
enum MacLiveFolderDemo {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-liveFoldersDemo") }

    private static func has(_ argument: String) -> Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    static var stateURL: URL? {
        guard isOn else { return nil }
        return FileManager.default.temporaryDirectory.appending(path: "CormorantLiveFoldersDemo/browser-state.json")
    }

    private static let clock = DemoClock()
    private static var signInWindow: NSWindow?
    private static var settingsWindow: NSWindow?
    private static let transport = DemoTransport(holdsSignIn: has("-liveFoldersDemoSlowSignIn"))

    static func liveFolders(store: BrowserStore) -> LiveFolders? {
        guard isOn else { return nil }
        // Its first refresh lands three hours back.
        if has("-liveFoldersDemoOld") { clock.offset.withLock { $0 = -(3 * 3600 + 5 * 60) } }
        let token = has("-liveFoldersDemoSignedOut") ? nil : GitHubToken(accessToken: "ghu_demo")
        return LiveFolders(store: store, tokens: MemoryGitHubTokenStore(token), transport: transport, cacheURL: nil,
                           policy: .mac, stackNamer: LiveFolders.onDeviceStackNamer,
                           now: { [clock] in .now.addingTimeInterval(clock.offset.withLock { $0 }) })
    }

    static func didLaunch(store: BrowserStore, liveFolders: LiveFolders) async {
        guard isOn else { return }
        if store.state.gitHubLiveFolder == nil {
            let space = store.state.activeSpace
            if !space.isIncognito {
                store.updateSpace(space.id, name: "Workspace", icon: .briefcase, color: .indigo,
                                  archivePolicy: space.archivePolicy, profileID: space.profileID)
            }
            store.addGitHubLiveFolder(inSpace: store.state.activeSpaceID)
        }
        if has("-liveFoldersDemoTabs"), let folder = store.state.gitHubLiveFolder {
            store.openLiveFolderDemoTabs()
            await liveFolders.refresh(folder.id, force: true)
        }
        if has("-liveFoldersDemoShowSignIn") {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: GitHubSignInView(store: store).environment(liveFolders)))
            window.title = "Sign In to GitHub"
            window.styleMask.remove(.resizable)
            window.isReleasedWhenClosed = false
            window.center()
            window.orderFront(nil)
            signInWindow = window
        }
        if has("-liveFoldersDemoShowSettings") {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: LiveFoldersSettings(store: store).environment(liveFolders).frame(width: 520, height: 560)))
            window.title = "Live Folders"
            window.isReleasedWhenClosed = false
            window.center()
            window.orderFront(nil)
            settingsWindow = window
        }
        if has("-liveFoldersDemoPrintPictures") {
            Task {
                try? await Task.sleep(for: .seconds(6))
                for window in NSApp.windows where window.isVisible && window.frame.height > 100 {
                    guard let picture = try? await DevBridgeCapture.anyWindow(window, scale: 2).image,
                          let png = DevBridgeCapture.encode(picture, as: .png) else { continue }
                    let title = window.title.isEmpty ? "window-\(window.windowNumber)" : window.title
                    print("PICTURE \(title)\n\(png.base64EncodedString())\nEND PICTURE")
                }
                fflush(stdout)
            }
        }
        guard has("-liveFoldersDemoOld"), !has("-liveFoldersDemoSignedOut"), let folder = store.state.gitHubLiveFolder else { return }
        while liveFolders.status(folder.id).lastSuccessAt == nil {
            await liveFolders.refresh(folder.id, force: true)
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Out of requests from here; the clock back to now only once no refresh is under way.
        transport.failing.withLock { $0 = true }
        while liveFolders.refreshing.contains(folder.id) { try? await Task.sleep(for: .milliseconds(100)) }
        clock.offset.withLock { $0 = 0 }
        while liveFolders.status(folder.id).problem == nil {
            await liveFolders.refresh(folder.id, force: true)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

private nonisolated final class DemoClock: Sendable {
    let offset = Mutex<TimeInterval>(0)
}

/// The package's pretend GitHub, which can also run out of requests or keep a sign-in waiting.
private nonisolated final class DemoTransport: HTTPTransport {
    private let base = DemoGitHubTransport()
    let failing = Mutex(false)
    private let holdsSignIn: Bool

    init(holdsSignIn: Bool) { self.holdsSignIn = holdsSignIn }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        if url == GitHubDeviceFlow.tokenURL, holdsSignIn { try await Task.sleep(for: .seconds(3600)) }
        if url == GitHubClient.endpoint, failing.withLock({ $0 }) {
            let reset = Int(Date.now.addingTimeInterval(95 * 60).timeIntervalSince1970)
            let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil,
                                           headerFields: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(reset)"])!
            return (Data("{}".utf8), response)
        }
        return try await base.data(for: request)
    }
}
#endif
