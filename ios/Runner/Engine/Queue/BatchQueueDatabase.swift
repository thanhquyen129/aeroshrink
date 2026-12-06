import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)

enum BatchQueueDatabaseError: Error, Equatable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case executionFailed(String)
    case jobNotFound(String)
}

struct StoredBatchJob: Equatable, Sendable {
    let jobId: String
    let trigger: BatchJobTrigger
    let preset: BatchPreset
    let outputFormat: BatchOutputFormat
    let stripPrivacyMetadata: Bool
    let autoCommitToGallery: Bool
    let status: BatchJobStatus
    let createdAtMs: Int64
    let updatedAtMs: Int64
    let thermalCooldownUntilMs: Int64
    let trashCompleted: Bool
    let lastErrorMessage: String?
}

struct StoredBatchItem: Equatable, Sendable {
    let itemId: String
    let jobId: String
    let sortOrder: Int64
    let sourceUri: String
    let displayName: String
    let mediaType: BatchMediaType
    let albumName: String?
    let creationTimeMs: Int64?
    let originalSizeBytes: Int64
    let compressedSizeBytes: Int64
    let targetSizeBytes: Int64?
    let maxDimensionPx: Int64?
    let muteAudio: Bool
    let status: BatchItemStatus
    let errorCode: BatchErrorCode
    let errorMessage: String?
    let tempOutputPath: String?
    let committedUri: String?
    let attemptCount: Int64
    let updatedAtMs: Int64
}

struct CrashRecoveryReport: Equatable, Sendable {
    let interruptedItemIds: [String]
    let orphanedTempPaths: [String]
    let poisonPillItemIds: [String]
    let resumableJobIds: [String]
}

/// Pure libsqlite3 persistent store for AeroShrink's resumable batch queue,
/// 30-day Safety Net ledger, and Overnight Smart Shrink schedule.
///
/// Enforces:
/// - WAL mode + `synchronous=NORMAL` + `foreign_keys=ON` + `busy_timeout=5000`
/// - Dedicated serial DispatchQueue + atomic `BEGIN IMMEDIATE` write transactions
/// - `SQLITE_TRANSIENT` on every `sqlite3_bind_text` binding
/// - Parent directory creation + `isExcludedFromBackup = true` prior to opening SQLite
final class BatchQueueDatabase: @unchecked Sendable {
    static let databaseFileName = "aeroshrink_batch_v1.db"
    static let poisonPillAttemptLimit: Int64 = 3
    static let safetyNetRetentionMs: Int64 = 30 * 86_400_000

    let databaseURL: URL
    private let dbQueue = DispatchQueue(label: "com.tbapp.aeroshrink.batch.sqlite", qos: .utility)
    private var db: OpaquePointer?

    static func defaultDatabaseURL(fileManager: FileManager = .default) -> URL {
        let baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return baseDir
            .appendingPathComponent("AeroShrink", isDirectory: true)
            .appendingPathComponent(databaseFileName, isDirectory: false)
    }

    init(databaseURL: URL = BatchQueueDatabase.defaultDatabaseURL()) throws {
        self.databaseURL = databaseURL
        try openAndInitialize()
    }

    deinit {
        close()
    }

    func close() {
        dbQueue.sync {
            if let handle = db {
                sqlite3_close_v2(handle)
                db = nil
            }
        }
    }

    // MARK: - Open & Schema Bootstrap

    private func openAndInitialize() throws {
        try dbQueue.sync {
            let fm = FileManager.default
            var parentDir = databaseURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: nil)
            } catch {
                throw BatchQueueDatabaseError.openFailed("Failed to create DB directory: \(error.localizedDescription)")
            }

            var parentValues = URLResourceValues()
            parentValues.isExcludedFromBackup = true
            try? parentDir.setResourceValues(parentValues)

            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
            guard rc == SQLITE_OK, let openedDb = handle else {
                let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 code \(rc)"
                if let h = handle {
                    sqlite3_close_v2(h)
                }
                throw BatchQueueDatabaseError.openFailed(msg)
            }
            self.db = openedDb

            var fileURL = databaseURL
            var fileValues = URLResourceValues()
            fileValues.isExcludedFromBackup = true
            try? fileURL.setResourceValues(fileValues)

            try execUnlocked("PRAGMA journal_mode = WAL;")
            try execUnlocked("PRAGMA synchronous = NORMAL;")
            try execUnlocked("PRAGMA foreign_keys = ON;")
            try execUnlocked("PRAGMA busy_timeout = 5000;")

