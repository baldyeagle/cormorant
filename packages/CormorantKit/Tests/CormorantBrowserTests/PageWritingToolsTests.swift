#if os(macOS)
import AppKit
import Testing
import WebKit
@testable import CormorantBrowser

/// Writing Tools in a page's right-click menu instead of the Siri button on its text fields. The menus
/// are WebKit's as it shows them on macOS 27 with the new Siri, Writing Tools left out.
@Suite("Page web view Writing Tools")
@MainActor
struct PageWritingToolsTests {
    @Test func theSiriButtonIsOff() {
        let webView = PageWebView(frame: .zero, configuration: WKWebViewConfiguration())
        #expect(webView.value(forKey: "allowsWritingToolsAffordance") as? Bool == false)
    }

    @Test func aTextFieldHasItBeforeSpelling() {
        let menu = Self.menu("Cut", "copy", "paste", "-", "-", "spelling", "Substitutions", "-", "share")
        Self.add(to: menu)
        #expect(Self.layout(menu) == ["Cut", "copy", "paste", "-", "-", "-", "Writing Tools", "-", "spelling",
                                      "Substitutions", "-", "share"])
    }

    @Test func textSelectedOnThePageHasItAfterShare() {
        let menu = Self.menu("Look Up", "-", "copy", "Copy Link with Highlight", "-", "share", "-", "-", "Speech")
        Self.add(to: menu)
        #expect(Self.layout(menu) == ["Look Up", "-", "copy", "Copy Link with Highlight", "-", "share", "-", "-",
                                      "-", "Writing Tools", "-", "Speech"])
    }

    @Test func itGoesLastWhenNothingFollows() {
        let menu = Self.menu("copy", "-", "share")
        Self.add(to: menu)
        #expect(Self.layout(menu) == ["copy", "-", "share", "-", "Writing Tools"])
    }

    /// WebKit leaves out Spelling and Writing Tools there on purpose.
    @Test func aPasswordFieldHasNone() {
        let menu = Self.menu("Cut", "copy", "paste", "-", "share")
        Self.add(to: menu)
        #expect(!Self.layout(menu).contains("Writing Tools"))
    }

    @Test func aLinkHasNone() {
        let menu = Self.menu("Open Link", "Copy Link", "-", "share")
        Self.add(to: menu)
        #expect(!Self.layout(menu).contains("Writing Tools"))
    }

    /// Without the new Siri, WebKit's menu has AppKit's submenu in it already.
    @Test func notTwiceWhereWebKitHasItsOwn() {
        let menu = Self.menu("Cut", "copy", "paste", "-", "spelling")
        let webKits = NSMenuItem.writingToolsItems
        for (offset, item) in webKits.enumerated() { menu.insertItem(item, at: 4 + offset) }
        let before = Self.layout(menu)
        Self.add(to: menu)
        #expect(Self.layout(menu) == before)
    }

    @Test func notWhereWritingToolsIsUnavailable() {
        let menu = Self.menu("Cut", "copy", "paste", "-", "spelling")
        PageWebView(frame: .zero, configuration: WKWebViewConfiguration()).addWritingTools(to: menu, available: false)
        #expect(!Self.layout(menu).contains("Writing Tools"))
    }

    @Test func itsToolsGoToThePage() throws {
        let webView = PageWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let menu = Self.menu("Cut", "copy", "paste", "-", "spelling")
        webView.addWritingTools(to: menu, available: true)
        let submenu = try #require(menu.items.first { $0.title == "Writing Tools" }?.submenu)
        let tools = submenu.items.filter { !$0.isSeparatorItem }
        #expect(!tools.isEmpty)
        #expect(tools.allSatisfy { $0.target === webView && $0.action == #selector(NSResponder.showWritingTools(_:)) })
    }

    // MARK: -

    private static func add(to menu: NSMenu) {
        PageWebView(frame: .zero, configuration: WKWebViewConfiguration()).addWritingTools(to: menu, available: true)
    }

    private static let ids = ["copy": PageWebView.MenuID.copy, "paste": PageWebView.MenuID.paste,
                              "share": PageWebView.MenuID.share, "spelling": PageWebView.MenuID.spelling]

    /// "-" a separator; "copy", "paste", "share" and "spelling" WebKit's items with those identifiers;
    /// anything else an item with that title and no identifier.
    private static func menu(_ items: String...) -> NSMenu {
        let menu = NSMenu()
        for name in items {
            if name == "-" { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.identifier = ids[name].map { NSUserInterfaceItemIdentifier($0) }
            menu.addItem(item)
        }
        return menu
    }

    private static func layout(_ menu: NSMenu) -> [String] {
        let names = Dictionary(uniqueKeysWithValues: ids.map { ($0.value, $0.key) })
        return menu.items.map { item in
            if item.isSeparatorItem { return "-" }
            return item.identifier.flatMap { names[$0.rawValue] } ?? item.title
        }
    }
}
#endif
