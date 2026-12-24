import Foundation
import Darwin

enum FileManagerOperationError: Error, Equatable, LocalizedError {
    case invalidName
    case nameTooLong
    case itemAlreadyExists
    case sourceMissing
    case destinationMissing
    case sourceIsDirectory
    case destinationIsDirectory
    case destinationNotDirectory
    case symbolicLinkUnsupported
    case recursiveDestination
    case sourceTooLarge
    case cannotCreate
    case cannotRename
    case cannotDelete
    case cannotImport
    case cannotCopy
    case cannotMove
    case cannotArchive
    case cannotExtract
    case unsafeArchive
    case insufficientSpace
    case sqliteFamilyRequiresFolder

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Enter a valid file or folder name."
        case .nameTooLong: return "The name is too long."
        case .itemAlreadyExists: return "An item with this name already exists."
        case .sourceMissing: return "The selected source file is unavailable."
        case .destinationMissing: return "The destination no longer exists."
        case .sourceIsDirectory: return "Select a file, not a folder."
        case .destinationIsDirectory: return "A folder with this name already exists."
        case .destinationNotDirectory: return "The destination is not a folder."
        case .symbolicLinkUnsupported: return "Symbolic links are not supported."
        case .recursiveDestination: return "A folder cannot be copied or moved into itself."
        case .sourceTooLarge: return "The selected file is too large."
        case .cannotCreate: return "The item could not be created."
        case .cannotRename: return "The item could not be renamed."
        case .cannotDelete: return "The item could not be deleted."
        case .cannotImport: return "The file could not be imported safely."
        case .cannotCopy: return "The selected items could not be copied."
        case .cannotMove: return "The selected items could not be moved."
        case .cannotArchive: return "The ZIP archive could not be created."
        case .cannotExtract: return "The ZIP archive could not be extracted."
        case .unsafeArchive: return "The ZIP archive contains unsafe or unsupported entries."
        case .insufficientSpace: return "There is not enough free space to extract this archive."
        case .sqliteFamilyRequiresFolder:
            return "This file belongs to a SQLite database set. Transfer or rename its containing folder so the database and its sidecars stay together."
        }
    }
}

enum FileTransferMode: Equatable {
    case copy
    case move
}

enum FileConflictPolicy: Equatable {
    case fail
    case replace
    case keepBoth
}

enum FileTransferDisposition: Equatable {
    case copied
    case moved
    case replaced
    case renamed
}

struct FileTransferResult: Equatable {
    let sourceURL: URL
    let destinationURL: URL
    let disposition: FileTransferDisposition
}

struct FileArchiveResult: Equatable {
    let archiveURL: URL
    let entryCount: Int
    let sourceBytes: Int64
}

enum FileImportDisposition: Equatable {
    case imported
    case replaced
}

struct FileImportResult: Equatable {
    let destinationURL: URL
    let byteCount: Int64
    let disposition: FileImportDisposition
}

struct FileImportSession: Equatable {
    let destinationDirectory: URL
    private(set) var pendingSourceURLs: [URL]
    private(set) var replaceAll = false
    private(set) var importedCount = 0
    private(set) var replacedCount = 0
    private(set) var failedCount = 0
    private(set) var isCancelled = false

    init(destinationDirectory: URL, sourceURLs: [URL]) {
        self.destinationDirectory = destinationDirectory
        self.pendingSourceURLs = sourceURLs
    }

    var isComplete: Bool { pendingSourceURLs.isEmpty }

    mutating func takeNext() -> URL? {
        guard !pendingSourceURLs.isEmpty else { return nil }
        return pendingSourceURLs.removeFirst()
    }

    mutating func enableReplaceAll() {
        replaceAll = true
    }

    mutating func record(_ disposition: FileImportDisposition) {
        switch disposition {
        case .imported: importedCount += 1
        case .replaced: replacedCount += 1
        }
    }

    mutating func recordFailure() {
        failedCount += 1
    }

    mutating func cancel() {
        pendingSourceURLs.removeAll()
        isCancelled = true
    }
}

