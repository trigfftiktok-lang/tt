import Foundation
import CryptoKit
import Darwin

// MARK: - Models

enum BackupFeature: String, Codable, CaseIterable, Identifiable {
    case patch
    case gestalt
    case keypad
    case file
    case wallpaper
    case manual
    /// Migration engine (folder copy, config-apply, launch artwork).
    case migration

    var id: String { rawValue }
}

enum BackupKind: String, Codable, CaseIterable {
    /// The first version of a target this app ever saw. Never overwritten.
    case original
    /// A snapshot taken immediately before a write.
    case version
    /// A user-created restore point.
    case manual
}

struct BackupRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let kind: BackupKind
    let feature: BackupFeature
    /// Absolute path of the file this record protects.
    let targetPath: String
    let containerPath: String?
    let bundleID: String?
    /// Path relative to the backup root, e.g. `Versions/.../payload`.
    let payloadRelativePath: String
    let sha256: String
    let byteCount: Int64
    let fileDevice: UInt64?
    let fileInode: UInt64?
    let createdAt: Date
    let reason: String
    let appVersion: String
    let osBuild: String
    var pinned: Bool

    var fileName: String {
        (targetPath as NSString).lastPathComponent
    }

    func payloadURL(rootURL: URL) -> URL {
        rootURL.appendingPathComponent(payloadRelativePath)
    }
}

struct BackupJournal: Codable, Identifiable, Equatable {
    let id: UUID
    let targetPath: String
    let feature: BackupFeature
    let backupRecordID: UUID
    let createdAt: Date
    let reason: String
}

private struct BackupManifest: Codable {
    var version: Int
    var records: [BackupRecord]

    static let empty = BackupManifest(version: 1, records: [])
}

enum BackupError: Error, Equatable {
    case targetMissing(String)
    case targetNotRegularFile(String)
    case targetIsSymbolicLink(String)
    case backupFailed(String)
    case backupVerificationFailed(String)
    case restoreFailed(String)
    case writeFailed(String)
    case readBackMismatch(String)
    case originalIsProtected(String)
    case recordMissing(String)
    case journalFailed(String)
}

extension BackupError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .targetMissing(let path): return "Target does not exist: \(path)"
        case .targetNotRegularFile(let path): return "Target is not a regular file: \(path)"
        case .targetIsSymbolicLink(let path): return "Symbolic links are not supported: \(path)"
        case .backupFailed(let detail): return "Backup failed: \(detail)"
        case .backupVerificationFailed(let detail): return "Backup verification failed: \(detail)"
        case .restoreFailed(let detail): return "Restore failed: \(detail)"
        case .writeFailed(let detail): return "Write failed: \(detail)"
        case .readBackMismatch(let path): return "Written contents did not verify: \(path)"
        case .originalIsProtected(let path): return "Original backups cannot be deleted: \(path)"
        case .recordMissing(let id): return "Backup record not found: \(id)"
        case .journalFailed(let detail): return "Journal operation failed: \(detail)"
        }
    }

    var localizationKey: String {
        switch self {
        case .targetMissing: return "backup.error.target_missing"
        case .targetNotRegularFile: return "backup.error.not_regular"
        case .targetIsSymbolicLink: return "backup.error.symlink"
        case .backupFailed: return "backup.error.backup_failed"
        case .backupVerificationFailed: return "backup.error.verify_failed"
        case .restoreFailed: return "backup.error.restore_failed"
        case .writeFailed: return "backup.error.write_failed"
        case .readBackMismatch: return "backup.error.readback"
        case .originalIsProtected: return "backup.error.original_protected"
        case .recordMissing: return "backup.error.record_missing"
        case .journalFailed: return "backup.error.journal"
        }
    }
}

// MARK: - Backup center

/// Storage for originals, per-write versions and manual restore points.
///
/// All writes in the app are expected to go through `VerifiedFileWriter`,
/// which snapshots the target before touching it. The center is deliberately
/// Foundation-only so the policy can be exercised by the macOS test harness.
final class BackupCenter {
    static let shared = BackupCenter()

    let rootURL: URL
    private let fileManager: FileManager
    private let lock = NSRecursiveLock()
    private var manifest = BackupManifest.empty
    private var batchDepth = 0
    private var manifestDirty = false
    private var versionsDirty = false
    private var activeRestoreRecordIDs: Set<UUID> = []

    private static let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
    private static let osBuild: String = {
        func sysctlString(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var buffer = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
            return String(cString: buffer)
        }
        let machine = sysctlString("hw.machine") ?? "unknown"
        let build = sysctlString("kern.osversion") ?? ProcessInfo.processInfo.operatingSystemVersionString
        return "\(machine) \(build)"
    }()

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let base = (try? fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            let modernRoot = base
                .appendingPathComponent("5013", isDirectory: true)
                .appendingPathComponent("Backups", isDirectory: true)
            let legacyRoot = base
                .appendingPathComponent("3106", isDirectory: true)
                .appendingPathComponent("Backups", isDirectory: true)
            if !fileManager.fileExists(atPath: modernRoot.path),
               fileManager.fileExists(atPath: legacyRoot.path) {
                try? fileManager.createDirectory(
                    at: modernRoot.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? fileManager.moveItem(at: legacyRoot, to: modernRoot)
            }
            self.rootURL = modernRoot
        }
        prepareDirectories()
        loadManifest()
    }

