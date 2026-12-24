import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum TextFileEncoding: String, CaseIterable, Identifiable {
    case utf8
    case utf8BOM
    case utf16LE
    case utf16BE

    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf8BOM: return "UTF-8 BOM"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        }
    }

    fileprivate var foundationEncoding: String.Encoding {
        switch self {
        case .utf8, .utf8BOM: return .utf8
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        }
    }

    fileprivate var byteOrderMark: Data {
        switch self {
        case .utf8: return Data()
        case .utf8BOM: return Data([0xEF, 0xBB, 0xBF])
        case .utf16LE: return Data([0xFF, 0xFE])
        case .utf16BE: return Data([0xFE, 0xFF])
        }
    }
}

enum TextLineEnding: String, CaseIterable, Identifiable {
    case preserve
    case lf
    case crlf
    case cr

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preserve: return "Preserve"
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }

    fileprivate func applying(to text: String) -> String {
        guard self != .preserve else { return text }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        switch self {
        case .preserve, .lf: return normalized
        case .crlf: return normalized.replacingOccurrences(of: "\n", with: "\r\n")
        case .cr: return normalized.replacingOccurrences(of: "\n", with: "\r")
        }
    }
}

struct TextFileSnapshot: Equatable {
    let text: String
    let encoding: TextFileEncoding
    /// The complete original bytes are also the optimistic save-conflict token.
    let data: Data
}

enum TextFileError: Error, Equatable, LocalizedError {
    case unsupported
    case tooLarge
    case encoding
    case binary
    case notRegular
    case changed
    case protected
    case read
    case write

    var errorDescription: String? {
        "texteditor.error.\(rawKey)"
    }

    private var rawKey: String {
        switch self {
        case .unsupported: return "unsupported"
        case .tooLarge: return "too_large"
        case .encoding: return "encoding"
        case .binary: return "binary"
        case .notRegular: return "not_regular"
        case .changed: return "changed"
        case .protected: return "protected"
        case .read: return "read"
        case .write: return "write"
        }
    }
}

/// Bounded plain-text editing. Explicit format changes are opt-in; saving the
/// unchanged editor text with its original encoding preserves every byte.
enum TextFileService {
    static let maximumBytes = 2 * 1024 * 1024

    private static let supportedExtensions: Set<String> = [
        "txt", "text", "md", "log", "csv", "json", "xml", "yaml", "yml",
        "ini", "conf", "cfg", "strings",
    ]

