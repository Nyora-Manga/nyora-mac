import XCTest
@testable import NyoraApp

final class SourceCatalogueSettingsTests: XCTestCase {
    private enum CatalogueReloadError: LocalizedError {
        case unavailable

        var errorDescription: String? { "reload unavailable" }
    }

    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "SourceCatalogueSettingsTests")!
        testDefaults.removePersistentDomain(forName: "SourceCatalogueSettingsTests")
    }

    override func tearDown() {
        testDefaults.removePersistentDomain(forName: "SourceCatalogueSettingsTests")
        testDefaults = nil
        super.tearDown()
    }

    func testCatalogueURLDefaultsToThePublicDataDrivenCatalogue() {
        let settings = SourceCatalogueSettings(defaults: testDefaults)

        XCTAssertEqual(settings.url, SourceCatalogueSettings.defaultURL)
    }

    func testValidatedURLTrimsWhitespaceAroundHTTPSURL() {
        XCTAssertEqual(
            SourceCatalogueSettings.validatedURL("  https://example.com/catalogue.json \n"),
            "https://example.com/catalogue.json"
        )
    }

    func testValidatedURLRejectsNonHTTPSURL() {
        XCTAssertNil(SourceCatalogueSettings.validatedURL("http://example.com/catalogue.json"))
    }

    func testLegacyCuratedMigrationMapsUniqueParserIDsCaseInsensitively() {
        let result = SourceCatalogueSettings.legacyCuratedSourceMigration(
            storedIDs: ["parser:TSUNDOKU", "parser:MANGAKOINU", "data:porncomic18"],
            availableSourceIDs: ["data:tsundoku", "data:mangakoinu", "data:other"]
        )

        XCTAssertEqual(
            result,
            .replace(["data:tsundoku", "data:mangakoinu", "data:porncomic18"])
        )
    }

    func testLegacyCuratedMigrationPreservesKnownRenamedParserSelections() {
        let storedIDs: Set<String> = [
            "parser:MANGANELO_COM",
            "parser:HMANGABAT",
            "parser:MANGAFIRE_ESLA",
            "parser:MANGAFIRE_PTBR",
            "parser:MAID_ID",
            "parser:SHIRO_DOUJIN",
            "parser:KOMIKINDO_INFO",
            "parser:WEBTOONS_EN",
            "parser:ASURASCANS_US",
        ]
        let renamedDataIDs: Set<String> = [
            "data:manganelo",
            "data:mangabat",
            "data:MANGAFIRE_ES_LA",
            "data:MANGAFIRE_PT_BR",
            "data:maid-id",
            "data:shiro-doujin",
            "data:komikindo-info",
            "data:WEBTOONS",
            "data:asurascans",
        ]
        let unrelatedDataIDs = Set((0..<20).map { "data:unrelated_\($0)" })

        let result = SourceCatalogueSettings.legacyCuratedSourceMigration(
            storedIDs: storedIDs,
            availableSourceIDs: renamedDataIDs.union(unrelatedDataIDs)
        )

        XCTAssertEqual(result, .replace(renamedDataIDs))
    }

    func testLegacyDominatedSelectionResetsToAllWhenMostParserIDsCannotBeMapped() {
        let result = SourceCatalogueSettings.legacyCuratedSourceMigration(
            storedIDs: [
                "parser:KNOWN", "parser:MISSING_ONE", "parser:MISSING_TWO",
                "parser:MISSING_THREE", "data:porncomic18",
            ],
            availableSourceIDs: ["data:known", "data:other"]
        )

        XCTAssertEqual(result, .replace(nil))
    }

    func testCatalogSizedLegacySelectionRemainsAllSourcesAfterMigration() {
        let legacyIDs = Set((0..<960).map { "parser:SOURCE_\($0)" })
        let availableIDs = Set((0..<670).map { "data:source_\($0)" })

        let result = SourceCatalogueSettings.legacyCuratedSourceMigration(
            storedIDs: legacyIDs.union(["data:porncomic18"]),
            availableSourceIDs: availableIDs.union(["data:porncomic18"])
        )

        XCTAssertEqual(result, .replace(nil))
    }

    func testLegacyCuratedMigrationDoesNotGuessAcrossAmbiguousDataIDs() {
        let result = SourceCatalogueSettings.legacyCuratedSourceMigration(
            storedIDs: ["parser:MANGA"],
            availableSourceIDs: ["data:MANGA", "data:manga"]
        )

        XCTAssertEqual(result, .replace(nil))
    }

    func testLegacyCuratedMigrationLeavesModernSelectionUnchanged() {
        let result = SourceCatalogueSettings.legacyCuratedSourceMigration(
            storedIDs: ["data:tsundoku", "data:porncomic18"],
            availableSourceIDs: ["data:tsundoku", "data:porncomic18"]
        )

        XCTAssertEqual(result, .unchanged)
    }

    func testPersistedLegacyMigrationRunsOnlyOnce() {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        settings.persist(curatedSourceIDs: ["parser:TSUNDOKU", "data:porncomic18"])

        XCTAssertEqual(
            settings.migrateLegacyCuratedSources(
                availableSourceIDs: ["data:tsundoku", "data:other"]
            ),
            ["data:tsundoku", "data:porncomic18"]
        )

        settings.persist(curatedSourceIDs: ["parser:MANGAKOINU"])
        XCTAssertEqual(
            settings.migrateLegacyCuratedSources(availableSourceIDs: ["data:mangakoinu"]),
            ["parser:MANGAKOINU"]
        )
    }

    func testPersistedLegacyMigrationWaitsForDataDrivenSources() {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        settings.persist(curatedSourceIDs: ["parser:TSUNDOKU"])

        XCTAssertEqual(
            settings.migrateLegacyCuratedSources(availableSourceIDs: []),
            ["parser:TSUNDOKU"]
        )
        XCTAssertEqual(
            settings.migrateLegacyCuratedSources(
                availableSourceIDs: ["data:tsundoku", "data:other"]
            ),
            ["data:tsundoku"]
        )
    }

    @MainActor
    func testSourceBootstrapMirrorsNewlyMigratedLegacySubsetExactlyOnce() async {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        settings.persist(curatedSourceIDs: ["parser:TSUNDOKU", "data:porncomic18"])
        let availableSources = [
            source(id: "data:tsundoku"),
            source(id: "data:porncomic18"),
            source(id: "data:other"),
        ]
        var mirroredSelections: [[String]] = []
        let operations = SourceBootstrapOperations(
            fetch: { availableSources },
            setInstalled: { ids in
                mirroredSelections.append(ids)
                return availableSources
            }
        )
        let state = AppState(
            sourceCatalogueSettings: settings,
            sourceBootstrapOperations: operations
        )

        await state.bootstrapSources()
        await state.bootstrapSources()

        XCTAssertEqual(
            mirroredSelections,
            [["data:porncomic18", "data:tsundoku"]]
        )
        XCTAssertEqual(
            settings.curatedSourceIDs,
            ["data:porncomic18", "data:tsundoku"]
        )
        XCTAssertEqual(
            Set(state.sources.filter(\.isInstalled).map(\.id)),
            ["data:porncomic18", "data:tsundoku"]
        )
    }

    @MainActor
    func testSourceBootstrapDoesNotReplaceModernCuration() async {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        settings.persist(curatedSourceIDs: ["data:porncomic18"])
        let availableSources = [source(id: "data:porncomic18"), source(id: "data:other")]
        var mirroredSelections: [[String]] = []
        let state = AppState(
            sourceCatalogueSettings: settings,
            sourceBootstrapOperations: SourceBootstrapOperations(
                fetch: { availableSources },
                setInstalled: { ids in
                    mirroredSelections.append(ids)
                    return availableSources
                }
            )
        )

        await state.bootstrapSources()

        XCTAssertTrue(mirroredSelections.isEmpty)
        XCTAssertEqual(settings.curatedSourceIDs, ["data:porncomic18"])
    }

    @MainActor
    func testSourceBootstrapDoesNotReplaceMissingCuration() async {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        let availableSources = [source(id: "data:porncomic18"), source(id: "data:other")]
        var mirroredSelections: [[String]] = []
        let state = AppState(
            sourceCatalogueSettings: settings,
            sourceBootstrapOperations: SourceBootstrapOperations(
                fetch: { availableSources },
                setInstalled: { ids in
                    mirroredSelections.append(ids)
                    return availableSources
                }
            )
        )

        await state.bootstrapSources()

        XCTAssertTrue(mirroredSelections.isEmpty)
        XCTAssertNil(settings.curatedSourceIDs)
    }

    @MainActor
    func testSourceBootstrapDoesNotReplaceLegacyAllSourcesSelectionWithEmptySet() async {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        settings.persist(
            curatedSourceIDs: Set((0..<8).map { "parser:SOURCE_\($0)" })
        )
        let availableSources = (0..<10).map { source(id: "data:source_\($0)") }
        var mirroredSelections: [[String]] = []
        let state = AppState(
            sourceCatalogueSettings: settings,
            sourceBootstrapOperations: SourceBootstrapOperations(
                fetch: { availableSources },
                setInstalled: { ids in
                    mirroredSelections.append(ids)
                    return availableSources
                }
            )
        )

        await state.bootstrapSources()

        XCTAssertTrue(mirroredSelections.isEmpty)
        XCTAssertNil(settings.curatedSourceIDs)
    }

    @MainActor
    func testInvalidCatalogueURLIsRejectedBeforeBridgeCall() async {
        let state = AppState()
        state.dataDrivenCatalogueURL = "http://example.com/catalogue.json"

        await state.applyDataDrivenCatalogueURL()

        XCTAssertEqual(state.sourceCatalogueError, "Use an HTTPS DataDriven catalogue URL.")
    }

    @MainActor
    func testSuccessfulCatalogueReplacementIsPersistedWhenReloadFails() async {
        let settings = SourceCatalogueSettings(defaults: testDefaults)
        let replacementSource = SourceSummary(
            id: "data:porncomic18",
            name: "18PornComic",
            lang: "en",
            engine: "manga18",
            isInstalled: true,
            isPinned: false,
            isNsfw: true
        )
        let operations = DataDrivenCatalogueOperations(
            replace: { _ in [replacementSource] },
            reload: { throw CatalogueReloadError.unavailable }
        )
        let state = AppState(
            sourceCatalogueSettings: settings,
            dataDrivenCatalogueOperations: operations
        )
        state.dataDrivenCatalogueURL = "https://example.com/new-catalogue.json"

        await state.applyDataDrivenCatalogueURL()

        XCTAssertEqual(settings.url, "https://example.com/new-catalogue.json")
        XCTAssertEqual(state.dataDrivenCatalogueURL, "https://example.com/new-catalogue.json")
        XCTAssertEqual(state.sources, [replacementSource])
        XCTAssertEqual(
            state.sourceCatalogueError,
            "DataDriven catalogue saved, but source refresh failed: reload unavailable"
        )
    }

    private func source(id: String) -> SourceSummary {
        SourceSummary(
            id: id,
            name: id,
            lang: "en",
            engine: "generic",
            isInstalled: true,
            isPinned: false,
            isNsfw: false
        )
    }
}
