import XCTest
@testable import NyoraApp

final class MangaDetailLayoutTests: XCTestCase {
    func testWideCoverLeavesMostOfDefaultHeightForMetadata() {
        let width = MangaDetailLayout.wideCoverWidth(
            availableWidth: 300,
            availableHeight: 700
        )

        XCTAssertEqual(width, 180)
    }
}
