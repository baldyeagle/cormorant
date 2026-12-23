import CoreGraphics
import Foundation
import Testing
@testable import CormorantCore

@Suite struct PageCaptureLayoutTests {
    private let page = CGRect(x: 0, y: 0, width: 1000, height: 700)
    private let panel = CGSize(width: 150, height: 120)

    @Test func aPressThatBarelyMovesIsAClick() {
        let start = CGPoint(x: 100, y: 100)
        #expect(!PageCaptureLayout.isDrag(from: start, to: CGPoint(x: 102, y: 102)))
        #expect(PageCaptureLayout.isDrag(from: start, to: CGPoint(x: 104, y: 100)))
    }

    @Test func selectionGoesEitherWayRoundOnWholePoints() {
        let forward = PageCaptureLayout.selection(from: CGPoint(x: 10.4, y: 20.6), to: CGPoint(x: 110.2, y: 70.5), within: page)
        let backward = PageCaptureLayout.selection(from: CGPoint(x: 110.2, y: 70.5), to: CGPoint(x: 10.4, y: 20.6), within: page)
        #expect(forward == CGRect(x: 10, y: 21, width: 100, height: 50))
        #expect(backward == forward)
    }

    @Test func selectionStaysInsideThePageItBeganIn() {
        let pane = CGRect(x: 500, y: 0, width: 500, height: 700)
        let dragged = PageCaptureLayout.selection(from: CGPoint(x: 600, y: 100), to: CGPoint(x: 300, y: 900), within: pane)
        #expect(dragged == CGRect(x: 500, y: 100, width: 100, height: 600))
    }

    @Test func selectionNeverLeavesAPageOnAHalfPoint() {
        let pane = CGRect(x: 500.5, y: 0, width: 499.5, height: 700)
        let dragged = PageCaptureLayout.selection(from: CGPoint(x: 600, y: 100), to: CGPoint(x: 0, y: 200), within: pane)
        #expect(pane.contains(dragged) && dragged.maxX == 600 && dragged.minX <= 501)
        let edge = PageCaptureLayout.selection(from: CGPoint(x: 400, y: 50), to: CGPoint(x: 0, y: 60), within: pane)
        #expect(!edge.isNull && pane.contains(edge.origin))
    }

    // Two panes side by side under 30-point bars, with an 8-point gap.
    private let split = CGRect(x: 0, y: 0, width: 1000, height: 700)
    private let panes = [PageCaptureLayout.Page(frame: CGRect(x: 0, y: 30, width: 496, height: 670), isLoaded: true),
                         PageCaptureLayout.Page(frame: CGRect(x: 504, y: 30, width: 496, height: 670), isLoaded: true)]

    @Test func inASplitTheDragCanGoAcrossEveryPane() {
        // From a page, from a bar, from the gap: the whole split either way.
        for start in [CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 10), CGPoint(x: 500, y: 300)] {
            #expect(PageCaptureLayout.dragArea(at: start, pages: panes, isSplit: true, bounds: split) == split)
        }
        let across = PageCaptureLayout.selection(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 900, y: 400),
                                                 within: PageCaptureLayout.dragArea(at: CGPoint(x: 100, y: 100), pages: panes,
                                                                                    isSplit: true, bounds: split)!)
        #expect(across == CGRect(x: 100, y: 100, width: 800, height: 300))
        // Across the divider, it's no one page's: pictured as the split is drawn.
        #expect(PageCaptureLayout.page(containing: across, among: panes) == nil)
    }

    @Test func aSelectionInsideOnePaneIsThatPagesOwn() {
        #expect(PageCaptureLayout.page(containing: CGRect(x: 600, y: 100, width: 100, height: 100), among: panes) == 1)
        // Taking in the pane's bar: not the page's, the split's.
        #expect(PageCaptureLayout.page(containing: CGRect(x: 600, y: 20, width: 100, height: 100), among: panes) == nil)
        // A blank pane has no page of its own to picture.
        let blank = [panes[0], PageCaptureLayout.Page(frame: panes[1].frame, isLoaded: false)]
        #expect(PageCaptureLayout.page(containing: CGRect(x: 600, y: 100, width: 100, height: 100), among: blank) == nil)
    }

    @Test func withoutASplitTheDragStaysOnThePage() {
        let one = [PageCaptureLayout.Page(frame: page, isLoaded: true)]
        #expect(PageCaptureLayout.dragArea(at: CGPoint(x: 10, y: 10), pages: one, isSplit: false, bounds: page) == page)
        #expect(PageCaptureLayout.dragArea(at: CGPoint(x: 10, y: 10), pages: [PageCaptureLayout.Page(frame: page, isLoaded: false)],
                                           isSplit: false, bounds: page) == nil)
        // A split of blank panes has nothing to capture.
        let blanks = panes.map { PageCaptureLayout.Page(frame: $0.frame, isLoaded: false) }
        #expect(PageCaptureLayout.dragArea(at: CGPoint(x: 100, y: 100), pages: blanks, isSplit: true, bounds: split) == nil)
    }

    @Test func aSlimSelectionIsntKept() {
        #expect(!PageCaptureLayout.isWorthKeeping(CGRect(x: 0, y: 0, width: 300, height: 3)))
        #expect(PageCaptureLayout.isWorthKeeping(CGRect(x: 0, y: 0, width: 4, height: 4)))
    }

    @Test func panelGoesRightOfThePictureWhenThereIsRoom() {
        let picture = CGRect(x: 40, y: 90, width: 400, height: 180)
        let frame = PageCaptureLayout.panelFrame(beside: picture, size: panel, in: page)
        #expect(frame == CGRect(x: 450, y: 90, width: 150, height: 120))
    }

    @Test func panelGoesLeftWhenTheRightIsFull() {
        let picture = CGRect(x: 400, y: 90, width: 560, height: 180)
        let frame = PageCaptureLayout.panelFrame(beside: picture, size: panel, in: page)
        #expect(frame.maxX == picture.minX - PageCaptureLayout.gap)
        #expect(frame.minY == picture.minY)
    }

    @Test func panelGoesInsideAPictureAsWideAsThePage() {
        let picture = CGRect(x: 0, y: 0, width: 1000, height: 400)
        let frame = PageCaptureLayout.panelFrame(beside: picture, size: panel, in: page)
        #expect(frame.maxX == 1000 - PageCaptureLayout.gap)
        #expect(frame.minY == PageCaptureLayout.gap)
        #expect(page.contains(frame))
    }

    @Test func panelStaysOnThePageForAPictureAtTheBottom() {
        let picture = CGRect(x: 40, y: 650, width: 200, height: 50)
        let frame = PageCaptureLayout.panelFrame(beside: picture, size: panel, in: page)
        #expect(frame.maxY == page.maxY - PageCaptureLayout.gap)
        #expect(frame.minX == picture.maxX + PageCaptureLayout.gap)
    }

    @Test func fileNameIsLikeAScreenshots() {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) = (2026, 12, 22, 9, 4, 3)
        let utc = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let date = calendar.date(from: parts)!
        #expect(PageCaptureLayout.fileName(at: date, timeZone: utc) == "Capture 2026-12-22 at 09.04.03.png")
    }
}
