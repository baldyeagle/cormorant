import CoreGraphics
import CormorantCore
import SwiftUI

/// What a site's icon says about drawing it and what's around it: its colours across its face, for
/// the border and tint of the pinned tile on screen (as Arc's are), and whether it's a dark mark with
/// nothing behind it, which dark mode draws white so it doesn't vanish into a dark surface.
nonisolated public struct IconLook: Equatable, Sendable {
    /// The icon's colours at a 3×3 grid of points, row by row from the top left (the top as drawn):
    /// each a blurred average of the colour around it, transparent pixels left out, so an empty
    /// corner takes its neighbours' colour, and coloured pixels counting for more than white, black
    /// and grey ones, so a red logo on a white square gives red, not pink. Nil when the icon has next
    /// to no colour (black, white, grey), whose tile stays plain, and for a dark glyph, drawn white.
    public let colors: [CormorantCore.RGBColor]?
    /// A dark mark with nothing behind it (GitHub's, Apple's): over 15% of it uncovered, and all but
    /// a sliver of the rest dark (a light detail inside would be lost when it's drawn white).
    public let isDarkGlyph: Bool

    public init(colors: [CormorantCore.RGBColor]?, isDarkGlyph: Bool) {
        self.colors = colors
        self.isDarkGlyph = isDarkGlyph
    }

    /// The grid of `colors`, as points 0...1 from the top left.
    public static let gridSize = 3

    /// The icon is read at this size: enough for a blurred average, and cheap to do on the main actor.
    static let side = 24
    /// Below this spread between a colour's strongest and weakest channel, at every point, the icon
    /// counts as grey.
    static let minimumColorfulness = 0.2
    /// What a pixel with no colour (white, black, grey: its channels within `greyPixelSpread` of each
    /// other) counts for in `colors`, against 1 for one with: a coloured logo outweighs what it sits on.
    static let greyWeight = 0.05
    static let greyPixelSpread = 0.15
    static let glyphMinimumClear = 0.15
    static let glyphMinimumDark = 0.98
    /// WCAG relative luminance under which a pixel counts as dark (#24292E is 0.02, mid-grey 0.22).
    static let darkLuminance = 0.1

    public init(image: CGImage) {
        let n = Self.side
        guard image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            self.init(colors: nil, isDarkGlyph: false)
            return
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = context.data else {
            self.init(colors: nil, isDarkGlyph: false)
            return
        }
        // Premultiplied RGBA, the first row the top of the image.
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: n * n * 4)
        let isDarkGlyph = Self.isDarkGlyph(pixels, side: n)
        self.init(colors: isDarkGlyph ? nil : Self.colors(pixels, side: n), isDarkGlyph: isDarkGlyph)
    }

    /// `colors` for a border or ring round the tile, kept far enough from the surface to show: in dark
    /// mode lifted toward white until they're light enough, in light mode taken toward black until
    /// they're dark enough. An icon whose colours sit on white or black (a red logo on a white square)
    /// would otherwise ring its tile in near-white on a light surface.
    public func borderColors(dark: Bool) -> [CormorantCore.RGBColor]? {
        colors?.map { Self.visible($0, dark: dark) }
    }

    /// WCAG relative luminance a border colour is kept above in dark mode (about 4:1 on #1C1C1E) and
    /// below in light mode (about 2:1 on #F2F2F7).
    static let darkModeMinimumLuminance = 0.2
    static let lightModeMaximumLuminance = 0.45

    static func visible(_ color: CormorantCore.RGBColor, dark: Bool) -> CormorantCore.RGBColor {
        let target: CormorantCore.RGBColor = dark ? .white : CormorantCore.RGBColor(red: 0, green: 0, blue: 0)
        func ok(_ c: CormorantCore.RGBColor) -> Bool {
            dark ? c.relativeLuminance >= darkModeMinimumLuminance : c.relativeLuminance <= lightModeMaximumLuminance
        }
        var mixed = color
        var amount = 0.0
        while !ok(mixed), amount < 1 {
            amount = min(1, amount + 0.05)
            mixed = CormorantCore.RGBColor(red: color.red + (target.red - color.red) * amount,
                                           green: color.green + (target.green - color.green) * amount,
                                           blue: color.blue + (target.blue - color.blue) * amount)
        }
        return mixed
    }

    private static func colors(_ pixels: UnsafeBufferPointer<UInt8>, side n: Int) -> [CormorantCore.RGBColor]? {
        let grid = gridSize
        // Wide enough that a point's average reaches the next point's area.
        let sigma = Double(n) / 4
        var colors: [CormorantCore.RGBColor] = []
        var colorfulness = 0.0
        for row in 0..<grid {
            for column in 0..<grid {
                let cx = (Double(column) + 0.5) / Double(grid) * Double(n)
                let cy = (Double(row) + 0.5) / Double(grid) * Double(n)
                var red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0
                for y in 0..<n {
                    for x in 0..<n {
                        let i = (y * n + x) * 4
                        let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                        let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
                        let a = Double(pixels[i + 3])
                        // Premultiplied, so the spread over alpha is the colour's own.
                        let isGrey = a == 0 || (max(r, g, b) - min(r, g, b)) / a < greyPixelSpread
                        let weight = exp(-(dx * dx + dy * dy) / (2 * sigma * sigma)) * (isGrey ? greyWeight : 1)
                        red += weight * Double(pixels[i])
                        green += weight * Double(pixels[i + 1])
                        blue += weight * Double(pixels[i + 2])
                        alpha += weight * Double(pixels[i + 3])
                    }
                }
                // Nothing drawn anywhere near: the icon is all but empty.
                guard alpha >= greyWeight else { return nil }
                // Premultiplied sums over the alpha sum: the colour of what's drawn, whatever its coverage.
                let color = CormorantCore.RGBColor(red: red / alpha, green: green / alpha, blue: blue / alpha)
                colorfulness = max(colorfulness, max(color.red, color.green, color.blue)
                    - min(color.red, color.green, color.blue))
                colors.append(color)
            }
        }
        return colorfulness < minimumColorfulness ? nil : colors
    }

    private static func isDarkGlyph(_ pixels: UnsafeBufferPointer<UInt8>, side n: Int) -> Bool {
        var clear = 0, solid = 0, dark = 0
        for i in stride(from: 0, to: n * n * 4, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            // Half covered or less counts as uncovered: a small icon read at 24 px has wide soft edges.
            guard alpha > 0.5 else {
                clear += 1
                continue
            }
            solid += 1
            let color = CormorantCore.RGBColor(red: Double(pixels[i]) / 255 / alpha, green: Double(pixels[i + 1]) / 255 / alpha,
                                 blue: Double(pixels[i + 2]) / 255 / alpha)
            if color.relativeLuminance < darkLuminance { dark += 1 }
        }
        return solid > 0 && Double(clear) / Double(n * n) > glyphMinimumClear
            && Double(dark) / Double(solid) >= glyphMinimumDark
    }
}

