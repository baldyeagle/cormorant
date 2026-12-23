import Testing
@testable import CormorantCore

@Suite("Sign-in prompt")
struct SignInPromptTests {
    private func prompt(host: String = "example.com", port: Int? = 443, secure: Bool = true, realm: String? = "Staging",
                        page: String? = nil) -> SignInPrompt {
        SignInPrompt(host: host, port: port, isSecure: secure, realm: realm, sendsPasswordInClear: false,
                     pageHost: page, failed: false, username: nil)
    }

    @Test func theAddressShowsAPortOnlyWhenItIsntTheSchemesDefault() {
        #expect(prompt(port: 443).address == "example.com")
        #expect(prompt(port: 80, secure: false).address == "example.com")
        #expect(prompt(port: 8443).address == "example.com:8443")
        #expect(prompt(port: 443, secure: false).address == "example.com:443")
        #expect(prompt(host: "EXAMPLE.com").address == "example.com")
        #expect(prompt(host: "::1", port: 8080, secure: false).address == "[::1]:8080")
        // WebKit gives an IPv6 host in brackets, URL.host() without.
        #expect(prompt(host: "[::1]", port: 8080, secure: false).address == "[::1]:8080")
        #expect(prompt(host: "[::1]", page: "::1").isAnotherSite == false)
    }

    @Test(arguments: [
        ("example.com", "example.com", true),
        ("www.example.com", "example.com", true),
        ("login.example.com", "example.com", true),
        ("example.com", "login.example.com", true),
        ("media.example.com", "www.example.com", true),
        ("a.example.com", "b.example.com", false),
        ("a.co.uk", "b.co.uk", false),
        ("notexample.com", "example.com", false),
        ("localhost", "127.0.0.1", false),
    ])
    func whatCountsAsTheSameSite(a: String, b: String, same: Bool) {
        #expect(SignInPrompt.isSameSite(a, b) == same)
    }

    @Test func thePageIsNamedOnlyWhenItsAnotherSite() {
        #expect(prompt(page: "www.example.com").pageHost == nil)
        #expect(prompt(page: nil).isAnotherSite == false)
        #expect(prompt(page: "News.Example.org").pageHost == "news.example.org")
    }

    @Test func theRealmIsOneShortLineOfPlainText() {
        #expect(prompt(realm: "  NETGEAR \n  R7000  ").realm == "NETGEAR R7000")
        #expect(prompt(realm: "   ").realm == nil)
        #expect(prompt(realm: nil).realm == nil)
        // A right-to-left override could make the text read as something else.
        #expect(prompt(realm: "abc\u{202E}def").realm == "abcdef")
        let long = String(repeating: "x", count: 200)
        let shown = prompt(realm: long).realm ?? ""
        #expect(shown.count == SignInPrompt.maxRealmLength)
        #expect(shown.hasSuffix("…"))
    }
}