    private var originalRecordsByKey: [String: BackupRecord] = [:]

    private static func originalIndexKey(feature: BackupFeature, targetPath: String) -> String {
        "\(feature.rawValue)\0\(targetPath)"
    }

    private func rebuildOriginalIndexLocked() {
        var indexed: [String: BackupRecord] = [:]
        indexed.reserveCapacity(manifest.records.count)
        for record in manifest.records where record.kind == .original {
            indexed[Self.originalIndexKey(feature: record.feature, targetPath: record.targetPath)] = record
        }
        originalRecordsByKey = indexed
    }

    var isInBatch: Bool {
        lock.lock()
        let active = batchDepth > 0
        lock.unlock()
        return active
    }

    private var originalsURL: URL { rootURL.appendingPathComponent("Originals", isDirectory: true) }
    private var versionsURL: URL { rootURL.appendingPathComponent("Versions", isDirectory: true) }
    private var manualURL: URL { rootURL.appendingPathComponent("Manual", isDirectory: true) }
    private var journalsURL: URL { rootURL.appendingPathComponent("Journals", isDirectory: true) }
    private var manifestURL: URL { rootURL.appendingPathComponent("manifest.json") }

    private func prepareDirectories() {
        for directory in [rootURL, originalsURL, versionsURL, manualURL, journalsURL] {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableRoot = rootURL
        try? mutableRoot.setResourceValues(values)
    }

    // MARK: Queries

    /// Re-read the manifest from disk. Full-backup restore overwrites
    /// manifest.json behind this instance's back; without this call the
    /// stale in-memory manifest would be persisted over the restored one
    /// by the next verified write, silently dropping every reinstalled
    /// record.
    func reloadFromDisk() {
        lock.lock()
        defer { lock.unlock() }
        loadManifest()
    }

    func records(feature: BackupFeature? = nil) -> [BackupRecord] {
        lock.lock()
        defer { lock.unlock() }
        let records = feature.map { value in manifest.records.filter { $0.feature == value } }
            ?? manifest.records
        return records.sorted { $0.createdAt > $1.createdAt }
    }

    func record(id: UUID) -> BackupRecord? {
        lock.lock()
        defer { lock.unlock() }
        return manifest.records.first { $0.id == id }
    }

    func storageUsage() -> Int64 {
        lock.lock()
        let records = manifest.records
        lock.unlock()
        return records.reduce(0) { $0 + $1.byteCount }
    }

    @discardableResult
    func performBatch<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        batchDepth += 1
        lock.unlock()
        defer {
            lock.lock()
            batchDepth -= 1
            if batchDepth == 0 {
                if versionsDirty {
                    versionsDirty = false
                    purgeVersionsLocked()
                }
                if manifestDirty {
                    manifestDirty = false
                    try? saveManifestLocked()
                }
            }
            lock.unlock()
        }
        return try operation()
    }

    private func flushManifestOrDeferLocked() throws {
        if batchDepth > 0 {
            manifestDirty = true
        } else {
            try saveManifestLocked()
        }
    }

    private func flushVersionsOrDeferLocked() {
        if batchDepth > 0 {
            versionsDirty = true
        } else {
            purgeVersionsLocked()
        }
    }

    // MARK: Snapshotting