/// The light tint of an icon's colours behind the pinned tile on screen: lightened in dark mode,
/// where a tint goes muddy (orange to brown) otherwise.
public struct IconTint: View {
    let colors: [CormorantCore.RGBColor]
    @Environment(\.colorScheme) private var colorScheme

    public init(colors: [CormorantCore.RGBColor]) {
        self.colors = colors
    }

    public var body: some View {
        let dark = colorScheme == .dark
        IconColorsFill(colors: colors, lightened: dark ? 0.45 : 0)
            .opacity(dark ? 0.21 : 0.28)
    }
}

/// An icon's colours (`IconLook.colors`, or its `borderColors`) stretched across whatever this
/// fills, as a 3×3 mesh, for a pinned tile's border and tint.
public struct IconColorsFill: View {
    let colors: [CormorantCore.RGBColor]
    /// How far each colour is mixed toward white, 0...1: a tint on a dark surface goes muddy (orange
    /// to brown) unless it's lightened first.
    let lightened: Double

    public init(colors: [CormorantCore.RGBColor], lightened: Double = 0) {
        self.colors = colors
        self.lightened = lightened
    }

    public var body: some View {
        let grid = IconLook.gridSize
        let points = (0..<grid * grid).map { i -> SIMD2<Float> in
            SIMD2(Float(i % grid) / Float(grid - 1), Float(i / grid) / Float(grid - 1))
        }
        if colors.count == grid * grid {
            MeshGradient(width: grid, height: grid, points: points, colors: colors.map(color))
        }
    }

    private func color(_ rgb: CormorantCore.RGBColor) -> Color {
        func mix(_ c: Double) -> Double { c + (1 - c) * lightened }
        return Color(.sRGB, red: mix(rgb.red), green: mix(rgb.green), blue: mix(rgb.blue))
    }
}
