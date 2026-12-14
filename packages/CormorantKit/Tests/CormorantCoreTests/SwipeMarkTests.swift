import CoreGraphics
import Testing
@testable import CormorantCore

@Suite struct SwipeMarkTests {
    private let width: CGFloat = 1000
    private let size: CGFloat = 60

    private func back(_ progress: CGFloat, closes: Bool = false) -> SwipeMark {
        SwipeMark(direction: .back, closes: closes, progress: progress, commit: 0.25, width: width,
                  movingEdge: width * progress, size: size)
    }

    private func forward(_ progress: CGFloat) -> SwipeMark {
        SwipeMark(direction: .forward, closes: false, progress: progress, commit: 0.25, width: width,
                  movingEdge: width * (1 - progress), size: size)
    }

    @Test func hiddenBeforeTheSwipeMoves() {
        let mark = back(0)
        #expect(mark.fill == 0 && mark.glyph == 0)
        #expect(!mark.isArmed)
    }

    @Test func backPeeksInFromTheLeftThenRidesBesideThePage() {
        // Barely moved: the page's edge is 5 in, so the circle peeks in from the side instead.
        let early = back(0.005)
        #expect(early.centerX + size / 2 < size / 2)
        #expect(early.centerX > -size / 2)
        // Well along: just left of the page's edge, in the gap it opened.
        let along = back(0.4)
        #expect(along.centerX + size / 2 + SwipeMark.gap == 400)
    }

    @Test func forwardPeeksInFromTheRightThenRidesOnTheIncomingPage() {
        let early = forward(0.005)
        #expect(early.centerX - size / 2 > width - size / 2)
        #expect(early.centerX - size / 2 < width)
        // On the page coming in, just past its leading edge.
        let along = forward(0.4)
        #expect(along.centerX - size / 2 - SwipeMark.gap == 600)
    }

    @Test func fillsInAsItNearsTheCommitPoint() {
        let marks = [0.05, 0.1, 0.2].map { back($0) }
        #expect(marks[0].fill < marks[1].fill && marks[1].fill < marks[2].fill)
        #expect(marks[0].glyph < marks[1].glyph && marks[1].glyph < marks[2].glyph)
        #expect(marks.allSatisfy { !$0.isArmed && $0.fill < 0.92 })
        let armed = back(0.25)
        #expect(armed.isArmed)
        #expect(armed.fill == 0.92 && armed.glyph == 1)
    }

    @Test func aCloseIsAnXFromTheStart() {
        #expect(back(0.01, closes: true).symbol == .close)
        #expect(back(0.2, closes: true).symbol == .close)
        #expect(!back(0.2, closes: true).isArmed)
        #expect(back(0.6, closes: true).symbol == .close)
        // Only a close does.
        #expect(back(0.6).symbol == .backArrow)
        #expect(forward(0.6).symbol == .forwardArrow)
    }

    @Test func progressOutsideZeroToOneIsClamped() {
        #expect(back(-0.2) == back(0))
        let past = back(1.4, closes: true)
        let end = back(1, closes: true)
        #expect(past.symbol == .close)
        #expect(past.isArmed)
        #expect(past.fill == end.fill && past.glyph == end.glyph)
        let pastForward = forward(1.4)
        #expect(pastForward.isArmed && pastForward.fill == forward(1).fill)
    }

    // A page 800 tall, 50 under the status bar at the top, the bar over its last 100.
    private func y(finger: CGFloat) -> CGFloat {
        SwipeMark.y(finger: finger, clearance: 50, top: 50, bottom: 700, size: 54)
    }

    @Test func sitsAboveTheFingerClearOfTheThumb() {
        #expect(y(finger: 400) == 350)
        #expect(y(finger: 154) == 104)
    }

    @Test func goesBelowTheFingerWhereThereIsNoRoomAbove() {
        #expect(y(finger: 140) == 190)
        #expect(y(finger: 20) == 104)
    }

    @Test func staysClearOfTheBarAtTheBottom() {
        #expect(y(finger: 780) == 646)
        #expect(y(finger: 690) == 640)
    }

    @Test func aPageTooShortForItKeepsItUnderTheStatusBar() {
        #expect(SwipeMark.y(finger: 60, clearance: 50, top: 50, bottom: 120, size: 54) == 104)
    }
}