    @discardableResult
    func recordOriginalIfNeeded(
        target: URL,
        feature: BackupFeature,
        containerPath: String? = nil,
        bundleID: String? = nil,
        reason: String
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }
        return try recordOriginalLocked(
            target: target,
            feature: feature,
            containerPath: containerPath,
            bundleID: bundleID,
            reason: reason
        )
    }

    private func recordOriginalLocked(
        target: URL,
        feature: BackupFeature,
        containerPath: String?,
        bundleID: String?,
        reason: String
    ) throws -> BackupRecord {
        let path = target.standardizedFileURL.path
        let key = Self.originalIndexKey(feature: feature, targetPath: path)
        if let existing = originalRecordsByKey[key] {
            return existing
        }

        let identity = try regularFileIdentity(target)
        let directory = originalsURL
            .appendingPathComponent(feature.rawValue, isDirectory: true)
            .appendingPathComponent(targetKey(for: path), isDirectory: true)
        let payload = directory.appendingPathComponent("payload")
        try prepareNewOriginalDirectory(directory)
        let hash = try copyAndHash(from: target, to: payload)

        let record = BackupRecord(
            id: UUID(),
            kind: .original,
            feature: feature,
            targetPath: path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: hash,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: reason,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: true
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        originalRecordsByKey[key] = record
        try flushManifestOrDeferLocked()
        return record
    }

    @discardableResult
    func recordOriginalFromVerifiedCopyIfNeeded(
        target: URL,
        copiedSource: URL,
        sha256Hex: String,
        feature: BackupFeature,
        containerPath: String? = nil,
        bundleID: String? = nil,
        reason: String
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }
        let path = target.standardizedFileURL.path
        let key = Self.originalIndexKey(feature: feature, targetPath: path)
        if let existing = originalRecordsByKey[key] {
            return existing
        }

        let identity = try regularFileIdentity(target)
        let directory = originalsURL
            .appendingPathComponent(feature.rawValue, isDirectory: true)
            .appendingPathComponent(targetKey(for: path), isDirectory: true)
        let payload = directory.appendingPathComponent("payload")
        try prepareNewOriginalDirectory(directory)
        try cloneOrCopy(from: copiedSource, to: payload)

        let record = BackupRecord(
            id: UUID(),
            kind: .original,
            feature: feature,
            targetPath: path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: sha256Hex,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: reason,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: true
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        originalRecordsByKey[key] = record
        try flushManifestOrDeferLocked()
        return record
    }

    @discardableResult
    func createVersionSnapshot(
        target: URL,
        feature: BackupFeature,
        containerPath: String? = nil,
        bundleID: String? = nil,
        reason: String
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }
        return try createVersionLocked(
            target: target,
            feature: feature,
            containerPath: containerPath,
            bundleID: bundleID,
            reason: reason
        )
    }

    private func createVersionLocked(
        target: URL,
        feature: BackupFeature,
        containerPath: String?,
        bundleID: String?,
        reason: String
    ) throws -> BackupRecord {
        _ = try recordOriginalLocked(
            target: target,
            feature: feature,
            containerPath: containerPath,
            bundleID: bundleID,
            reason: "original before \(reason)"
        )

        let identity = try regularFileIdentity(target)
        let stamp = Self.timestampFormatter.string(from: Date())
        let suffix = String(UUID().uuidString.prefix(8))
        let directory = versionsURL.appendingPathComponent(
            "\(stamp)-\(targetKey(for: target.standardizedFileURL.path))-\(suffix)",
            isDirectory: true
        )
        let payload = directory.appendingPathComponent("payload")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let hash = try copyAndHash(from: target, to: payload)

        let record = BackupRecord(
            id: UUID(),
            kind: .version,
            feature: feature,
            targetPath: target.standardizedFileURL.path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: hash,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: reason,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: false
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        try flushManifestOrDeferLocked()
        flushVersionsOrDeferLocked()
        return record
    }

    @discardableResult
    func manualBackup(
        target: URL,
        feature: BackupFeature,
        label: String,
        containerPath: String? = nil,
        bundleID: String? = nil
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }

        let identity = try regularFileIdentity(target)
        let stamp = Self.timestampFormatter.string(from: Date())
        let safeLabel = label
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .prefix(48)
        let suffix = String(UUID().uuidString.prefix(8))
        let directory = manualURL.appendingPathComponent(
            "\(stamp)-\(safeLabel)-\(suffix)",
            isDirectory: true
        )
        let payload = directory.appendingPathComponent("payload")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try cloneOrCopy(from: target, to: payload)
        let hash = try hashFile(payload)
        let sourceHash = try hashFile(target)
        guard hash == sourceHash else {
            throw BackupError.backupVerificationFailed("manual copy hash mismatch \(target.path)")
        }

        let record = BackupRecord(
            id: UUID(),
            kind: .manual,
            feature: feature,
            targetPath: target.standardizedFileURL.path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: hash,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: label,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: false
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        try saveManifestLocked()
        return record
    }

    // MARK: Restore / delete / pin

    func restore(_ suppliedRecord: BackupRecord) throws {
        lock.lock()
        defer { lock.unlock() }

        let record = try authoritativeRecordLocked(suppliedRecord)
        let payload = try validatedPayloadURL(for: record)
        activeRestoreRecordIDs.insert(record.id)
        defer { activeRestoreRecordIDs.remove(record.id) }
        let payloadHash = try hashFile(payload)
        guard payloadHash == record.sha256 else {
            throw BackupError.restoreFailed("payload hash mismatch \(record.id.uuidString)")
        }

        let target = URL(fileURLWithPath: record.targetPath)
        var beforeRestore: BackupRecord?
        if fileManager.fileExists(atPath: target.path) {
            // Make the restore itself undoable before touching the target.
            beforeRestore = try createVersionLocked(
                target: target,
                feature: record.feature,
                containerPath: record.containerPath,
                bundleID: record.bundleID,
                reason: "before restore of \(record.id.uuidString.prefix(8))"
            )
        }

        do {
            let data = try Data(contentsOf: payload, options: .mappedIfSafe)
            var writtenIdentity: (device: dev_t, inode: ino_t)?
            try SQLiteSidecarPolicy.performRestore(
                target: target,
                replacement: payload,
                snapshot: { sidecar in
                    let version = try self.createVersionLocked(
                        target: sidecar, feature: record.feature,
                        containerPath: record.containerPath, bundleID: record.bundleID,
                        reason: "before SQLite restore of \(record.id.uuidString.prefix(8))"
                    )
                    return try self.validatedPayloadURL(for: version)
                },
                writeMain: {
                    try self.writeDataInPlace(data, to: target)
                    var current = stat()
                    if lstat(target.path, &current) == 0 {
                        writtenIdentity = (current.st_dev, current.st_ino)
                    }
                    guard try self.hashFile(target) == record.sha256 else {
                        throw BackupError.restoreFailed("restored file hash mismatch \(record.targetPath)")
                    }
                },
                rollbackMain: {
                    var current = stat()
                    guard lstat(target.path, &current) == 0 else {
                        if errno == ENOENT, beforeRestore == nil { return }
                        throw BackupError.restoreFailed("target unavailable during recovery \(record.targetPath)")
                    }
                    guard (current.st_mode & S_IFMT) == S_IFREG else {
                        throw BackupError.targetNotRegularFile(record.targetPath)
                    }
                    if let previous = beforeRestore {
                        guard previous.fileDevice == UInt64(current.st_dev),
                              previous.fileInode == UInt64(current.st_ino) else {
                            throw BackupError.restoreFailed("target changed during recovery \(record.targetPath)")
                        }
                        let recovery = try self.validatedPayloadURL(for: previous)
                        guard try self.hashFile(recovery) == previous.sha256 else {
                            throw BackupError.restoreFailed("recovery snapshot did not verify")
                        }
                        try self.writeDataInPlace(Data(contentsOf: recovery), to: target)
                        guard try self.hashFile(target) == previous.sha256 else {
                            throw BackupError.restoreFailed("main-file recovery did not verify")
                        }
                    } else {
                        guard let identity = writtenIdentity,
                              current.st_dev == identity.device, current.st_ino == identity.inode else {
                            throw BackupError.restoreFailed("new target changed during recovery")
                        }
                        try self.fileManager.removeItem(at: target)
                    }
                }
            )
        } catch let error as SQLiteRestoreError {
            throw error
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.restoreFailed(error.localizedDescription)
        }
    }

    func setPinned(_ pinned: Bool, recordID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let index = manifest.records.firstIndex(where: { $0.id == recordID }) else {
            throw BackupError.recordMissing(recordID.uuidString)
        }
        manifest.records[index].pinned = pinned
        try saveManifestLocked()
    }

    func delete(_ suppliedRecord: BackupRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        let record = try authoritativeRecordLocked(suppliedRecord)
        guard record.kind != .original else {
            throw BackupError.originalIsProtected(record.targetPath)
        }
        try removeRecordFilesLocked(record)
        manifest.records.removeAll { $0.id == record.id }
        try saveManifestLocked()
    }

    // MARK: Journals

    func beginJournal(
        target: URL,
        feature: BackupFeature,
        backupRecordID: UUID,
        reason: String
    ) throws -> UUID {
        lock.lock()
        defer { lock.unlock() }
        let journal = BackupJournal(
            id: UUID(),
            targetPath: target.standardizedFileURL.path,
            feature: feature,
            backupRecordID: backupRecordID,
            createdAt: Date(),
            reason: reason
        )
        guard recordForJournalLocked(journal) != nil else {
            throw BackupError.journalFailed("journal does not match its backup record")
        }
        do {
            let data = try Self.encoder.encode(journal)
            let url = try validatedJournalDirectory().appendingPathComponent("\(journal.id.uuidString).json")
            try data.write(to: url, options: .atomic)
            return journal.id
        } catch {
            throw BackupError.journalFailed(error.localizedDescription)
        }
    }

    func commitJournal(_ id: UUID) {
        guard let directory = try? validatedJournalDirectory() else { return }
        let url = directory.appendingPathComponent("\(id.uuidString).json")
        _ = unlink(url.path)
    }

    func pendingJournals() -> [BackupJournal] {
        lock.lock()
        defer { lock.unlock() }
        guard let directory = try? validatedJournalDirectory(),
              let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? readBoundedMetadata(at: url),
                  let journal = try? Self.decoder.decode(BackupJournal.self, from: data),
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) == journal.id else {
                return nil
            }
            return journal
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Restores every unfinished journal's backup. Returns the restored count.
    @discardableResult
    func recoverPendingJournals() -> Int {
        lock.lock()
        defer { lock.unlock() }
        var restored = 0
        for journal in pendingJournals() {
            guard let record = recordForJournalLocked(journal) else { continue }
            if (try? restore(record)) != nil {
                commitJournal(journal.id)
                restored += 1
            }
        }
        return restored
    }

    // MARK: Writing

    /// Writes in place, preserving the target's inode, owner and xattrs.
    /// Missing targets are created atomically. The caller is responsible for
    /// having a backup when the target already exists.
    func writeDataInPlace(
        _ data: Data,
        to target: URL,
        syncToDisk: Bool = true,
        progress: ((Int64) -> Void)? = nil
    ) throws {
        let path = target.standardizedFileURL.path
        var existing = stat()
        let exists = lstat(path, &existing) == 0

        if exists {
            guard (existing.st_mode & S_IFMT) != S_IFLNK else {
                throw BackupError.targetIsSymbolicLink(path)
            }
            guard (existing.st_mode & S_IFMT) == S_IFREG else {
                throw BackupError.targetNotRegularFile(path)
            }

            let descriptor = open(path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else {
                throw BackupError.writeFailed("open \(path) errno \(errno)")
            }
            defer { close(descriptor) }

            var opened = stat()
            guard fstat(descriptor, &opened) == 0,
                  opened.st_dev == existing.st_dev,
                  opened.st_ino == existing.st_ino else {
                throw BackupError.writeFailed("target changed while opening \(path)")
            }

            do {
                try writeAll(data, to: descriptor, progress: progress)
                guard ftruncate(descriptor, off_t(data.count)) == 0 else {
                    throw BackupError.writeFailed("truncate \(path) errno \(errno)")
                }
                if syncToDisk {
                    guard fsync(descriptor) == 0 else {
                        throw BackupError.writeFailed("fsync \(path) errno \(errno)")
                    }
                }
            } catch let error as BackupError {
                throw error
            } catch {
                throw BackupError.writeFailed(error.localizedDescription)
            }
        } else {
            do {
                try fileManager.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: target, options: syncToDisk ? .atomic : [])
                progress?(Int64(data.count))
            } catch {
                throw BackupError.writeFailed(error.localizedDescription)
            }
        }
    }

    private func writeAll(
        _ data: Data,
        to descriptor: Int32,
        progress: ((Int64) -> Void)? = nil
    ) throws {
        var offset = 0
        var lastReportedOffset = 0
        var lastReportedAt = DispatchTime.now().uptimeNanoseconds

        func reportProgress(_ bytes: Int) {
            guard let progress else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = now - lastReportedAt
            guard bytes == data.count
                    || bytes - lastReportedOffset >= 1_048_576
                    || elapsed >= 50_000_000 else { return }
            lastReportedOffset = bytes
            lastReportedAt = now
            progress(Int64(bytes))
        }

        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < raw.count {
                let written = write(descriptor, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw BackupError.writeFailed("write errno \(errno)")
                }
                if written == 0 {
                    throw BackupError.writeFailed("write returned 0")
                }
                offset += written
                reportProgress(offset)
            }
        }
        reportProgress(offset)
    }

    // MARK: Internals

    private func prepareNewOriginalDirectory(_ directory: URL) throws {
        var info = stat()
        if lstat(directory.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR,
                  try fileManager.contentsOfDirectory(atPath: directory.path).isEmpty else {
                // An invalid/missing manifest or record.json must not turn an
                // existing first-original payload into permission to replace it.
                throw BackupError.backupVerificationFailed("an unindexed original backup already exists")
            }
        } else if errno != ENOENT {
            throw BackupError.backupFailed("could not inspect original backup location")
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func validatedJournalDirectory() throws -> URL {
        let directory = rootURL.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("Journals", isDirectory: true)
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw BackupError.journalFailed("journal directory is unavailable or is a symlink")
        }
        return directory
    }

    private func recordForJournalLocked(_ journal: BackupJournal) -> BackupRecord? {
        manifest.records.first {
            $0.id == journal.backupRecordID
                && $0.targetPath == journal.targetPath
                && $0.feature == journal.feature
        }
    }

    /// Record/file identity validation follows GestaltX's metadata hardening
    /// (4583b2788e6fecc056ea310b4ce76b1962be55de). 5013 uses record.json inside
    /// each payload directory instead of UUID-named metadata files, so validate
    /// that metadata, the manifest's authoritative record, and its path together.
    private func authoritativeRecordLocked(_ supplied: BackupRecord) throws -> BackupRecord {
        guard let stored = manifest.records.first(where: { $0.id == supplied.id }) else {
            throw BackupError.recordMissing(supplied.id.uuidString)
        }
        guard stored == supplied else {
            throw BackupError.backupVerificationFailed("backup metadata changed; reload the backup list")
        }
        return stored
    }

    private func validatedPayloadURL(for record: BackupRecord, allowMissingPayload: Bool = false) throws -> URL {
        let components = record.payloadRelativePath.components(separatedBy: "/")
        let bucket: String
        switch record.kind {
        case .original: bucket = "Originals"
        case .version: bucket = "Versions"
        case .manual: bucket = "Manual"
        }
        guard components.count >= 3, components.first == bucket, components.last == "payload",
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }),
              !(record.payloadRelativePath as NSString).isAbsolutePath else {
            throw BackupError.backupVerificationFailed("invalid backup payload path")
        }
        let root = rootURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw BackupError.backupVerificationFailed("backup root is not a directory")
        }
        var current = root
        for (index, component) in components.enumerated() {
            current.appendPathComponent(component)
            var info = stat()
            if lstat(current.path, &info) != 0 {
                if index == components.count - 1, allowMissingPayload, errno == ENOENT { break }
                throw BackupError.recordMissing(record.id.uuidString)
            }
            let expectedType = index == components.count - 1 ? S_IFREG : S_IFDIR
            guard (info.st_mode & S_IFMT) == expectedType else {
                throw BackupError.backupVerificationFailed("backup payload contains a symlink or nonregular entry")
            }
        }
        // Each path component was checked without following symlinks. Requiring
        // an actual payload filename also prevents an entry naming a whole
        // bucket or the backup root from becoming a recursive-delete target.
        let metadataURL = current.deletingLastPathComponent().appendingPathComponent("record.json")
        let metadata = try Self.decoder.decode(BackupRecord.self, from: readBoundedMetadata(at: metadataURL))
        guard metadata.id == record.id, metadata.kind == record.kind, metadata.feature == record.feature,
              metadata.targetPath == record.targetPath, metadata.containerPath == record.containerPath,
              metadata.bundleID == record.bundleID, metadata.payloadRelativePath == record.payloadRelativePath,
              metadata.sha256 == record.sha256, metadata.byteCount == record.byteCount,
              metadata.fileDevice == record.fileDevice, metadata.fileInode == record.fileInode,
              metadata.reason == record.reason, metadata.appVersion == record.appVersion,
              metadata.osBuild == record.osBuild,
              metadata.createdAt.timeIntervalSince1970.rounded(.down)
                == record.createdAt.timeIntervalSince1970.rounded(.down) else {
            throw BackupError.backupVerificationFailed("backup record does not match its payload metadata")
        }
        // Pinning intentionally lives in the manifest; setPinned does not
        // rewrite immutable payload metadata. Automatic retention honors that
        // authoritative manifest value, as it did before this validation.
        return current
    }

    private func readBoundedMetadata(at url: URL) throws -> Data {
        let limit = 256 * 1024
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw BackupError.backupVerificationFailed("metadata is unavailable") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= Int64(limit) else {
            throw BackupError.backupVerificationFailed("metadata is not a bounded regular file")
        }
        var data = Data()
        while let chunk = try file.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else {
                throw BackupError.backupVerificationFailed("metadata is too large")
            }
        }
        var after = stat()
        var current = stat()
        guard fstat(descriptor, &after) == 0, lstat(url.path, &current) == 0,
              info.st_dev == after.st_dev, info.st_ino == after.st_ino,
              info.st_dev == current.st_dev, info.st_ino == current.st_ino,
              info.st_size == after.st_size, after.st_size == Int64(data.count),
              info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
            throw BackupError.backupVerificationFailed("metadata changed while being read")
        }
        return data
    }

    private func removeRecordFilesLocked(_ record: BackupRecord) throws {
        let payload = try validatedPayloadURL(for: record, allowMissingPayload: true)
        let directory = payload.deletingLastPathComponent()
        let relativeDirectory = (record.payloadRelativePath as NSString).deletingLastPathComponent
        guard !manifest.records.contains(where: {
            $0.id != record.id
                && ($0.payloadRelativePath as NSString).deletingLastPathComponent == relativeDirectory
        }) else {
            throw BackupError.backupVerificationFailed("backup directory is shared by another record")
        }
        // unlink never recursively removes a directory and never follows a
        // final symlink. Unknown siblings remain intact; rmdir succeeds only
        // when this individual record directory is completely empty.
        guard unlink(payload.path) == 0 || errno == ENOENT else {
            throw BackupError.backupFailed("could not remove backup payload")
        }
        guard unlink(directory.appendingPathComponent("record.json").path) == 0 || errno == ENOENT else {
            throw BackupError.backupFailed("could not remove backup metadata")
        }
        _ = rmdir(directory.path)
    }

    struct FileIdentity {
        let device: UInt64
        let inode: UInt64
        let size: Int64
    }

    private func regularFileIdentity(_ url: URL) throws -> FileIdentity {
        let path = url.standardizedFileURL.path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw BackupError.targetMissing(path)
        }
        guard (info.st_mode & S_IFMT) != S_IFLNK else {
            throw BackupError.targetIsSymbolicLink(path)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw BackupError.targetNotRegularFile(path)
        }
        return FileIdentity(
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size)
        )
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func hexString<D: Sequence>(from digest: D) -> String where D.Element == UInt8 {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func targetKey(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        return String(Self.hexString(from: digest).prefix(16))
    }

    private func copyAndHash(from source: URL, to destination: URL) throws -> String {
        let srcPath = source.standardizedFileURL.path
        let dstPath = destination.standardizedFileURL.path
        let srcFd = open(srcPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFd >= 0 else {
            throw BackupError.backupFailed("open \(srcPath) errno \(errno)")
        }
        defer { close(srcFd) }

        let dstFd = open(dstPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        guard dstFd >= 0 else {
            throw BackupError.backupFailed("create \(dstPath) errno \(errno)")
        }
        var closedDst = false
        defer { if !closedDst { close(dstFd) } }

        var srcStat = stat()
        let srcLen = fstat(srcFd, &srcStat) == 0 ? Int(max(0, srcStat.st_size)) : 0
        let chunkSize = max(4096, min(262_144, srcLen == 0 ? 4096 : srcLen))

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var totalWritten = 0

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(srcFd, raw.baseAddress, chunkSize)
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw BackupError.backupFailed("read \(srcPath) errno \(errno)")
            }
            if bytesRead == 0 { break }

            buffer.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                hasher.update(data: UnsafeRawBufferPointer(start: base, count: bytesRead))
            }

            var writtenOffset = 0
            while writtenOffset < bytesRead {
                let n = buffer.withUnsafeBufferPointer { buf -> Int in
                    guard let base = buf.baseAddress else { return -1 }
                    return Darwin.write(dstFd, base.advanced(by: writtenOffset), bytesRead - writtenOffset)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw BackupError.backupFailed("write \(dstPath) errno \(errno)")
                }
                if n == 0 {
                    throw BackupError.backupFailed("write \(dstPath) returned 0")
                }
                writtenOffset += n
            }
            totalWritten += bytesRead
        }

        var writtenStat = stat()
        guard fstat(dstFd, &writtenStat) == 0, writtenStat.st_size == off_t(totalWritten) else {
            throw BackupError.backupVerificationFailed("copy length mismatch \(srcPath)")
        }
        closedDst = true
        close(dstFd)
        return Self.hexString(from: hasher.finalize())
    }

    private func relativePath(of url: URL) -> String {
        let root = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(root.count + 1))
    }

    private func cloneOrCopy(from source: URL, to destination: URL) throws {
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        var cloned = false
        source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return }
                cloned = clonefile(sourcePath, destinationPath, 0) == 0
            }
        }
        if !cloned {
            do {
                try fileManager.copyItem(at: source, to: destination)
            } catch {
                throw BackupError.backupFailed(error.localizedDescription)
            }
        }
    }

    func hashFile(_ url: URL) throws -> String {
        let path = url.standardizedFileURL.path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw BackupError.backupFailed("open \(path): errno \(errno)")
        }
        defer { close(fd) }

        var st = stat()
        let fileLen = fstat(fd, &st) == 0 ? Int(max(0, st.st_size)) : 0
        let chunkSize = max(4096, min(262_144, fileLen == 0 ? 4096 : fileLen))
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var hasher = SHA256()

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, chunkSize)
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw BackupError.backupFailed("read \(path): errno \(errno)")
            }
            if bytesRead == 0 { break }
            buffer.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                hasher.update(data: UnsafeRawBufferPointer(start: base, count: bytesRead))
            }
        }
        return Self.hexString(from: hasher.finalize())
    }

    static func hashData(_ data: Data) -> String {
        hexString(from: SHA256.hash(data: data))
    }

    private func writeRecordFile(_ record: BackupRecord, in directory: URL) throws {
        do {
            let data = try Self.encoder.encode(record)
            try data.write(
                to: directory.appendingPathComponent("record.json"),
                options: batchDepth > 0 ? [] : .atomic
            )
        } catch {
            throw BackupError.backupFailed("write record: \(error.localizedDescription)")
        }
    }

    private func loadManifest() {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? Self.decoder.decode(BackupManifest.self, from: data) else {
            manifest = .empty
            originalRecordsByKey.removeAll()
            return
        }
        let idCounts = Dictionary(grouping: decoded.records, by: \.id).mapValues(\.count)
        let pathCounts = Dictionary(grouping: decoded.records, by: \.payloadRelativePath).mapValues(\.count)
        let validated = decoded.records.filter { record in
            idCounts[record.id] == 1 && pathCounts[record.payloadRelativePath] == 1
                && (try? validatedPayloadURL(for: record, allowMissingPayload: true)) != nil
        }
        manifest = BackupManifest(version: decoded.version, records: validated)
        rebuildOriginalIndexLocked()
    }

    private func saveManifestLocked() throws {
        do {
            let data = try Self.encoder.encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            throw BackupError.backupFailed("write manifest: \(error.localizedDescription)")
        }
    }

    private func purgeVersionsLocked() {
        let versions = manifest.records
            .filter { $0.kind == .version }
            .sorted { $0.createdAt > $1.createdAt }
        var keptPerTarget: [String: Int] = [:]
        var removal: [BackupRecord] = []
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        // An unfinished write still needs its preimage even if later writes
        // exceed the normal retention limit before the user requests recovery.
        let pendingRecordIDs = Set(pendingJournals().compactMap { recordForJournalLocked($0)?.id })

        for record in versions {
            guard !record.pinned, !activeRestoreRecordIDs.contains(record.id),
                  !pendingRecordIDs.contains(record.id) else { continue }
            let key = "\(record.feature.rawValue)|\(record.targetPath)"
            let count = keptPerTarget[key, default: 0]
            let expired = record.createdAt < cutoff
            if count >= 20 || expired {
                removal.append(record)
            } else {
                keptPerTarget[key] = count + 1
            }
        }
        guard !removal.isEmpty else { return }
        let removed = removal.filter { (try? removeRecordFilesLocked($0)) != nil }
        let ids = Set(removed.map(\.id))
        manifest.records.removeAll { ids.contains($0.id) }
        try? saveManifestLocked()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}

