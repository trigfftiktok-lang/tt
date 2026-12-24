import Foundation
import Darwin

enum PlistDatePolicyError: Error, LocalizedError {
    case fileTooLarge(Int64)
    case invalidDate
    case dateNotRepresentable

    var localizationKey: String {
        switch self {
        case .fileTooLarge: return "plist.error.file_too_large"
        case .invalidDate: return "plist.error.invalid_date"
        case .dateNotRepresentable: return "plist.error.date_precision"
        }
    }

    var localizationArguments: [CVarArg] {
        guard case .fileTooLarge(let bytes) = self else { return [] }
        return [ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
                ByteCountFormatter.string(fromByteCount: Int64(PlistDatePolicy.maximumBytes), countStyle: .file)]
    }

    var errorDescription: String? {
        String(format: NSLocalizedString(localizationKey, comment: ""), arguments: localizationArguments)
    }
}

/// Bounded plist loading and explicit date precision rules. A successful load
/// always contains the whole stable regular file, never a size-limited prefix.
enum PlistDatePolicy {
    static let maximumBytes = 64 * 1024 * 1024

    static func readData(at url: URL, maximumBytes limit: Int = maximumBytes) throws -> Data {
        precondition(limit >= 0 && limit < Int.max)
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw posixError(path: url.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0 else { throw posixError(path: url.path) }
        guard (before.st_mode & S_IFMT) == S_IFREG else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSFilePathErrorKey: url.path])
        }
        guard before.st_size <= Int64(limit) else {
            throw PlistDatePolicyError.fileTooLarge(before.st_size)
        }
        var data = Data()
        data.reserveCapacity(Int(max(0, before.st_size)))
        while let chunk = try file.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else {
                throw PlistDatePolicyError.fileTooLarge(Int64(data.count))
            }
        }
        var after = stat()
        var current = stat()
        guard fstat(descriptor, &after) == 0, lstat(url.path, &current) == 0,
              after.st_dev == before.st_dev, after.st_ino == before.st_ino,
              current.st_dev == before.st_dev, current.st_ino == before.st_ino,
              after.st_size == before.st_size, Int64(data.count) == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return data
    }

    static func hasFractionalSeconds(_ date: Date) -> Bool {
        let value = date.timeIntervalSince1970
        return !value.isFinite || value != value.rounded(.down)
    }

    static func displayText(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = hasFractionalSeconds(date)
            ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func date(
        from text: String,
        format: PropertyListSerialization.PropertyListFormat,
        original: Date? = nil
    ) throws -> Date {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The formatter presents milliseconds. Retain every original binary
        // date bit when an editor is opened and saved without changing it.
        if let original, original.timeIntervalSince1970.isFinite,
           trimmed == displayText(for: original) {
            if format == .xml && hasFractionalSeconds(original) {
                throw PlistDatePolicyError.dateNotRepresentable
            }
            return original
        }
        let formatter = ISO8601DateFormatter()
        let optionSets: [ISO8601DateFormatter.Options] = [
            [.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]
        ]
        for options in optionSets {
            formatter.formatOptions = options
            guard let date = formatter.date(from: trimmed), date.timeIntervalSince1970.isFinite,
                  formatter.string(from: date) == trimmed else { continue }
            guard format != .xml || !hasFractionalSeconds(date) else {
                throw PlistDatePolicyError.dateNotRepresentable
            }
            return date
        }
        throw PlistDatePolicyError.invalidDate
    }

    static func validateDates(in value: Any, format: PropertyListSerialization.PropertyListFormat) throws {
        guard format == .xml else { return }
        if let date = value as? Date {
            guard !hasFractionalSeconds(date) else { throw PlistDatePolicyError.dateNotRepresentable }
        } else if let dictionary = value as? NSDictionary {
            for child in dictionary.allValues { try validateDates(in: child, format: format) }
        } else if let array = value as? NSArray {
            for child in array { try validateDates(in: child, format: format) }
        }
    }

    private static func posixError(path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
    }
}
