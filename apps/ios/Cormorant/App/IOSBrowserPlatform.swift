import CormorantBrowser
import PassKit
import UIKit
import WebKit

final class IOSBrowserPlatform: BrowserPlatform {
    private let backgroundStage = BackgroundPageStage()
    /// Where background tabs load, and at what size: the window and layout of the tab they were opened
    /// from, so they're ready to show as they are.
    private weak var stagingWindow: UIWindow?
    private var stagingLayout: PageLayout?
    private let checksSafeBrowsing: Bool

    /// - Parameter checksSafeBrowsing: WebKit's fraudulent-website check, which asks the system's Safe
    ///   Browsing service about every page. Tests turn it off: while the service is slow (as on a
    ///   simulator soon after boot), WebKit holds a page's commit for a while and a download until it
    ///   answers, however long.
    init(checksSafeBrowsing: Bool = true) {
        self.checksSafeBrowsing = checksSafeBrowsing
    }

    func configure(_ configuration: WKWebViewConfiguration) {
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.isFraudulentWebsiteWarningEnabled = checksSafeBrowsing
    }

    func makeChrome(for session: TabSession, in store: BrowserStore) -> any TabChrome {
        IOSTabChrome(session: session, platform: self, favicons: store.favicons,
                     activeStripColor: { [weak store] in store?.stripUIColor(for: $0) })
    }

    var canAddPasses: Bool { PKAddPassesViewController.canAddPasses() }
    /// Two at a time fit the phone: stacked, or side by side held sideways.
    var maxSplitPanes: Int { 2 }

    func announce(_ message: String) {
        let announcement = NSAttributedString(string: message, attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }

    var toastLifetime: Duration { UIAccessibility.isVoiceOverRunning ? .seconds(15) : .seconds(5) }

    func keepRunning(until task: Task<Void, Never>, named name: String) {
        let application = UIApplication.shared
        let backgroundTask = application.beginBackgroundTask(withName: name, expirationHandler: nil)
        Task {
            await task.value
            application.endBackgroundTask(backgroundTask)
        }
    }

    func prepareStage(from opener: WKWebView) {
        guard let window = opener.window else { return }
        stagingWindow = window
        stagingLayout = PageLayout(of: opener)
    }

    var canStage: Bool { stagingWindow != nil && stagingLayout != nil }

    func stage(_ webView: WKWebView) {
        guard let window = stagingWindow, let layout = stagingLayout else { return }
        backgroundStage.add(webView, layout: layout, in: window)
    }

    func unstage(_ webView: WKWebView) {
        backgroundStage.remove(webView)
    }
}
