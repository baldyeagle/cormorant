import Foundation

/// A site asking for a username and password the old way (HTTP Basic or Digest auth: router admin
/// pages, password-protected staging sites), as the sign-in sheet shows it.
public struct SignInPrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// The site asking, lowercased.
    public let host: String
    /// Only when it isn't the scheme's default.
    public let port: Int?
    /// What the site calls the protected area. Any text the site likes, so the sheet shows it quoted
    /// and secondary, never as its title.
    public let realm: String?
    /// Basic auth on plain http: anyone on the network can read the password.
    public let sendsPasswordInClear: Bool
    /// The page on screen, when it isn't the site asking (an image or frame from another site wants
    /// a login).
    public let pageHost: String?
    /// The last username and password tried for this site were refused.
    public let failed: Bool
    /// The username tried last, to fill in again after a refusal.
    public let username: String?

    public init(id: UUID = UUID(), host: String, port: Int?, isSecure: Bool, realm: String?, sendsPasswordInClear: Bool,
                pageHost: String?, failed: Bool, username: String?) {
        self.id = id
        let host = Self.bare(host)
        self.host = host
        self.port = port == (isSecure ? 443 : 80) ? nil : port
        self.realm = Self.cleanRealm(realm)
        self.sendsPasswordInClear = sendsPasswordInClear
        let page = pageHost.map(Self.bare)
        self.pageHost = page.flatMap { Self.isSameSite($0, host) ? nil : $0 }
        self.failed = failed
        self.username = username.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A different site from the page on screen is asking.
    public var isAnotherSite: Bool { pageHost != nil }

    /// The sheet's title: the host, with its port when it isn't the default.
    public var address: String {
        let shown = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(shown):\($0)" } ?? shown
    }

    /// Two hosts count as the same site when, with any leading `www.` dropped, they're equal or one is
    /// a subdomain of the other: `login.example.com` and `media.example.com` are `www.example.com`'s.
    /// Other siblings (`a.example.com`, `b.example.com`) aren't: without the public suffix list, a
    /// shared parent can't be told from a shared registry (`a.co.uk`, `b.co.uk`).
    public static func isSameSite(_ a: String, _ b: String) -> Bool {
        let a = strippingWWW(bare(a)), b = strippingWWW(bare(b))
        return a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
    }

    /// Lowercased, without the brackets an IPv6 address comes in.
    private static func bare(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    private static func strippingWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// One line, at most `maxRealmLength` characters; nil when there's nothing to show.
    static func cleanRealm(_ realm: String?) -> String? {
        guard let realm else { return nil }
        let words = realm.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let line = String(String.UnicodeScalarView(words.joined(separator: " ").unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }))
        guard !line.isEmpty else { return nil }
        return line.count > maxRealmLength ? line.prefix(maxRealmLength - 1) + "…" : line
    }

    static let maxRealmLength = 80
}