enum FileManagerService {
    private static let maximumNameByteCount = 255
    private static let copyChunkSize = 1_024 * 1_024

    static func validatedName(_ rawName: String) throws -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw FileManagerOperationError.invalidName
        }
        guard name.lengthOfBytes(using: .utf8) <= maximumNameByteCount else {
            throw FileManagerOperationError.nameTooLong
        }
        return name
    }

    static func destinationURL(
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try validateDirectory(directoryURL, fileManager: fileManager)
        let name = try validatedName(rawName)
        return directoryURL.appendingPathComponent(name, isDirectory: false)
    }

    static func createFile(
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let destinationURL = try destinationURL(
            named: rawName,
            in: directoryURL,
            fileManager: fileManager
        )
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        try validateSQLiteDestination(destinationURL, incomingIsDatabase: false)
        try createExclusiveFile(
            at: destinationURL,
            existingError: .itemAlreadyExists,
            failureError: .cannotCreate
        )
        return destinationURL
    }

    static func createFolder(
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let destinationURL = try destinationURL(
            named: rawName,
            in: directoryURL,
            fileManager: fileManager
        )
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        try validateSQLiteDestination(destinationURL, incomingIsDatabase: false)
        do {
            try fileManager.createDirectory(
                at: destinationURL,
                withIntermediateDirectories: false
            )
            return destinationURL
        } catch {
            throw FileManagerOperationError.cannotCreate
        }
    }

    static func renameItem(
        at sourceURL: URL,
        to rawName: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        let sourceValues = try values(
            for: sourceURL,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard sourceValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        let destinationURL = try destinationURL(
            named: rawName,
            in: sourceURL.deletingLastPathComponent(),
            fileManager: fileManager
        )
        if destinationURL.standardizedFileURL == sourceURL.standardizedFileURL {
            return sourceURL
        }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        if sourceValues.isDirectory != true {
            try validateSQLiteFileOperation(from: sourceURL, to: destinationURL)
        } else {
            try validateSQLiteDestination(destinationURL, incomingIsDatabase: false)
        }
        do {
            try fileManager.moveItem(at: sourceURL, to: destinationURL)
            return destinationURL
        } catch {
            throw FileManagerOperationError.cannotRename
        }
    }

    static func deleteItem(
        at itemURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let itemValues = try values(
            for: itemURL,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard itemValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        if itemValues.isDirectory != true {
            _ = try validateSQLiteSource(itemURL)
        }
        if itemValues.isRegularFile == true {
            try BackupCenter.shared.createVersionSnapshot(
                target: itemURL,
                feature: .file,
                reason: "delete \(itemURL.lastPathComponent)"
            )
        }
        do {
            try fileManager.removeItem(at: itemURL)
        } catch {
            throw FileManagerOperationError.cannotDelete
        }
    }

    static func transferItem(
        at sourceURL: URL,
        into directoryURL: URL,
        mode: FileTransferMode,
        conflictPolicy: FileConflictPolicy,
        fileManager: FileManager = .default
    ) throws -> FileTransferResult {
        let source = sourceURL.standardizedFileURL
        let destinationDirectory = directoryURL.standardizedFileURL
        let sourceValues = try values(
            for: source,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard sourceValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        try validateDirectory(destinationDirectory, fileManager: fileManager)
        try validateNoSymbolicLinks(in: source, fileManager: fileManager)

        if sourceValues.isDirectory == true {
            let sourcePath = source.path.hasSuffix("/") ? source.path : source.path + "/"
            let destinationPath = destinationDirectory.path.hasSuffix("/")
                ? destinationDirectory.path
                : destinationDirectory.path + "/"
            guard destinationDirectory.path != source.path,
                  !destinationPath.hasPrefix(sourcePath) else {
                throw FileManagerOperationError.recursiveDestination
            }
        }

        let requestedDestination = destinationDirectory.appendingPathComponent(
            source.lastPathComponent,
            isDirectory: sourceValues.isDirectory == true
        )
        if mode == .move,
           source.standardizedFileURL == requestedDestination.standardizedFileURL {
            return FileTransferResult(
                sourceURL: source,
                destinationURL: requestedDestination,
                disposition: .moved
            )
        }
        let destinationExists = fileManager.fileExists(atPath: requestedDestination.path)
        let destination: URL
        let replacing: Bool
        if destinationExists {
            switch conflictPolicy {
            case .fail:
                throw FileManagerOperationError.itemAlreadyExists
            case .replace:
                destination = requestedDestination
                replacing = true
            case .keepBoth:
                destination = uniqueDestinationURL(
                    for: requestedDestination,
                    isDirectory: sourceValues.isDirectory == true,
                    fileManager: fileManager
                )
                replacing = false
            }
        } else {
            destination = requestedDestination
            replacing = false
        }

        if sourceValues.isDirectory != true {
            try validateSQLiteFileOperation(from: source, to: destination)
        } else {
            try validateSQLiteDestination(destination, incomingIsDatabase: false)
        }
        do {
            switch mode {
            case .copy:
                try copyItemSafely(
                    source,
                    to: destination,
                    replacing: replacing,
                    fileManager: fileManager
                )
            case .move:
                try moveItemSafely(
                    source,
                    to: destination,
                    replacing: replacing,
                    fileManager: fileManager
                )
            }
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            throw mode == .copy
                ? FileManagerOperationError.cannotCopy
                : FileManagerOperationError.cannotMove
        }

        let disposition: FileTransferDisposition
        if replacing {
            disposition = .replaced
        } else if destination != requestedDestination {
            disposition = .renamed
        } else {
            disposition = mode == .copy ? .copied : .moved
        }
        return FileTransferResult(
            sourceURL: source,
            destinationURL: destination,
            disposition: disposition
        )
    }

    static func createZIPArchive(
        containing sourceURLs: [URL],
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> FileArchiveResult {
        try validateDirectory(directoryURL, fileManager: fileManager)
        var name = try validatedName(rawName)
        if (name as NSString).pathExtension.lowercased() != "zip" {
            name += ".zip"
        }
        let destination = directoryURL.appendingPathComponent(name)
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        do {
            let result = try ZIPArchiveWriter.write(
                items: sourceURLs,
                to: destination,
                fileManager: fileManager
            )
            return FileArchiveResult(
                archiveURL: destination,
                entryCount: result.entryCount,
                sourceBytes: result.sourceBytes
            )
        } catch let error as ZIPArchiveWriterError {
            switch error {
            case .symbolicLinkUnsupported:
                throw FileManagerOperationError.symbolicLinkUnsupported
            case .emptySelection, .invalidSource, .duplicateEntry, .archiveTooLarge, .writeFailed:
                throw FileManagerOperationError.cannotArchive
            }
        } catch {
            throw FileManagerOperationError.cannotArchive
        }
    }

    static func importFile(
        _ sourceURL: URL,
        into directoryURL: URL,
        replaceExisting: Bool,
        fileManager: FileManager = .default
    ) throws -> FileImportResult {
        let sourceValues = try values(
            for: sourceURL,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard sourceValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard sourceValues.isDirectory != true else {
            throw FileManagerOperationError.sourceIsDirectory
        }
        let destinationURL = try destinationURL(
            named: sourceURL.lastPathComponent,
            in: directoryURL,
            fileManager: fileManager
        )
        try validateSQLiteFileOperation(from: sourceURL, to: destinationURL)
        if fileManager.fileExists(atPath: destinationURL.path) {
            guard replaceExisting else {
                throw FileManagerOperationError.itemAlreadyExists
            }
            let destinationValues = try values(
                for: destinationURL,
                missingError: .destinationMissing,
                fileManager: fileManager
            )
            guard destinationValues.isSymbolicLink != true else {
                throw FileManagerOperationError.symbolicLinkUnsupported
            }
            guard destinationValues.isDirectory != true else {
                throw FileManagerOperationError.destinationIsDirectory
            }
            do {
                let result = try FileReplacementService.replace(
                    target: destinationURL,
                    with: sourceURL,
                    fileManager: fileManager
                )
                return FileImportResult(
                    destinationURL: destinationURL,
                    byteCount: result.byteCount,
                    disposition: .replaced
                )
            } catch let error as FileReplacementError {
                switch error {
                case .sourceMissing: throw FileManagerOperationError.sourceMissing
                case .sourceIsDirectory: throw FileManagerOperationError.sourceIsDirectory
                case .sourceTooLarge: throw FileManagerOperationError.sourceTooLarge
                case .symbolicLinkUnsupported: throw FileManagerOperationError.symbolicLinkUnsupported
                default: throw FileManagerOperationError.cannotImport
                }
            } catch {
                throw FileManagerOperationError.cannotImport
            }
        }

        let stagingURL = directoryURL.appendingPathComponent(
            ".5013-import-\(UUID().uuidString)",
            isDirectory: false
        )
        try createExclusiveFile(
            at: stagingURL,
            existingError: .cannotImport,
            failureError: .cannotImport
        )
        defer { try? fileManager.removeItem(at: stagingURL) }

        let copiedByteCount = try copyFile(
            from: sourceURL,
            to: stagingURL
        )
        guard renamex_np(
            stagingURL.path,
            destinationURL.path,
            UInt32(RENAME_EXCL)
        ) == 0 else {
            if errno == EEXIST {
                throw FileManagerOperationError.itemAlreadyExists
            }
            throw FileManagerOperationError.cannotImport
        }
        return FileImportResult(
            destinationURL: destinationURL,
            byteCount: copiedByteCount,
            disposition: .imported
        )
    }

    static func extractZIPArchive(
        _ archiveURL: URL,
        into directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> ZIPArchiveExtractionResult {
        do {
            return try ZIPArchiveExtractor.extract(
                archiveURL: archiveURL,
                into: directoryURL,
                fileManager: fileManager
            )
        } catch let error as ZIPArchiveExtractorError {
            switch error {
            case .symbolicLinkUnsupported:
                throw FileManagerOperationError.symbolicLinkUnsupported
            case .invalidArchive:
                throw FileManagerOperationError.unsafeArchive
            case .insufficientSpace:
                throw FileManagerOperationError.insufficientSpace
            case .extractionFailed:
                throw FileManagerOperationError.cannotExtract
            }
        } catch {
            throw FileManagerOperationError.cannotExtract
        }
    }

    private static func validateDirectory(
        _ directoryURL: URL,
        fileManager: FileManager
    ) throws {
        let directoryValues = try values(
            for: directoryURL,
            missingError: .destinationMissing,
            fileManager: fileManager
        )
        guard directoryValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard directoryValues.isDirectory == true else {
            throw FileManagerOperationError.destinationNotDirectory
        }
    }

    private static func validateNoSymbolicLinks(
        in sourceURL: URL,
        fileManager: FileManager
    ) throws {
        let rootValues = try values(
            for: sourceURL,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard rootValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard rootValues.isDirectory == true else { return }
        var enumerationFailed = false
        guard let enumerator = fileManager.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else {
            throw FileManagerOperationError.sourceMissing
        }
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                throw FileManagerOperationError.symbolicLinkUnsupported
            }
        }
        guard !enumerationFailed else {
            throw FileManagerOperationError.sourceMissing
        }
    }

    private static func uniqueDestinationURL(
        for requestedURL: URL,
        isDirectory: Bool,
        fileManager: FileManager
    ) -> URL {
        let directory = requestedURL.deletingLastPathComponent()
        let originalName = requestedURL.lastPathComponent
        let pathExtension = isDirectory ? "" : (originalName as NSString).pathExtension
        let baseName: String
        if pathExtension.isEmpty {
            baseName = originalName
        } else {
            baseName = (originalName as NSString).deletingPathExtension
        }
        var suffix = 2
        while true {
            let candidateName = pathExtension.isEmpty
                ? "\(baseName) \(suffix)"
                : "\(baseName) \(suffix).\(pathExtension)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: isDirectory)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }

    // WQ Files 3ab7cec6fa77f64b190f6ea2cc146365d2edc371 keeps a renamed
    // database and its companions under the same new base name. These APIs
    // operate on individual items, so refuse known family members before a
    // mutation rather than attempt a partially successful family transfer.
    private static let sqliteHeader = Array("SQLite format 3\0".utf8)
    private static let sqliteSidecarSuffixes = ["-wal", "-shm", "-journal"]

    private static func validateSQLiteFileOperation(from source: URL, to destination: URL) throws {
        let sourceIsDatabase = try validateSQLiteSource(source)
        try validateSQLiteDestination(destination, incomingIsDatabase: sourceIsDatabase)
    }

    private static func validateSQLiteSource(_ source: URL) throws -> Bool {
        let sourceIsDatabase = try isSQLiteDatabase(source)
        if sourceIsDatabase, try hasSQLiteSidecarBeside(source) {
            throw FileManagerOperationError.sqliteFamilyRequiresFolder
        }
        if let database = sqliteDatabaseBesideSidecar(source), try isSQLiteDatabase(database) {
            throw FileManagerOperationError.sqliteFamilyRequiresFolder
        }
        return sourceIsDatabase
    }

    private static func validateSQLiteDestination(_ destination: URL, incomingIsDatabase: Bool) throws {
        if let database = sqliteDatabaseBesideSidecar(destination), try isSQLiteDatabase(database) {
            throw FileManagerOperationError.sqliteFamilyRequiresFolder
        }
        // Orphan sidecars can attach to an incoming database, even when no
        // database exists at its requested (or Keep Both) destination yet.
        let destinationIsDatabase = try isSQLiteDatabase(destination)
        if incomingIsDatabase || destinationIsDatabase {
            if try hasSQLiteSidecarBeside(destination) {
                throw FileManagerOperationError.sqliteFamilyRequiresFolder
            }
        }
    }

    private static func sqliteDatabaseBesideSidecar(_ url: URL) -> URL? {
        let name = url.lastPathComponent
        guard let suffix = sqliteSidecarSuffixes.first(where: { name.hasSuffix($0) }),
              name.count > suffix.count else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(String(name.dropLast(suffix.count)))
    }

    private static func hasSQLiteSidecarBeside(_ database: URL) throws -> Bool {
        for suffix in sqliteSidecarSuffixes {
            var info = stat()
            if lstat(database.path + suffix, &info) == 0 { return true }
            guard errno == ENOENT || errno == ENOTDIR else {
                // A denied stat is not proof that a companion is absent.
                throw FileManagerOperationError.sqliteFamilyRequiresFolder
            }
        }
        return false
    }

    /// Probe only the 16-byte SQLite magic, never the extension or a complete
    /// database. Nonblocking/nofollow opens and descriptor/path identity checks
    /// avoid hanging on special files or trusting a replaced leaf.
    private static func isSQLiteDatabase(_ url: URL) throws -> Bool {
        var before = stat()
        guard lstat(url.path, &before) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return false }
            throw FileManagerOperationError.sqliteFamilyRequiresFolder
        }
        guard (before.st_mode & S_IFMT) != S_IFLNK else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard (before.st_mode & S_IFMT) == S_IFREG else { return false }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw FileManagerOperationError.sqliteFamilyRequiresFolder }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0,
              (opened.st_mode & S_IFMT) == S_IFREG,
              opened.st_dev == before.st_dev, opened.st_ino == before.st_ino else {
            throw FileManagerOperationError.sqliteFamilyRequiresFolder
        }
        var bytes = [UInt8](repeating: 0, count: sqliteHeader.count)
        var count = 0
        while count < bytes.count {
            let length = bytes.withUnsafeMutableBytes { buffer in
                pread(descriptor, buffer.baseAddress!.advanced(by: count), buffer.count - count, off_t(count))
            }
            if length < 0 {
                if errno == EINTR { continue }
                throw FileManagerOperationError.sqliteFamilyRequiresFolder
            }
            if length == 0 { break }
            count += length
        }
        var after = stat()
        var current = stat()
        guard fstat(descriptor, &after) == 0, lstat(url.path, &current) == 0,
              current.st_dev == opened.st_dev, current.st_ino == opened.st_ino,
              (current.st_mode & S_IFMT) == S_IFREG,
              after.st_size == opened.st_size,
              after.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec else {
            throw FileManagerOperationError.sqliteFamilyRequiresFolder
        }
        return count == sqliteHeader.count && bytes == sqliteHeader
    }

    private static func copyItemSafely(
        _ sourceURL: URL,
        to destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        let staging = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".5013-copy-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staging) }
        do {
            try fileManager.copyItem(at: sourceURL, to: staging)
            try installStagingItem(
                staging,
                at: destinationURL,
                replacing: replacing,
                fileManager: fileManager
            )
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            throw FileManagerOperationError.cannotCopy
        }
    }

    private static func moveItemSafely(
        _ sourceURL: URL,
        to destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        if !replacing {
            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                return
            } catch {
                do {
                    try copyItemSafely(
                        sourceURL,
                        to: destinationURL,
                        replacing: false,
                        fileManager: fileManager
                    )
                    try fileManager.removeItem(at: sourceURL)
                    return
                } catch {
                    // A failed copy may have found a destination created by
                    // another writer. If copying did succeed, source removal
                    // can fail after deleting only part of a folder. Preserve
                    // the destination in either case rather than erase bytes
                    // that may now be the only complete copy.
                    throw FileManagerOperationError.cannotMove
                }
            }
        }

        let backup = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".5013-displaced-\(UUID().uuidString)")
        do {
            try fileManager.moveItem(at: destinationURL, to: backup)
            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                // Installing the requested item is the operation's commit point.
                // A stale backup is safer than reporting a failed move after the
                // source has already changed locations.
                try? fileManager.removeItem(at: backup)
            } catch {
                if !fileManager.fileExists(atPath: destinationURL.path) {
                    try? fileManager.moveItem(at: backup, to: destinationURL)
                }
                throw FileManagerOperationError.cannotMove
            }
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            throw FileManagerOperationError.cannotMove
        }
    }

    private static func installStagingItem(
        _ stagingURL: URL,
        at destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        guard replacing else {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            return
        }
        let backup = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".5013-displaced-\(UUID().uuidString)")
        try fileManager.moveItem(at: destinationURL, to: backup)
        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            try? fileManager.removeItem(at: backup)
        } catch {
            if !fileManager.fileExists(atPath: destinationURL.path) {
                try? fileManager.moveItem(at: backup, to: destinationURL)
            }
            throw FileManagerOperationError.cannotCopy
        }
    }

    private static func values(
        for url: URL,
        missingError: FileManagerOperationError,
        fileManager: FileManager
    ) throws -> URLResourceValues {
        guard fileManager.fileExists(atPath: url.path) else { throw missingError }
        do {
            return try url.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            )
        } catch {
            throw missingError
        }
    }

    private static func copyFile(from sourceURL: URL, to stagingURL: URL) throws -> Int64 {
        do {
            let source = try FileHandle(forReadingFrom: sourceURL)
            let staging = try FileHandle(forWritingTo: stagingURL)
            defer {
                try? source.close()
                try? staging.close()
            }
            var copiedByteCount: Int64 = 0
            while let data = try source.read(upToCount: copyChunkSize), !data.isEmpty {
                let (nextCount, overflow) = copiedByteCount.addingReportingOverflow(Int64(data.count))
                guard !overflow else {
                    throw FileManagerOperationError.sourceTooLarge
                }
                copiedByteCount = nextCount
                try staging.write(contentsOf: data)
            }
            try staging.synchronize()
            return copiedByteCount
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            throw FileManagerOperationError.cannotImport
        }
    }

    private static func createExclusiveFile(
        at url: URL,
        existingError: FileManagerOperationError,
        failureError: FileManagerOperationError
    ) throws {
        let descriptor = open(
            url.path,
            O_WRONLY | O_CREAT | O_EXCL,
            S_IRUSR | S_IWUSR
        )
        guard descriptor >= 0 else {
            if errno == EEXIST { throw existingError }
            throw failureError
        }
        guard close(descriptor) == 0 else {
            try? FileManager.default.removeItem(at: url)
            throw failureError
        }
    }
}
