import CormorantBrowser
import SwiftUI

/// How the checks stand on the GitHub pull request a tab is on: a dot at the bottom-right corner of the
/// tab's favicon, in the live folder rows' colors (amber running, red failed, green passed), cut into
/// the icon so it reads on any background. Nothing on any other page, or with no live folder on or no
/// GitHub sign-in (`LiveFolders.checks(forTabAt:)`: a lookup rides along in the folder's refresh, never
/// a request of its own).
struct ChecksBadge: ViewModifier {
    /// The tab's page.
    let url: URL?
    /// The favicon's side.
    let side: CGFloat
    /// Optional: a drag preview may be drawn without the app's environment.
    @Environment(LiveFolders.self) private var liveFolders: LiveFolders?

    func body(content: Content) -> some View {
        // Asked again each minute, so a dot goes once its news is over 15 minutes old.
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            badged(content, mark: LiveFolderWording.checksMark(liveFolders?.checks(forTabAt: url, at: timeline.date)))
        }
    }

    private func badged(_ content: Content, mark: LiveFolderWording.ChecksMark?) -> some View {
        // One branch whether or not there's a dot, so the favicon keeps its identity as checks come and go.
        let geometry = Self.geometry(side: side)
        return content
            .mask {
                Rectangle()
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .frame(width: geometry.dot + 2 * geometry.gap, height: geometry.dot + 2 * geometry.gap)
                            .offset(x: geometry.overhang + geometry.gap, y: geometry.overhang + geometry.gap)
                            .blendMode(.destinationOut)
                            .opacity(mark == nil ? 0 : 1)
                    }
                    .compositingGroup()
            }
            .overlay(alignment: .bottomTrailing) {
                if let mark {
                    Circle()
                        .fill(mark.color)
                        .frame(width: geometry.dot, height: geometry.dot)
                        .offset(x: geometry.overhang, y: geometry.overhang)
                        .help(mark.label)
                        // Said in the row's or card's value instead, after its name.
                        .accessibilityHidden(true)
                }
            }
    }

    /// The dot's diameter, the clear ring cut around it, and how far it sits out past the corner: half
    /// the favicon (8pt on a 16pt one), a tenth of it (at least 1.5pt), a quarter of the dot.
    static func geometry(side: CGFloat) -> (dot: CGFloat, gap: CGFloat, overhang: CGFloat) {
        let dot = (side * 0.5).rounded()
        return (dot, max(1.5, side * 0.1), dot * 0.25)
    }
}

extension View {
    /// The dot for a pull request's checks on a tab's favicon (`ChecksBadge`).
    func checksBadge(url: URL?, side: CGFloat) -> some View {
        modifier(ChecksBadge(url: url, side: side))
    }
}