// MARK: - Verified writer

enum VerifiedFileWriter {
    /// Backs up the current file, writes the new bytes in place, verifies them,
    /// and returns the pre-write version. Throws before writing if the backup
    /// cannot be created.
    @discardableResult
    static func write(
        _ data: Data,
        to target: URL,
        feature: BackupFeature,
        reason: String,
        containerPath: String? = nil,
        bundleID: String? = nil,
        center: BackupCenter = .shared
    ) throws -> BackupRecord? {
        let targetPath = target.standardizedFileURL.path
        var info = stat()
        let exists = lstat(targetPath, &info) == 0

        var version: BackupRecord?
        if exists {
            guard (info.st_mode & S_IFMT) != S_IFLNK else {
                throw BackupError.targetIsSymbolicLink(targetPath)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw BackupError.targetNotRegularFile(targetPath)
            }
            version = try center.createVersionSnapshot(
                target: target,
                feature: feature,
                containerPath: containerPath,
                bundleID: bundleID,
                reason: reason
            )
        }

        let journalID: UUID?
        if let version {
            journalID = try center.beginJournal(
                target: target,
                feature: feature,
                backupRecordID: version.id,
                reason: reason
            )
        } else {
            journalID = nil
        }

        do {
            try center.writeDataInPlace(data, to: target, syncToDisk: !center.isInBatch)
            let written = try center.hashFile(target)
            let expected = BackupCenter.hashData(data)
            guard written == expected else {
                throw BackupError.readBackMismatch(targetPath)
            }
            if let journalID { center.commitJournal(journalID) }
            return version
        } catch {
            if let version {
                do {
                    try center.restore(version)
                    if let journalID { center.commitJournal(journalID) }
                } catch {
                    // Keep the journal so the next launch can offer recovery.
                }
            } else if let journalID {
                center.commitJournal(journalID)
            }
            throw error
        }
    }