            try inImmediateTransactionUnlocked {
                try createSchemaUnlocked()
            }
        }
    }

    private func createSchemaUnlocked() throws {
        let ddlStatements: [String] = [
            """
            CREATE TABLE IF NOT EXISTS batch_jobs (
              job_id TEXT PRIMARY KEY,
              trigger TEXT NOT NULL,
              preset TEXT NOT NULL,
              output_format TEXT NOT NULL,
              strip_privacy_metadata INTEGER NOT NULL DEFAULT 0,
              auto_commit_to_gallery INTEGER NOT NULL DEFAULT 1,
              status TEXT NOT NULL,
              created_at_ms INTEGER NOT NULL,
              updated_at_ms INTEGER NOT NULL,
              thermal_cooldown_until_ms INTEGER NOT NULL DEFAULT 0,
              trash_completed INTEGER NOT NULL DEFAULT 0,
              last_error_message TEXT
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS batch_items (
              item_id TEXT PRIMARY KEY,
              job_id TEXT NOT NULL REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
              sort_order INTEGER NOT NULL,
              source_uri TEXT NOT NULL,
              display_name TEXT NOT NULL,
              media_type TEXT NOT NULL,
              album_name TEXT,
              creation_time_ms INTEGER,
              original_size_bytes INTEGER NOT NULL,
              compressed_size_bytes INTEGER NOT NULL DEFAULT 0,
              target_size_bytes INTEGER,
              max_dimension_px INTEGER,
              mute_audio INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL,
              error_code TEXT NOT NULL DEFAULT 'NONE',
              error_message TEXT,
              temp_output_path TEXT,
              committed_uri TEXT,
              attempt_count INTEGER NOT NULL DEFAULT 0,
              updated_at_ms INTEGER NOT NULL
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_batch_items_job_status
            ON batch_items(job_id, status, sort_order);
            """,
            """
            CREATE TABLE IF NOT EXISTS safety_net_history (
              record_id TEXT PRIMARY KEY,
              job_id TEXT NOT NULL UNIQUE REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
              trigger TEXT NOT NULL,
              created_at_ms INTEGER NOT NULL,
              trash_expires_at_ms INTEGER NOT NULL DEFAULT 0,
              files_committed INTEGER NOT NULL DEFAULT 0,
              files_trashed INTEGER NOT NULL DEFAULT 0,
              files_skipped_no_gain INTEGER NOT NULL DEFAULT 0,
              files_failed INTEGER NOT NULL DEFAULT 0,
              total_original_bytes INTEGER NOT NULL DEFAULT 0,
              total_compressed_bytes INTEGER NOT NULL DEFAULT 0,
              total_bytes_saved INTEGER NOT NULL DEFAULT 0,
              trash_status TEXT NOT NULL DEFAULT 'PENDING'
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS safety_net_mappings (
              mapping_id TEXT PRIMARY KEY,
              job_id TEXT NOT NULL REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
              item_id TEXT NOT NULL UNIQUE,
              original_uri TEXT NOT NULL,
              compressed_uri TEXT NOT NULL,
              display_name TEXT NOT NULL,
              original_size_bytes INTEGER NOT NULL,
              compressed_size_bytes INTEGER NOT NULL,
              committed_at_ms INTEGER NOT NULL,
              trashed_at_ms INTEGER,
              trash_expires_at_ms INTEGER
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_safety_mappings_job
            ON safety_net_mappings(job_id);
            """,
            """
            CREATE TABLE IF NOT EXISTS overnight_config (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              enabled INTEGER NOT NULL DEFAULT 0,
              window_start_hour INTEGER NOT NULL DEFAULT 23,
              window_start_minute INTEGER NOT NULL DEFAULT 0,
              window_end_hour INTEGER NOT NULL DEFAULT 6,
              window_end_minute INTEGER NOT NULL DEFAULT 0,
              min_media_age_months INTEGER NOT NULL DEFAULT 3,
              preset TEXT NOT NULL DEFAULT 'SMART_BALANCE',
              output_format TEXT NOT NULL DEFAULT 'AUTO_OPTIMAL',
              max_files_per_night INTEGER NOT NULL DEFAULT 200,
              min_battery_percent INTEGER NOT NULL DEFAULT 20,
              updated_at_ms INTEGER NOT NULL
            );
            """,
        ]

        for sql in ddlStatements {
            try execUnlocked(sql)
        }
    }

    // MARK: - Jobs & Items CRUD

    func enqueueJob(
        request: EnqueueBatchRequest,
        nowMs: Int64,
        thermalState: BatchThermalState = .nominal
    ) throws -> BatchJobSnapshot {
        return try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let jobStatus: BatchJobStatus = request.items.isEmpty ? .completed : .queued

                let insertJobSql = """
                INSERT OR REPLACE INTO batch_jobs (
                  job_id, trigger, preset, output_format, strip_privacy_metadata,
                  auto_commit_to_gallery, status, created_at_ms, updated_at_ms,
                  thermal_cooldown_until_ms, trash_completed, last_error_message
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, NULL);
                """
                let jobStmt = try prepareUnlocked(insertJobSql)
                defer { sqlite3_finalize(jobStmt) }

                bindText(jobStmt, 1, request.jobId)
                bindText(jobStmt, 2, BatchContractMapper.toDbString(request.trigger))
                bindText(jobStmt, 3, BatchContractMapper.toDbString(request.preset))
                bindText(jobStmt, 4, BatchContractMapper.toDbString(request.outputFormat))
                sqlite3_bind_int64(jobStmt, 5, request.stripPrivacyMetadata ? 1 : 0)
                sqlite3_bind_int64(jobStmt, 6, request.autoCommitToGallery ? 1 : 0)
                bindText(jobStmt, 7, BatchContractMapper.toDbString(jobStatus))
                sqlite3_bind_int64(jobStmt, 8, nowMs)
                sqlite3_bind_int64(jobStmt, 9, nowMs)
                try stepDoneUnlocked(jobStmt)

                let insertItemSql = """
                INSERT OR REPLACE INTO batch_items (
                  item_id, job_id, sort_order, source_uri, display_name, media_type,
                  album_name, creation_time_ms, original_size_bytes, compressed_size_bytes,
                  target_size_bytes, max_dimension_px, mute_audio, status, error_code,
                  error_message, temp_output_path, committed_uri, attempt_count, updated_at_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, 'QUEUED', 'NONE', NULL, NULL, NULL, 0, ?);
                """
                let itemStmt = try prepareUnlocked(insertItemSql)
                defer { sqlite3_finalize(itemStmt) }

                for (index, item) in request.items.enumerated() {
                    sqlite3_reset(itemStmt)
                    sqlite3_clear_bindings(itemStmt)

                    bindText(itemStmt, 1, item.itemId)
                    bindText(itemStmt, 2, request.jobId)
                    sqlite3_bind_int64(itemStmt, 3, Int64(index))
                    bindText(itemStmt, 4, item.sourceUri)
                    bindText(itemStmt, 5, item.displayName)
                    bindText(itemStmt, 6, BatchContractMapper.toDbString(item.mediaType))
                    bindOptionalText(itemStmt, 7, item.albumName)
                    bindOptionalInt64(itemStmt, 8, item.creationTimeEpochMs)
                    sqlite3_bind_int64(itemStmt, 9, max(0, item.originalSizeBytes))
                    bindOptionalInt64(itemStmt, 10, item.targetSizeBytes)
                    bindOptionalInt64(itemStmt, 11, item.maxDimensionPx)
                    sqlite3_bind_int64(itemStmt, 12, item.muteAudio ? 1 : 0)
                    sqlite3_bind_int64(itemStmt, 13, nowMs)
                    try stepDoneUnlocked(itemStmt)
                }

                guard let snapshot = try buildJobSnapshotUnlocked(
                    jobId: request.jobId,
                    thermalState: thermalState,
                    cooldownSecondsRemaining: 0
                ) else {
                    throw BatchQueueDatabaseError.jobNotFound(request.jobId)
                }
                return snapshot
            }
        }
    }

    func getJob(jobId: String) throws -> StoredBatchJob? {
        return try dbQueue.sync {
            try fetchJobUnlocked(jobId: jobId)
        }
    }

    func getJobSnapshot(
        jobId: String,
        thermalState: BatchThermalState = .nominal,
        cooldownSecondsRemaining: Int64 = 0
    ) throws -> BatchJobSnapshot? {
        return try dbQueue.sync {
            try buildJobSnapshotUnlocked(
                jobId: jobId,
                thermalState: thermalState,
                cooldownSecondsRemaining: cooldownSecondsRemaining
            )
        }
    }

    func listActiveAndRecentJobs(
        limit: Int,
        thermalState: BatchThermalState = .nominal
    ) throws -> [BatchJobSnapshot] {
        let clampedLimit = max(1, min(500, limit))
        return try dbQueue.sync {
            let sql = """
            SELECT job_id FROM batch_jobs
            ORDER BY
              CASE status
                WHEN 'RUNNING' THEN 0
                WHEN 'QUEUED' THEN 1
                WHEN 'THERMAL_PAUSED' THEN 2
                WHEN 'PAUSED' THEN 3
                WHEN 'AWAITING_TRASH' THEN 4
                ELSE 5
              END ASC,
              updated_at_ms DESC
            LIMIT ?;
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(clampedLimit))

            var jobIds: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let jobId = columnText(stmt, 0) {
                    jobIds.append(jobId)
                }
            }

            var snapshots: [BatchJobSnapshot] = []
            snapshots.reserveCapacity(jobIds.count)
            for id in jobIds {
                if let snap = try buildJobSnapshotUnlocked(
                    jobId: id,
                    thermalState: thermalState,
                    cooldownSecondsRemaining: 0
                ) {
                    snapshots.append(snap)
                }
            }
            return snapshots
        }
    }

    func listJobItems(jobId: String) throws -> [StoredBatchItem] {
        return try dbQueue.sync {
            try fetchJobItemsUnlocked(jobId: jobId, statusFilter: nil)
        }
    }

    func listQueuedItems(jobId: String) throws -> [StoredBatchItem] {
        return try dbQueue.sync {
            try fetchJobItemsUnlocked(jobId: jobId, statusFilter: .queued)
        }
    }

    func listJobItemSnapshots(
        jobId: String,
        activeProgress: [String: Double] = [:]
    ) throws -> [BatchItemSnapshot] {
        let items = try listJobItems(jobId: jobId)
        return items.map { item in
            let progress: Double
            switch item.status {
            case .queued:
                progress = 0.0
            case .running:
                progress = min(0.99, max(0.0, activeProgress[item.itemId] ?? 0.0))
            case .committed, .skippedNoGain:
                progress = 1.0
            case .failed, .cancelled:
                progress = 0.0
            }
            return BatchItemSnapshot(
                itemId: item.itemId,
                jobId: item.jobId,
                sourceUri: item.sourceUri,
                displayName: item.displayName,
                mediaType: item.mediaType,
                status: item.status,
                errorCode: item.errorCode,
                originalSizeBytes: item.originalSizeBytes,
                compressedSizeBytes: item.compressedSizeBytes,
                progress: progress,
                committedUri: item.committedUri,
                errorMessage: item.errorMessage
            )
        }
    }

    func nextRunnableJobId() throws -> String? {
        return try dbQueue.sync {
            let sql = """
            SELECT job_id FROM batch_jobs
            WHERE status IN ('RUNNING', 'QUEUED')
            ORDER BY
              CASE status WHEN 'RUNNING' THEN 0 ELSE 1 END ASC,
              created_at_ms ASC
            LIMIT 1;
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return columnText(stmt, 0)
            }
            return nil
        }
    }

    func markJobStatus(
        jobId: String,
        status: BatchJobStatus,
        nowMs: Int64,
        cooldownUntilMs: Int64? = nil,
        lastErrorMessage: String? = nil,
        clearLastError: Bool = false,
        trashCompleted: Bool? = nil
    ) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_jobs
                SET status = ?,
                    updated_at_ms = ?,
                    thermal_cooldown_until_ms = COALESCE(?, thermal_cooldown_until_ms),
                    last_error_message = CASE WHEN ? = 1 THEN NULL ELSE COALESCE(?, last_error_message) END,
                    trash_completed = COALESCE(?, trash_completed)
                WHERE job_id = ?;
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }

                bindText(stmt, 1, BatchContractMapper.toDbString(status))
                sqlite3_bind_int64(stmt, 2, nowMs)
                bindOptionalInt64(stmt, 3, cooldownUntilMs)
                sqlite3_bind_int64(stmt, 4, clearLastError ? 1 : 0)
                bindOptionalText(stmt, 5, lastErrorMessage)
                bindOptionalInt64(stmt, 6, trashCompleted.map { $0 ? 1 : 0 })
                bindText(stmt, 7, jobId)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    /// Atomically transitions a single item from `QUEUED` -> `RUNNING`.
    /// Returns `true` only if the CAS succeeded (prevents duplicate execution).
    func markItemRunning(itemId: String, nowMs: Int64) throws -> Bool {
        return try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_items
                SET status = 'RUNNING',
                    updated_at_ms = ?
                WHERE item_id = ? AND status = 'QUEUED';
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, nowMs)
                bindText(stmt, 2, itemId)
                try stepDoneUnlocked(stmt)
                return sqlite3_changes(db) > 0
            }
        }
    }

    func updateItemTempOutputPath(itemId: String, tempOutputPath: String?, nowMs: Int64) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_items
                SET temp_output_path = ?,
                    updated_at_ms = ?
                WHERE item_id = ?;
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                bindOptionalText(stmt, 1, tempOutputPath)
                sqlite3_bind_int64(stmt, 2, nowMs)
                bindText(stmt, 3, itemId)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    /// Controlled pause/stop requeue: returns `RUNNING -> QUEUED` WITHOUT incrementing `attempt_count`.
    /// Used for user pause, thermal pause, storage pause, BGProcessingTask expiration, and Bedside unplug.
    func requeueItemControlled(itemId: String, nowMs: Int64) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_items
                SET status = 'QUEUED',
                    temp_output_path = NULL,
                    updated_at_ms = ?
                WHERE item_id = ? AND status = 'RUNNING';
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, nowMs)
                bindText(stmt, 2, itemId)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    /// Controlled job-level stop: transitions all `RUNNING` items of `jobId` (or all running jobs if `jobId == nil`)
    /// back to `QUEUED` WITHOUT incrementing `attempt_count`, and updates the job status cleanly.
    @discardableResult
    func requeueRunningItemsForControlledStop(
        jobId: String?,
        targetJobStatus: BatchJobStatus,
        reason: String?,
        nowMs: Int64
    ) throws -> [String] {
        return try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let queryItemsSql: String
                if jobId != nil {
                    queryItemsSql = "SELECT item_id FROM batch_items WHERE job_id = ? AND status = 'RUNNING';"
                } else {
                    queryItemsSql = "SELECT item_id FROM batch_items WHERE status = 'RUNNING';"
                }
                let qStmt = try prepareUnlocked(queryItemsSql)
                defer { sqlite3_finalize(qStmt) }
                if let jobId = jobId {
                    bindText(qStmt, 1, jobId)
                }
                var affectedItemIds: [String] = []
                while sqlite3_step(qStmt) == SQLITE_ROW {
                    if let itemId = columnText(qStmt, 0) {
                        affectedItemIds.append(itemId)
                    }
                }

                if let jobId = jobId {
                    let updateItemsSql = """
                    UPDATE batch_items
                    SET status = 'QUEUED',
                        temp_output_path = NULL,
                        updated_at_ms = ?
                    WHERE job_id = ? AND status = 'RUNNING';
                    """
                    let uItem = try prepareUnlocked(updateItemsSql)
                    defer { sqlite3_finalize(uItem) }
                    sqlite3_bind_int64(uItem, 1, nowMs)
                    bindText(uItem, 2, jobId)
                    try stepDoneUnlocked(uItem)

                    let updateJobSql = """
                    UPDATE batch_jobs
                    SET status = ?,
                        updated_at_ms = ?,
                        last_error_message = COALESCE(?, last_error_message)
                    WHERE job_id = ? AND status IN ('QUEUED', 'RUNNING');
                    """
                    let uJob = try prepareUnlocked(updateJobSql)
                    defer { sqlite3_finalize(uJob) }
                    bindText(uJob, 1, BatchContractMapper.toDbString(targetJobStatus))
                    sqlite3_bind_int64(uJob, 2, nowMs)
                    bindOptionalText(uJob, 3, reason)
                    bindText(uJob, 4, jobId)
                    try stepDoneUnlocked(uJob)
                } else {
                    let updateItemsSql = """
                    UPDATE batch_items
                    SET status = 'QUEUED',
                        temp_output_path = NULL,
                        updated_at_ms = ?
                    WHERE status = 'RUNNING';
                    """
                    let uItem = try prepareUnlocked(updateItemsSql)
                    defer { sqlite3_finalize(uItem) }
                    sqlite3_bind_int64(uItem, 1, nowMs)
                    try stepDoneUnlocked(uItem)

                    let updateJobSql = """
                    UPDATE batch_jobs
                    SET status = ?,
                        updated_at_ms = ?,
                        last_error_message = COALESCE(?, last_error_message)
                    WHERE status = 'RUNNING';
                    """
                    let uJob = try prepareUnlocked(updateJobSql)
                    defer { sqlite3_finalize(uJob) }
                    bindText(uJob, 1, BatchContractMapper.toDbString(targetJobStatus))
                    sqlite3_bind_int64(uJob, 2, nowMs)
                    bindOptionalText(uJob, 3, reason)
                    try stepDoneUnlocked(uJob)
                }

                return affectedItemIds
            }
        }
    }

    func markItemSkippedNoGain(itemId: String, message: String?, nowMs: Int64) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_items
                SET status = 'SKIPPED_NO_GAIN',
                    error_code = 'NONE',
                    error_message = ?,
                    temp_output_path = NULL,
                    updated_at_ms = ?
                WHERE item_id = ?;
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                bindOptionalText(stmt, 1, message)
                sqlite3_bind_int64(stmt, 2, nowMs)
                bindText(stmt, 3, itemId)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    func markItemFailed(
        itemId: String,
        errorCode: BatchErrorCode,
        errorMessage: String?,
        incrementAttempt: Bool,
        nowMs: Int64
    ) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_items
                SET status = 'FAILED',
                    error_code = ?,
                    error_message = ?,
                    temp_output_path = NULL,
                    attempt_count = attempt_count + ?,
                    updated_at_ms = ?
                WHERE item_id = ?;
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, BatchContractMapper.toDbString(errorCode))
                bindOptionalText(stmt, 2, errorMessage)
                sqlite3_bind_int64(stmt, 3, incrementAttempt ? 1 : 0)
                sqlite3_bind_int64(stmt, 4, nowMs)
                bindText(stmt, 5, itemId)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    func markItemCancelled(itemId: String, nowMs: Int64) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                UPDATE batch_items
                SET status = 'CANCELLED',
                    temp_output_path = NULL,
                    updated_at_ms = ?
                WHERE item_id = ? AND status IN ('QUEUED', 'RUNNING');
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, nowMs)
                bindText(stmt, 2, itemId)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    func cancelJobAndRemainingItems(jobId: String, nowMs: Int64) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let itemSql = """
                UPDATE batch_items
                SET status = 'CANCELLED',
                    temp_output_path = NULL,
                    updated_at_ms = ?
                WHERE job_id = ? AND status IN ('QUEUED', 'RUNNING');
                """
                let itemStmt = try prepareUnlocked(itemSql)
                defer { sqlite3_finalize(itemStmt) }
                sqlite3_bind_int64(itemStmt, 1, nowMs)
                bindText(itemStmt, 2, jobId)
                try stepDoneUnlocked(itemStmt)

                let jobSql = """
                UPDATE batch_jobs
                SET status = 'CANCELLED',
                    updated_at_ms = ?
                WHERE job_id = ?;
                """
                let jobStmt = try prepareUnlocked(jobSql)
                defer { sqlite3_finalize(jobStmt) }
                sqlite3_bind_int64(jobStmt, 1, nowMs)
                bindText(jobStmt, 2, jobId)
                try stepDoneUnlocked(jobStmt)

                try refreshSafetyNetHistoryUnlocked(jobId: jobId, trashStatusOverride: nil, trashExpiresAtMs: nil, nowMs: nowMs)
            }
        }
    }

    /// Atomic Step 3 DB commit: marks item `COMMITTED`, records `committed_uri`, clears `temp_output_path`,
    /// inserts Safety Net mapping (`original_uri <-> compressed_uri`), and refreshes `safety_net_history`
    /// inside a single `BEGIN IMMEDIATE` transaction. Zero duplicate commits on crash recovery!
    func commitItemAtomically(
        jobId: String,
        item: StoredBatchItem,
        originalSizeBytes: Int64,
        compressedSizeBytes: Int64,
        committedUri: String,
        nowMs: Int64
    ) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let effectiveOriginal = max(originalSizeBytes, item.originalSizeBytes)
                let updateItemSql = """
                UPDATE batch_items
                SET status = 'COMMITTED',
                    original_size_bytes = ?,
                    compressed_size_bytes = ?,
                    committed_uri = ?,
                    temp_output_path = NULL,
                    error_code = 'NONE',
                    error_message = NULL,
                    updated_at_ms = ?
                WHERE item_id = ?;
                """
                let uStmt = try prepareUnlocked(updateItemSql)
                defer { sqlite3_finalize(uStmt) }
                sqlite3_bind_int64(uStmt, 1, effectiveOriginal)
                sqlite3_bind_int64(uStmt, 2, max(0, compressedSizeBytes))
                bindText(uStmt, 3, committedUri)
                sqlite3_bind_int64(uStmt, 4, nowMs)
                bindText(uStmt, 5, item.itemId)
                try stepDoneUnlocked(uStmt)

                let mappingId = "map_\(item.itemId)"
                let insertMapSql = """
                INSERT OR REPLACE INTO safety_net_mappings (
                  mapping_id, job_id, item_id, original_uri, compressed_uri, display_name,
                  original_size_bytes, compressed_size_bytes, committed_at_ms,
                  trashed_at_ms, trash_expires_at_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL);
                """
                let mStmt = try prepareUnlocked(insertMapSql)
                defer { sqlite3_finalize(mStmt) }
                bindText(mStmt, 1, mappingId)
                bindText(mStmt, 2, jobId)
                bindText(mStmt, 3, item.itemId)
                bindText(mStmt, 4, item.sourceUri)
                bindText(mStmt, 5, committedUri)
                bindText(mStmt, 6, item.displayName)
                sqlite3_bind_int64(mStmt, 7, effectiveOriginal)
                sqlite3_bind_int64(mStmt, 8, max(0, compressedSizeBytes))
                sqlite3_bind_int64(mStmt, 9, nowMs)
                try stepDoneUnlocked(mStmt)

                let touchJobSql = "UPDATE batch_jobs SET updated_at_ms = ? WHERE job_id = ?;"
                let jStmt = try prepareUnlocked(touchJobSql)
                defer { sqlite3_finalize(jStmt) }
                sqlite3_bind_int64(jStmt, 1, nowMs)
                bindText(jStmt, 2, jobId)
                try stepDoneUnlocked(jStmt)

                try refreshSafetyNetHistoryUnlocked(
                    jobId: jobId,
                    trashStatusOverride: nil,
                    trashExpiresAtMs: nil,
                    nowMs: nowMs
                )
            }
        }
    }

    // MARK: - Crash Recovery (Poison-Pill Guard)

    /// Atomically recovers interrupted `RUNNING` items on startup / worker boot.
    /// Increments `attempt_count` ONLY for interrupted/crashed `RUNNING` items:
    /// - `attempt_count >= 3` -> `FAILED (CORRUPTED_INPUT)` (poison-pill protection)
    /// - `attempt_count < 3` -> `QUEUED` (preserving `sort_order`, clearing `temp_output_path`)
    func recoverOnStartup(nowMs: Int64) throws -> CrashRecoveryReport {
        return try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let selectRunningSql = """
                SELECT item_id, job_id, attempt_count, temp_output_path
                FROM batch_items
                WHERE status = 'RUNNING'
                ORDER BY sort_order ASC;
                """
                let qStmt = try prepareUnlocked(selectRunningSql)
                defer { sqlite3_finalize(qStmt) }

                struct InterruptedRow {
                    let itemId: String
                    let jobId: String
                    let attemptCount: Int64
                    let tempOutputPath: String?
                }

                var interruptedRows: [InterruptedRow] = []
                while sqlite3_step(qStmt) == SQLITE_ROW {
                    guard let itemId = columnText(qStmt, 0),
                          let jobId = columnText(qStmt, 1) else { continue }
                    let attempts = sqlite3_column_int64(qStmt, 2)
                    let tempPath = columnText(qStmt, 3)
                    interruptedRows.append(
                        InterruptedRow(
                            itemId: itemId,
                            jobId: jobId,
                            attemptCount: attempts,
                            tempOutputPath: tempPath
                        )
                    )
                }

                var interruptedItemIds: [String] = []
                var orphanedTempPaths: [String] = []
                var poisonPillItemIds: [String] = []
                var affectedJobIds = Set<String>()

                for row in interruptedRows {
                    interruptedItemIds.append(row.itemId)
                    affectedJobIds.insert(row.jobId)
                    if let tempPath = row.tempOutputPath, !tempPath.isEmpty {
                        orphanedTempPaths.append(tempPath)
                    }

                    let nextAttempts = row.attemptCount + 1
                    if nextAttempts >= BatchQueueDatabase.poisonPillAttemptLimit {
                        poisonPillItemIds.append(row.itemId)
                        let failSql = """
                        UPDATE batch_items
                        SET status = 'FAILED',
                            error_code = 'CORRUPTED_INPUT',
                            error_message = 'Item interrupted/crashed 3 times (poison-pill guard).',
                            temp_output_path = NULL,
                            attempt_count = ?,
                            updated_at_ms = ?
                        WHERE item_id = ?;
                        """
                        let stmt = try prepareUnlocked(failSql)
                        defer { sqlite3_finalize(stmt) }
                        sqlite3_bind_int64(stmt, 1, nextAttempts)
                        sqlite3_bind_int64(stmt, 2, nowMs)
                        bindText(stmt, 3, row.itemId)
                        try stepDoneUnlocked(stmt)
                    } else {
                        let requeueSql = """
                        UPDATE batch_items
                        SET status = 'QUEUED',
                            temp_output_path = NULL,
                            attempt_count = ?,
                            updated_at_ms = ?
                        WHERE item_id = ?;
                        """
                        let stmt = try prepareUnlocked(requeueSql)
                        defer { sqlite3_finalize(stmt) }
                        sqlite3_bind_int64(stmt, 1, nextAttempts)
                        sqlite3_bind_int64(stmt, 2, nowMs)
                        bindText(stmt, 3, row.itemId)
                        try stepDoneUnlocked(stmt)
                    }
                }

                // Collect all jobs stuck in RUNNING or QUEUED
                let runningJobsSql = "SELECT job_id FROM batch_jobs WHERE status IN ('RUNNING', 'QUEUED') ORDER BY created_at_ms ASC;"
                let rjStmt = try prepareUnlocked(runningJobsSql)
                defer { sqlite3_finalize(rjStmt) }
                var candidateJobIds: [String] = []
                while sqlite3_step(rjStmt) == SQLITE_ROW {
                    if let jobId = columnText(rjStmt, 0) {
                        candidateJobIds.append(jobId)
                        affectedJobIds.insert(jobId)
                    }
                }

                var resumableJobIds: [String] = []
                for jobId in candidateJobIds {
                    guard let job = try fetchJobUnlocked(jobId: jobId) else { continue }
                    let counts = try fetchItemCountsUnlocked(jobId: jobId)
                    if counts.queued > 0 {
                        if job.status == .running {
                            let sql = "UPDATE batch_jobs SET status = 'QUEUED', updated_at_ms = ? WHERE job_id = ?;"
                            let uStmt = try prepareUnlocked(sql)
                            defer { sqlite3_finalize(uStmt) }
                            sqlite3_bind_int64(uStmt, 1, nowMs)
                            bindText(uStmt, 2, jobId)
                            try stepDoneUnlocked(uStmt)
                        }
                        resumableJobIds.append(jobId)
                    } else if job.status == .running {
                        let terminalStatus: BatchJobStatus
                        if counts.committed > 0 && !job.trashCompleted && job.autoCommitToGallery {
                            terminalStatus = .awaitingTrash
                        } else if counts.committed == 0 && counts.skippedNoGain == 0 && counts.failed > 0 {
                            terminalStatus = .failed
                        } else {
                            terminalStatus = .completed
                        }
                        let sql = "UPDATE batch_jobs SET status = ?, updated_at_ms = ? WHERE job_id = ?;"
                        let uStmt = try prepareUnlocked(sql)
                        defer { sqlite3_finalize(uStmt) }
                        bindText(uStmt, 1, BatchContractMapper.toDbString(terminalStatus))
                        sqlite3_bind_int64(uStmt, 2, nowMs)
                        bindText(uStmt, 3, jobId)
                        try stepDoneUnlocked(uStmt)
                    }
                }

                for jobId in affectedJobIds {
                    try refreshSafetyNetHistoryUnlocked(jobId: jobId, trashStatusOverride: nil, trashExpiresAtMs: nil, nowMs: nowMs)
                }

                return CrashRecoveryReport(
                    interruptedItemIds: interruptedItemIds,
                    orphanedTempPaths: orphanedTempPaths,
                    poisonPillItemIds: poisonPillItemIds,
                    resumableJobIds: resumableJobIds
                )
            }
        }
    }

    // MARK: - Safety Net 30-Day Ledger & OS Trash Updates

    func upsertSafetyNetHistory(
        jobId: String,
        trashStatusOverride: SafetyNetTrashStatus? = nil,
        trashExpiresAtMs: Int64? = nil,
        nowMs: Int64
    ) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                try refreshSafetyNetHistoryUnlocked(
                    jobId: jobId,
                    trashStatusOverride: trashStatusOverride,
                    trashExpiresAtMs: trashExpiresAtMs,
                    nowMs: nowMs
                )
            }
        }
    }

    func markMappingsTrashed(
        jobId: String,
        mappingIds: [String],
        trashedAtMs: Int64,
        trashExpiresAtMs: Int64,
        trashStatus: SafetyNetTrashStatus,
        markJobCompleted: Bool
    ) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                if !mappingIds.isEmpty {
                    let updateMapSql = """
                    UPDATE safety_net_mappings
                    SET trashed_at_ms = ?,
                        trash_expires_at_ms = ?
                    WHERE mapping_id = ? AND job_id = ?;
                    """
                    let mStmt = try prepareUnlocked(updateMapSql)
                    defer { sqlite3_finalize(mStmt) }
                    for mappingId in mappingIds {
                        sqlite3_reset(mStmt)
                        sqlite3_clear_bindings(mStmt)
                        sqlite3_bind_int64(mStmt, 1, trashedAtMs)
                        sqlite3_bind_int64(mStmt, 2, trashExpiresAtMs)
                        bindText(mStmt, 3, mappingId)
                        bindText(mStmt, 4, jobId)
                        try stepDoneUnlocked(mStmt)
                    }
                }

                if markJobCompleted {
                    let updateJobSql = """
                    UPDATE batch_jobs
                    SET status = 'COMPLETED',
                        trash_completed = 1,
                        updated_at_ms = ?
                    WHERE job_id = ?;
                    """
                    let jStmt = try prepareUnlocked(updateJobSql)
                    defer { sqlite3_finalize(jStmt) }
                    sqlite3_bind_int64(jStmt, 1, trashedAtMs)
                    bindText(jStmt, 2, jobId)
                    try stepDoneUnlocked(jStmt)
                }

                try refreshSafetyNetHistoryUnlocked(
                    jobId: jobId,
                    trashStatusOverride: trashStatus,
                    trashExpiresAtMs: trashExpiresAtMs,
                    nowMs: trashedAtMs
                )
            }
        }
    }

    func listSafetyNetHistory(limit: Int) throws -> [SafetyNetRecord] {
        let clampedLimit = max(1, min(500, limit))
        return try dbQueue.sync {
            let sql = """
            SELECT record_id, job_id, trigger, created_at_ms, trash_expires_at_ms,
                   files_committed, files_trashed, files_skipped_no_gain, files_failed,
                   total_original_bytes, total_compressed_bytes, total_bytes_saved, trash_status
            FROM safety_net_history
            ORDER BY created_at_ms DESC
            LIMIT ?;
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(clampedLimit))

            var records: [SafetyNetRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let recordId = columnText(stmt, 0),
                      let jobId = columnText(stmt, 1),
                      let triggerStr = columnText(stmt, 2),
                      let trashStatusStr = columnText(stmt, 12) else { continue }
                records.append(
                    SafetyNetRecord(
                        recordId: recordId,
                        jobId: jobId,
                        trigger: BatchContractMapper.trigger(fromDb: triggerStr),
                        createdAtEpochMs: sqlite3_column_int64(stmt, 3),
                        trashExpiresAtEpochMs: sqlite3_column_int64(stmt, 4),
                        filesCommitted: sqlite3_column_int64(stmt, 5),
                        filesTrashed: sqlite3_column_int64(stmt, 6),
                        filesSkippedNoGain: sqlite3_column_int64(stmt, 7),
                        filesFailed: sqlite3_column_int64(stmt, 8),
                        totalOriginalBytes: sqlite3_column_int64(stmt, 9),
                        totalCompressedBytes: sqlite3_column_int64(stmt, 10),
                        totalBytesSaved: sqlite3_column_int64(stmt, 11),
                        trashStatus: BatchContractMapper.safetyNetTrashStatus(fromDb: trashStatusStr)
                    )
                )
            }
            return records
        }
    }

    func listSafetyNetMappings(jobId: String, pendingTrashOnly: Bool = false) throws -> [SafetyNetItemMapping] {
        return try dbQueue.sync {
            let sql: String
            if pendingTrashOnly {
                sql = """
                SELECT mapping_id, job_id, item_id, original_uri, compressed_uri, display_name,
                       original_size_bytes, compressed_size_bytes, committed_at_ms,
                       trashed_at_ms, trash_expires_at_ms
                FROM safety_net_mappings
                WHERE job_id = ? AND trashed_at_ms IS NULL
                ORDER BY committed_at_ms ASC;
                """
            } else {
                sql = """
                SELECT mapping_id, job_id, item_id, original_uri, compressed_uri, display_name,
                       original_size_bytes, compressed_size_bytes, committed_at_ms,
                       trashed_at_ms, trash_expires_at_ms
                FROM safety_net_mappings
                WHERE job_id = ?
                ORDER BY committed_at_ms ASC;
                """
            }
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, jobId)

            var mappings: [SafetyNetItemMapping] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let mappingId = columnText(stmt, 0),
                      let rowJobId = columnText(stmt, 1),
                      let itemId = columnText(stmt, 2),
                      let originalUri = columnText(stmt, 3),
                      let compressedUri = columnText(stmt, 4),
                      let displayName = columnText(stmt, 5) else { continue }
                mappings.append(
                    SafetyNetItemMapping(
                        mappingId: mappingId,
                        jobId: rowJobId,
                        itemId: itemId,
                        originalUri: originalUri,
                        compressedUri: compressedUri,
                        displayName: displayName,
                        originalSizeBytes: sqlite3_column_int64(stmt, 6),
                        compressedSizeBytes: sqlite3_column_int64(stmt, 7),
                        committedAtEpochMs: sqlite3_column_int64(stmt, 8),
                        trashedAtEpochMs: columnOptionalInt64(stmt, 9),
                        trashExpiresAtEpochMs: columnOptionalInt64(stmt, 10)
                    )
                )
            }
            return mappings
        }
    }

    // MARK: - Overnight Scanner Exclusion Lock

    /// Returns the exact set of URIs / PHAsset localIdentifiers that Overnight Smart Shrink
    /// MUST NEVER re-select:
    /// (a) BOTH `original_uri` AND `compressed_uri` from `safety_net_mappings`, AND
    /// (b) all `source_uri` from `batch_items` where `status IN ('QUEUED', 'RUNNING', 'COMMITTED', 'SKIPPED_NO_GAIN')`.
    func loadExcludedOvernightUris() throws -> Set<String> {
        return try dbQueue.sync {
            let sql = """
            SELECT original_uri AS uri FROM safety_net_mappings
            UNION
            SELECT compressed_uri AS uri FROM safety_net_mappings
            UNION
            SELECT source_uri AS uri FROM batch_items
            WHERE status IN ('QUEUED', 'RUNNING', 'COMMITTED', 'SKIPPED_NO_GAIN');
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }

            var excluded = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let uri = columnText(stmt, 0), !uri.isEmpty {
                    excluded.insert(uri)
                }
            }
            return excluded
        }
    }

    func loadLiveBatchSourceUris() throws -> Set<String> {
        return try dbQueue.sync {
            let sql = """
            SELECT source_uri FROM batch_items
            WHERE status IN ('QUEUED', 'RUNNING');
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            var live = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let uri = columnText(stmt, 0), !uri.isEmpty {
                    live.insert(uri)
                }
            }
            return live
        }
    }

    // MARK: - Overnight Schedule Config

    static func defaultOvernightConfig() -> OvernightScheduleConfig {
        return OvernightScheduleConfig(
            enabled: false,
            windowStartHour: 23,
            windowStartMinute: 0,
            windowEndHour: 6,
            windowEndMinute: 0,
            minMediaAgeMonths: 3,
            preset: .smartBalance,
            outputFormat: .autoOptimal,
            maxFilesPerNight: 200,
            minBatteryPercent: 20
        )
    }

    func saveOvernightConfig(_ config: OvernightScheduleConfig, nowMs: Int64) throws {
        try dbQueue.sync {
            try inImmediateTransactionUnlocked {
                let sql = """
                INSERT OR REPLACE INTO overnight_config (
                  id, enabled, window_start_hour, window_start_minute,
                  window_end_hour, window_end_minute, min_media_age_months,
                  preset, output_format, max_files_per_night, min_battery_percent, updated_at_ms
                ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, config.enabled ? 1 : 0)
                sqlite3_bind_int64(stmt, 2, config.windowStartHour)
                sqlite3_bind_int64(stmt, 3, config.windowStartMinute)
                sqlite3_bind_int64(stmt, 4, config.windowEndHour)
                sqlite3_bind_int64(stmt, 5, config.windowEndMinute)
                sqlite3_bind_int64(stmt, 6, config.minMediaAgeMonths)
                bindText(stmt, 7, BatchContractMapper.toDbString(config.preset))
                bindText(stmt, 8, BatchContractMapper.toDbString(config.outputFormat))
                sqlite3_bind_int64(stmt, 9, config.maxFilesPerNight)
                sqlite3_bind_int64(stmt, 10, config.minBatteryPercent)
                sqlite3_bind_int64(stmt, 11, nowMs)
                try stepDoneUnlocked(stmt)
            }
        }
    }

    func loadOvernightConfig() throws -> OvernightScheduleConfig {
        return try dbQueue.sync {
            let sql = """
            SELECT enabled, window_start_hour, window_start_minute,
                   window_end_hour, window_end_minute, min_media_age_months,
                   preset, output_format, max_files_per_night, min_battery_percent
            FROM overnight_config
            WHERE id = 1;
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else {
                return BatchQueueDatabase.defaultOvernightConfig()
            }
            return OvernightScheduleConfig(
                enabled: sqlite3_column_int64(stmt, 0) != 0,
                windowStartHour: sqlite3_column_int64(stmt, 1),
                windowStartMinute: sqlite3_column_int64(stmt, 2),
                windowEndHour: sqlite3_column_int64(stmt, 3),
                windowEndMinute: sqlite3_column_int64(stmt, 4),
                minMediaAgeMonths: sqlite3_column_int64(stmt, 5),
                preset: BatchContractMapper.preset(fromDb: columnText(stmt, 6) ?? "SMART_BALANCE"),
                outputFormat: BatchContractMapper.outputFormat(fromDb: columnText(stmt, 7) ?? "AUTO_OPTIMAL"),
                maxFilesPerNight: sqlite3_column_int64(stmt, 8),
                minBatteryPercent: sqlite3_column_int64(stmt, 9)
            )
        }
    }

    /// Exposes journal mode string for verification tests.
    func queryJournalMode() throws -> String {
        return try dbQueue.sync {
            let stmt = try prepareUnlocked("PRAGMA journal_mode;")
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW, let mode = columnText(stmt, 0) {
                return mode
            }
            return ""
        }
    }

    // MARK: - Internal Unlocked Queries

    private struct ItemAggregates {
        let total: Int64
        let queued: Int64
        let running: Int64
        let committed: Int64
        let skippedNoGain: Int64
        let failed: Int64
        let cancelled: Int64
        let totalOriginalAllBytes: Int64
        let totalOriginalCommittedBytes: Int64
        let totalCompressedCommittedBytes: Int64
        let totalBytesSaved: Int64
    }

    private func fetchJobUnlocked(jobId: String) throws -> StoredBatchJob? {
        let sql = """
        SELECT job_id, trigger, preset, output_format, strip_privacy_metadata,
               auto_commit_to_gallery, status, created_at_ms, updated_at_ms,
               thermal_cooldown_until_ms, trash_completed, last_error_message
        FROM batch_jobs
        WHERE job_id = ?;
        """
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, jobId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        guard let id = columnText(stmt, 0),
              let trigger = columnText(stmt, 1),
              let preset = columnText(stmt, 2),
              let format = columnText(stmt, 3),
              let status = columnText(stmt, 6) else {
            return nil
        }
        return StoredBatchJob(
            jobId: id,
            trigger: BatchContractMapper.trigger(fromDb: trigger),
            preset: BatchContractMapper.preset(fromDb: preset),
            outputFormat: BatchContractMapper.outputFormat(fromDb: format),
            stripPrivacyMetadata: sqlite3_column_int64(stmt, 4) != 0,
            autoCommitToGallery: sqlite3_column_int64(stmt, 5) != 0,
            status: BatchContractMapper.jobStatus(fromDb: status),
            createdAtMs: sqlite3_column_int64(stmt, 7),
            updatedAtMs: sqlite3_column_int64(stmt, 8),
            thermalCooldownUntilMs: sqlite3_column_int64(stmt, 9),
            trashCompleted: sqlite3_column_int64(stmt, 10) != 0,
            lastErrorMessage: columnText(stmt, 11)
        )
    }

    private func fetchJobItemsUnlocked(jobId: String, statusFilter: BatchItemStatus?) throws -> [StoredBatchItem] {
        let sql: String
        if statusFilter != nil {
            sql = """
            SELECT item_id, job_id, sort_order, source_uri, display_name, media_type,
                   album_name, creation_time_ms, original_size_bytes, compressed_size_bytes,
                   target_size_bytes, max_dimension_px, mute_audio, status, error_code,
                   error_message, temp_output_path, committed_uri, attempt_count, updated_at_ms
            FROM batch_items
            WHERE job_id = ? AND status = ?
            ORDER BY sort_order ASC;
            """
        } else {
            sql = """
            SELECT item_id, job_id, sort_order, source_uri, display_name, media_type,
                   album_name, creation_time_ms, original_size_bytes, compressed_size_bytes,
                   target_size_bytes, max_dimension_px, mute_audio, status, error_code,
                   error_message, temp_output_path, committed_uri, attempt_count, updated_at_ms
            FROM batch_items
            WHERE job_id = ?
            ORDER BY sort_order ASC;
            """
        }
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, jobId)
        if let filter = statusFilter {
            bindText(stmt, 2, BatchContractMapper.toDbString(filter))
        }

        var items: [StoredBatchItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let itemId = columnText(stmt, 0),
                  let rowJobId = columnText(stmt, 1),
                  let sourceUri = columnText(stmt, 3),
                  let displayName = columnText(stmt, 4),
                  let mediaTypeStr = columnText(stmt, 5),
                  let statusStr = columnText(stmt, 13),
                  let errorCodeStr = columnText(stmt, 14) else { continue }
            items.append(
                StoredBatchItem(
                    itemId: itemId,
                    jobId: rowJobId,
                    sortOrder: sqlite3_column_int64(stmt, 2),
                    sourceUri: sourceUri,
                    displayName: displayName,
                    mediaType: BatchContractMapper.mediaType(fromDb: mediaTypeStr),
                    albumName: columnText(stmt, 6),
                    creationTimeMs: columnOptionalInt64(stmt, 7),
                    originalSizeBytes: sqlite3_column_int64(stmt, 8),
                    compressedSizeBytes: sqlite3_column_int64(stmt, 9),
                    targetSizeBytes: columnOptionalInt64(stmt, 10),
                    maxDimensionPx: columnOptionalInt64(stmt, 11),
                    muteAudio: sqlite3_column_int64(stmt, 12) != 0,
                    status: BatchContractMapper.itemStatus(fromDb: statusStr),
                    errorCode: BatchContractMapper.errorCode(fromDb: errorCodeStr),
                    errorMessage: columnText(stmt, 15),
                    tempOutputPath: columnText(stmt, 16),
                    committedUri: columnText(stmt, 17),
                    attemptCount: sqlite3_column_int64(stmt, 18),
                    updatedAtMs: sqlite3_column_int64(stmt, 19)
                )
            )
        }
        return items
    }

    private func fetchItemCountsUnlocked(jobId: String) throws -> ItemAggregates {
        let sql = """
        SELECT
          COUNT(*),
          COALESCE(SUM(CASE WHEN status = 'QUEUED' THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'RUNNING' THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'COMMITTED' THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'SKIPPED_NO_GAIN' THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'FAILED' THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'CANCELLED' THEN 1 ELSE 0 END), 0),
          COALESCE(SUM(original_size_bytes), 0),
          COALESCE(SUM(CASE WHEN status = 'COMMITTED' THEN original_size_bytes ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'COMMITTED' THEN compressed_size_bytes ELSE 0 END), 0),
          COALESCE(SUM(CASE WHEN status = 'COMMITTED' AND original_size_bytes > compressed_size_bytes
                            THEN original_size_bytes - compressed_size_bytes ELSE 0 END), 0)
        FROM batch_items
        WHERE job_id = ?;
        """
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, jobId)
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return ItemAggregates(
                total: 0, queued: 0, running: 0, committed: 0, skippedNoGain: 0,
                failed: 0, cancelled: 0, totalOriginalAllBytes: 0,
                totalOriginalCommittedBytes: 0, totalCompressedCommittedBytes: 0, totalBytesSaved: 0
            )
        }
        return ItemAggregates(
            total: sqlite3_column_int64(stmt, 0),
            queued: sqlite3_column_int64(stmt, 1),
            running: sqlite3_column_int64(stmt, 2),
            committed: sqlite3_column_int64(stmt, 3),
            skippedNoGain: sqlite3_column_int64(stmt, 4),
            failed: sqlite3_column_int64(stmt, 5),
            cancelled: sqlite3_column_int64(stmt, 6),
            totalOriginalAllBytes: sqlite3_column_int64(stmt, 7),
            totalOriginalCommittedBytes: sqlite3_column_int64(stmt, 8),
            totalCompressedCommittedBytes: sqlite3_column_int64(stmt, 9),
            totalBytesSaved: sqlite3_column_int64(stmt, 10)
        )
    }

    private func fetchPendingTrashCountUnlocked(jobId: String) throws -> Int64 {
        let sql = "SELECT COUNT(*) FROM safety_net_mappings WHERE job_id = ? AND trashed_at_ms IS NULL;"
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, jobId)
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
    }

    private func fetchTrashedCountUnlocked(jobId: String) throws -> Int64 {
        let sql = "SELECT COUNT(*) FROM safety_net_mappings WHERE job_id = ? AND trashed_at_ms IS NOT NULL;"
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, jobId)
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
    }

    private func buildJobSnapshotUnlocked(
        jobId: String,
        thermalState: BatchThermalState,
        cooldownSecondsRemaining: Int64
    ) throws -> BatchJobSnapshot? {
        guard let job = try fetchJobUnlocked(jobId: jobId) else {
            return nil
        }
        let agg = try fetchItemCountsUnlocked(jobId: jobId)
        let pendingTrash = try fetchPendingTrashCountUnlocked(jobId: jobId)
        let terminalCount = agg.committed + agg.skippedNoGain + agg.failed + agg.cancelled
        let progress: Double
        if agg.total <= 0 {
            progress = 1.0
        } else {
            progress = min(1.0, max(0.0, Double(terminalCount) / Double(agg.total)))
        }

        return BatchJobSnapshot(
            jobId: job.jobId,
            trigger: job.trigger,
            status: job.status,
            createdAtEpochMs: job.createdAtMs,
            updatedAtEpochMs: job.updatedAtMs,
            totalCount: agg.total,
            queuedCount: agg.queued,
            runningCount: agg.running,
            committedCount: agg.committed,
            skippedNoGainCount: agg.skippedNoGain,
            failedCount: agg.failed,
            cancelledCount: agg.cancelled,
            totalOriginalBytes: agg.totalOriginalAllBytes,
            totalCompressedBytes: agg.totalCompressedCommittedBytes,
            totalBytesSaved: agg.totalBytesSaved,
            overallProgress: progress,
            currentThermalState: thermalState,
            thermalCooldownSecondsRemaining: max(0, cooldownSecondsRemaining),
            pendingTrashCount: pendingTrash,
            trashCompleted: job.trashCompleted,
            lastErrorMessage: job.lastErrorMessage
        )
    }

    private func refreshSafetyNetHistoryUnlocked(
        jobId: String,
        trashStatusOverride: SafetyNetTrashStatus?,
        trashExpiresAtMs: Int64?,
        nowMs: Int64
    ) throws {
        guard let job = try fetchJobUnlocked(jobId: jobId) else { return }
        let agg = try fetchItemCountsUnlocked(jobId: jobId)
        let trashedCount = try fetchTrashedCountUnlocked(jobId: jobId)

        let existingSql = "SELECT trash_status, trash_expires_at_ms FROM safety_net_history WHERE job_id = ?;"
        let eStmt = try prepareUnlocked(existingSql)
        defer { sqlite3_finalize(eStmt) }
        bindText(eStmt, 1, jobId)

        var existingStatus: SafetyNetTrashStatus = .pending
        var existingExpiresAt: Int64 = 0
        if sqlite3_step(eStmt) == SQLITE_ROW {
            if let s = columnText(eStmt, 0) {
                existingStatus = BatchContractMapper.safetyNetTrashStatus(fromDb: s)
            }
            existingExpiresAt = sqlite3_column_int64(eStmt, 1)
        }

        let finalTrashStatus = trashStatusOverride ?? existingStatus
        let finalExpiresAt = trashExpiresAtMs ?? existingExpiresAt
        let recordId = "rec_\(jobId)"

        let upsertSql = """
        INSERT INTO safety_net_history (
          record_id, job_id, trigger, created_at_ms, trash_expires_at_ms,
          files_committed, files_trashed, files_skipped_no_gain, files_failed,
          total_original_bytes, total_compressed_bytes, total_bytes_saved, trash_status
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(job_id) DO UPDATE SET
          trash_expires_at_ms = excluded.trash_expires_at_ms,
          files_committed = excluded.files_committed,
          files_trashed = excluded.files_trashed,
          files_skipped_no_gain = excluded.files_skipped_no_gain,
          files_failed = excluded.files_failed,
          total_original_bytes = excluded.total_original_bytes,
          total_compressed_bytes = excluded.total_compressed_bytes,
          total_bytes_saved = excluded.total_bytes_saved,
          trash_status = excluded.trash_status;
        """
        let uStmt = try prepareUnlocked(upsertSql)
        defer { sqlite3_finalize(uStmt) }

        bindText(uStmt, 1, recordId)
        bindText(uStmt, 2, jobId)
        bindText(uStmt, 3, BatchContractMapper.toDbString(job.trigger))
        sqlite3_bind_int64(uStmt, 4, job.createdAtMs > 0 ? job.createdAtMs : nowMs)
        sqlite3_bind_int64(uStmt, 5, finalExpiresAt)
        sqlite3_bind_int64(uStmt, 6, agg.committed)
        sqlite3_bind_int64(uStmt, 7, trashedCount)
        sqlite3_bind_int64(uStmt, 8, agg.skippedNoGain)
        sqlite3_bind_int64(uStmt, 9, agg.failed)
        sqlite3_bind_int64(uStmt, 10, agg.totalOriginalCommittedBytes)
        sqlite3_bind_int64(uStmt, 11, agg.totalCompressedCommittedBytes)
        sqlite3_bind_int64(uStmt, 12, agg.totalBytesSaved)
        bindText(uStmt, 13, BatchContractMapper.toDbString(finalTrashStatus))
        try stepDoneUnlocked(uStmt)
    }

    // MARK: - Low-Level SQLite3 Helpers

    private func inImmediateTransactionUnlocked<T>(_ body: () throws -> T) throws -> T {
        try execUnlocked("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execUnlocked("COMMIT;")
            return result
        } catch {
            try? execUnlocked("ROLLBACK;")
            throw error
        }
    }

    private func execUnlocked(_ sql: String) throws {
        guard let handle = db else {
            throw BatchQueueDatabaseError.executionFailed("SQLite handle is closed.")
        }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errMsg = errMsg {
                sqlite3_free(errMsg)
            }
            throw BatchQueueDatabaseError.executionFailed(message)
        }
    }

    private func prepareUnlocked(_ sql: String) throws -> OpaquePointer {
        guard let handle = db else {
            throw BatchQueueDatabaseError.prepareFailed("SQLite handle is closed.")
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            let message = String(cString: sqlite3_errmsg(handle))
            throw BatchQueueDatabaseError.prepareFailed("\(message) [sql: \(sql)]")
        }
        return prepared
    }

    private func stepDoneUnlocked(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_step code \(rc)"
            throw BatchQueueDatabaseError.stepFailed(message)
        }
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, SQLITE_TRANSIENT)
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value = value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt64(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64?) {
        if let value = value {
            sqlite3_bind_int64(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let raw = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: raw)
    }

    private func columnOptionalInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_int64(stmt, index)
    }
}
