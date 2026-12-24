import CryptoKit
import Darwin
import Foundation

struct PatchTransactionReceipt: Equatable, Identifiable {
    let id: UUID
    let projectID: UUID
    let journalURL: URL
}

enum PatchTargetChangeKind: Equatable {
    case modified
    case missing
}

struct PatchTargetChange: Equatable {
    let bundleID: String
    let relativePath: String
    let kind: PatchTargetChangeKind

    var displayPath: String {
        bundleID + "/" + relativePath
    }
}

struct PatchRestoreInspection: Equatable {
    let changedTargets: [PatchTargetChange]
}

struct PatchTransactionProgress: Equatable {
    enum Stage: Equatable {
        case resolvingContainers
        case syncingWorkspace
        case preparingBackups
        case applying
        case snapshotting
        case restoring
        case resetting
        case rollingBack
    }

    let stage: Stage
    let completedUnits: Int
    let totalUnits: Int
    let completedBytes: Int64
    let totalBytes: Int64
    let currentFile: String?
    let currentFileBytes: Int64
    let currentFileTotalBytes: Int64
}

enum PatchTransaction {
    private enum Status: String, Codable {
        case prepared
        case applied
        case rolledBack
        case restored
    }

    private struct Record: Codable {
        let ruleID: UUID
        let bundleID: String
        let relativePath: String
        let containerFingerprint: Data
        let originalExisted: Bool
        let backupFilename: String?
        let originalDigest: Data?
        let replacementDigest: Data
        let appliedFilename: String?
    }

    private struct DirectoryRecord: Codable {
        let bundleID: String
        let relativePath: String
        let containerFingerprint: Data
    }

    private struct Journal: Codable {
        let schemaVersion: Int
        let transactionID: UUID
        let projectID: UUID
        let createdAt: Date
        var status: Status
        let records: [Record]
        let createdDirectories: [DirectoryRecord]?
    }

    private struct ResolvedRule {
        let rule: PatchRule
        let containerRoot: URL
        let target: URL
    }

    private struct ResolvedDirectory {
        let bundleID: String
        let relativePath: String
        let containerRoot: URL
        let target: URL
    }

    private struct ResolvedRecord {
        let record: Record
        let target: URL
    }

    private struct CurrentFileSnapshot {
        let target: URL
        let existed: Bool
        let snapshotURL: URL?
        let digest: Data?
    }

    private enum AppliedSource {
        case file(URL)
        case data(Data)
    }

    private static let minimumSchemaVersion = 1
    private static let schemaVersion = 2
    private static let journalFilename = "journal.plist"

