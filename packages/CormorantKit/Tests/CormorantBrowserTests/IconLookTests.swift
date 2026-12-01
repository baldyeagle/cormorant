import CormorantCore
import CoreGraphics
import Foundation
import Testing
@testable import CormorantBrowser

/// An icon's colours for its pinned tile, and which icons dark mode draws white.
@Suite("Icon look")
struct IconLookTests {
    @Test func aTwoColourIconGivesEachSideItsOwnColour() throws {
        // Red on the left half, blue on the right.
        let image = Self.icon { context, side in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side / 2, height: side))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: side / 2, y: 0, width: side / 2, height: side))
        }
        let colors = try #require(IconLook(image: image).colors)
        #expect(colors.count == 9)
        for row in 0..<3 {
            let left = colors[row * 3], middle = colors[row * 3 + 1], right = colors[row * 3 + 2]
            #expect(left.red > 0.7 && left.blue < 0.3)
            #expect(right.blue > 0.7 && right.red < 0.3)
            #expect(abs(middle.red - middle.blue) < 0.1)
        }
    }

    @Test func theTopRowIsTheTopOfTheIcon() throws {
        // Green across the top third, as drawn; yellow below.
        let image = Self.icon { context, side in
            context.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(CGColor(srgbRed: 0, green: 0.6, blue: 0.2, alpha: 1))
            // CoreGraphics' origin is the bottom left.
            context.fill(CGRect(x: 0, y: side * 2 / 3, width: side, height: side / 3))
        }
        let colors = try #require(IconLook(image: image).colors)
        #expect(colors[1].red < 0.4)
        #expect(colors[7].red > 0.9)
    }

    @Test func anEmptyCornerTakesItsNeighboursColour() throws {
        // An orange disc: its corners are transparent, and come out orange, not grey or black.
        let image = Self.icon { context, side in
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.4, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let colors = try #require(IconLook(image: image).colors)
        for color in colors {
            #expect(color.distance(to: RGBColor(red: 0.95, green: 0.4, blue: 0.1)) < 0.03)
        }
    }

    @Test func greyIconsGetNoColour() {
        let blackSquareWithWhiteLines = Self.icon { context, side in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: side / 2, width: side, height: side / 8))
        }
        #expect(IconLook(image: blackSquareWithWhiteLines).colors == nil)
        #expect(IconLook(image: Self.darkDisc).colors == nil)
    }

    @Test func aDarkMarkOnNothingIsADarkGlyph() {
        #expect(IconLook(image: Self.darkDisc).isDarkGlyph)
    }

    /// Those already show on a dark surface: a dark tile with a light mark, a coloured mark, an icon
    /// filling its square.
    @Test func iconsThatShowOnDarkAreNotDarkGlyphs() {
        let blackDiscWithWhiteMark = Self.icon { context, side in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
        }
        let orangeDisc = Self.icon { context, side in
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.4, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let blackSquare = Self.icon { context, side in
            context.setFillColor(CGColor(gray: 0.1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        #expect(!IconLook(image: blackDiscWithWhiteMark).isDarkGlyph)
        #expect(!IconLook(image: orangeDisc).isDarkGlyph)
        #expect(!IconLook(image: blackSquare).isDarkGlyph)
    }

    /// Drawn white, the detail would be lost in a white blob.
    @Test func aDarkMarkWithALightOrColouredDetailIsNoGlyph() {
        let withThinWhiteBar = Self.icon { context, side in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: side * 0.47, y: side / 4, width: side * 0.06, height: side / 2))
        }
        let withRedDot = Self.icon { context, side in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fillEllipse(in: CGRect(x: side * 0.4, y: side * 0.4, width: side * 0.2, height: side * 0.2))
        }
        #expect(!IconLook(image: withThinWhiteBar).isDarkGlyph)
        #expect(!IconLook(image: withRedDot).isDarkGlyph)
    }

    /// A navy mark is dark too: drawn white, with a white border, so it has no colours of its own.
    @Test func aDarkColouredMarkIsAGlyphWithNoColours() {
        let navyDisc = Self.icon { context, side in
            context.setFillColor(CGColor(srgbRed: 0x1A / 255, green: 0x23 / 255, blue: 0x7E / 255, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let look = IconLook(image: navyDisc)
        #expect(look.isDarkGlyph)
        #expect(look.colors == nil)
    }

    /// A 16 px favicon.ico, read at 24 px, has wide soft edges.
    @Test func aSmallDarkMarkIsStillAGlyph() {
        for side in [16, 24, 32] {
            let disc = Self.icon(side: side) { context, side in
                context.setFillColor(CGColor(srgbRed: 0x24 / 255, green: 0x29 / 255, blue: 0x2E / 255, alpha: 1))
                context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
            }
            #expect(IconLook(image: disc).isDarkGlyph, "\(side) px")
        }
    }

    /// The logo's colour, not the white it sits on.
    @Test func aColouredLogoOnWhiteGivesTheLogosColour() throws {
        let redDiscOnWhite = Self.icon { context, side in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
        }
        let colors = try #require(IconLook(image: redDiscOnWhite).colors)
        for color in colors {
            #expect(color.red > 0.8 && color.green < 0.45, "\(color)")
        }
    }

    @Test func borderColoursStayVisibleOnTheSurface() {
        let nearWhite = RGBColor(red: 1, green: 0.92, blue: 0.92)
        let nearBlack = RGBColor(red: 0.1, green: 0.05, blue: 0)
        let orange = RGBColor(red: 0.95, green: 0.5, blue: 0.13)
        let look = IconLook(colors: Array(repeating: nearWhite, count: 4) + [orange] + Array(repeating: nearBlack, count: 4),
                            isDarkGlyph: false)
        let light = look.borderColors(dark: false) ?? []
        let dark = look.borderColors(dark: true) ?? []
        #expect(light.count == 9 && dark.count == 9)
        #expect(light.allSatisfy { $0.relativeLuminance <= IconLook.lightModeMaximumLuminance })
        #expect(dark.allSatisfy { $0.relativeLuminance >= IconLook.darkModeMinimumLuminance })
        // Already far enough from both: left alone.
        #expect(light[4] == orange && dark[4] == orange)
        #expect(IconLook(colors: nil, isDarkGlyph: true).borderColors(dark: true) == nil)
    }

    @Test func anEmptyIconHasNoColourAndIsNoGlyph() {
        let look = IconLook(image: Self.icon { _, _ in })
        #expect(look.colors == nil)
        #expect(!look.isDarkGlyph)
    }

    /// GitHub's icon, near enough: a #24292E disc on transparency.
    static let darkDisc = icon { context, side in
        context.setFillColor(CGColor(srgbRed: 0x24 / 255, green: 0x29 / 255, blue: 0x2E / 255, alpha: 1))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
    }

    static func icon(side: Int = 48, _ draw: (CGContext, CGFloat) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context, CGFloat(side))
        return context.makeImage()!
    }
}
