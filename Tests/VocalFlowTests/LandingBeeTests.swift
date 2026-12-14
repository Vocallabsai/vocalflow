import XCTest
@testable import VocalFlow

/// The landing page's pixel bee: where `BeeFlightPath` puts it for a scroll position, and how
/// `BeeFlight` moves it from frame to frame.
final class LandingBeeTests: XCTestCase {
    /// A narrow window's strip, a laptop's margin, a wide screen's margin.
    private let columns = [CGSize(width: 170, height: 560), CGSize(width: 246, height: 900),
                           CGSize(width: 340, height: 1200)]
    private let frame = 1.0 / 60

    // MARK: - Path

    func testAtTheTopItSitsOnItsFlower() {
        for column in columns {
            let path = BeeFlightPath(column: column)
            let bee = BeeFlightPath.beeSize, flower = path.flowerOrigin
            XCTAssertEqual(path.origin(at: 0), path.rest)
            XCTAssertEqual(path.rest.y + bee.height, flower.y + 2 * BeeFlightPath.cell, "bottom on the petals")
            XCTAssertLessThan(path.rest.x, flower.x)
            XCTAssertGreaterThan(path.rest.x + bee.width, flower.x + BeeFlightPath.flowerSize.width)
        }
    }

    func testItLiftsOffAsThePageScrolls() {
        let path = BeeFlightPath(column: columns[1])
        XCTAssertLessThan(path.origin(at: 40).y, path.rest.y)
        XCTAssertLessThan(path.origin(at: BeeFlightPath.takeOff).y, path.rest.y - 150)
    }

    func testItStaysInsideItsColumnAndBelowTheHeader() {
        for column in columns {
            let path = BeeFlightPath(column: column)
            for offset in stride(from: CGFloat(0), through: 9000, by: 5) {
                let p = path.origin(at: offset)
                XCTAssertGreaterThanOrEqual(p.x, 0, "\(column) at \(offset)")
                XCTAssertLessThanOrEqual(p.x + BeeFlightPath.beeSize.width, column.width, "\(column) at \(offset)")
                XCTAssertGreaterThanOrEqual(p.y, LandingView.headerHeight, "\(column) at \(offset)")
                XCTAssertLessThanOrEqual(p.y + BeeFlightPath.beeSize.height, column.height, "\(column) at \(offset)")
            }
        }
    }

    /// No jumps: a point of scrolling moves it a few points at most (most while it lifts off).
    func testItMovesWithoutJumping() {
        for column in columns {
            let path = BeeFlightPath(column: column)
            var last = path.origin(at: 0)
            for offset in stride(from: CGFloat(1), through: 6000, by: 1) {
                let p = path.origin(at: offset)
                XCTAssertLessThan(hypot(p.x - last.x, p.y - last.y), 4, "\(column) at \(offset)")
                last = p
            }
        }
    }

    // MARK: - Motion

    /// Feeds the model one scroll position per frame and returns the last pose.
    @discardableResult
    private func fly(_ flight: BeeFlight, _ path: BeeFlightPath, from start: inout Double,
                     offsets: [CGFloat], still: Bool = false) -> BeePose {
        var pose: BeePose!
        for offset in offsets {
            pose = flight.pose(at: start, offset: offset, path: path, hovering: false, still: still)
            start += frame
        }
        return pose
    }

    func testItFacesTheWayItFlies() {
        let flight = BeeFlight(), path = BeeFlightPath(column: columns[1])
        var t = 0.0
        // Around 1508 pt (one full loop) the path heads right while the page goes down.
        fly(flight, path, from: &t, offsets: Array(repeating: 1440, count: 90))
        let down = fly(flight, path, from: &t, offsets: stride(from: 1440, through: 1580, by: 2).map { CGFloat($0) })
        XCTAssertTrue(down.facingRight)
        let up = fly(flight, path, from: &t, offsets: stride(from: 1580, through: 1440, by: -2).map { CGFloat($0) })
        XCTAssertFalse(up.facingRight)
    }

    func testItHidesTheBubbleAndLeavesATrailInFlight() {
        let flight = BeeFlight(), path = BeeFlightPath(column: columns[1])
        var t = 0.0
        let flying = fly(flight, path, from: &t, offsets: stride(from: 0, through: 700, by: 10).map { CGFloat($0) })
        XCTAssertEqual(flying.bubble, 0)
        XCTAssertFalse(flying.trail.isEmpty)
        // Hovering in one place, the trail fades away.
        let hovering = fly(flight, path, from: &t, offsets: Array(repeating: 700, count: 90))
        XCTAssertTrue(hovering.trail.isEmpty)
    }

    func testBackAtTheTopItLandsOnTheFlowerFacingThePage() {
        let flight = BeeFlight(), path = BeeFlightPath(column: columns[1])
        var t = 0.0
        fly(flight, path, from: &t, offsets: stride(from: 0, through: 900, by: 15).map { CGFloat($0) })
        let landed = fly(flight, path, from: &t, offsets: Array(repeating: 0, count: 120))
        XCTAssertEqual(landed.bee, path.rest)
        XCTAssertFalse(landed.facingRight)
        XCTAssertEqual(landed.bubble, 1)
        XCTAssertTrue(landed.trail.isEmpty)
    }

    func testWithReduceMotionItStaysOnTheFlower() {
        let flight = BeeFlight(), path = BeeFlightPath(column: columns[1])
        var t = 0.0
        let pose = fly(flight, path, from: &t, offsets: stride(from: 0, through: 900, by: 15).map { CGFloat($0) },
                       still: true)
        XCTAssertEqual(pose.bee, path.rest)
        XCTAssertEqual(pose.wings, .up)
        XCTAssertFalse(pose.blink)
        XCTAssertEqual(pose.bubble, 1)
        XCTAssertTrue(pose.trail.isEmpty)
    }
}
