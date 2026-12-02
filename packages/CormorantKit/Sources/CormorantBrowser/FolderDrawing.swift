import SwiftUI

/// A folder, closed or open, in `tint`, with `mark` (a symbol, a source's logo) on its front face.
/// Drawn on an 18 × 15 grid scaled to `width`; opening it tips the front toward you, and the mark
/// leans and shortens with it (`FolderFaceEffect`). The Mac sidebar's folders and the iPhone's live
/// folder tile both draw this.
public struct FolderDrawing<Mark: View>: View {
    let isOpen: Bool
    let tint: Color
    let width: CGFloat
    let mark: Mark

    public init(isOpen: Bool, tint: Color, width: CGFloat = 18, @ViewBuilder mark: () -> Mark) {
        self.isOpen = isOpen
        self.tint = tint
        self.width = width
        self.mark = mark()
    }

    /// Its height for `width`: the grid's proportions.
    public static func height(forWidth width: CGFloat) -> CGFloat { width * 15 / 18 }

    public var body: some View {
        let height = Self.height(forWidth: width)
        ZStack {
            if isOpen {
                OpenFolderBackShape().fill(tint.opacity(0.55))
                OpenFolderFrontShape().fill(tint)
            } else {
                ClosedFolderShape().fill(tint)
            }
            mark
                .position(x: FolderFaceEffect.bodyCenter.x * width / 18, y: FolderFaceEffect.bodyCenter.y * height / 15)
                .frame(width: width, height: height)
                .modifier(FolderFaceEffect(openness: isOpen ? 1 : 0))
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

/// On the 18 × 15 grid: the closed body (x 1…17, y 2.8…14) onto the open front, a parallelogram from
/// its top edge (5.2…17, y 5.4) to its bottom edge (1.6…13.4, y 14). The same affine map takes every
/// corner across: 11.8 / 16 as wide, 8.6 / 11.2 as tall, leaning left 3.6 over its height.
public struct FolderFaceEffect: GeometryEffect {
    public var openness: CGFloat

    /// The closed body's centre, where a mark sits.
    public static let bodyCenter = CGPoint(x: 9, y: 8.4)
    static let open = CGAffineTransform(a: 11.8 / 16, b: 0, c: -3.6 / 11.2, d: 8.6 / 11.2,
                                        tx: 5.2 - 11.8 / 16 + 3.6 / 11.2 * 2.8, ty: 5.4 - 8.6 / 11.2 * 2.8)

    public init(openness: CGFloat) {
        self.openness = openness
    }

    public var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    public func effectValue(size: CGSize) -> ProjectionTransform {
        let open = Self.open, t = openness
        // The map is on the 18 × 15 grid: into it, across, and back out to the view's size.
        let scale = CGAffineTransform(scaleX: size.width / 18, y: size.height / 15)
        let between = CGAffineTransform(a: 1 + (open.a - 1) * t, b: 0, c: open.c * t, d: 1 + (open.d - 1) * t,
                                        tx: open.tx * t, ty: open.ty * t)
        return ProjectionTransform(scale.inverted().concatenating(between).concatenating(scale))
    }
}

/// The folder shapes, on an 18 × 15 grid.
nonisolated struct ClosedFolderShape: Shape {
    func path(in rect: CGRect) -> Path {
        scaled(rect) { path in
            path.move(to: CGPoint(x: 1, y: 3))
            path.addQuadCurve(to: CGPoint(x: 3, y: 1), control: CGPoint(x: 1, y: 1))
            path.addLine(to: CGPoint(x: 6.6, y: 1))
            path.addLine(to: CGPoint(x: 8.4, y: 2.8))
            path.addLine(to: CGPoint(x: 15, y: 2.8))
            path.addQuadCurve(to: CGPoint(x: 17, y: 4.8), control: CGPoint(x: 17, y: 2.8))
            path.addLine(to: CGPoint(x: 17, y: 12))
            path.addQuadCurve(to: CGPoint(x: 15, y: 14), control: CGPoint(x: 17, y: 14))
            path.addLine(to: CGPoint(x: 3, y: 14))
            path.addQuadCurve(to: CGPoint(x: 1, y: 12), control: CGPoint(x: 1, y: 14))
            path.closeSubpath()
        }
    }
}

nonisolated struct OpenFolderBackShape: Shape {
    func path(in rect: CGRect) -> Path {
        scaled(rect) { path in
            path.move(to: CGPoint(x: 1, y: 3))
            path.addQuadCurve(to: CGPoint(x: 3, y: 1), control: CGPoint(x: 1, y: 1))
            path.addLine(to: CGPoint(x: 6.6, y: 1))
            path.addLine(to: CGPoint(x: 8.4, y: 2.8))
            path.addLine(to: CGPoint(x: 15, y: 2.8))
            path.addQuadCurve(to: CGPoint(x: 17, y: 4.8), control: CGPoint(x: 17, y: 2.8))
            path.addLine(to: CGPoint(x: 17, y: 5.6))
            path.addLine(to: CGPoint(x: 5.2, y: 5.6))
            path.addLine(to: CGPoint(x: 1, y: 12))
            path.closeSubpath()
        }
    }
}

nonisolated struct OpenFolderFrontShape: Shape {
    func path(in rect: CGRect) -> Path {
        scaled(rect) { path in
            path.move(to: CGPoint(x: 3.6, y: 6.4))
            path.addQuadCurve(to: CGPoint(x: 5.2, y: 5.4), control: CGPoint(x: 4.1, y: 5.4))
            path.addLine(to: CGPoint(x: 17, y: 5.4))
            path.addLine(to: CGPoint(x: 15, y: 12.6))
            path.addQuadCurve(to: CGPoint(x: 13.2, y: 14), control: CGPoint(x: 14.7, y: 14))
            path.addLine(to: CGPoint(x: 1.6, y: 14))
            path.closeSubpath()
        }
    }
}

private nonisolated func scaled(_ rect: CGRect, _ build: (inout Path) -> Void) -> Path {
    var path = Path()
    build(&path)
    return path.applying(CGAffineTransform(scaleX: rect.width / 18, y: rect.height / 15)
        .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
}
