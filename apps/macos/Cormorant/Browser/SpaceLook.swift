import AppKit
import CormorantCore
import SwiftUI

extension Swatch {
    var color: Color { Color(red: rgb.red, green: rgb.green, blue: rgb.blue) }

    /// The window behind the sidebar and page: 15% of the Space's color on light grey, 22% on near
    /// black.
    func windowTint(dark: Bool) -> CormorantCore.RGBColor {
        let base = dark ? CormorantCore.RGBColor(hex: 0x0B0F19) : CormorantCore.RGBColor(hex: 0xECEEF1)
        return base.mixed(with: rgb, amount: dark ? 0.22 : 0.15)
    }

    /// The loading bar: the Space's color, deeper on the light frame, paler on the dark one.
    func loadingColor(dark: Bool) -> Color {
        dark ? Color(red: rgb.red + (1 - rgb.red) * 0.45, green: rgb.green + (1 - rgb.green) * 0.45,
                     blue: rgb.blue + (1 - rgb.blue) * 0.45)
            : Color(red: rgb.red * 0.7, green: rgb.green * 0.7, blue: rgb.blue * 0.7)
    }
}

extension CormorantCore.RGBColor {
    var color: Color { Color(red: red, green: green, blue: blue, opacity: alpha) }

    func mixed(with other: CormorantCore.RGBColor, amount: Double) -> CormorantCore.RGBColor {
        CormorantCore.RGBColor(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
                 blue: blue + (other.blue - blue) * amount)
    }
}

/// A Space's icon, white on a rounded square of its color.
struct SpaceBadge: View {
    let icon: SpaceIcon
    let color: Swatch
    let side: CGFloat

    init(space: Space, side: CGFloat) {
        self.init(icon: space.icon, color: space.color, side: side)
    }

    init(icon: SpaceIcon, color: Swatch, side: CGFloat) {
        self.icon = icon
        self.color = color
        self.side = side
    }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let image = SpaceBadgeImages.badge(icon, color: color, side: side, scale: displayScale) {
                // Shifted, never resampled, should it land on a half pixel.
                Image(decorative: image.image, scale: image.scale)
                    .interpolation(.none)
            } else {
                SpaceBadgeImages.badge(icon, color: color, side: side, size: CGSize(width: side, height: side))
            }
        }
        .accessibilityHidden(true)
    }

    /// The badge for a menu item, in its colors: menus draw SwiftUI symbols as templates. Square: drawn
    /// at 2x, a fitted size of 16.5 points would be scaled down unevenly on a 1x screen.
    static func menuImage(for space: Space) -> NSImage {
        MenuImages.image(key: "space/\(space.icon.rawValue)/\(space.color.rawValue)") {
            SpaceBadgeImages.badge(space.icon, color: space.color, side: 16, size: CGSize(width: 16, height: 16))
        }
    }

    /// For a pop-up button's items: a closed pop-up sets its image right against its title, so this
    /// one carries room after it (`MenuImages.pickerGap`).
    static func pickerImage(for space: Space) -> NSImage {
        MenuImages.image(key: "picker/space/\(space.icon.rawValue)/\(space.color.rawValue)") {
            SpaceBadgeImages.badge(space.icon, color: space.color, side: 16, size: CGSize(width: 16, height: 16))
                .padding(.trailing, MenuImages.pickerGap)
        }
    }
}

/// Space badges, drawn once off screen and then shown pixel for pixel, a pixel wider or taller where
/// that centres the symbol.
///
/// SwiftUI lays a symbol out at the exact centre of its frame but draws it on whole pixels, so at 1x the
/// glyph can sit half a pixel off centre, a different way for each symbol. A frame one pixel wider (or
/// taller) moves its centre half a pixel, so each axis takes whichever of the two sizes has the glyph
/// nearer the middle. The badge shown is drawn the way the measured glyph was, background and all in one
/// image: on screen a symbol rounds differently than off screen, and a badge on a half pixel would round
/// its background and its glyph apart.
enum SpaceBadgeImages {
    private static var sizes: [String: CGSize] = [:]
    private static var badges: [String: (image: CGImage, scale: CGFloat)] = [:]

