import Foundation
import Testing
@testable import NyoraApp

private actor BackupTestLatch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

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
        #expect(session.requiresDataRefresh)
        #expect(!session.canApply)

        session.markDataRefreshed()
        #expect(!session.requiresDataRefresh)
        #expect(!session.canApply)
    }

    @Test @MainActor
    func committedApplyWithMismatchedResponseStillRequiresDataRefresh() async {
        let archive = Data([0x50, 0x4b, 0x03, 0x04, 0x07])
        let session = NyoraBackupRestoreSession()
        await session.preview(archive) { _, mode in
            Self.plan(mode: mode, archiveId: "previewed")
        }

        let applied = await session.apply { _, mode in
            HelperBackupImportResult(
                ok: true,
                plan: Self.plan(mode: mode, archiveId: "different-response"),
                applied: ["manga": 1]
            )
        }

        #expect(!applied)
        #expect(session.result == nil)
        #expect(session.errorMessage != nil)
        #expect(session.requiresDataRefresh)

        session.markDataRefreshed()
        #expect(!session.requiresDataRefresh)
        #expect(!session.canApply)
    }

    @Test @MainActor
    func olderPreviewCannotOverwriteThePlanForNewerArchiveBytes() async {
        let olderArchive = Data([0x50, 0x4b, 0x01])
        let newerArchive = Data([0x50, 0x4b, 0x02])
        let olderStarted = BackupTestLatch()
        let releaseOlder = BackupTestLatch()
        let session = NyoraBackupRestoreSession()

        let olderPreview = Task { @MainActor in
            await session.preview(olderArchive) { _, mode in
                await olderStarted.open()
                await releaseOlder.wait()
                return Self.plan(mode: mode, archiveId: "older")
            }
        }
        await olderStarted.wait()

        await session.preview(newerArchive) { _, mode in
            Self.plan(mode: mode, archiveId: "newer")
        }
        #expect(session.bufferedArchive == newerArchive)
        #expect(session.plan?.archiveId == "newer")

        await releaseOlder.open()
        await olderPreview.value

        #expect(session.bufferedArchive == newerArchive)
        #expect(session.plan?.archiveId == "newer")
        #expect(session.errorMessage == nil)
        #expect(!session.isWorking)
        #expect(session.canApply)
    }

    @Test @MainActor
    func applyCannotStartWhilePreviewIsStillPlanning() async {
        let archive = Data([0x50, 0x4b, 0x03])
        let planningStarted = BackupTestLatch()
        let releasePlanning = BackupTestLatch()
        let session = NyoraBackupRestoreSession()
        var applyWasCalled = false

        let preview = Task { @MainActor in
            await session.preview(archive) { _, mode in
                await planningStarted.open()
                await releasePlanning.wait()
                return Self.plan(mode: mode)
            }
        }
        await planningStarted.wait()

        let applied = await session.apply { _, mode in
            applyWasCalled = true
            return HelperBackupImportResult(
                ok: true,
                plan: Self.plan(mode: mode),
                applied: [:]
            )
        }

        #expect(!applied)
        #expect(!applyWasCalled)
        #expect(session.isWorking)

        await releasePlanning.open()
        await preview.value
        #expect(session.canApply)
    }

    @Test @MainActor
    func newArchiveIsRejectedWhileApplyIsInFlight() async {
        let applyingArchive = Data([0x50, 0x4b, 0x04])
        let overlappingArchive = Data([0x50, 0x4b, 0x05])
        let applyStarted = BackupTestLatch()
        let releaseApply = BackupTestLatch()
        let session = NyoraBackupRestoreSession()
        await session.preview(applyingArchive) { _, mode in
            Self.plan(mode: mode, archiveId: "applying")
        }

        let apply = Task { @MainActor in
            await session.apply { _, mode in
                await applyStarted.open()
                await releaseApply.wait()
                return HelperBackupImportResult(
                    ok: true,
                    plan: Self.plan(mode: mode, archiveId: "applying"),
                    applied: ["manga": 1]
                )
            }
        }
        await applyStarted.wait()

        await session.preview(overlappingArchive) { _, mode in
            Self.plan(mode: mode, archiveId: "overlapping")
        }

        #expect(session.bufferedArchive == applyingArchive)
        #expect(session.plan?.archiveId == "applying")

        await releaseApply.open()
        #expect(await apply.value)
        #expect(session.bufferedArchive == applyingArchive)
        #expect(session.result?.plan.archiveId == "applying")
    }

    @Test @MainActor
    func staleModePlanCannotRestoreCanApplyAfterCurrentReplanFails() async {
        let archive = Data([0x50, 0x4b, 0x06])
        let stalePlanningStarted = BackupTestLatch()
        let releaseStalePlanning = BackupTestLatch()
        let session = NyoraBackupRestoreSession()
        await session.preview(archive) { _, mode in Self.plan(mode: mode) }

        let staleReplace = Task { @MainActor in
            await session.selectMode(.replace) { _, _ in
                await stalePlanningStarted.open()
                await releaseStalePlanning.wait()
                return Self.plan(mode: .merge, archiveId: "stale-replace-request")
            }
        }
        await stalePlanningStarted.wait()

        await session.selectMode(.merge) { _, _ in throw TestFailure.rejected }
        #expect(session.mode == .merge)
        #expect(session.plan == nil)
        #expect(!session.canApply)

        await releaseStalePlanning.open()
        await staleReplace.value

        #expect(session.mode == .merge)
        #expect(session.plan == nil)
        #expect(!session.canApply)
        #expect(session.errorMessage != nil)
        #expect(!session.isWorking)
    }

    @Test
    func backupFileContractAdvertisesOnlyNyoraArchiveExtension() throws {
        let type = try #require(NyoraBackupFileContract.contentType)

        #expect(NyoraBackupFileContract.filenameExtension == "nyorabk")
        #expect(type.preferredFilenameExtension == "nyorabk")
        #expect(!type.conforms(to: .json))
    }

    private static func plan(
        mode: HelperRestoreMode,
        archiveId: String = "11111111-2222-3333-4444-555555555555"
    ) -> HelperRestorePlan {
        HelperRestorePlan(
            mode: mode,
            archiveId: archiveId,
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
