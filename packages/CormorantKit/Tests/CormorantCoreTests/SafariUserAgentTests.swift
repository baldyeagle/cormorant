import Foundation
import Testing
@testable import CormorantCore

@Suite struct SafariUserAgentTests {
    @Test func aMacEndsAsSafariDoes() {
        let system = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)
        #expect(SafariUserAgent.applicationName(system: system, mobile: false) == "Version/27.0.1 Safari/605.1.15")
    }

    @Test func anIPhoneEndsAsMobileSafariDoes() {
        let system = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)
        #expect(SafariUserAgent.applicationName(system: system, mobile: true) == "Version/26.1 Mobile/15E148 Safari/604.1")
        let patched = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 2)
        #expect(SafariUserAgent.applicationName(system: patched, mobile: true) == "Version/26.1.2 Mobile/15E148 Safari/604.1")
    }

    @Test func theDesktopOneIsAMacsSafari() {
        let system = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)
        #expect(SafariUserAgent.desktop(system: system)
            == "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15")
    }
}