    static func badge(_ icon: SpaceIcon, color: Swatch, side: CGFloat, size: CGSize) -> some View {
        symbol(icon, side: side)
            .frame(width: size.width, height: size.height)
            .background(color.color, in: .rect(cornerRadius: side * 0.27))
    }

    /// Nil only if drawing fails, and the badge is then drawn in place.
    static func badge(_ icon: SpaceIcon, color: Swatch, side: CGFloat, scale: CGFloat) -> (image: CGImage, scale: CGFloat)? {
        let scale = max(scale, 1)
        let key = "\(icon.rawValue)/\(color.rawValue)/\(side)/\(scale)"
        if let badge = badges[key] { return badge }
        let size = fittedSize(icon, side: side, scale: scale)
        guard let image = draw(badge(icon, color: color, side: side, size: size), scale: scale) else { return nil }
        badges[key] = (image, scale)
        return (image, scale)
    }

    private static func symbol(_ icon: SpaceIcon, side: CGFloat) -> some View {
        Image(systemName: icon.rawValue)
            .font(.system(size: side * 0.55, weight: .semibold))
            .foregroundStyle(.white)
    }

    private static func fittedSize(_ icon: SpaceIcon, side: CGFloat, scale: CGFloat) -> CGSize {
        let key = "\(icon.rawValue)/\(side)/\(scale)"
        if let size = sizes[key] { return size }
        let step = 1 / scale
        var size = CGSize(width: side, height: side)
        // An axis's offset depends only on that axis's length, so a square of each length settles both.
        if let a = draw(symbol(icon, side: side).frame(width: side, height: side), scale: scale).flatMap(offCentre),
           let b = draw(symbol(icon, side: side).frame(width: side + step, height: side + step), scale: scale).flatMap(offCentre) {
            if abs(b.x) < abs(a.x) { size.width += step }
            if abs(b.y) < abs(a.y) { size.height += step }
        }
        sizes[key] = size
        return size
    }

    private static func draw(_ content: some View, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return renderer.cgImage
    }

    private static func offCentre(_ image: CGImage) -> CGPoint? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var columns = [Double](repeating: 0, count: width), rows = [Double](repeating: 0, count: height)
        for y in 0..<height {
            for x in 0..<width {
                let coverage = Double(pixels[(y * width + x) * 4 + 3]) / 255
                columns[x] = max(columns[x], coverage)
                rows[y] = max(rows[y], coverage)
            }
        }
        func offset(_ profile: [Double]) -> Double? {
            guard let first = profile.firstIndex(where: { $0 > 0.03 }),
                  let last = profile.lastIndex(where: { $0 > 0.03 }) else { return nil }
            let leading = Double(first) + 1 - profile[first]
            let trailing = Double(profile.count) - (Double(last) + profile[last])
            return (leading - trailing) / 2
        }
        guard let x = offset(columns), let y = offset(rows) else { return nil }
        return CGPoint(x: x, y: y)
    }

}

/// A profile's monogram: the first letter of its name, white on a circle of its color. Always a
/// circle, where a Space's icon is a rounded square, so the two never look alike.
struct ProfileMonogram: View {
    let profile: Profile
    let side: CGFloat

    var body: some View {
        Text(profile.monogram)
            .font(.system(size: side * 0.56, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(profile.color.color, in: .circle)
            .accessibilityHidden(true)
    }

    static func menuImage(for profile: Profile) -> NSImage {
        MenuImages.image(key: "profile/\(profile.monogram)/\(profile.color.rawValue)") {
            ProfileMonogram(profile: profile, side: 14)
        }
    }
}

enum MenuImages {
    private static var cache: [String: NSImage] = [:]
    /// The room after a pop-up item's image, so its closed title sits as far from it as a menu's do.
    static let pickerGap: CGFloat = 5

    /// `template`: drawn in the menu's text color (a symbol), not its own colors (a badge).
    static func image(key: String, template: Bool = false, _ content: () -> some View) -> NSImage {
        if let image = cache[key] { return image }
        let renderer = ImageRenderer(content: content())
        renderer.scale = 2
        guard let image = renderer.nsImage else { return NSImage() }
        image.isTemplate = template
        cache[key] = image
        return image
    }
}