    /// Fast transactional target write for callers (like `PatchTransaction.apply`)
    /// that already persist an independent pre-image backup + crash journal.
    /// Avoids duplicate version snapshots, duplicate journals, and per-file fsync
    /// stalls inside multi-file batches while still validating symlink safety,
    /// recording `.original` in `BackupCenter` once per target, and read-back
    /// verifying the written SHA-256.
    static func writeInTransaction(
        _ data: Data,
        to target: URL,
        expectedSha256Hex: String,
        originalBackupURL: URL?,
        originalSha256Hex: String?,
        feature: BackupFeature,
        reason: String,
        containerPath: String? = nil,
        bundleID: String? = nil,
        center: BackupCenter = .shared,
        progress: ((Int64) -> Void)? = nil
    ) throws {
        let targetPath = target.standardizedFileURL.path
        var info = stat()
        let exists = lstat(targetPath, &info) == 0

        if exists {
            guard (info.st_mode & S_IFMT) != S_IFLNK else {
                throw BackupError.targetIsSymbolicLink(targetPath)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw BackupError.targetNotRegularFile(targetPath)
            }
            if let originalBackupURL, let originalSha256Hex {
                _ = try center.recordOriginalFromVerifiedCopyIfNeeded(
                    target: target,
                    copiedSource: originalBackupURL,
                    sha256Hex: originalSha256Hex,
                    feature: feature,
                    containerPath: containerPath,
                    bundleID: bundleID,
                    reason: reason
                )
            } else {
                _ = try center.recordOriginalIfNeeded(
                    target: target,
                    feature: feature,
                    containerPath: containerPath,
                    bundleID: bundleID,
                    reason: reason
                )
            }
        }

        try center.writeDataInPlace(data, to: target, syncToDisk: false, progress: progress)
        let written = try center.hashFile(target)
        guard written == expectedSha256Hex else {
            throw BackupError.readBackMismatch(targetPath)
        }
    }
}
