import XCTest
@testable import VocalFlow

/// The landing page's panda: where `PandaClimbPath` puts it for a scroll position, and how
/// `PandaClimb` moves it from frame to frame.
final class LandingPandaTests: XCTestCase {
    /// A narrow window's strip, a laptop's margin, a wide screen's margin.
    private let columns = [CGSize(width: 190, height: 560), CGSize(width: 246, height: 900),
                           CGSize(width: 300, height: 1200)]
    private let frame = 1.0 / 60
    private let pageLength: CGFloat = 5000

    // MARK: - Path

    func testAtTheTopItSitsAtTheFootOfTheStalk() {
        for column in columns {
            let path = PandaClimbPath(column: column)
            let size = PandaClimbPath.pandaSize
            XCTAssertEqual(path.origin(offset: 0, maxOffset: pageLength).x, path.rest.x)
            XCTAssertEqual(path.rest.y + size.height, column.height - 8, "on the ground")
            XCTAssertLessThan(path.rest.x + size.width / 2, path.stalkX, "left of the stalk")
            XCTAssertGreaterThan(path.rest.x + size.width, path.stalkX, "a paw on it")
        }
    }

    func testItStepsOntoTheStalkThenClimbsToTheTopByTheEndOfThePage() {
        let path = PandaClimbPath(column: columns[1])
        let onStalk = path.origin(offset: PandaClimbPath.stepOn, maxOffset: pageLength)
        XCTAssertEqual(onStalk.x + PandaClimbPath.pandaSize.width / 2, path.stalkX, accuracy: 0.01)
        let end = path.origin(offset: pageLength, maxOffset: pageLength)
        XCTAssertEqual(end.y, PandaClimbPath.top, accuracy: 0.01)
        // Past the end (overscroll) it stays put.
        XCTAssertEqual(path.origin(offset: pageLength + 300, maxOffset: pageLength), end)
    }

    func testItStaysInItsColumnAndBelowTheHeader() {
        for column in columns {
            let path = PandaClimbPath(column: column)
            for offset in stride(from: CGFloat(0), through: pageLength, by: 10) {
                let p = path.origin(offset: offset, maxOffset: pageLength)
                XCTAssertGreaterThanOrEqual(p.x, 0, "\(column) at \(offset)")
                XCTAssertLessThanOrEqual(p.x + PandaClimbPath.pandaSize.width, column.width, "\(column) at \(offset)")
                XCTAssertGreaterThanOrEqual(p.y, LandingView.headerHeight, "\(column) at \(offset)")
                XCTAssertLessThanOrEqual(p.y + PandaClimbPath.pandaSize.height, column.height, "\(column) at \(offset)")
            }
        }
    }

    func testScrollingDownOnlyEverTakesItUp() {
        let path = PandaClimbPath(column: columns[1])
        var last = path.origin(offset: 0, maxOffset: pageLength).y
        for offset in stride(from: CGFloat(1), through: pageLength, by: 1) {
            let y = path.origin(offset: offset, maxOffset: pageLength).y
            XCTAssertLessThanOrEqual(y, last, "at \(offset)")
            last = y
        }
    }

    // MARK: - Motion

    @discardableResult
    private func climb(_ panda: PandaClimb, _ path: PandaClimbPath, from start: inout Double,
                       offsets: [CGFloat], still: Bool = false) -> [PandaPose] {
        var poses: [PandaPose] = []
        for offset in offsets {
            poses.append(panda.pose(at: start, offset: offset, maxOffset: pageLength, path: path, still: still))
            start += frame
        }
        return poses
    }

    func testItChangesGripAsItClimbsAndKeepsStillWhenThePageDoes() {
        let panda = PandaClimb(), path = PandaClimbPath(column: columns[1])
        var t = 0.0
        let going = climb(panda, path, from: &t, offsets: stride(from: 0, through: 3000, by: 15).map { CGFloat($0) })
        XCTAssertFalse(going.last!.sitting)
        XCTAssertEqual(Set(going.filter { !$0.sitting }.map(\.stride)), [0, 1], "both grips used")
        XCTAssertEqual(going.last!.bubble, 0)
        // The page stops: after it catches up, the panda holds the same grip.
        let resting = climb(panda, path, from: &t, offsets: Array(repeating: 3000, count: 120))
        let settled = resting.suffix(30)
        XCTAssertEqual(Set(settled.map(\.stride)).count, 1)
        XCTAssertTrue(settled.allSatisfy { $0.origin == settled.first!.origin })
    }

    func testBackAtTheTopItSitsDownAgainWithItsBubble() {
        let panda = PandaClimb(), path = PandaClimbPath(column: columns[1])
        var t = 0.0
        climb(panda, path, from: &t, offsets: stride(from: 0, through: 2000, by: 20).map { CGFloat($0) })
        let back = climb(panda, path, from: &t, offsets: Array(repeating: 0, count: 120)).last!
        XCTAssertTrue(back.sitting)
        XCTAssertEqual(back.origin, path.rest)
        XCTAssertEqual(back.bubble, 1)
    }

    func testWithReduceMotionItStaysSitting() {
        let panda = PandaClimb(), path = PandaClimbPath(column: columns[1])
        var t = 0.0
        let pose = climb(panda, path, from: &t, offsets: stride(from: 0, through: 2000, by: 20).map { CGFloat($0) },
                         still: true).last!
        XCTAssertTrue(pose.sitting)
        XCTAssertEqual(pose.origin, path.rest)
        XCTAssertFalse(pose.blink)
        XCTAssertEqual(pose.bubble, 1)
    }
}