    static func supports(path: String) -> Bool {
        supportedExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func load(from url: URL) throws -> TextFileSnapshot {
        try validateURL(url)
        let grant = ContainerStore.grantContainerAccess(url.deletingLastPathComponent().path)
        defer { if grant >= 0 { SandboxAccess.release(grant) } }
        return try decode(readBoundedData(from: url))
    }

    @discardableResult
    static func save(
        text: String,
        encoding: TextFileEncoding,
        lineEnding: TextLineEnding,
        original: TextFileSnapshot,
        to url: URL,
        containerPath: String?,
        bundleID: String?
    ) throws -> TextFileSnapshot {
        try validateURL(url)
        let grant = ContainerStore.grantContainerAccess(url.deletingLastPathComponent().path)
        defer { if grant >= 0 { SandboxAccess.release(grant) } }

        try validateDestination(url, containerPath: containerPath)
        // Bound allocations before newline expansion or encoding conversion.
        guard text.utf16.count <= maximumBytes else { throw TextFileError.tooLarge }
        let savedText = lineEnding.applying(to: text)
        try validateText(savedText)
        guard let payload = savedText.data(using: encoding.foundationEncoding, allowLossyConversion: false) else {
            throw TextFileError.encoding
        }
        var data = encoding.byteOrderMark
        data.append(payload)
        guard data.count <= maximumBytes else { throw TextFileError.tooLarge }
        let snapshot = TextFileSnapshot(text: savedText, encoding: encoding, data: data)

        // Perform the potentially expensive encoding work before the final
        // conflict read so a change during formatting is also detected.
        let current = try readBoundedData(from: url)
        guard current == original.data else { throw TextFileError.changed }
        guard data != current else { return snapshot }

        // Resolve once more immediately before the backup/write boundary. The
        // verified writer owns backup, read-back verification, and rollback;
        // failed writes are never retried by this service.
        try validateDestination(url, containerPath: containerPath)
        do {
            try VerifiedFileWriter.write(
                data,
                to: url,
                feature: .file,
                reason: "text edit",
                containerPath: containerPath,
                bundleID: bundleID
            )
        } catch {
            throw TextFileError.write
        }
        return snapshot
    }

    /// Remove only horizontal indentation at line ends, retaining all CR/LF
    /// scalars and the presence or absence of the final newline.
    static func trimTrailingWhitespace(_ text: String) -> String {
        text.replacingOccurrences(
            of: "[\\t ]+(?=\\r\\n|[\\r\\n]|$)",
            with: "",
            options: .regularExpression
        )
    }

    static func replaceTabs(_ text: String, spaces: Int = 4) -> String {
        text.replacingOccurrences(of: "\t", with: String(repeating: " ", count: max(0, spaces)))
    }

    private static func validateURL(_ url: URL) throws {
        guard url.isFileURL, supports(path: url.path) else { throw TextFileError.unsupported }
    }

    private static func validateDestination(_ url: URL, containerPath: String?) throws {
        let standardized = url.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard FileReplaceService.blockedSystemPathReason(for: standardized.path) == nil,
              FileReplaceService.blockedSystemPathReason(for: resolved.path) == nil else {
            throw TextFileError.protected
        }
        if let containerPath {
            let root = URL(fileURLWithPath: containerPath, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = root == "/" ? "/" : root + "/"
            guard resolved.path.hasPrefix(prefix), resolved.path != root else {
                throw TextFileError.protected
            }
        }
    }

    private static func decode(_ data: Data) throws -> TextFileSnapshot {
        // UTF-32 LE shares the UTF-16 LE prefix, so reject it first.
        guard !data.starts(with: [0xFF, 0xFE, 0x00, 0x00]),
              !data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) else {
            throw TextFileError.encoding
        }
        let encoding: TextFileEncoding
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            encoding = .utf8BOM
        } else if data.starts(with: [0xFF, 0xFE]) {
            encoding = .utf16LE
        } else if data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16BE
        } else {
            encoding = .utf8
        }
        let payload = Data(data.dropFirst(encoding.byteOrderMark.count))
        guard let text = String(data: payload, encoding: encoding.foundationEncoding),
              text.data(using: encoding.foundationEncoding, allowLossyConversion: false) == payload else {
            throw TextFileError.encoding
        }
        try validateText(text)
        return TextFileSnapshot(text: text, encoding: encoding, data: data)
    }

    private static func validateText(_ text: String) throws {
        guard !text.unicodeScalars.contains(where: { scalar in
            let value = scalar.value
            return (value < 0x20 && value != 0x09 && value != 0x0A && value != 0x0D)
                || (0x7F...0x9F).contains(value)
        }) else { throw TextFileError.binary }
    }

    /// O_NONBLOCK prevents opening a pipe/device from blocking the editor;
    /// O_NOFOLLOW refuses final-component symlinks. Always read the complete
    /// stable regular file, with at most maximumBytes + 1 bytes resident.
    private static func readBoundedData(from url: URL) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ELOOP { throw TextFileError.notRegular }
            throw TextFileError.read
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0 else { throw TextFileError.read }
        guard (before.st_mode & S_IFMT) == S_IFREG else { throw TextFileError.notRegular }
        guard before.st_size >= 0, before.st_size <= Int64(maximumBytes) else {
            throw TextFileError.tooLarge
        }
        var data = Data()
        data.reserveCapacity(Int(before.st_size))
        do {
            while let chunk = try file.read(upToCount: min(65_536, maximumBytes + 1 - data.count)), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= maximumBytes else { throw TextFileError.tooLarge }
            }
        } catch let error as TextFileError {
            throw error
        } catch {
            throw TextFileError.read
        }
        var after = stat()
        var current = stat()
        guard fstat(descriptor, &after) == 0, lstat(url.path, &current) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_dev == current.st_dev, before.st_ino == current.st_ino,
              before.st_size == after.st_size, Int64(data.count) == after.st_size,
              modificationTimeMatches(before, after) else {
            throw TextFileError.changed
        }
        return data
    }

    private static func modificationTimeMatches(_ lhs: stat, _ rhs: stat) -> Bool {
#if canImport(Darwin)
        lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
#else
        lhs.st_mtim.tv_sec == rhs.st_mtim.tv_sec
            && lhs.st_mtim.tv_nsec == rhs.st_mtim.tv_nsec
#endif
    }
}
