import Foundation

/// The end of Safari's user agent, for `WKWebViewConfiguration.applicationNameForUserAgent`.
///
/// WebKit's own user agent stops at "(KHTML, like Gecko)" on a Mac and at "Mobile/15E148" on an
/// iPhone, with no Safari version, which is what an app's embedded web view sends. Sites that check
/// for Safari by its version (Google Meet says it "doesn't work on your browser") then turn the page
/// away, and some treat it as an in-app browser. Ending it as Safari does makes the whole string
/// Safari's: the engine is the system's WebKit, the same one Safari runs on, and since the 26
/// releases Safari's version is the system's.
public enum SafariUserAgent {
    /// - Parameters:
    ///   - system: the OS version, which is Safari's (`ProcessInfo.operatingSystemVersion`).
    ///   - mobile: an iPhone's ("Version/… Mobile/15E148 Safari/604.1"), else a Mac's
    ///     ("Version/… Safari/605.1.15").
    public static func applicationName(system: OperatingSystemVersion, mobile: Bool) -> String {
        var version = "\(system.majorVersion).\(system.minorVersion)"
        if system.patchVersion > 0 { version += ".\(system.patchVersion)" }
        return mobile ? "Version/\(version) Mobile/15E148 Safari/604.1" : "Version/\(version) Safari/605.1.15"
    }

    /// The whole of a Mac's Safari user agent, for an iPhone asking for a site's desktop layout: WebKit
    /// ends its desktop one with `applicationNameForUserAgent` as well, which there is mobile Safari's
    /// ending. Its start is the one WebKit and Safari send from every Mac, frozen.
    public static func desktop(system: OperatingSystemVersion) -> String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + applicationName(system: system, mobile: false)
    }
}
