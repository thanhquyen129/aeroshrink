import XCTest
@testable import Runner

final class BatchQueueDatabaseTests: XCTestCase {
    private var tempRoot: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_db_tests_\(UUID().uuidString)", isDirectory: true)
        dbURL = tempRoot
            .appendingPathComponent("Nested/AeroShrink", isDirectory: true)
            .appendingPathComponent("aeroshrink_batch_v1.db")
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testCreatesParentDirectoryWalModeAndBackupExclusion() throws {
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }

        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))
        XCTAssertEqual(try db.queryJournalMode().lowercased(), "wal")

        let dirValues = try dbURL.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        let fileValues = try dbURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(dirValues.isExcludedFromBackup, true)
        XCTAssertEqual(fileValues.isExcludedFromBackup, true)
    }

    func testSqliteTransientMultiStringPersistenceStressAcrossReopen() throws {
        let nowMs: Int64 = 1_700_000_000_000
        let itemCount = 60

        var expectedItems: [(id: String, uri: String, name: String, album: String)] = []
        do {
            let db = try BatchQueueDatabase(databaseURL: dbURL)
            var inputs: [BatchItemInput] = []
            for i in 0..<itemCount {
                // Dynamically allocate transient Swift Strings (ASCII + Vietnamese + Emoji + long paths)
                let dynamicId = String("item_\(i)_" + UUID().uuidString.prefix(8))
                let dynamicUri = String("PHAsset/\(i)/" + String(repeating: "X", count: (i % 7) + 4) + "/L0/001")
                let dynamicName = String("Ảnh_Kỷ_Niệm_\(i)_🎉_\(i * 17).HEIC")
                let dynamicAlbum = String("Album Du Lịch Đà Lạt #\(i)")
                expectedItems.append((dynamicId, dynamicUri, dynamicName, dynamicAlbum))

                inputs.append(
                    BatchItemInput(
                        itemId: dynamicId,
                        sourceUri: dynamicUri,
                        displayName: dynamicName,
                        mediaType: i % 5 == 0 ? .video : .image,
                        originalSizeBytes: Int64(1_000_000 + i * 1024),
                        albumName: dynamicAlbum,
                        creationTimeEpochMs: nowMs - Int64(i * 60_000),
                        targetSizeBytes: i % 10 == 0 ? 500_000 : nil,
                        maxDimensionPx: i % 4 == 0 ? 2560 : nil,
                        muteAudio: i % 3 == 0
                    )
                )
            }

            let req = EnqueueBatchRequest(
                jobId: "job_transient_stress",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: inputs
            )
            let snap = try db.enqueueJob(request: req, nowMs: nowMs)
            XCTAssertEqual(snap.totalCount, Int64(itemCount))
            XCTAssertEqual(snap.queuedCount, Int64(itemCount))
            db.close()
        }

        // Re-open fresh SQLite handle and verify 100% string fidelity
        let reopened = try BatchQueueDatabase(databaseURL: dbURL)
        defer { reopened.close() }
        let stored = try reopened.listJobItems(jobId: "job_transient_stress")
        XCTAssertEqual(stored.count, itemCount)
        for (idx, exp) in expectedItems.enumerated() {
            XCTAssertEqual(stored[idx].itemId, exp.id)
            XCTAssertEqual(stored[idx].sourceUri, exp.uri)
            XCTAssertEqual(stored[idx].displayName, exp.name)
            XCTAssertEqual(stored[idx].albumName, exp.album)
            XCTAssertEqual(stored[idx].sortOrder, Int64(idx))
        }
    }

    func testCrashRecoveryPoisonPillVersusControlledPauseAttemptCountLock() throws {
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }
        let nowMs: Int64 = 1_700_000_000_000

        let items = [
            BatchItemInput(itemId: "it_poison", sourceUri: "uri/poison", displayName: "poison.mov", mediaType: .video, originalSizeBytes: 5_000_000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
            BatchItemInput(itemId: "it_controlled", sourceUri: "uri/ctrl", displayName: "ctrl.jpg", mediaType: .image, originalSizeBytes: 2_000_000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
        ]
        _ = try db.enqueueJob(
            request: EnqueueBatchRequest(
                jobId: "job_recovery",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: items
            ),
            nowMs: nowMs
        )

        // 1. Controlled pause 5 times MUST NEVER increment attempt_count
        for step in 1...5 {
            XCTAssertTrue(try db.markItemRunning(itemId: "it_controlled", nowMs: nowMs + Int64(step)))
            try db.updateItemTempOutputPath(itemId: "it_controlled", tempOutputPath: "/tmp/ctrl.jpg", nowMs: nowMs + Int64(step))
            try db.requeueItemControlled(itemId: "it_controlled", nowMs: nowMs + Int64(step) + 1)

            let reloaded = try XCTUnwrap(try db.listJobItems(jobId: "job_recovery").first(where: { $0.itemId == "it_controlled" }))
            XCTAssertEqual(reloaded.status, .queued)
            XCTAssertEqual(reloaded.attemptCount, 0, "Controlled pause must never increment attempt_count")
            XCTAssertNil(reloaded.tempOutputPath)
        }

        // Also verify job-level controlled stop keeps attempt_count == 0
        try db.markJobStatus(jobId: "job_recovery", status: .running, nowMs: nowMs + 10)
        XCTAssertTrue(try db.markItemRunning(itemId: "it_controlled", nowMs: nowMs + 11))
        let requeuedIds = try db.requeueRunningItemsForControlledStop(
            jobId: "job_recovery",
            targetJobStatus: .thermalPaused,
            reason: "Device hot",
            nowMs: nowMs + 12
        )
        XCTAssertEqual(requeuedIds, ["it_controlled"])
        let afterThermal = try XCTUnwrap(try db.listJobItems(jobId: "job_recovery").first(where: { $0.itemId == "it_controlled" }))
        XCTAssertEqual(afterThermal.status, .queued)
        XCTAssertEqual(afterThermal.attemptCount, 0)

        // 2. Real crash recovery (recoverOnStartup) increments attempt_count and triggers poison-pill on attempt #3
        for crashNumber in 1...3 {
            try db.markJobStatus(jobId: "job_recovery", status: .running, nowMs: nowMs + Int64(crashNumber * 100))
            XCTAssertTrue(try db.markItemRunning(itemId: "it_poison", nowMs: nowMs + Int64(crashNumber * 100 + 1)))
            try db.updateItemTempOutputPath(itemId: "it_poison", tempOutputPath: "/tmp/orphan_\(crashNumber).mp4", nowMs: nowMs + Int64(crashNumber * 100 + 2))

            let report = try db.recoverOnStartup(nowMs: nowMs + Int64(crashNumber * 100 + 5))
            XCTAssertEqual(report.interruptedItemIds, ["it_poison"])
            XCTAssertEqual(report.orphanedTempPaths, ["/tmp/orphan_\(crashNumber).mp4"])

            let item = try XCTUnwrap(try db.listJobItems(jobId: "job_recovery").first(where: { $0.itemId == "it_poison" }))
            XCTAssertEqual(item.attemptCount, Int64(crashNumber))
            XCTAssertNil(item.tempOutputPath)

            if crashNumber < 3 {
                XCTAssertEqual(item.status, .queued)
                XCTAssertTrue(report.poisonPillItemIds.isEmpty)
            } else {
                XCTAssertEqual(item.status, .failed)
                XCTAssertEqual(item.errorCode, .corruptedInput)
                XCTAssertEqual(report.poisonPillItemIds, ["it_poison"])
            }
        }
    }

    func testOvernightExclusionLockIncludesOriginalCompressedAndActiveOrSkippedStatuses() throws {
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }
        let nowMs: Int64 = 1_700_000_000_000

        let items = [
            BatchItemInput(itemId: "i_queued", sourceUri: "asset/queued", displayName: "q.jpg", mediaType: .image, originalSizeBytes: 1000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
            BatchItemInput(itemId: "i_running", sourceUri: "asset/running", displayName: "r.jpg", mediaType: .image, originalSizeBytes: 1000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
            BatchItemInput(itemId: "i_committed", sourceUri: "asset/orig_committed", displayName: "c.jpg", mediaType: .image, originalSizeBytes: 5000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
            BatchItemInput(itemId: "i_skipped", sourceUri: "asset/skipped_no_gain", displayName: "s.jpg", mediaType: .image, originalSizeBytes: 1000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
            BatchItemInput(itemId: "i_failed", sourceUri: "asset/failed_retryable", displayName: "f.jpg", mediaType: .image, originalSizeBytes: 1000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
            BatchItemInput(itemId: "i_cancelled", sourceUri: "asset/cancelled_retryable", displayName: "x.jpg", mediaType: .image, originalSizeBytes: 1000, albumName: nil, creationTimeEpochMs: nil, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false),
        ]

        _ = try db.enqueueJob(
            request: EnqueueBatchRequest(
                jobId: "job_excl",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: items
            ),
            nowMs: nowMs
        )

        XCTAssertTrue(try db.markItemRunning(itemId: "i_running", nowMs: nowMs + 1))

        let committedRow = try XCTUnwrap(try db.listJobItems(jobId: "job_excl").first(where: { $0.itemId == "i_committed" }))
        try db.commitItemAtomically(
            jobId: "job_excl",
            item: committedRow,
            originalSizeBytes: 5000,
            compressedSizeBytes: 2000,
            committedUri: "asset/new_compressed_output",
            nowMs: nowMs + 2
        )

        try db.markItemSkippedNoGain(itemId: "i_skipped", message: "<10%", nowMs: nowMs + 3)
        try db.markItemFailed(itemId: "i_failed", errorCode: .cloudAssetNotDownloaded, errorMessage: "iCloud", incrementAttempt: false, nowMs: nowMs + 4)
        try db.markItemCancelled(itemId: "i_cancelled", nowMs: nowMs + 5)

        let excluded = try db.loadExcludedOvernightUris()
        XCTAssertTrue(excluded.contains("asset/queued"))
        XCTAssertTrue(excluded.contains("asset/running"))
        XCTAssertTrue(excluded.contains("asset/orig_committed"))
        XCTAssertTrue(excluded.contains("asset/new_compressed_output"), "Compressed output URI must be excluded so overnight never re-compresses outputs")
        XCTAssertTrue(excluded.contains("asset/skipped_no_gain"))
        XCTAssertFalse(excluded.contains("asset/failed_retryable"))
        XCTAssertFalse(excluded.contains("asset/cancelled_retryable"))
    }

    func testSafetyNet30DayExpiryAndOvernightConfigPersistence() throws {
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }
        let baseMs: Int64 = 1_700_000_000_000

        let item = BatchItemInput(itemId: "sn_1", sourceUri: "ph/orig_1", displayName: "IMG_1.HEIC", mediaType: .image, originalSizeBytes: 4_000_000, albumName: "Trips", creationTimeEpochMs: baseMs, targetSizeBytes: nil, maxDimensionPx: nil, muteAudio: false)
        _ = try db.enqueueJob(
            request: EnqueueBatchRequest(
                jobId: "job_sn",
                trigger: .overnight,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: [item]
            ),
            nowMs: baseMs
        )
        let storedItem = try XCTUnwrap(try db.listJobItems(jobId: "job_sn").first)
        try db.commitItemAtomically(
            jobId: "job_sn",
            item: storedItem,
            originalSizeBytes: 4_000_000,
            compressedSizeBytes: 1_200_000,
            committedUri: "ph/comp_1",
            nowMs: baseMs + 100
        )

        let pending = try db.listSafetyNetMappings(jobId: "job_sn", pendingTrashOnly: true)
        XCTAssertEqual(pending.count, 1)
        XCTAssertNil(pending[0].trashedAtEpochMs)

        let trashedAtMs = baseMs + 5000
        let expectedExpiresMs = trashedAtMs + 30 * 86_400_000
        try db.markMappingsTrashed(
            jobId: "job_sn",
            mappingIds: [pending[0].mappingId],
            trashedAtMs: trashedAtMs,
            trashExpiresAtMs: expectedExpiresMs,
            trashStatus: .trashed,
            markJobCompleted: true
        )

        let history = try db.listSafetyNetHistory(limit: 10)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history[0].filesCommitted, 1)
        XCTAssertEqual(history[0].filesTrashed, 1)
        XCTAssertEqual(history[0].totalBytesSaved, 2_800_000)
        XCTAssertEqual(history[0].trashExpiresAtEpochMs, expectedExpiresMs)
        XCTAssertEqual(history[0].trashStatus, .trashed)

        let allMappings = try db.listSafetyNetMappings(jobId: "job_sn", pendingTrashOnly: false)
        XCTAssertEqual(allMappings[0].trashedAtEpochMs, trashedAtMs)
        XCTAssertEqual(allMappings[0].trashExpiresAtEpochMs, expectedExpiresMs)

        // Overnight config round-trip
        let customConfig = OvernightScheduleConfig(
            enabled: true,
            windowStartHour: 22,
            windowStartMinute: 30,
            windowEndHour: 5,
            windowEndMinute: 45,
            minMediaAgeMonths: 6,
            preset: .ultraSave,
            outputFormat: .hevc,
            maxFilesPerNight: 120,
            minBatteryPercent: 30
        )
        try db.saveOvernightConfig(customConfig, nowMs: baseMs + 9000)
        XCTAssertEqual(try db.loadOvernightConfig(), customConfig)
    }
}
