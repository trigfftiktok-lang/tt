import Foundation
import CryptoKit
import Darwin

enum SQLiteRestoreError: Error, LocalizedError {
    case sidecarNotRegularFile(String)
    case changedDuringRestore(String)
    case recoveryFailed(String)

    var localizationKey: String {
        switch self {
        case .sidecarNotRegularFile: return "filereplace.error.sidecar_not_regular"
        case .changedDuringRestore: return "filereplace.error.changed_during_restore"
        case .recoveryFailed: return "filereplace.error.restore_failed"
        }
    }

    var localizationArguments: [CVarArg] {
        switch self {
        case .sidecarNotRegularFile(let path): return [path]
        case .changedDuringRestore(let path): return [path]
        case .recoveryFailed(let detail): return [detail]
        }
    }

    var errorDescription: String? {
        String(format: NSLocalizedString(localizationKey, comment: ""), arguments: localizationArguments)
    }
}

/// SQLite sidecars belong to the database state being replaced. Retain a
/// verified snapshot of each before clearing stale WAL/SHM bytes; never infer
/// SQLite from an extension or treat a failed stat as an absent sidecar.
enum SQLiteSidecarPolicy {
    static let header = Data("SQLite format 3\0".utf8)
    static let suffixes = ["-wal", "-shm"]

    static func hasSQLiteHeader(_ data: Data) -> Bool {
        data.count >= header.count && data.prefix(header.count) == header
    }

