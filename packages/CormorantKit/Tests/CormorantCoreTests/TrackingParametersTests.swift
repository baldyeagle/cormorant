import Foundation
import Testing
@testable import CormorantCore

@Suite struct TrackingParametersTests {
    private func cleaned(_ string: String) -> String {
        TrackingParameters.removed(from: url(string)).absoluteString
    }

    @Test func aLinkWithNoQueryIsUnchanged() {
        #expect(cleaned("https://example.com") == "https://example.com")
        #expect(cleaned("https://example.com/a/b") == "https://example.com/a/b")
        #expect(cleaned("https://example.com/a#utm_source=x") == "https://example.com/a#utm_source=x")
    }

    @Test func onlyTrackersLeaveNoQuestionMark() {
        #expect(cleaned("https://example.com/a?utm_source=news&utm_medium=email") == "https://example.com/a")
        #expect(cleaned("https://example.com/?fbclid=IwAR0abc") == "https://example.com/")
        #expect(cleaned("https://example.com/a?gclid=x#top") == "https://example.com/a#top")
    }

    @Test func contentStaysInItsOrder() {
        #expect(cleaned("https://example.com/s?q=swift&utm_source=x&page=2&fbclid=y&sort=new")
            == "https://example.com/s?q=swift&page=2&sort=new")
        #expect(cleaned("https://example.com/s?z=1&utm_campaign=c&a=2&m=3") == "https://example.com/s?z=1&a=2&m=3")
    }

    @Test func aQueryThatIsAllContentIsUnchanged() {
        for link in [
            "https://www.google.com/search?q=cormorant&hl=en",
            "https://github.com/apple/swift/blob/main/README.md?plain=1#L10",
            "https://example.com/?ref=main&source=docs&src=a&t=30&s=2&si=1",
            "https://example.com/?a=1&&b=2&",
            "https://example.com/?",
            "https://example.com/?=x&utm",
        ] {
            #expect(cleaned(link) == link)
        }
    }

    @Test func encodedValuesKeepTheirEncoding() {
        #expect(cleaned("https://example.com/s?q=a%20b%26c&utm_source=x&next=%2Fhome%3Fx%3D1")
            == "https://example.com/s?q=a%20b%26c&next=%2Fhome%3Fx%3D1")
        #expect(cleaned("https://example.com/s?q=caf%C3%A9+cr%C3%A8me&mc_cid=1") == "https://example.com/s?q=caf%C3%A9+cr%C3%A8me")
        // A tracker's value can hold anything encoded; its own name can be encoded too.
        #expect(cleaned("https://example.com/?utm_source=a%26b%3Dc&x=1") == "https://example.com/?x=1")
        #expect(cleaned("https://example.com/?utm%5Fsource=a&x=1") == "https://example.com/?x=1")
    }

    @Test func repeatedNamesAllStayOrAllGo() {
        #expect(cleaned("https://example.com/?tag=a&utm_source=x&tag=b&utm_source=y&tag=c")
            == "https://example.com/?tag=a&tag=b&tag=c")
    }

    @Test func aNameWithNoValueOrCapitalsIsStillATracker() {
        #expect(cleaned("https://example.com/?a=1&fbclid") == "https://example.com/?a=1")
        #expect(cleaned("https://example.com/?UTM_Source=x&a=1&GCLID=2") == "https://example.com/?a=1")
    }

    @Test func emptyPiecesGoOnceSomethingIsTakenOff() {
        #expect(cleaned("https://example.com/?a=1&&utm_source=x&") == "https://example.com/?a=1")
    }

    @Test func theFragmentIsNeverTouched() {
        #expect(cleaned("https://example.com/app?utm_source=x#/route?utm_medium=y&id=2")
            == "https://example.com/app#/route?utm_medium=y&id=2")
        // A `?` after the `#` is the fragment's, not a query.
        #expect(cleaned("https://example.com/#/page?utm_source=x") == "https://example.com/#/page?utm_source=x")
    }

    @Test func theRestOfTheLinkIsKept() {
        #expect(cleaned("http://user@example.com:8080/a;b/c?x=1&utm_source=y")
            == "http://user@example.com:8080/a;b/c?x=1")
    }

    @Test func onlyWebLinksAreTouched() {
        for link in ["mailto:a@example.com?subject=hi&utm_source=x", "ftp://example.com/f?utm_source=x", "about:blank"] {
            #expect(cleaned(link) == link)
        }
    }

    @Test func siteTrackersOnlyGoOnTheirSite() {
        #expect(cleaned("https://youtu.be/dQw4w9WgXcQ?si=abc123&t=42") == "https://youtu.be/dQw4w9WgXcQ?t=42")
        #expect(cleaned("https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=abc&pp=ygUF&t=42s")
            == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s")
        #expect(cleaned("https://music.youtube.com/watch?v=x&list=y&si=z") == "https://music.youtube.com/watch?v=x&list=y")
        #expect(cleaned("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=a1b2c3") == "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")
        #expect(cleaned("https://x.com/user/status/123?s=20&t=AbC") == "https://x.com/user/status/123")
        #expect(cleaned("https://www.reddit.com/r/swift/comments/abc/?share_id=xyz&utm_content=1")
            == "https://www.reddit.com/r/swift/comments/abc/")
        // The same names elsewhere are content.
        #expect(cleaned("https://example.com/?si=1&s=2&t=3&pp=4&utm_source=x") == "https://example.com/?si=1&s=2&t=3&pp=4")
        // A site's name inside another host isn't that site.
        #expect(cleaned("https://notyoutube.com/?si=1") == "https://notyoutube.com/?si=1")
    }

    @Test func siteMatchingIgnoresCaseSubdomainsAndATrailingDot() {
        #expect(cleaned("https://WWW.YouTube.com/watch?v=1&si=2") == "https://WWW.YouTube.com/watch?v=1")
        #expect(cleaned("https://mobile.twitter.com/a/status/1?s=21") == "https://mobile.twitter.com/a/status/1")
        #expect(cleaned("https://www.youtube.com./watch?v=1&si=2") == "https://www.youtube.com./watch?v=1")
        #expect(cleaned("https://youtube.com.evil.net/?si=1") == "https://youtube.com.evil.net/?si=1")
    }

    @Test func xsEmbedReferrerOnlyGoesOnX() {
        #expect(cleaned("https://x.com/a/status/1?ref_url=https%3A%2F%2Fexample.com") == "https://x.com/a/status/1")
        #expect(cleaned("https://example.com/login?ref_url=%2Fdashboard") == "https://example.com/login?ref_url=%2Fdashboard")
        // Its other parameter lands on the page the tweet linked to, wherever that is.
        #expect(cleaned("https://example.com/post?id=4&ref_src=twsrc%5Etfw") == "https://example.com/post?id=4")
    }

    @Test func amazonsRefPathAndWidgetTrackersGo() {
        #expect(cleaned("https://www.amazon.com/Some-Cable/dp/B0ABC12345/ref=sr_1_3?crid=2X&dib=eyJ2&dib_tag=se&keywords=usb+cable&qid=1734&sprefix=usb%2Caps%2C1&sr=8-3&th=1")
            == "https://www.amazon.com/Some-Cable/dp/B0ABC12345?th=1")
        #expect(cleaned("https://www.amazon.co.uk/gp/product/B0ABC12345/ref=ppx_yo_dt_b_asin_title?ie=UTF8&psc=1&pd_rd_w=a&pf_rd_p=b&pd_rd_r=c")
            == "https://www.amazon.co.uk/gp/product/B0ABC12345?ie=UTF8&psc=1")
        #expect(cleaned("https://www.amazon.de/dp/B0ABC12345/ref=x/") == "https://www.amazon.de/dp/B0ABC12345/")
        // Only the path left: no query, the fragment kept.
        #expect(cleaned("https://smile.amazon.com/dp/B0X/ref=y#reviews") == "https://smile.amazon.com/dp/B0X#reviews")
        #expect(cleaned("https://www.amazon.com/ref=nav_logo") == "https://www.amazon.com/")
        // A search page's keywords are the search; the seller, the option and an affiliate's tag stay.
        #expect(cleaned("https://www.amazon.com/s/ref=nb_sb_noss?keywords=usb&k=usb&crid=1")
            == "https://www.amazon.com/s?keywords=usb&k=usb")
        #expect(cleaned("https://www.amazon.com/dp/B0X?smid=A1&psc=1&tag=someone-20") == "https://www.amazon.com/dp/B0X?smid=A1&psc=1&tag=someone-20")
        // Not Amazon: the same path and names are someone else's.
        #expect(cleaned("https://example.com/dp/B0X/ref=y?qid=1&sr=2") == "https://example.com/dp/B0X/ref=y?qid=1&sr=2")
        #expect(cleaned("https://amazon.example.com/dp/ref=y?sr=2") == "https://amazon.example.com/dp/ref=y?sr=2")
        // Not the store: AWS and Amazon's other sites keep theirs.
        #expect(cleaned("https://docs.aws.amazon.com/foo/latest/ref=bar/index.html?sr=1")
            == "https://docs.aws.amazon.com/foo/latest/ref=bar/index.html?sr=1")
        #expect(cleaned("https://developer.amazon.com/docs?ref=a") == "https://developer.amazon.com/docs?ref=a")
    }

    @Test func googleResultsKeepOnlyTheSearch() {
        #expect(cleaned("https://www.google.com/search?q=cormorant+bird&sca_esv=abc&sxsrf=def&ei=ghi&ved=0ahUK&oq=cormor&gs_lp=Egdn&sclient=gws-wiz-serp&udm=2&tbs=qdr:w")
            == "https://www.google.com/search?q=cormorant+bird&udm=2&tbs=qdr:w")
        #expect(cleaned("https://www.google.co.uk/search?q=a&sourceid=chrome&ie=UTF-8&start=10")
            == "https://www.google.co.uk/search?q=a&ie=UTF-8&start=10")
        // Elsewhere on Google, and other sites' /search, these names aren't Google's trackers.
        #expect(cleaned("https://www.google.com/maps/place/x?source=hp&ved=1") == "https://www.google.com/maps/place/x?source=hp&ved=1")
        #expect(cleaned("https://news.google.com/search?q=a&source=b") == "https://news.google.com/search?q=a&source=b")
        #expect(cleaned("https://example.com/search?q=a&source=hp&ei=1") == "https://example.com/search?q=a&source=hp&ei=1")
    }

    @Test func newerAdAndEmailTrackersGo() {
        #expect(cleaned("https://example.com/p?id=1&gad_source=1&gad_campaignid=99&gclid=x") == "https://example.com/p?id=1")
        #expect(cleaned("https://example.com/p?_bhlid=abc&hsa_acc=1&hsa_cam=2&WT.mc_id=x&id=1") == "https://example.com/p?id=1")
    }

    @Test func namesThatAreContentElsewhereStay() {
        // A library catalogue number; Yahoo's campaign tag on Yahoo's sites.
        #expect(cleaned("https://ci.nii.ac.jp/books/search?ncid=BA12345678") == "https://ci.nii.ac.jp/books/search?ncid=BA12345678")
        #expect(cleaned("https://www.engadget.com/a.html?ncid=rss&x=1") == "https://www.engadget.com/a.html?x=1")
        #expect(cleaned("https://example.com/?hsa_other=1&hsa_cam=2") == "https://example.com/?hsa_other=1")
        // I'm Feeling Lucky goes straight to the result only with its signature.
        #expect(cleaned("https://www.google.com/search?q=a&btnI=1&iflsig=AbC&ved=1") == "https://www.google.com/search?q=a&btnI=1&iflsig=AbC")
    }

    @Test func aSemicolonQueryIsKeptWhole() {
        #expect(cleaned("https://example.com/a?utm_source=x;id=5") == "https://example.com/a?utm_source=x;id=5")
        #expect(cleaned("https://example.com/a?utm_source=x;id=5&fbclid=y") == "https://example.com/a?utm_source=x;id=5")
    }

    @Test func otherHostsKeepTheirShape() {
        #expect(cleaned("http://[::1]:8080/a?x=1&utm_source=y") == "http://[::1]:8080/a?x=1")
        #expect(cleaned("https://example.com:8443?utm_source=y&x=1") == "https://example.com:8443?x=1")
        #expect(cleaned("https://www.amazon.com?ref=x&k=1") == "https://www.amazon.com?k=1")
        #expect(cleaned("https://notgoogle.com/search?ved=1") == "https://notgoogle.com/search?ved=1")
    }

    @Test func everyNameIsLowercase() {
        let all = TrackingParameters.names.union(TrackingParameters.prefixes).union(TrackingParameters.bySite.values.joined())
            .union(TrackingParameters.bySite.keys).union(TrackingParameters.amazonNames)
            .union(TrackingParameters.amazonPrefixes).union(TrackingParameters.googleSearchNames)
        #expect(all.allSatisfy { $0 == $0.lowercased() })
    }

    @Test func theCommonTrackersAreKnown() {
        for name in ["utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id", "fbclid",
                     "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "ref_src", "_hsenc", "_hsmi",
                     "yclid", "twclid", "li_fat_id"] {
            #expect(TrackingParameters.isTracker(name, host: "example.com"), "\(name)")
        }
        #expect(TrackingParameters.isTracker("si", host: "youtube.com"))
        #expect(!TrackingParameters.isTracker("si", host: "example.com"))
        #expect(!TrackingParameters.isTracker("ref", host: "github.com"))
    }
}
