import XCTest
@testable import NyoraApp

final class HelperMangaSourceRefTests: XCTestCase {
    func testScriptDataDrivenIdentityPassesThrough() {
        let source = HelperMangaSourceRef(
            type: "app.nyora.domain.manga.MangaSource.Script",
            name: "data:porncomic18"
        )

        XCTAssertEqual(
            source.resolvedOpenableID(availableSourceIDs: ["data:porncomic18", "data:other"]),
            "data:porncomic18"
        )
    }

    func testLegacyParserIdentityMapsToDataDrivenSourceCaseInsensitively() {
        let source = HelperMangaSourceRef(
            type: "app.nyora.domain.manga.MangaSource.Parser",
            name: "PORNCOMIC18"
        )

        XCTAssertEqual(
            source.resolvedOpenableID(availableSourceIDs: ["data:porncomic18", "data:other"]),
            "data:porncomic18"
        )
    }

    func testLegacyParserIdentityDoesNotGuessAcrossAmbiguousDataDrivenIDs() {
        let source = HelperMangaSourceRef(
            type: "app.nyora.domain.manga.MangaSource.Parser",
            name: "PORNCOMIC18"
        )

        XCTAssertNil(
            source.resolvedOpenableID(
                availableSourceIDs: ["data:porncomic18", "data:PORNCOMIC18"]
            )
        )
    }
}