    static func isSQLiteFile(at url: URL) throws -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw posixError(path: url.path) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw posixError(path: url.path) }
        guard (status.st_mode & S_IFMT) == S_IFREG else {
            throw SQLiteRestoreError.sidecarNotRegularFile(url.path)
        }
        var bytes = [UInt8](repeating: 0, count: header.count)
        var count = 0
        while count < bytes.count {
            let readCount = bytes.withUnsafeMutableBytes { buffer in
                Darwin.pread(descriptor, buffer.baseAddress!.advanced(by: count), buffer.count - count, off_t(count))
            }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw posixError(path: url.path)
            }
            if readCount == 0 { break }
            count += readCount
        }
        return count == header.count && Data(bytes) == header
    }

    static func sidecars(for path: String) -> [String] {
        suffixes.map { path + $0 }
    }

    /// The caller owns the main-file backup and write. Preflight *both*
    /// sidecars, then persist their snapshots before the first main-file write.
    /// A failure restores the main file and every sidecar already touched.
    static func performRestore(
        target: URL,
        replacement: URL,
        snapshot: (URL) throws -> URL,
        writeMain: () throws -> Void,
        rollbackMain: () throws -> Void,
        beforeSidecarWrite: ((Int) throws -> Void)? = nil
    ) throws {
        guard try isSQLiteFile(at: replacement) else {
            try writeMain()
            return
        }
        let entries = try sidecars(for: target.standardizedFileURL.path).map { try OpenSidecar(path: $0) }
        // Constructing the whole array above checks nonregular and inaccessible
        // entries before even making snapshots, and long before main mutation.
        for entry in entries where entry.descriptor >= 0 && entry.status.st_size > 0 {
            let backup = try snapshot(URL(fileURLWithPath: entry.path))
            let expected = try digest(descriptor: entry.descriptor, path: entry.path)
            guard try fileDigest(at: backup) == expected else {
                throw SQLiteRestoreError.changedDuringRestore(entry.path)
            }
            entry.backup = backup
            entry.expectedDigest = expected
        }
        for entry in entries { try entry.validate(requireOriginalState: true) }

        var mainStarted = false
        do {
            mainStarted = true
            try writeMain()
            for entry in entries { try entry.validate(requireOriginalState: true) }
            for (index, entry) in entries.enumerated() where entry.descriptor >= 0 && entry.status.st_size > 0 {
                try beforeSidecarWrite?(index)
                entry.touched = true
                guard ftruncate(entry.descriptor, 0) == 0, fsync(entry.descriptor) == 0 else {
                    throw posixError(path: entry.path)
                }
            }
            for entry in entries {
                try entry.validate(requireOriginalState: false)
                if entry.descriptor >= 0 {
                    var current = stat()
                    guard fstat(entry.descriptor, &current) == 0, current.st_size == 0 else {
                        throw SQLiteRestoreError.changedDuringRestore(entry.path)
                    }
                }
            }
        } catch {
            let operationError = error
            var recoveryErrors: [String] = []
            if mainStarted {
                do { try rollbackMain() } catch { recoveryErrors.append(error.localizedDescription) }
            }
            for entry in entries where entry.touched {
                do {
                    try entry.validate(requireOriginalState: false)
                    guard let backup = entry.backup, let expected = entry.expectedDigest,
                          try fileDigest(at: backup) == expected else {
                        throw SQLiteRestoreError.recoveryFailed("Sidecar snapshot did not verify: \(entry.path)")
                    }
                    try restore(backup: backup, to: entry.descriptor, path: entry.path)
                    guard try digest(descriptor: entry.descriptor, path: entry.path) == expected else {
                        throw SQLiteRestoreError.recoveryFailed("Sidecar recovery did not verify: \(entry.path)")
                    }
                } catch { recoveryErrors.append(error.localizedDescription) }
            }
            guard recoveryErrors.isEmpty else {
                throw SQLiteRestoreError.recoveryFailed(
                    ([operationError.localizedDescription] + recoveryErrors).joined(separator: "\n")
                )
            }
            throw operationError
        }
    }

    private final class OpenSidecar {
        let path: String
        let descriptor: Int32
        let status: stat
        var backup: URL?
        var expectedDigest: Data?
        var touched = false

        init(path: String) throws {
            self.path = path
            var initial = stat()
            guard lstat(path, &initial) == 0 else {
                guard errno == ENOENT else { throw SQLiteSidecarPolicy.posixError(path: path) }
                descriptor = -1
                status = initial
                return
            }
            guard (initial.st_mode & S_IFMT) == S_IFREG else {
                throw SQLiteRestoreError.sidecarNotRegularFile(path)
            }
            let opened = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard opened >= 0 else { throw SQLiteSidecarPolicy.posixError(path: path) }
            var actual = stat()
            guard fstat(opened, &actual) == 0,
                  (actual.st_mode & S_IFMT) == S_IFREG,
                  actual.st_dev == initial.st_dev, actual.st_ino == initial.st_ino else {
                close(opened)
                throw SQLiteRestoreError.changedDuringRestore(path)
            }
            descriptor = opened
            status = actual
        }

        deinit { if descriptor >= 0 { close(descriptor) } }

        func validate(requireOriginalState: Bool) throws {
            var current = stat()
            if descriptor < 0 {
                guard lstat(path, &current) != 0, errno == ENOENT else {
                    throw SQLiteRestoreError.changedDuringRestore(path)
                }
                return
            }
            var opened = stat()
            guard lstat(path, &current) == 0, fstat(descriptor, &opened) == 0,
                  (current.st_mode & S_IFMT) == S_IFREG,
                  current.st_dev == status.st_dev, current.st_ino == status.st_ino,
                  opened.st_dev == status.st_dev, opened.st_ino == status.st_ino else {
                throw SQLiteRestoreError.changedDuringRestore(path)
            }
            if requireOriginalState {
                guard opened.st_size == status.st_size,
                      opened.st_mtimespec.tv_sec == status.st_mtimespec.tv_sec,
                      opened.st_mtimespec.tv_nsec == status.st_mtimespec.tv_nsec else {
                    throw SQLiteRestoreError.changedDuringRestore(path)
                }
            }
        }
    }

    static func fileDigest(at url: URL) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw posixError(path: url.path) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            throw SQLiteRestoreError.sidecarNotRegularFile(url.path)
        }
        return try digest(descriptor: descriptor, path: url.path)
    }

    private static func digest(descriptor: Int32, path: String) throws -> Data {
        var original = stat()
        guard fstat(descriptor, &original) == 0, original.st_size >= 0,
              (original.st_mode & S_IFMT) == S_IFREG else { throw posixError(path: path) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var offset: off_t = 0
        while offset < original.st_size {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.pread(descriptor, raw.baseAddress, min(raw.count, Int(original.st_size - offset)), offset)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw posixError(path: path)
            }
            guard count > 0 else { throw SQLiteRestoreError.changedDuringRestore(path) }
            hasher.update(data: Data(buffer[..<count]))
            offset += off_t(count)
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, after.st_size == original.st_size,
              after.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec else {
            throw SQLiteRestoreError.changedDuringRestore(path)
        }
        return Data(hasher.finalize())
    }

    private static func restore(backup: URL, to destination: Int32, path: String) throws {
        let source = open(backup.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard source >= 0 else { throw posixError(path: backup.path) }
        defer { close(source) }
        var original = stat()
        guard fstat(source, &original) == 0, original.st_size >= 0,
              (original.st_mode & S_IFMT) == S_IFREG else { throw posixError(path: backup.path) }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var offset: off_t = 0
        while offset < original.st_size {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.pread(source, raw.baseAddress, min(raw.count, Int(original.st_size - offset)), offset)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw posixError(path: backup.path)
            }
            guard count > 0 else { throw SQLiteRestoreError.changedDuringRestore(backup.path) }
            var written = 0
            while written < count {
                let amount = buffer.withUnsafeBytes { raw in
                    Darwin.pwrite(destination, raw.baseAddress!.advanced(by: written), count - written, offset + off_t(written))
                }
                if amount < 0 {
                    if errno == EINTR { continue }
                    throw posixError(path: path)
                }
                guard amount > 0 else { throw SQLiteRestoreError.recoveryFailed("Zero-byte recovery write: \(path)") }
                written += amount
            }
            offset += off_t(count)
        }
        guard ftruncate(destination, offset) == 0, fsync(destination) == 0 else { throw posixError(path: path) }
    }

    private static func posixError(path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
    }
}