    static func apply(
        project: PatchProject,
        backupRoot: URL,
        containerResolver: (String) throws -> URL,
        beforeWrite: ((Int) throws -> Void)? = nil,
        progress: ((PatchTransactionProgress) -> Void)? = nil,
        fileManager: FileManager = .default,
        backupCenter: BackupCenter? = nil
    ) throws -> PatchTransactionReceipt {
        guard !project.rules.isEmpty || !project.directories.isEmpty else {
            throw PatchPackageError.invalidProject
        }
        guard latestReceipt(
            projectID: project.id,
            backupRoot: backupRoot,
            fileManager: fileManager
        ) == nil else {
            throw PatchPackageError.projectAlreadyApplied
        }

        var roots: [String: URL] = [:]
        var resolvedRules: [ResolvedRule] = []
        resolvedRules.reserveCapacity(project.rules.count)
        var resolvedDirectories: [ResolvedDirectory] = []
        var targetKeys = Set<String>()
        targetKeys.reserveCapacity(project.rules.count)
        var validatedDirectories = Set<String>()

        func resolvedRoot(for bundleID: String) throws -> URL {
            if let cached = roots[bundleID] { return cached }
            let root = PatchPathValidator.canonicalFileURL(try containerResolver(bundleID))
            roots[bundleID] = root
            return root
        }

        var requestedDirectories = Set<String>()
        for directory in project.directories {
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(directory.bundleID)
            guard bundleID == directory.bundleID else { throw PatchPackageError.invalidProject }
            requestedDirectories.insert(bundleID + "\0" + directory.relativePath)
        }
        for rule in project.rules {
            let components = try PatchPathValidator.canonicalRelativePath(rule.relativePath)
                .split(separator: "/").map(String.init)
            guard components.count > 1 else { continue }
            for count in 1..<components.count {
                requestedDirectories.insert(
                    rule.bundleID + "\0" + components.prefix(count).joined(separator: "/")
                )
            }
        }

        for key in requestedDirectories.sorted(by: directoryKeySort) {
            let parts = key.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw PatchPackageError.invalidProject }
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(String(parts[0]))
            let relativePath = try PatchPathValidator.canonicalRelativePath(String(parts[1]))
            let root = try resolvedRoot(for: bundleID)
            let target = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: relativePath,
                containerRoot: root
            )
            try validateDirectoryTarget(
                target,
                relativePath: relativePath,
                containerRoot: root,
                fileManager: fileManager,
                validatedDirectories: &validatedDirectories
            )
            resolvedDirectories.append(ResolvedDirectory(
                bundleID: bundleID,
                relativePath: relativePath,
                containerRoot: root,
                target: target
            ))
        }

        for rule in project.rules {
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(rule.bundleID)
            guard bundleID == rule.bundleID else { throw PatchPackageError.invalidProject }
            let root = try resolvedRoot(for: bundleID)
            let target = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: rule.relativePath,
                containerRoot: root
            )
            let targetKey = target.path
            guard targetKeys.insert(targetKey).inserted else {
                throw PatchPackageError.duplicateTarget
            }
            try validateFileTarget(
                target,
                relativePath: rule.relativePath,
                containerRoot: root,
                allowMissingParents: true,
                fileManager: fileManager,
                validatedDirectories: &validatedDirectories
            )
            resolvedRules.append(ResolvedRule(rule: rule, containerRoot: root, target: target))
        }

        // Each transaction backs up the current bytes, allowing patch layers.
        // Restore still checks replacement digests before touching live files.
        let transactionID = UUID()
        let transactionDirectory = backupRoot
            .appendingPathComponent(project.id.uuidString, isDirectory: true)
            .appendingPathComponent(transactionID.uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: transactionDirectory, withIntermediateDirectories: true)
        } catch {
            throw PatchPackageError.applyFailed
        }

        // Before the prepared journal exists, no target has been modified.
        // Failed backup/hash work can safely release its temporary disk space.
        var journalPrepared = false
        defer {
            if !journalPrepared {
                try? fileManager.removeItem(at: transactionDirectory)
            }
        }
        let records: [Record]
        let backupSizes = resolvedRules.map { resolved -> Int64 in
            var info = stat()
            return lstat(resolved.target.path, &info) == 0
                ? Int64(max(0, info.st_size))
                : 0
        }
        let totalBackupBytes = backupSizes.reduce(0, +)
        let backupProgressLock = NSLock()
        var completedBackupIndexes = Set<Int>()
        var completedBackupBytes: Int64 = 0
        var activeBackupBytes: [Int: Int64] = [:]
        let createdDirectories = resolvedDirectories.compactMap { resolved -> DirectoryRecord? in
            guard !fileManager.fileExists(atPath: resolved.target.path) else { return nil }
            return DirectoryRecord(
                bundleID: resolved.bundleID,
                relativePath: resolved.relativePath,
                containerFingerprint: containerFingerprint(resolved.containerRoot)
            )
        }
        do {
            records = try concurrentMap(resolvedRules) { index, resolved in
                var st = stat()
                let existed = lstat(resolved.target.path, &st) == 0
                guard existed || errno == ENOENT else {
                    throw PatchPackageError.applyFailed
                }
                let backupFilename = existed ? "\(resolved.rule.id.uuidString).original" : nil
                let appliedFilename = project.isPrivate
                    ? nil
                    : "\(resolved.rule.id.uuidString).applied"
                var originalDigest: Data?
                if let backupFilename {
                    let backupURL = transactionDirectory.appendingPathComponent(backupFilename)
                    let totalFileBytes = Int64(max(0, st.st_size))
                    let visiblePath = project.isPrivate
                        ? nil
                        : resolved.rule.bundleID + "/" + resolved.rule.relativePath
                    originalDigest = try copyAndDigest(
                        from: resolved.target,
                        to: backupURL,
                        progress: { copiedBytes in
                            backupProgressLock.lock()
                            activeBackupBytes[index] = copiedBytes
                            let completedBytes = completedBackupBytes
                                + activeBackupBytes.values.reduce(0, +)
                            let completedUnits = completedBackupIndexes.count
                            backupProgressLock.unlock()
                            progress?(PatchTransactionProgress(
                                stage: .preparingBackups,
                                completedUnits: completedUnits,
                                totalUnits: resolvedRules.count,
                                completedBytes: completedBytes,
                                totalBytes: totalBackupBytes,
                                currentFile: visiblePath,
                                currentFileBytes: copiedBytes,
                                currentFileTotalBytes: totalFileBytes
                            ))
                        }
                    )
                }
                let replacementDigest = digest(resolved.rule.replacementData)
                if let appliedFilename {
                    let appliedURL = transactionDirectory.appendingPathComponent(appliedFilename)
                    // Brand-new per-transaction directory; plain write avoids extra temp+rename overhead.
                    try resolved.rule.replacementData.write(to: appliedURL)
                    var appliedStat = stat()
                    guard lstat(appliedURL.path, &appliedStat) == 0,
                          appliedStat.st_size == off_t(resolved.rule.replacementData.count) else {
                        throw PatchPackageError.applyFailed
                    }
                }
                backupProgressLock.lock()
                activeBackupBytes.removeValue(forKey: index)
                completedBackupIndexes.insert(index)
                completedBackupBytes += backupSizes[index]
                let completedBytes = completedBackupBytes
                let completedUnits = completedBackupIndexes.count
                backupProgressLock.unlock()
                progress?(PatchTransactionProgress(
                    stage: .preparingBackups,
                    completedUnits: completedUnits,
                    totalUnits: resolvedRules.count,
                    completedBytes: completedBytes,
                    totalBytes: totalBackupBytes,
                    currentFile: nil,
                    currentFileBytes: 0,
                    currentFileTotalBytes: 0
                ))
                return Record(
                    ruleID: resolved.rule.id,
                    bundleID: resolved.rule.bundleID,
                    relativePath: resolved.rule.relativePath,
                    containerFingerprint: containerFingerprint(resolved.containerRoot),
                    originalExisted: existed,
                    backupFilename: backupFilename,
                    originalDigest: originalDigest,
                    replacementDigest: replacementDigest,
                    appliedFilename: appliedFilename
                )
            }
        } catch let error as PatchPackageError {
            throw error
        } catch {
            throw PatchPackageError.applyFailed
        }

        let journalURL = transactionDirectory.appendingPathComponent(journalFilename)
        var journal = Journal(
            schemaVersion: schemaVersion,
            transactionID: transactionID,
            projectID: project.id,
            createdAt: Date(),
            status: .prepared,
            records: records,
            createdDirectories: createdDirectories
        )
        do {
            try writeJournal(journal, to: journalURL)
            journalPrepared = true
        } catch {
            throw PatchPackageError.applyFailed
        }

        let parentGrants = ParentGrantScope()
        defer { parentGrants.releaseAll() }

        func applyAllWrites() throws {
            let totalReplacementBytes = resolvedRules.reduce(Int64(0)) {
                $0 + Int64($1.rule.replacementData.count)
            }
            var completedReplacementBytes: Int64 = 0
            for resolved in resolvedDirectories where !fileManager.fileExists(atPath: resolved.target.path) {
                // The container-root grant is not always enough to create or
                // write nested paths; ask for each target's own folder once.
                parentGrants.grantParentIfNeeded(for: resolved.target)
                try fileManager.createDirectory(
                    at: resolved.target,
                    withIntermediateDirectories: false
                )
            }
            for (index, resolved) in resolvedRules.enumerated() {
                let fileBytes = Int64(resolved.rule.replacementData.count)
                let visiblePath = project.isPrivate
                    ? nil
                    : resolved.rule.bundleID + "/" + resolved.rule.relativePath
                progress?(PatchTransactionProgress(
                    stage: .applying,
                    completedUnits: index,
                    totalUnits: resolvedRules.count,
                    completedBytes: completedReplacementBytes,
                    totalBytes: totalReplacementBytes,
                    currentFile: visiblePath,
                    currentFileBytes: 0,
                    currentFileTotalBytes: fileBytes
                ))
                try beforeWrite?(index)
                parentGrants.grantParentIfNeeded(for: resolved.target)
                if let backupCenter {
                    let record = records[index]
                    let backupURL = record.backupFilename.map {
                        transactionDirectory.appendingPathComponent($0)
                    }
                    let originalSha256Hex = record.originalDigest.map {
                        BackupCenter.hexString(from: $0)
                    }
                    try VerifiedFileWriter.writeInTransaction(
                        resolved.rule.replacementData,
                        to: resolved.target,
                        expectedSha256Hex: BackupCenter.hexString(from: record.replacementDigest),
                        originalBackupURL: backupURL,
                        originalSha256Hex: originalSha256Hex,
                        feature: .patch,
                        reason: "patch \(project.name)/\(resolved.rule.relativePath)",
                        containerPath: roots[resolved.rule.bundleID]?.path,
                        bundleID: resolved.rule.bundleID,
                        center: backupCenter,
                        progress: { writtenBytes in
                            progress?(PatchTransactionProgress(
                                stage: .applying,
                                completedUnits: index,
                                totalUnits: resolvedRules.count,
                                completedBytes: completedReplacementBytes + writtenBytes,
                                totalBytes: totalReplacementBytes,
                                currentFile: visiblePath,
                                currentFileBytes: writtenBytes,
                                currentFileTotalBytes: fileBytes
                            ))
                        }
                    )
                } else {
                    try atomicWrite(
                        resolved.rule.replacementData,
                        to: resolved.target,
                        preservingExistingAttributes: true,
                        syncToDisk: false,
                        fileManager: fileManager
                    )
                    guard try digestFile(resolved.target) == records[index].replacementDigest else {
                        throw PatchPackageError.applyFailed
                    }
                }
                completedReplacementBytes += fileBytes
                progress?(PatchTransactionProgress(
                    stage: .applying,
                    completedUnits: index + 1,
                    totalUnits: resolvedRules.count,
                    completedBytes: completedReplacementBytes,
                    totalBytes: totalReplacementBytes,
                    currentFile: nil,
                    currentFileBytes: 0,
                    currentFileTotalBytes: 0
                ))
            }
        }

        do {
            if let backupCenter {
                try backupCenter.performBatch {
                    try applyAllWrites()
                }
            } else {
                try applyAllWrites()
            }
            journal.status = .applied
            try writeJournal(journal, to: journalURL)
            return PatchTransactionReceipt(
                id: transactionID,
                projectID: project.id,
                journalURL: journalURL
            )
        } catch {
            do {
                try restoreRecords(
                    records,
                    transactionDirectory: transactionDirectory,
                    roots: roots,
                    requirePatchedDigest: false,
                    createdDirectories: createdDirectories,
                    fileManager: fileManager
                )
                journal.status = .rolledBack
                try writeJournal(journal, to: journalURL)
            } catch {
                // Preserve the prepared journal and backups for explicit recovery.
            }
            throw PatchPackageError.applyFailed
        }
    }

    static func inspectRestore(
        receipt: PatchTransactionReceipt,
        containerResolver: (String) throws -> URL,
        fileManager: FileManager = .default
    ) throws -> PatchRestoreInspection {
        do {
            let journal = try activeJournal(for: receipt)
            guard journal.status == .applied else {
                return PatchRestoreInspection(changedTargets: [])
            }
            let roots = try resolvedRoots(
                journal: journal,
                containerResolver: containerResolver
            )
            let resolved = try resolvedRecords(
                journal.records,
                transactionDirectory: receipt.journalURL.deletingLastPathComponent(),
                roots: roots,
                fileManager: fileManager
            )
            return PatchRestoreInspection(
                changedTargets: try changedTargets(in: resolved, fileManager: fileManager)
            )
        } catch {
            throw PatchPackageError.restoreFailed
        }
    }

    static func restore(
        receipt: PatchTransactionReceipt,
        allowChangedTargets: Bool = false,
        containerResolver: (String) throws -> URL,
        beforeWrite: ((Int) throws -> Void)? = nil,
        progress: ((PatchTransactionProgress) -> Void)? = nil,
        fileManager: FileManager = .default
    ) throws {
        do {
            var journal = try activeJournal(for: receipt)
            let transactionDirectory = receipt.journalURL.deletingLastPathComponent()
            let roots = try resolvedRoots(
                journal: journal,
                containerResolver: containerResolver
            )
            let resolved = try resolvedRecords(
                journal.records,
                transactionDirectory: transactionDirectory,
                roots: roots,
                allowMissingParents: journal.status == .prepared,
                fileManager: fileManager
            )
            let createdDirectoryURLs = try resolvedCreatedDirectories(
                journal.createdDirectories ?? [],
                roots: roots,
                fileManager: fileManager
            )

            let parentGrants = ParentGrantScope()
            defer { parentGrants.releaseAll() }
            let hidesPaths = journal.records.contains { $0.appliedFilename == nil }
            let restoreTotalBytes = resolved.reduce(Int64(0)) { total, item in
                total + (item.record.originalExisted
                    ? fileSize(transactionDirectory.appendingPathComponent(item.record.backupFilename!))
                    : 0)
            }
            var restoredBytes: Int64 = 0

            try withCurrentStateRecovery(
                resolved,
                transactionDirectory: transactionDirectory,
                requireUnchangedTargets: !allowChangedTargets && journal.status == .applied,
                isPrivate: hidesPaths,
                progress: progress,
                fileManager: fileManager
            ) {
                progress?(PatchTransactionProgress(
                    stage: .restoring,
                    completedUnits: 0,
                    totalUnits: resolved.count,
                    completedBytes: 0,
                    totalBytes: restoreTotalBytes,
                    currentFile: nil,
                    currentFileBytes: 0,
                    currentFileTotalBytes: 0
                ))
                for (index, item) in resolved.reversed().enumerated() {
                    let visiblePath = hidesPaths
                        ? nil
                        : item.record.bundleID + "/" + item.record.relativePath
                    let totalFileBytes = item.record.originalExisted
                        ? fileSize(
                            transactionDirectory.appendingPathComponent(item.record.backupFilename!)
                        )
                        : 0
                    progress?(PatchTransactionProgress(
                        stage: .restoring,
                        completedUnits: index,
                        totalUnits: resolved.count,
                        completedBytes: restoredBytes,
                        totalBytes: restoreTotalBytes,
                        currentFile: visiblePath,
                        currentFileBytes: 0,
                        currentFileTotalBytes: totalFileBytes
                    ))
                    try beforeWrite?(index)
                    parentGrants.grantParentIfNeeded(for: item.target)
                    if item.record.originalExisted {
                        let backup = transactionDirectory.appendingPathComponent(
                            item.record.backupFilename!
                        )
                        try atomicCopy(
                            backup,
                            to: item.target,
                            syncToDisk: false,
                            fileManager: fileManager,
                            progress: { copiedBytes in
                                progress?(PatchTransactionProgress(
                                    stage: .restoring,
                                    completedUnits: index,
                                    totalUnits: resolved.count,
                                    completedBytes: restoredBytes + copiedBytes,
                                    totalBytes: restoreTotalBytes,
                                    currentFile: visiblePath,
                                    currentFileBytes: copiedBytes,
                                    currentFileTotalBytes: totalFileBytes
                                ))
                            }
                        )
                        restoredBytes += totalFileBytes
                    } else if fileManager.fileExists(atPath: item.target.path) {
                        try fileManager.removeItem(at: item.target)
                    }
                    progress?(PatchTransactionProgress(
                        stage: .restoring,
                        completedUnits: index + 1,
                        totalUnits: resolved.count,
                        completedBytes: restoredBytes,
                        totalBytes: restoreTotalBytes,
                        currentFile: nil,
                        currentFileBytes: 0,
                        currentFileTotalBytes: 0
                    ))
                }
                journal.status = .restored
                try writeJournal(journal, to: receipt.journalURL)
            }

            removeEmptyCreatedDirectories(createdDirectoryURLs, fileManager: fileManager)
        } catch let error as PatchPackageError {
            if case .restoreTargetsChanged = error { throw error }
            throw PatchPackageError.restoreFailed
        } catch {
            throw PatchPackageError.restoreFailed
        }
    }

    static func resetToAppliedState(
        receipt: PatchTransactionReceipt,
        fallbackProject: PatchProject? = nil,
        containerResolver: (String) throws -> URL,
        beforeWrite: ((Int) throws -> Void)? = nil,
        progress: ((PatchTransactionProgress) -> Void)? = nil,
        fileManager: FileManager = .default
    ) throws {
        do {
            let journal = try activeJournal(for: receipt)
            guard journal.status == .applied else {
                throw PatchPackageError.resetFailed
            }
            let transactionDirectory = receipt.journalURL.deletingLastPathComponent()
            let roots = try resolvedRoots(
                journal: journal,
                containerResolver: containerResolver
            )
            let resolved = try resolvedRecords(
                journal.records,
                transactionDirectory: transactionDirectory,
                roots: roots,
                fileManager: fileManager
            )
            let fallbackRules = Dictionary(
                uniqueKeysWithValues: (fallbackProject?.rules ?? []).map { ($0.id, $0) }
            )
            let sources = try concurrentMap(resolved, fallbackError: PatchPackageError.resetFailed) { _, item -> AppliedSource in
                if let filename = item.record.appliedFilename {
                    let source = transactionDirectory.appendingPathComponent(filename)
                    guard fileManager.fileExists(atPath: source.path),
                          try digestFile(source) == item.record.replacementDigest else {
                        throw PatchPackageError.resetFailed
                    }
                    return .file(source)
                }
                guard let rule = fallbackRules[item.record.ruleID],
                      rule.bundleID == item.record.bundleID,
                      rule.relativePath == item.record.relativePath,
                      digest(rule.replacementData) == item.record.replacementDigest else {
                    throw PatchPackageError.resetFailed
                }
                return .data(rule.replacementData)
            }

            let parentGrants = ParentGrantScope()
            defer { parentGrants.releaseAll() }
            let hidesPaths = journal.records.contains { $0.appliedFilename == nil }
            let resetFileSizes = resolved.map { item -> Int64 in
                if let filename = item.record.appliedFilename {
                    return fileSize(transactionDirectory.appendingPathComponent(filename))
                }
                return Int64(fallbackRules[item.record.ruleID]?.replacementData.count ?? 0)
            }
            let totalResetBytes = resetFileSizes.reduce(0, +)
            var resetBytes: Int64 = 0

            try withCurrentStateRecovery(
                resolved,
                transactionDirectory: transactionDirectory,
                isPrivate: hidesPaths,
                progress: progress,
                fileManager: fileManager
            ) {
                for (index, item) in resolved.enumerated() {
                    let visiblePath = hidesPaths
                        ? nil
                        : item.record.bundleID + "/" + item.record.relativePath
                    let fileBytes = resetFileSizes[index]
                    progress?(PatchTransactionProgress(
                        stage: .resetting,
                        completedUnits: index,
                        totalUnits: resolved.count,
                        completedBytes: resetBytes,
                        totalBytes: totalResetBytes,
                        currentFile: visiblePath,
                        currentFileBytes: 0,
                        currentFileTotalBytes: fileBytes
                    ))
                    try beforeWrite?(index)
                    parentGrants.grantParentIfNeeded(for: item.target)
                    switch sources[index] {
                    case .file(let source):
                        try atomicCopy(
                            source,
                            to: item.target,
                            preservingExistingAttributes: true,
                            syncToDisk: false,
                            fileManager: fileManager,
                            progress: { copiedBytes in
                                progress?(PatchTransactionProgress(
                                    stage: .resetting,
                                    completedUnits: index,
                                    totalUnits: resolved.count,
                                    completedBytes: resetBytes + copiedBytes,
                                    totalBytes: totalResetBytes,
                                    currentFile: visiblePath,
                                    currentFileBytes: copiedBytes,
                                    currentFileTotalBytes: fileBytes
                                ))
                            }
                        )
                    case .data(let data):
                        try atomicWrite(
                            data,
                            to: item.target,
                            preservingExistingAttributes: true,
                            syncToDisk: false,
                            fileManager: fileManager
                        )
                    }
                    guard try digestFile(item.target) == item.record.replacementDigest else {
                        throw PatchPackageError.resetFailed
                    }
                    resetBytes += fileBytes
                    progress?(PatchTransactionProgress(
                        stage: .resetting,
                        completedUnits: index + 1,
                        totalUnits: resolved.count,
                        completedBytes: resetBytes,
                        totalBytes: totalResetBytes,
                        currentFile: nil,
                        currentFileBytes: 0,
                        currentFileTotalBytes: 0
                    ))
                }
            }
        } catch {
            throw PatchPackageError.resetFailed
        }
    }

    static func latestReceipt(
        projectID: UUID,
        backupRoot: URL,
        fileManager: FileManager = .default
    ) -> PatchTransactionReceipt? {
        let projectDirectory = backupRoot.appendingPathComponent(projectID.uuidString, isDirectory: true)
        guard let directories = try? fileManager.contentsOfDirectory(
            at: projectDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }

        return directories.compactMap { directory -> (Journal, URL)? in
            let url = directory.appendingPathComponent(journalFilename)
            guard let journal = try? readJournal(url),
                  (minimumSchemaVersion...schemaVersion).contains(journal.schemaVersion),
                  journal.status == .applied || journal.status == .prepared else { return nil }
            return (journal, url)
        }
        .sorted { $0.0.createdAt > $1.0.createdAt }
        .first
        .map {
            PatchTransactionReceipt(
                id: $0.0.transactionID,
                projectID: $0.0.projectID,
                journalURL: $0.1
            )
        }
    }

    static func appliedTargetKeys(
        backupRoot: URL,
        excludingProjectID: UUID? = nil,
        fileManager: FileManager = .default
    ) -> Set<String> {
        guard let projectDirectories = try? fileManager.contentsOfDirectory(
            at: backupRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let candidates = projectDirectories.compactMap { directory -> UUID? in
            guard let projectID = UUID(uuidString: directory.lastPathComponent),
                  projectID != excludingProjectID else { return nil }
            return projectID
        }
        if candidates.isEmpty { return [] }

        let keysLock = NSLock()
        var keys = Set<String>()
        func collectKeys(for projectID: UUID) {
            guard let receipt = latestReceipt(
                projectID: projectID,
                backupRoot: backupRoot,
                fileManager: fileManager
            ),
                  let journal = try? readJournal(receipt.journalURL),
                  journal.status == .applied || journal.status == .prepared else { return }
            let projectKeys = journal.records.map { $0.bundleID + "\0" + $0.relativePath }
            keysLock.lock()
            keys.formUnion(projectKeys)
            keysLock.unlock()
        }

        if candidates.count == 1 {
            collectKeys(for: candidates[0])
        } else {
            DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
                collectKeys(for: candidates[index])
            }
        }
        return keys
    }

    static func activeAppliedReceipts(
        overlappingTargetKeys: Set<String>,
        backupRoot: URL,
        excludingProjectID: UUID? = nil,
        fileManager: FileManager = .default
    ) -> [PatchTransactionReceipt] {
        guard !overlappingTargetKeys.isEmpty,
              let projectDirectories = try? fileManager.contentsOfDirectory(
                  at: backupRoot,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else { return [] }

        return projectDirectories.compactMap { directory -> (Date, PatchTransactionReceipt)? in
            guard let projectID = UUID(uuidString: directory.lastPathComponent),
                  projectID != excludingProjectID,
                  let receipt = latestReceipt(
                      projectID: projectID,
                      backupRoot: backupRoot,
                      fileManager: fileManager
                  ),
                  let journal = try? readJournal(receipt.journalURL),
                  journal.status == .applied,
                  journal.records.contains(where: {
                      overlappingTargetKeys.contains($0.bundleID + "\0" + $0.relativePath)
                  }) else { return nil }
            return (journal.createdAt, receipt)
        }
        .sorted { $0.0 < $1.0 }
        .map { $0.1 }
    }

    static func requiredBundleIdentifiers(for receipt: PatchTransactionReceipt) throws -> [String] {
        let journal = try readJournal(receipt.journalURL)
        guard (minimumSchemaVersion...schemaVersion).contains(journal.schemaVersion),
              journal.transactionID == receipt.id,
              journal.projectID == receipt.projectID else {
            throw PatchPackageError.restoreFailed
        }
        var seen = Set<String>()
        return (journal.records.map(\.bundleID)
            + (journal.createdDirectories ?? []).map(\.bundleID)).compactMap { bundleID in
                seen.insert(bundleID).inserted ? bundleID : nil
            }
    }

    private static func activeJournal(for receipt: PatchTransactionReceipt) throws -> Journal {
        let journal = try readJournal(receipt.journalURL)
        guard (minimumSchemaVersion...schemaVersion).contains(journal.schemaVersion),
              journal.transactionID == receipt.id,
              journal.projectID == receipt.projectID,
              journal.status == .applied || journal.status == .prepared else {
            throw PatchPackageError.restoreFailed
        }
        return journal
    }

    private static func resolvedRoots(
        journal: Journal,
        containerResolver: (String) throws -> URL
    ) throws -> [String: URL] {
        var roots: [String: URL] = [:]
        let identities = journal.records.map { ($0.bundleID, $0.containerFingerprint) }
            + (journal.createdDirectories ?? []).map { ($0.bundleID, $0.containerFingerprint) }
        for (bundleID, expectedFingerprint) in identities {
            if let root = roots[bundleID] {
                guard containerFingerprint(root) == expectedFingerprint else {
                    throw PatchPackageError.restoreFailed
                }
                continue
            }
            let root = PatchPathValidator.canonicalFileURL(try containerResolver(bundleID))
            guard containerFingerprint(root) == expectedFingerprint else {
                throw PatchPackageError.restoreFailed
            }
            roots[bundleID] = root
        }
        return roots
    }

    private static func resolvedRecords(
        _ records: [Record],
        transactionDirectory: URL,
        roots: [String: URL],
        allowMissingParents: Bool = false,
        fileManager: FileManager
    ) throws -> [ResolvedRecord] {
        var validatedDirectories = Set<String>()
        validatedDirectories.reserveCapacity(records.count)
        let validated = try records.map { record -> ResolvedRecord in
            guard let root = roots[record.bundleID],
                  containerFingerprint(root) == record.containerFingerprint else {
                throw PatchPackageError.restoreFailed
            }
            let target = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: record.relativePath,
                containerRoot: root
            )
            try validateFileTarget(
                target,
                relativePath: record.relativePath,
                containerRoot: root,
                allowMissingParents: allowMissingParents,
                fileManager: fileManager,
                validatedDirectories: &validatedDirectories
            )
            if record.originalExisted {
                guard record.backupFilename != nil, record.originalDigest != nil else {
                    throw PatchPackageError.restoreFailed
                }
            }
            return ResolvedRecord(record: record, target: target)
        }

        let backupChecks = validated.filter { $0.record.originalExisted }
        _ = try concurrentMap(backupChecks, fallbackError: PatchPackageError.restoreFailed) { _, item in
            let backup = transactionDirectory.appendingPathComponent(item.record.backupFilename!)
            guard fileManager.fileExists(atPath: backup.path),
                  try digestFile(backup) == item.record.originalDigest! else {
                throw PatchPackageError.restoreFailed
            }
        }
        return validated
    }

    private static func changedTargets(
        in resolved: [ResolvedRecord],
        fileManager: FileManager
    ) throws -> [PatchTargetChange] {
        let optionalChanges = try concurrentMap(
            resolved,
            fallbackError: PatchPackageError.restoreFailed
        ) { _, item -> PatchTargetChange? in
            var st = stat()
            guard lstat(item.target.path, &st) == 0 else {
                return PatchTargetChange(
                    bundleID: item.record.bundleID,
                    relativePath: item.record.relativePath,
                    kind: .missing
                )
            }
            guard try digestFile(item.target) != item.record.replacementDigest else {
                return nil
            }
            return PatchTargetChange(
                bundleID: item.record.bundleID,
                relativePath: item.record.relativePath,
                kind: .modified
            )
        }
        return optionalChanges.compactMap { $0 }
    }

    private static func resolvedCreatedDirectories(
        _ directories: [DirectoryRecord],
        roots: [String: URL],
        fileManager: FileManager
    ) throws -> [URL] {
        try directories.map { directory in
            guard let root = roots[directory.bundleID],
                  containerFingerprint(root) == directory.containerFingerprint else {
                throw PatchPackageError.restoreFailed
            }
            let target = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: directory.relativePath,
                containerRoot: root
            )
            if fileManager.fileExists(atPath: target.path) {
                let values = try target.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                )
                guard values.isSymbolicLink != true, values.isDirectory == true else {
                    throw PatchPackageError.restoreFailed
                }
            }
            return target
        }
    }

    private static func withCurrentStateRecovery(
        _ resolved: [ResolvedRecord],
        transactionDirectory: URL,
        requireUnchangedTargets: Bool = false,
        isPrivate: Bool = false,
        progress: ((PatchTransactionProgress) -> Void)? = nil,
        fileManager: FileManager,
        operation: () throws -> Void
    ) throws {
        let recoveryDirectory = transactionDirectory.appendingPathComponent(
            ".recovery-\(UUID().uuidString)",
            isDirectory: true
        )
        let snapshotFileSizes = resolved.map { item -> Int64 in
            var info = stat()
            return lstat(item.target.path, &info) == 0
                ? Int64(max(0, info.st_size))
                : 0
        }
        let totalSnapshotBytes = snapshotFileSizes.reduce(0, +)
        let snapshotProgressLock = NSLock()
        var completedSnapshotIndexes = Set<Int>()
        var completedSnapshotBytes: Int64 = 0
        var activeSnapshotBytes: [Int: Int64] = [:]
        try fileManager.createDirectory(at: recoveryDirectory, withIntermediateDirectories: false)
        let snapshots: [CurrentFileSnapshot]
        do {
            snapshots = try concurrentMap(
                resolved,
                fallbackError: PatchPackageError.restoreFailed
            ) { index, item -> CurrentFileSnapshot in
                var st = stat()
                guard lstat(item.target.path, &st) == 0 else {
                    // Access/I/O errors must not be treated as an absent file:
                    // recovery could otherwise delete a file it never saved.
                    guard errno == ENOENT else {
                        throw PatchPackageError.restoreFailed
                    }
                    snapshotProgressLock.lock()
                    completedSnapshotIndexes.insert(index)
                    let completedUnits = completedSnapshotIndexes.count
                    let completedBytes = completedSnapshotBytes
                    snapshotProgressLock.unlock()
                    progress?(PatchTransactionProgress(
                        stage: .snapshotting,
                        completedUnits: completedUnits,
                        totalUnits: resolved.count,
                        completedBytes: completedBytes,
                        totalBytes: totalSnapshotBytes,
                        currentFile: nil,
                        currentFileBytes: 0,
                        currentFileTotalBytes: 0
                    ))
                    return CurrentFileSnapshot(
                        target: item.target,
                        existed: false,
                        snapshotURL: nil,
                        digest: nil
                    )
                }
                let snapshotURL = recoveryDirectory.appendingPathComponent("\(index).current")
                let snapshotDigest: Data
                do {
                    snapshotDigest = try copyAndDigest(
                        from: item.target,
                        to: snapshotURL,
                        progress: { copiedBytes in
                            snapshotProgressLock.lock()
                            activeSnapshotBytes[index] = copiedBytes
                            let completedBytes = completedSnapshotBytes
                                + activeSnapshotBytes.values.reduce(0, +)
                            let completedUnits = completedSnapshotIndexes.count
                            snapshotProgressLock.unlock()
                            progress?(PatchTransactionProgress(
                                stage: .snapshotting,
                                completedUnits: completedUnits,
                                totalUnits: resolved.count,
                                completedBytes: completedBytes,
                                totalBytes: totalSnapshotBytes,
                                currentFile: isPrivate
                                    ? nil
                                    : item.record.bundleID + "/" + item.record.relativePath,
                                currentFileBytes: copiedBytes,
                                currentFileTotalBytes: Int64(max(0, st.st_size))
                            ))
                        }
                    )
                } catch {
                    throw PatchPackageError.restoreFailed
                }
                snapshotProgressLock.lock()
                activeSnapshotBytes.removeValue(forKey: index)
                completedSnapshotIndexes.insert(index)
                completedSnapshotBytes += max(snapshotFileSizes[index], Int64(max(0, st.st_size)))
                let completedBytes = completedSnapshotBytes
                let completedUnits = completedSnapshotIndexes.count
                snapshotProgressLock.unlock()
                progress?(PatchTransactionProgress(
                    stage: .snapshotting,
                    completedUnits: completedUnits,
                    totalUnits: resolved.count,
                    completedBytes: completedBytes,
                    totalBytes: totalSnapshotBytes,
                    currentFile: nil,
                    currentFileBytes: 0,
                    currentFileTotalBytes: 0
                ))
                return CurrentFileSnapshot(
                    target: item.target,
                    existed: true,
                    snapshotURL: snapshotURL,
                    digest: snapshotDigest
                )
            }
        } catch {
            try? fileManager.removeItem(at: recoveryDirectory)
            throw error
        }

        // The recovery copy already reads and hashes every live file. Reuse
        // that digest for the unchanged-target check instead of reading the
        // complete patch twice before restoring. Finish every check before
        // the first write so a rejected restore leaves all live files intact.
        if requireUnchangedTargets {
            let changes = zip(resolved, snapshots).compactMap { item, snapshot -> PatchTargetChange? in
                guard snapshot.existed else {
                    return PatchTargetChange(
                        bundleID: item.record.bundleID,
                        relativePath: item.record.relativePath,
                        kind: .missing
                    )
                }
                guard snapshot.digest != item.record.replacementDigest else { return nil }
                return PatchTargetChange(
                    bundleID: item.record.bundleID,
                    relativePath: item.record.relativePath,
                    kind: .modified
                )
            }
            if !changes.isEmpty {
                try? fileManager.removeItem(at: recoveryDirectory)
                throw PatchPackageError.restoreTargetsChanged(changes.map(\.displayPath))
            }
        }

        do {
            try operation()
        } catch {
            do {
                let rollbackTotalBytes = snapshots.reduce(Int64(0)) { total, snapshot in
                    guard snapshot.existed, let snapshotURL = snapshot.snapshotURL else { return total }
                    return total + fileSize(snapshotURL)
                }
                var rollbackBytes: Int64 = 0
                for snapshot in snapshots.reversed() {
                    if snapshot.existed, let snapshotURL = snapshot.snapshotURL {
                        let index = snapshots.firstIndex { $0.target == snapshot.target } ?? 0
                        let rollbackFileBytes = fileSize(snapshotURL)
                        try atomicCopy(
                            snapshotURL,
                            to: snapshot.target,
                            syncToDisk: false,
                            fileManager: fileManager,
                            progress: { copiedBytes in
                                progress?(PatchTransactionProgress(
                                    stage: .rollingBack,
                                    completedUnits: index,
                                    totalUnits: snapshots.count,
                                    completedBytes: rollbackBytes + copiedBytes,
                                    totalBytes: rollbackTotalBytes,
                                    currentFile: isPrivate
                                        ? nil
                                        : resolved[index].record.bundleID + "/" + resolved[index].record.relativePath,
                                    currentFileBytes: copiedBytes,
                                    currentFileTotalBytes: rollbackFileBytes
                                ))
                            }
                        )
                        rollbackBytes += rollbackFileBytes
                    } else if fileManager.fileExists(atPath: snapshot.target.path) {
                        try fileManager.removeItem(at: snapshot.target)
                    }
                }
                try? fileManager.removeItem(at: recoveryDirectory)
            } catch {
                // Keep the recovery directory when rollback cannot complete.
                throw PatchPackageError.restoreFailed
            }
            throw error
        }
        try? fileManager.removeItem(at: recoveryDirectory)
    }

    private static func removeEmptyCreatedDirectories(
        _ directories: [URL],
        fileManager: FileManager
    ) {
        for directory in directories.reversed() {
            guard fileManager.fileExists(atPath: directory.path),
                  let values = try? directory.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                  ),
                  values.isSymbolicLink != true,
                  values.isDirectory == true,
                  let contents = try? fileManager.contentsOfDirectory(atPath: directory.path),
                  contents.isEmpty else { continue }
            try? fileManager.removeItem(at: directory)
        }
    }

    private static func restoreRecords(
        _ records: [Record],
        transactionDirectory: URL,
        roots: [String: URL],
        requirePatchedDigest: Bool,
        createdDirectories: [DirectoryRecord],
        fileManager: FileManager
    ) throws {
        var resolvedTargets: [(Record, URL)] = []
        var validatedDirectories = Set<String>()
        validatedDirectories.reserveCapacity(records.count)
        for record in records {
            guard let root = roots[record.bundleID],
                  containerFingerprint(root) == record.containerFingerprint else {
                throw PatchPackageError.restoreFailed
            }
            let target = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: record.relativePath,
                containerRoot: root
            )
            try validateFileTarget(
                target,
                relativePath: record.relativePath,
                containerRoot: root,
                allowMissingParents: !requirePatchedDigest,
                fileManager: fileManager,
                validatedDirectories: &validatedDirectories
            )

            if requirePatchedDigest {
                guard fileManager.fileExists(atPath: target.path),
                      try digestFile(target) == record.replacementDigest else {
                    throw PatchPackageError.restoreFailed
                }
            }
            if record.originalExisted {
                guard let backupFilename = record.backupFilename,
                      let expectedDigest = record.originalDigest else {
                    throw PatchPackageError.restoreFailed
                }
                let backup = transactionDirectory.appendingPathComponent(backupFilename)
                guard fileManager.fileExists(atPath: backup.path),
                      try digestFile(backup) == expectedDigest else {
                    throw PatchPackageError.restoreFailed
                }
            }
            resolvedTargets.append((record, target))
        }

        for (record, target) in resolvedTargets.reversed() {
            if record.originalExisted {
                let backup = transactionDirectory.appendingPathComponent(record.backupFilename!)
                try atomicCopy(backup, to: target, syncToDisk: false, fileManager: fileManager)
            } else if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
        }

        for directory in createdDirectories.reversed() {
            guard let root = roots[directory.bundleID],
                  containerFingerprint(root) == directory.containerFingerprint else {
                throw PatchPackageError.restoreFailed
            }
            let target = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: directory.relativePath,
                containerRoot: root
            )
            guard fileManager.fileExists(atPath: target.path) else { continue }
            let values = try target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, values.isDirectory == true else {
                throw PatchPackageError.restoreFailed
            }
            let contents = try fileManager.contentsOfDirectory(atPath: target.path)
            if contents.isEmpty {
                try fileManager.removeItem(at: target)
            }
        }
    }

    private static func validateFileTarget(
        _ target: URL,
        relativePath: String,
        containerRoot: URL,
        allowMissingParents: Bool,
        fileManager: FileManager,
        validatedDirectories: inout Set<String>
    ) throws {
        let components = try PatchPathValidator.canonicalRelativePath(relativePath)
            .split(separator: "/")
            .map(String.init)
        var cursor = PatchPathValidator.canonicalFileURL(containerRoot)
        for component in components.dropLast() {
            cursor.appendPathComponent(component, isDirectory: true)
            let path = cursor.path
            if validatedDirectories.contains(path) { continue }
            var st = stat()
            guard lstat(path, &st) == 0 else {
                if allowMissingParents { break }
                throw PatchPackageError.applyFailed
            }
            let mode = st.st_mode & S_IFMT
            guard mode != S_IFLNK else {
                throw PatchPackageError.symbolicLinkUnsupported
            }
            guard mode == S_IFDIR else {
                throw PatchPackageError.applyFailed
            }
            validatedDirectories.insert(path)
        }
        var targetStat = stat()
        if lstat(target.path, &targetStat) == 0 {
            let mode = targetStat.st_mode & S_IFMT
            guard mode != S_IFLNK else {
                throw PatchPackageError.symbolicLinkUnsupported
            }
            guard mode != S_IFDIR else {
                throw PatchPackageError.applyFailed
            }
        }
    }

    private static func validateFileTarget(
        _ target: URL,
        relativePath: String,
        containerRoot: URL,
        allowMissingParents: Bool,
        fileManager: FileManager
    ) throws {
        var dummy = Set<String>()
        try validateFileTarget(
            target,
            relativePath: relativePath,
            containerRoot: containerRoot,
            allowMissingParents: allowMissingParents,
            fileManager: fileManager,
            validatedDirectories: &dummy
        )
    }

    private static func validateDirectoryTarget(
        _ target: URL,
        relativePath: String,
        containerRoot: URL,
        fileManager: FileManager,
        validatedDirectories: inout Set<String>
    ) throws {
        let components = try PatchPathValidator.canonicalRelativePath(relativePath)
            .split(separator: "/").map(String.init)
        var cursor = PatchPathValidator.canonicalFileURL(containerRoot)
        for component in components {
            cursor.appendPathComponent(component, isDirectory: true)
            let path = cursor.path
            if validatedDirectories.contains(path) { continue }
            var st = stat()
            guard lstat(path, &st) == 0 else { break }
            let mode = st.st_mode & S_IFMT
            guard mode != S_IFLNK else {
                throw PatchPackageError.symbolicLinkUnsupported
            }
            guard mode == S_IFDIR else {
                throw PatchPackageError.applyFailed
            }
            validatedDirectories.insert(path)
        }
        var targetStat = stat()
        if lstat(target.path, &targetStat) == 0 {
            let mode = targetStat.st_mode & S_IFMT
            guard mode != S_IFLNK, mode == S_IFDIR else {
                throw PatchPackageError.applyFailed
            }
        }
    }

    private static func validateDirectoryTarget(
        _ target: URL,
        relativePath: String,
        containerRoot: URL,
        fileManager: FileManager
    ) throws {
        var dummy = Set<String>()
        try validateDirectoryTarget(
            target,
            relativePath: relativePath,
            containerRoot: containerRoot,
            fileManager: fileManager,
            validatedDirectories: &dummy
        )
    }

    private static func directoryKeySort(_ lhs: String, _ rhs: String) -> Bool {
        let leftDepth = lhs.filter { $0 == "/" }.count
        let rightDepth = rhs.filter { $0 == "/" }.count
        return leftDepth == rightDepth ? lhs < rhs : leftDepth < rightDepth
    }

    private final class ParentGrantScope {
        private var grants: [Int64] = []
        private var grantedParents = Set<String>()

        func grantParentIfNeeded(for targetURL: URL) {
            let parentPath = targetURL.deletingLastPathComponent().path
            guard grantedParents.insert(parentPath).inserted else { return }
            if access(parentPath, R_OK | W_OK | X_OK) == 0 { return }
            let grant = ContainerStore.grantContainerAccess(parentPath)
            if grant >= 0 { grants.append(grant) }
        }

        func releaseAll() {
            for grant in grants { SandboxAccess.release(grant) }
            grants.removeAll()
        }

        deinit {
            releaseAll()
        }
    }

    private static func concurrentMap<Element, Result>(
        _ items: [Element],
        parallelThreshold: Int = 4,
        fallbackError: Error = PatchPackageError.applyFailed,
        transform: (Int, Element) throws -> Result
    ) throws -> [Result] {
        guard items.count >= parallelThreshold else {
            return try items.enumerated().map { try transform($0.offset, $0.element) }
        }
        let lock = NSLock()
        var results = [Result?](repeating: nil, count: items.count)
        var firstError: Error?
        var nextIndex = 0
        // Bound file descriptors, buffers and storage contention independently
        // of the number of patch rules. Keep result ordering for journal records.
        let workerCount = min(4, min(ProcessInfo.processInfo.activeProcessorCount, items.count))
        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            while true {
                lock.lock()
                guard firstError == nil, nextIndex < items.count else {
                    lock.unlock()
                    return
                }
                let index = nextIndex
                nextIndex += 1
                lock.unlock()
                do {
                    let value = try autoreleasepool { try transform(index, items[index]) }
                    lock.lock()
                    results[index] = value
                    lock.unlock()
                } catch {
                    lock.lock()
                    if firstError == nil { firstError = error }
                    lock.unlock()
                    return
                }
            }
        }
        if let firstError { throw firstError }
        return try results.map { value in
            guard let value else { throw fallbackError }
            return value
        }
    }

    private static func atomicWrite(
        _ data: Data,
        to target: URL,
        preservingExistingAttributes: Bool,
        syncToDisk: Bool = true,
        fileManager: FileManager
    ) throws {
        let staging = target.deletingLastPathComponent()
            .appendingPathComponent(".5013-patch-\(UUID().uuidString)")
        var attributes: [FileAttributeKey: Any] = [:]
        if preservingExistingAttributes,
           let current = try? fileManager.attributesOfItem(atPath: target.path) {
            if let permissions = current[.posixPermissions] { attributes[.posixPermissions] = permissions }
            if let protection = current[.protectionKey] { attributes[.protectionKey] = protection }
        }
        guard fileManager.createFile(atPath: staging.path, contents: data, attributes: attributes) else {
            throw PatchPackageError.applyFailed
        }
        defer { try? fileManager.removeItem(at: staging) }
        if syncToDisk {
            let handle = try FileHandle(forWritingTo: staging)
            try handle.synchronize()
            try handle.close()
        }
        guard rename(staging.path, target.path) == 0 else {
            throw PatchPackageError.applyFailed
        }
    }

    private static func atomicCopy(
        _ source: URL,
        to target: URL,
        preservingExistingAttributes: Bool = false,
        syncToDisk: Bool = true,
        fileManager: FileManager,
        progress: ((Int64) -> Void)? = nil
    ) throws {
        let staging = target.deletingLastPathComponent()
            .appendingPathComponent(".5013-restore-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staging) }
        if let progress {
            _ = try copyAndDigest(
                from: source,
                to: staging,
                progress: progress,
                calculateDigest: false
            )
        } else {
            try fileManager.copyItem(at: source, to: staging)
        }
        if preservingExistingAttributes,
           let current = try? fileManager.attributesOfItem(atPath: target.path) {
            var attributes: [FileAttributeKey: Any] = [:]
            if let permissions = current[.posixPermissions] {
                attributes[.posixPermissions] = permissions
            }
            if let protection = current[.protectionKey] {
                attributes[.protectionKey] = protection
            }
            if !attributes.isEmpty {
                try fileManager.setAttributes(attributes, ofItemAtPath: staging.path)
            }
        }
        if syncToDisk {
            let handle = try FileHandle(forWritingTo: staging)
            try handle.synchronize()
            try handle.close()
        }
        guard rename(staging.path, target.path) == 0 else {
            throw PatchPackageError.restoreFailed
        }
    }

    private static func writeJournal(_ journal: Journal, to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(journal).write(to: url, options: .atomic)
    }

    private static func readJournal(_ url: URL) throws -> Journal {
        try PropertyListDecoder().decode(Journal.self, from: Data(contentsOf: url))
    }

    private static func digest(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    private static func copyAndDigest(
        from source: URL,
        to destination: URL,
        progress: ((Int64) -> Void)? = nil,
        calculateDigest: Bool = true
    ) throws -> Data {
        let srcPath = source.standardizedFileURL.path
        let dstPath = destination.standardizedFileURL.path
        let srcFd = open(srcPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFd >= 0 else {
            throw PatchPackageError.applyFailed
        }
        defer { close(srcFd) }

        let dstFd = open(dstPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        guard dstFd >= 0 else {
            throw PatchPackageError.applyFailed
        }
        var closedDst = false
        defer { if !closedDst { close(dstFd) } }

        var srcStat = stat()
        guard fstat(srcFd, &srcStat) == 0, srcStat.st_mode & S_IFMT == S_IFREG else {
            throw PatchPackageError.applyFailed
        }
        let fileLen = Int(max(0, srcStat.st_size))
        let chunkSize = max(4_096, min(262_144, fileLen))

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var totalWritten = 0
        var lastReportedBytes = 0
        var lastReportedAt = DispatchTime.now().uptimeNanoseconds

        func reportProgress(_ bytes: Int) {
            guard let progress else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = now - lastReportedAt
            guard bytes == fileLen
                    || bytes - lastReportedBytes >= 1_048_576
                    || elapsed >= 50_000_000 else { return }
            lastReportedBytes = bytes
            lastReportedAt = now
            progress(Int64(bytes))
        }

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(srcFd, raw.baseAddress, chunkSize)
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw PatchPackageError.applyFailed
            }
            if bytesRead == 0 { break }

            if calculateDigest {
                buffer.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    hasher.update(data: UnsafeRawBufferPointer(start: base, count: bytesRead))
                }
            }

            var offset = 0
            while offset < bytesRead {
                let n = buffer.withUnsafeBufferPointer { buf -> Int in
                    guard let base = buf.baseAddress else { return -1 }
                    return Darwin.write(dstFd, base.advanced(by: offset), bytesRead - offset)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw PatchPackageError.applyFailed
                }
                if n == 0 {
                    throw PatchPackageError.applyFailed
                }
                offset += n
            }
            totalWritten += bytesRead
            reportProgress(totalWritten)
        }
        reportProgress(totalWritten)

        var st = stat()
        guard fstat(dstFd, &st) == 0, st.st_size == off_t(totalWritten) else {
            throw PatchPackageError.applyFailed
        }
        // The saved file is later copied back by restore and rollback. Preserve
        // its permissions instead of turning every restored file into 0644.
        guard fchmod(dstFd, srcStat.st_mode & 0o777) == 0 else {
            throw PatchPackageError.applyFailed
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: srcPath)
        if let protection = attributes[.protectionKey] {
            try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: dstPath)
        }
        closedDst = true
        close(dstFd)
        return calculateDigest ? Data(hasher.finalize()) : Data()
    }

    private static func fileSize(_ url: URL) -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        return Int64(max(0, info.st_size))
    }

    private static func digestFile(_ url: URL) throws -> Data {
        let fd = open(url.standardizedFileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }

        var st = stat()
        let fileLen = fstat(fd, &st) == 0 ? Int(max(0, st.st_size)) : 65_536
        let chunkSize = max(4_096, min(262_144, fileLen))

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, chunkSize)
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if bytesRead == 0 { break }
            buffer.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                hasher.update(data: UnsafeRawBufferPointer(start: base, count: bytesRead))
            }
        }
        return Data(hasher.finalize())
    }

    private static func containerFingerprint(_ url: URL) -> Data {
        digest(Data(PatchPathValidator.canonicalFileURL(url).path.utf8))
    }
}
