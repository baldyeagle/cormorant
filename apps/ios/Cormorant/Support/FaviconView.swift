import CormorantBrowser
import SwiftUI

/// A site's icon, or its initial on the host's tint until one arrives. Reads the store itself, so an
/// icon landing re-renders just this view.
struct FaviconView: View {
    let favicons: FaviconStore
    let url: URL?
    let host: String
    var side: CGFloat = 18
    /// In dark mode, a dark mark with nothing behind it (GitHub's, Apple's) drawn white, so it doesn't
    /// vanish into a dark surface. Off where the icon may sit on something light.
    var whitensDarkGlyphs = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let image = favicons.icon(for: url, pixels: Int((side * displayScale).rounded())) {
                let whitened = whitensDarkGlyphs && colorScheme == .dark && favicons.look(for: url)?.isDarkGlyph == true
                Image(decorative: image, scale: displayScale)
                    .renderingMode(whitened ? .template : .original)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
            } else {
                HostTint.color(for: host)
                    .overlay {
                        Text(host.first.map { String($0).uppercased() } ?? "")
                            .font(.system(size: side * 0.6, weight: .bold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}
