import Foundation
import Testing
@testable import NyoraApp

struct NyoraBackupSessionTests {
    private enum TestFailure: Error {
        case rejected
    }

    @Test @MainActor
    func newArchiveBuffersExactBytesAndPreviewsMergeBeforeApply() async {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0x80, 0xff, 0x00])
        let session = NyoraBackupRestoreSession()
        var plannedBytes: Data?
        var plannedMode: HelperRestoreMode?

        await session.preview(archive) { bytes, mode in
            plannedBytes = bytes
            plannedMode = mode
            return Self.plan(mode: mode)
        }

        #expect(session.mode == .merge)
        #expect(plannedMode == .merge)
        #expect(plannedBytes == archive)
        #expect(session.bufferedArchive == archive)
        #expect(session.plan?.mode == .merge)
        #expect(session.canApply)
        #expect(session.result == nil)
    }

    @Test @MainActor
    func switchingToReplaceReplansSameBytesAndRequiresConfirmation() async {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0xff])
        let session = NyoraBackupRestoreSession()
        var calls: [(Data, HelperRestoreMode)] = []
        let planner: (Data, HelperRestoreMode) async throws -> HelperRestorePlan = { bytes, mode in
            calls.append((bytes, mode))
            return Self.plan(mode: mode)
        }

        await session.preview(archive, using: planner)
        await session.selectMode(.replace, using: planner)

        #expect(calls.count == 2)
        #expect(calls[0].0 == archive)
        #expect(calls[0].1 == .merge)
        #expect(calls[1].0 == archive)
        #expect(calls[1].1 == .replace)
        #expect(session.plan?.mode == .replace)
        #expect(!session.canApply)

        session.confirmReplace()

        #expect(session.canApply)
    }

    @Test @MainActor
    func failedReplanInvalidatesTheOldPlanAndCannotApply() async {
        let archive = Data([0x50, 0x4b, 0x03, 0x04])
        let session = NyoraBackupRestoreSession()
        await session.preview(archive) { _, mode in Self.plan(mode: mode) }

        await session.selectMode(.replace) { _, _ in throw TestFailure.rejected }

        #expect(session.mode == .replace)
        #expect(session.plan == nil)
        #expect(!session.canApply)
        #expect(session.errorMessage != nil)
        #expect(session.result == nil)
    }

    @Test @MainActor
    func applyFailureNeverBecomesSuccess() async {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0x80])
        let session = NyoraBackupRestoreSession()
        await session.preview(archive) { _, mode in Self.plan(mode: mode) }

        let applied = await session.apply { _, _ in throw TestFailure.rejected }

        #expect(!applied)
        #expect(session.result == nil)
        #expect(session.errorMessage != nil)
        #expect(session.canApply)
    }

    @Test @MainActor
    func successfulApplyExposesPerSectionCounts() async {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0xff])
        let session = NyoraBackupRestoreSession()
        await session.preview(archive) { _, mode in Self.plan(mode: mode) }

        let applied = await session.apply { bytes, mode in
            #expect(bytes == archive)
            #expect(mode == .merge)
            return HelperBackupImportResult(
                ok: true,
                plan: Self.plan(mode: .merge),
                applied: ["manga": 3, "history": 1]
            )
        }

        #expect(applied)
        #expect(session.result?.applied == ["manga": 3, "history": 1])
        #expect(!session.canApply)
    }

    @Test
    func backupFileContractAdvertisesOnlyNyoraArchiveExtension() throws {
        let type = try #require(NyoraBackupFileContract.contentType)

        #expect(NyoraBackupFileContract.filenameExtension == "nyorabk")
        #expect(type.preferredFilenameExtension == "nyorabk")
        #expect(!type.conforms(to: .json))
    }

    private static func plan(mode: HelperRestoreMode) -> HelperRestorePlan {
        HelperRestorePlan(
            mode: mode,
            archiveId: "11111111-2222-3333-4444-555555555555",
            createdAt: "2026-08-21T10:20:30.000Z",
            platform: "linux",
            sections: [
                "manga": HelperRestoreSectionPlan(
                    additions: 1,
                    updates: 2,
                    deletions: 0,
                    unchanged: 4
                )
            ],
            unresolvedSources: ["data:missing"],
            omissions: ["local-media": 2],
            warnings: ["Catalogue source is not installed"]
        )
    }
}
