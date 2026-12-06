import XCTest
@testable import Runner

private struct MockDiskSpaceProvider: DiskSpaceProviding {
    let bytesProvider: () -> Int64
    func availableBytes(for directoryURL: URL) -> Int64 {
        return bytesProvider()
    }
}

final class StorageGuardTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testCheckPreflightEnforcesStrictOneAndHalfThreshold() {
        var available: Int64 = 1500
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockDiskSpaceProvider { available },
            minimumFloorBytes: 0
        )

        let atBoundary = guardUtil.checkPreflight(inputFileSizeBytes: 1000)
        XCTAssertFalse(atBoundary.hasEnoughSpace)
        XCTAssertEqual(atBoundary.requiredBytes, 1500)
        XCTAssertEqual(atBoundary.availableBytes, 1500)

        available = 1499
        XCTAssertFalse(guardUtil.checkPreflight(inputFileSizeBytes: 1000).hasEnoughSpace)

        available = 1501
        let aboveBoundary = guardUtil.checkPreflight(inputFileSizeBytes: 1000)
        XCTAssertTrue(aboveBoundary.hasEnoughSpace)
        XCTAssertEqual(aboveBoundary.requiredBytes, 1500)
    }

    func testCheckPreflightHandlesOddZeroNegativeAndOverflow() {
        var available: Int64 = 4
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockDiskSpaceProvider { available },
            minimumFloorBytes: 0
        )

        let oddTooLow = guardUtil.checkPreflight(inputFileSizeBytes: 3)
        XCTAssertFalse(oddTooLow.hasEnoughSpace)
        XCTAssertEqual(oddTooLow.requiredBytes, 5)

        available = 5
        let oddPass = guardUtil.checkPreflight(inputFileSizeBytes: 3)
        XCTAssertTrue(oddPass.hasEnoughSpace)
        XCTAssertEqual(oddPass.requiredBytes, 5)

        available = 0
        XCTAssertFalse(guardUtil.checkPreflight(inputFileSizeBytes: 0).hasEnoughSpace)
        available = 1
        XCTAssertTrue(guardUtil.checkPreflight(inputFileSizeBytes: 0).hasEnoughSpace)

        available = Int64.max
        let negative = guardUtil.checkPreflight(inputFileSizeBytes: -5)
        XCTAssertFalse(negative.hasEnoughSpace)
        XCTAssertEqual(negative.requiredBytes, 0)

        let overflow = guardUtil.checkPreflight(inputFileSizeBytes: Int64.max)
        XCTAssertFalse(overflow.hasEnoughSpace)
        XCTAssertEqual(overflow.requiredBytes, Int64.max)
    }

    func testCreateTempOutputFilePreventsPathTraversal() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockDiskSpaceProvider { 10_000 }
        )

        XCTAssertThrowsError(try guardUtil.createTempOutputFile(taskId: "../escape", extension: "jpg"))
        XCTAssertThrowsError(try guardUtil.createTempOutputFile(taskId: "task/sub", extension: "jpg"))
        XCTAssertThrowsError(try guardUtil.createTempOutputFile(taskId: "task_1", extension: "../evil"))
        XCTAssertThrowsError(try guardUtil.createTempOutputFile(taskId: "task_1", extension: "..jpg"))
        XCTAssertThrowsError(try guardUtil.createTempOutputFile(taskId: "", extension: "mp4"))

        let created = try guardUtil.createTempOutputFile(taskId: "task_valid-01", extension: ".HEIC")
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))
        XCTAssertEqual(created.pathExtension, "heic")
        let workCanonical = guardUtil.workDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let createdCanonical = created.resolvingSymlinksInPath().standardizedFileURL.path
        XCTAssertTrue(createdCanonical.hasPrefix(workCanonical + "/"))
    }

    func testCleanupTaskAndAllTempFilesZeroLeaks() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockDiskSpaceProvider { 100_000 }
        )

        let fileA = try guardUtil.createTempOutputFile(taskId: "taskA", extension: "jpg")
        try Data(repeating: 0xAA, count: 128).write(to: fileA)
        let fileB = try guardUtil.createTempOutputFile(taskId: "taskB", extension: "mov")
        try Data(repeating: 0xBB, count: 256).write(to: fileB)

        let reclaimedA = try guardUtil.cleanupTaskFiles(taskId: "taskA")
        XCTAssertEqual(reclaimedA, 128)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileB.path))

        let reclaimedAll = guardUtil.cleanupAllTempFiles()
        XCTAssertEqual(reclaimedAll, 256)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileB.path))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: guardUtil.workDirectory.path)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testSweepOrphanedTempFilesRemovesOnlyOlderThan24hAndNotActive() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockDiskSpaceProvider { 100_000 },
            nowProvider: { now }
        )

        let oldDate = now.addingTimeInterval(-StorageGuard.defaultOrphanMaxAgeSeconds - 60)
        let freshDate = now.addingTimeInterval(-60)

        let orphanOld = try guardUtil.createTempOutputFile(taskId: "old_orphan", extension: "jpg")
        try Data(repeating: 1, count: 100).write(to: orphanOld)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: orphanOld.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: orphanOld.deletingLastPathComponent().path)

        let activeOld = try guardUtil.createTempOutputFile(taskId: "active_task", extension: "mov")
        try Data(repeating: 2, count: 200).write(to: activeOld)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: activeOld.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: activeOld.deletingLastPathComponent().path)

        let freshFile = try guardUtil.createTempOutputFile(taskId: "fresh_task", extension: "heic")
        try Data(repeating: 3, count: 300).write(to: freshFile)
        try FileManager.default.setAttributes([.modificationDate: freshDate], ofItemAtPath: freshFile.path)

        let reclaimed = guardUtil.sweepOrphanedTempFiles(activeTaskIds: ["active_task"])
        XCTAssertEqual(reclaimed, 100)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanOld.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeOld.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshFile.path))
    }

    func testCheckPreflightEnforcesTwoHundredMebibyteFloor() {
        let floor = StorageGuard.defaultMinimumFloorBytes
        var available = floor
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockDiskSpaceProvider { available }
        )
        let tiny = guardUtil.checkPreflight(inputFileSizeBytes: 1024)
        XCTAssertFalse(tiny.hasEnoughSpace)
        XCTAssertEqual(tiny.requiredBytes, floor)
        available = floor + 1
        XCTAssertTrue(guardUtil.checkPreflight(inputFileSizeBytes: 1024).hasEnoughSpace)
    }

    func testOutOfSpaceMapsBeforeGenericGalleryFailure() {
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: 28, userInfo: [
            NSLocalizedDescriptionKey: "No space left on device",
        ])
        XCTAssertTrue(StorageFailureSignals.isOutOfSpace(enospc))
        XCTAssertTrue(StorageFailureSignals.isOutOfSpaceMessage("ENOSPC while copying"))
        XCTAssertFalse(StorageFailureSignals.isOutOfSpaceMessage("PHAssetCreationRequest did not yield a localIdentifier."))
    }
}
