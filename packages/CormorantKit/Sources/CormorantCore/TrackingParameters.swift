import Foundation

/// The parts of a link that only say where it came from (an ad click, a newsletter, a share button,
/// the search that found it), and the link with them taken off: Arc's Supercopy, for copying or
/// sharing a link.
///
/// Only names known to be trackers go: anything else in the query is assumed to be the page's
/// content. A name that's a tracker on one site and content on another (YouTube's and Spotify's
/// `si`, X's `s` and `t`) is only taken off on that site. Besides the query, Amazon's `/ref=…` path
/// segments go.
public enum TrackingParameters {
    /// `url` with its trackers taken off. The rest of it is left exactly as it was: the other
    /// parameters in their order, with their encoding and any repeats, and the fragment (which a
    /// page's own script may read a query from). A link with no trackers, or one that isn't http(s),
    /// comes back unchanged; one left with an empty query loses its `?`.
    public static func removed(from url: URL) -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return url }
        let string = url.absoluteString
        let fragmentStart = string.firstIndex(of: "#") ?? string.endIndex
        let queryMark = string[..<fragmentStart].firstIndex(of: "?")
        let pathEnd = queryMark ?? fragmentStart
        let authorityStart = string[..<pathEnd].range(of: "://")?.upperBound ?? pathEnd
        let pathStart = string[authorityStart..<pathEnd].firstIndex(of: "/") ?? pathEnd

        var host = url.host(percentEncoded: true)?.lowercased() ?? ""
        if host.hasSuffix(".") { host.removeLast() }
        let path = String(string[pathStart..<pathEnd])
        let cleanedPath = siteOf(host) == .amazon ? removingRefSegments(from: path) : path

        let pieces = queryMark.map {
            string[string.index(after: $0)..<fragmentStart].split(separator: "&", omittingEmptySubsequences: true)
        } ?? []
        // A piece with a `;` may be several parameters (`a=1;b=2`): kept whole.
        let kept = pieces.filter { $0.contains(";") || !isTracker(name(of: $0), host: host, path: path) }
        guard kept.count < pieces.count || cleanedPath != path else { return url }

        var cleaned = String(string[..<pathStart]) + cleanedPath
        if !kept.isEmpty { cleaned += "?" + kept.joined(separator: "&") }
        cleaned += string[fragmentStart...]
        return URL(string: cleaned) ?? url
    }

    /// Whether a parameter called `name` only tracks, on a page at `host` and `path`. Case doesn't
    /// matter.
    public static func isTracker(_ name: String, host: String, path: String = "/") -> Bool {
        let name = name.lowercased()
        if names.contains(name) || prefixes.contains(where: name.hasPrefix) { return true }
        let host = host.lowercased()
        if bySite.contains(where: { site, names in
            (host == site || host.hasSuffix("." + site)) && names.contains(name)
        }) {
            return true
        }
        switch siteOf(host) {
        case .amazon:
            if amazonNames.contains(name) || amazonPrefixes.contains(where: name.hasPrefix) { return true }
            // On a product page, the search that found it; on a search page it's the search.
            let path = path.lowercased()
            return name == "keywords" && (path.contains("/dp/") || path.contains("/gp/product/"))
        case .google:
            return path == "/search" && googleSearchNames.contains(name)
        case nil:
            return false
        }
    }

    /// A parameter's name, decoded: `utm%5Fsource=x` is `utm_source`.
    private static func name(of piece: Substring) -> String {
        let raw = piece.prefix { $0 != "=" }
        return raw.removingPercentEncoding ?? String(raw)
    }

    /// `/Some-Title/dp/B0ABC/ref=sr_1_3` is `/Some-Title/dp/B0ABC`: Amazon's path segments naming
    /// the link that led there.
    private static func removingRefSegments(from path: String) -> String {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        let kept = segments.filter { segment in
            !(segment.removingPercentEncoding ?? String(segment)).lowercased().hasPrefix("ref=")
        }
        guard kept.count < segments.count else { return path }
        let joined = kept.joined(separator: "/")
        return joined.isEmpty ? "/" : joined
    }

    // MARK: The lists

    /// Campaign tags: Google Analytics' `utm_source`, `utm_medium`…, and Matomo's.
    static let prefixes = ["utm_", "mtm_"]

    /// Trackers on any site. Lowercase.
    static let names: Set<String> = [
        // Ad clicks: Google (gclid, its iOS gbraid/wbraid, Display's dclid, gad_*), Facebook,
        // Microsoft, Yandex, X, TikTok, LinkedIn, Pinterest, Reddit, Adobe, AT Internet, Impact, Branch.
        "gclid", "gclsrc", "gbraid", "wbraid", "dclid", "gad_source", "gad_campaignid", "srsltid", "_ga", "_gl",
        "fbclid", "fb_action_ids", "fb_action_types", "fb_source", "fb_ref",
        "msclkid", "yclid", "twclid", "ttclid", "li_fat_id", "epik", "rdt_cid",
        "s_kwcid", "ef_id", "xtor", "at_medium", "at_campaign", "irclickid", "rb_clickid",
        "_branch_match_id", "_branch_referrer",
        // Shares: Instagram, X's embeds (on the page a tweet links to), Hootsuite.
        "igshid", "igsh", "ref_src", "hmb_campaign", "hmb_medium", "hmb_source",
        // Email: Mailchimp, HubSpot, Marketo, Omeda, Vero, Klaviyo, Kit, MailerLite, Dotdigital, beehiiv.
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking",
        "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "_kx", "ck_subscriber_id",
        "ml_subscriber", "ml_subscriber_hash", "dm_i", "wickedid", "_bhlid",
        // HubSpot's ads.
        "hsa_acc", "hsa_cam", "hsa_grp", "hsa_ad", "hsa_src", "hsa_tgt", "hsa_kw", "hsa_mt", "hsa_net", "hsa_ver",
        "hsa_la", "hsa_ol",
        // Microsoft Learn's campaigns; Yahoo's consent wall's.
        "wt.mc_id", "guccounter", "guce_referrer", "guce_referrer_sig",
        // Matomo's older campaign names.
        "pk_campaign", "pk_kwd", "pk_source", "pk_medium", "pk_content", "piwik_campaign", "piwik_kwd",
    ]

    /// Trackers only on one site (and its subdomains): elsewhere the same names can be content.
    static let bySite: [String: Set<String>] = [
        "youtube.com": ["si", "pp", "feature"],
        "youtu.be": ["si", "pp", "feature"],
        "spotify.com": ["si"],
        "x.com": ["s", "t", "ref_url"],
        "twitter.com": ["s", "t", "ref_url"],
        "threads.net": ["xmt"],
        "threads.com": ["xmt"],
        "tiktok.com": ["_r", "_t", "_d", "is_from_webapp", "sender_device", "sender_web_id", "share_app_id",
                       "share_link_id"],
        "reddit.com": ["share_id", "rdt"],
        "linkedin.com": ["trk", "trackingid", "lipi", "refid", "midtoken", "midsig", "trkemail", "rcm"],
        "facebook.com": ["mibextid", "__tn__"],
        "msn.com": ["ocid", "cvid", "ei"],
        "imdb.com": ["ref_"],
        // Yahoo's campaigns, on its sites (elsewhere an `ncid` can be a catalogue number).
        "yahoo.com": ["ncid"],
        "engadget.com": ["ncid"],
        "techcrunch.com": ["ncid"],
        "aol.com": ["ncid"],
    ]

    /// Amazon's, on every page: the widget and search that led to it, and Amazon's link-maker's.
    /// Not `tag` (an affiliate's) or `smid`, `psc` and `th` (the seller and the option chosen).
    static let amazonNames: Set<String> = [
        "ref", "ref_", "content-id", "crid", "qid", "sr", "sprefix", "dib", "dib_tag", "_encoding",
        "linkcode", "linkid",
    ]
    static let amazonPrefixes = ["pd_rd_", "pf_rd_"]

    /// Google's on its results page: the session, the click and the typing that led to the search.
    /// Not `iflsig`, which I'm Feeling Lucky needs to go straight to the result.
    /// The query and its filters (`q`, `tbm`, `udm`, `tbs`, `start`, `hl`) stay.
    static let googleSearchNames: Set<String> = [
        "ved", "ei", "sca_esv", "sca_upv", "sxsrf", "oq", "gs_lp", "gs_lcrp", "gs_ssp", "sclient", "uact",
        "aqs", "sourceid", "source", "rlz", "bih", "biw", "dpr", "sa", "fbs",
    ]

    /// Sites with a domain in many countries (amazon.co.uk, google.de). Only the store and the search
    /// themselves: not their other subdomains (docs.aws.amazon.com, news.google.com), whose links
    /// these names could be part of.
    enum Site { case amazon, google }

    static func siteOf(_ host: String) -> Site? {
        let labels = host.split(separator: ".")
        for (index, label) in labels.enumerated() {
            let site: Site? = switch label {
            case "amazon": .amazon
            case "google": .google
            default: nil
            }
            guard let site else { continue }
            let suffix = labels[(index + 1)...].joined(separator: ".")
            guard countrySuffixes.contains(suffix) else { continue }
            let subdomain = labels[..<index].joined(separator: ".")
            let allowed: Set<String> = site == .amazon ? ["", "www", "smile"] : ["", "www"]
            return allowed.contains(subdomain) ? site : nil
        }
        return nil
    }

    static let countrySuffixes: Set<String> = [
        "com", "ca", "com.mx", "com.br", "com.ar", "cl", "co", "co.uk", "ie", "de", "at", "ch", "fr", "be",
        "com.be", "nl", "it", "es", "pt", "se", "no", "dk", "fi", "pl", "cz", "gr", "com.tr", "ae", "sa",
        "eg", "co.za", "in", "co.in", "co.jp", "jp", "co.kr", "com.sg", "sg", "com.au", "co.nz", "com.hk",
        "com.tw",
    ]
}
