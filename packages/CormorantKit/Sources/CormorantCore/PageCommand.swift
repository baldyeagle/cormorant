import Foundation

/// What the command bar can do with the page on screen, found by typing its name.
public enum PageCommand: String, CaseIterable, Sendable {
    /// The page's link with its trackers taken off (`TrackingParameters`), as ⇧⌘C copies it.
    case copyURL
    /// The page's link exactly as it is.
    case copyRawURL

    public var title: String {
        switch self {
        case .copyURL: "Copy URL"
        case .copyRawURL: "Copy Raw URL"
        }
    }

    /// Its title's words and "link" (what the Mac called it before): what typing finds it by.
    var searchWords: [String] { title.lowercased().split(separator: " ").map(String.init) + ["link"] }

    /// The commands `query` finds: each of its words starts one of the command's ("cop", "copy raw",
    /// "raw url", "copy link"), and it's at least 3 letters, so a short start of an address doesn't bring them up.
    /// In `allCases` order; none for nothing typed.
    public static func matching(_ query: String?) -> [PageCommand] {
        guard let query else { return [] }
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard words.joined().count >= 3 else { return [] }
        return allCases.filter { command in
            words.allSatisfy { word in command.searchWords.contains { $0.hasPrefix(word) } }
        }
    }
}
