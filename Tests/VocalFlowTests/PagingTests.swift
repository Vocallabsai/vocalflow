import XCTest
@testable import VocalFlow

/// The meetings list's pages.
final class PagingTests: XCTestCase {
    func testPagesOfTen() {
        let items = Array(1...23)
        let first = Paging.page(items, index: 0, size: 10)
        XCTAssertEqual(first.items, Array(1...10))
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(Paging.page(items, index: 2, size: 10).items, [21, 22, 23])
    }

    /// A page past the end (notes were deleted) shows the last page instead of nothing.
    func testOutOfRangeIsClamped() {
        let items = Array(1...12)
        let page = Paging.page(items, index: 5, size: 10)
        XCTAssertEqual(page.index, 1)
        XCTAssertEqual(page.items, [11, 12])
        XCTAssertEqual(Paging.page(items, index: -3, size: 10).index, 0)
    }

    func testAnEmptyListIsOnePage() {
        let page = Paging.page([Int](), index: 0, size: 10)
        XCTAssertEqual(page.count, 1)
        XCTAssertTrue(page.items.isEmpty)
    }
}
