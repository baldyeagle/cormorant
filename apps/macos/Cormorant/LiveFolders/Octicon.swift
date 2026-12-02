import AppKit
import CormorantBrowser
import CormorantLiveFolders
import SwiftUI

/// GitHub's octicons, from the approved mockup: template vectors in the asset catalog, drawn in
/// whatever color they're given.
enum Octicon: String {
    case pullRequest = "OcticonPullRequest"
    case draft = "OcticonDraft"
    case merged = "OcticonMerged"
    case markGitHub = "OcticonMarkGitHub"
    case check = "OcticonCheck"
    case x = "OcticonX"
    case dot = "OcticonDot"
    case eye = "OcticonEye"
    case fileDiff = "OcticonFileDiff"
    case approved = "OcticonApproved"
    case stack = "OcticonStack"
    case clock = "OcticonClock"

    func image(size: CGFloat) -> some View {
        Image(rawValue)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// GitHub's status colors: its dark theme's on a dark sidebar, its light theme's on a light one.
enum GitHubColor {
    static let open = adaptive(light: 0x1A7F37, dark: 0x3FB950)
    static let passed = open
    static let failed = adaptive(light: 0xD1242F, dark: 0xF85149)
    static let running = adaptive(light: 0x9A6700, dark: 0xD29922)
    static let draft = adaptive(light: 0x59636E, dark: 0x8B949E)
    static let merged = adaptive(light: 0x8250DF, dark: 0xA371F7)

    /// A pull request's own octicon and color: merged, draft or open.
    static func kind(_ pullRequest: GitHubPullRequest) -> (octicon: Octicon, color: Color) {
        pullRequest.isMerged ? (.merged, merged) : pullRequest.isDraft ? (.draft, draft) : (.pullRequest, open)
    }

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension LiveFolderWording.ReviewMark {
    var octicon: Octicon {
        switch self {
        case .waitingOnMe: .eye
        case .changesRequested: .fileDiff
        case .approved: .approved
        }
    }

    var color: Color {
        switch self {
        case .waitingOnMe: .primary
        case .changesRequested: GitHubColor.failed
        case .approved: GitHubColor.passed
        }
    }
}

extension LiveFolderWording.ChecksMark {
    var octicon: Octicon {
        switch self {
        case .passed: .check
        case .running: .dot
        case .failed: .x
        case .merged: .merged
        }
    }

    var color: Color {
        switch self {
        case .passed: GitHubColor.passed
        case .running: GitHubColor.running
        case .failed: GitHubColor.failed
        case .merged: GitHubColor.merged
        }
    }
}
