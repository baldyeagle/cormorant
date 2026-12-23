import CoreGraphics
import Foundation

/// Capture (Arc's): a region of the page dragged out with ⌘⇧ held, or after File › Capture…, then kept
/// at its spot over the dimmed page with its actions beside it. The geometry and the file's name; the
/// Mac app draws it and takes the picture.
public enum PageCaptureLayout {
    /// How far the pointer has to move before a press is a drag; less, and a ⌘⇧ press was a click,
    /// which goes on to the page (a ⇧⌘-click on a link opens it in a new tab).
    public static let dragThreshold: CGFloat = 4

    /// Smaller than this either way and there's nothing worth keeping: let go, it's called off.
    public static let minimumSide: CGFloat = 4

    /// Room kept between the picture and its panel, and between the panel and the page's edges.
    public static let gap: CGFloat = 10

    /// The pointer moved far enough from `start` for a drag.
    public static func isDrag(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= dragThreshold
    }

    /// The rectangle dragged from `start` to `point`, either way round, on whole points and kept inside
    /// `bounds` (the web view the drag began in, which may be on a half point at 2x).
    public static func selection(from start: CGPoint, to point: CGPoint, within bounds: CGRect) -> CGRect {
        func clamp(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
        }
        let a = clamp(start), b = clamp(point)
        let minX = min(a.x, b.x).rounded(), maxX = max(a.x, b.x).rounded()
        let minY = min(a.y, b.y).rounded(), maxY = max(a.y, b.y).rounded()
        let rounded = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let kept = rounded.intersection(bounds)
        // Nothing left (a line along an edge rounded off the page): an empty one where the drag began.
        return kept.isNull ? CGRect(origin: a, size: .zero) : kept
    }

    /// A page on screen, for the split's rules: where it is, and whether it has a page loaded.
    public struct Page: Equatable, Sendable {
        public let frame: CGRect
        public let isLoaded: Bool

        public init(frame: CGRect, isLoaded: Bool) {
            self.frame = frame
            self.isLoaded = isLoaded
        }
    }

    /// What a drag from `point` is kept inside, or nil if there's nothing to capture there. In a split
    /// (`bounds` holds the panes, their bars and the gaps between them) it's the whole split, so one drag
    /// can go across the divider; Arc's stopped at it. Else it's the page under the point. Either way only
    /// with a page loaded somewhere.
    public static func dragArea(at point: CGPoint, pages: [Page], isSplit: Bool, bounds: CGRect) -> CGRect? {
        guard pages.contains(where: \.isLoaded) else { return nil }
        if isSplit, pages.count > 1 { return bounds.contains(point) ? bounds : nil }
        return pages.first { $0.isLoaded && $0.frame.intersection(bounds).contains(point) }?.frame.intersection(bounds)
    }

    /// The loaded page a selection lies wholly inside, by index: pictured on its own, its own pixels.
    /// Nil for a selection across pages, a bar or a gap, which is pictured as the split is drawn.
    public static func page(containing selection: CGRect, among pages: [Page]) -> Int? {
        pages.firstIndex { $0.isLoaded && $0.frame.contains(selection) }
    }

    /// Big enough to keep.
    public static func isWorthKeeping(_ selection: CGRect) -> Bool {
        selection.width >= minimumSide && selection.height >= minimumSide
    }

    /// Where the actions' panel goes, in `bounds`' coordinates (y down): to the right of the picture,
    /// top-aligned with it; else to its left; else inside it, in its top right corner (a picture the width
    /// of the page). Always kept inside `bounds`.
    public static func panelFrame(beside picture: CGRect, size: CGSize, in bounds: CGRect) -> CGRect {
        let fitsRight = picture.maxX + gap + size.width <= bounds.maxX - gap
        let fitsLeft = picture.minX - gap - size.width >= bounds.minX + gap
        let x: CGFloat
        var y = picture.minY
        if fitsRight {
            x = picture.maxX + gap
        } else if fitsLeft {
            x = picture.minX - gap - size.width
        } else {
            x = picture.maxX - gap - size.width
            y = picture.minY + gap
        }
        let clampedX = min(max(x, bounds.minX + gap), max(bounds.maxX - gap - size.width, bounds.minX + gap))
        let clampedY = min(max(y, bounds.minY + gap), max(bounds.maxY - gap - size.height, bounds.minY + gap))
        return CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: size)
    }

    /// "Capture 2026-12-22 at 10.41.03.png", as macOS names a screenshot (dots in the time: a colon
    /// shows as a slash in Finder).
    public static func fileName(at date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        let day = "\(String(format: "%04d", parts.year ?? 0))-\(two(parts.month))-\(two(parts.day))"
        let time = "\(two(parts.hour)).\(two(parts.minute)).\(two(parts.second))"
        return "Capture \(day) at \(time).png"
    }
}
