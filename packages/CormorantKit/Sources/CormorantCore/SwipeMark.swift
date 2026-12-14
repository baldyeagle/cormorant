import CoreGraphics

/// The circle a back, forward or close swipe shows beside the sliding page, after Arc's: an arrow, or an
/// X on a swipe that closes the tab, that fills in as the swipe nears the point where letting go goes
/// and is solid from there on. It sits on the page being uncovered (back) or brought in (forward), just past
/// the moving edge, peeking in from the side of the page until that edge has moved far enough to
/// make room. Horizontal only: where it sits up and down is the platform's (the pointer, the finger).
public struct SwipeMark: Equatable, Sendable {
    public enum Direction: Sendable {
        /// The page slides right, off the one under it.
        case back
        /// The next page slides in from the right, over this one.
        case forward
    }

    public enum Symbol: Equatable, Sendable {
        case backArrow, forwardArrow, close
    }

    /// The circle's center, from the left of the area the page slides in.
    public var centerX: CGFloat
    /// The circle's (black) opacity; 0 hides it.
    public var fill: CGFloat
    /// The symbol's (white) opacity.
    public var glyph: CGFloat
    public var symbol: Symbol
    /// Past the point where letting go goes back, forward or closes.
    public var isArmed: Bool

    /// Between the circle and the moving edge.
    public static let gap: CGFloat = 8

    /// - Parameters:
    ///   - closes: Letting go closes the tab (a back swipe on its first page).
    ///   - progress: How far the swipe has gone, as a share of `width` (0 to 1).
    ///   - commit: The share from which letting go goes.
    ///   - width: The area the page slides in.
    ///   - movingEdge: The left edge of the page that moves, from the left of that area: the page
    ///     going away (back), or the page coming in (forward).
    ///   - size: The circle's diameter.
    public init(direction: Direction, closes: Bool, progress: CGFloat, commit: CGFloat, width: CGFloat,
                movingEdge: CGFloat, size: CGFloat) {
        let progress = min(max(progress, 0), 1)
        let nearing = commit > 0 ? min(progress / commit, 1) : 1
        isArmed = progress > 0 && progress >= commit
        // How much of it is in from the side while there's no room beside the edge yet.
        let peeking = size * (0.15 + 0.6 * nearing)
        switch direction {
        case .back:
            centerX = max(-size / 2 + peeking, movingEdge - size / 2 - Self.gap)
        case .forward:
            centerX = min(width + size / 2 - peeking, movingEdge + size / 2 + Self.gap)
        }
        if progress <= 0 {
            (fill, glyph) = (0, 0)
        } else if isArmed {
            (fill, glyph) = (0.92, 1)
        } else {
            (fill, glyph) = (0.35 + 0.4 * nearing, 0.45 + 0.35 * nearing)
        }
        symbol = closes && direction == .back ? .close : direction == .back ? .backArrow : .forwardArrow
    }

    /// Where the circle goes up and down beside a finger at `finger` on a touch screen: `clearance`
    /// above it, where the thumb doesn't cover it, or as far below where there's no room above. Kept
    /// its `size` clear of what's over the page at the top (`top`, the status bar) and the bottom
    /// (`bottom`, the bar). All in the page's coordinates, y down.
    public static func y(finger: CGFloat, clearance: CGFloat, top: CGFloat, bottom: CGFloat, size: CGFloat) -> CGFloat {
        let highest = top + size
        let lowest = max(bottom - size, highest)
        let above = finger - clearance
        return min(max(above >= highest ? above : finger + clearance, highest), lowest)
    }
}
