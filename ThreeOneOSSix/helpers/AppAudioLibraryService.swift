import Foundation
import Darwin

/// App Audio Library (GestaltX v1.1.1 parity): inspect, preview, replace, add,
/// and restore custom notification sound files under an app container's
/// `Library/Sounds/` directory. Every replacement writes through
/// `VerifiedFileWriter` so the original sound is preserved in `BackupCenter`.
enum AppAudioLibraryService {
    static let maxAudioBytes: Int64 = 10 * 1_048_576
    static let supportedExtensions: Set<String> = ["caf", "wav", "aiff", "aif", "m4a", "mp3"]

    struct SoundEntry: Identifiable, Equatable {
        let path: String
        let name: String
        let byteCount: Int64
        let hasOriginalBackup: Bool

        var id: String { path }
        var fileExtension: String {
            (name as NSString).pathExtension.lowercased()
        }
    }

    enum AudioLibraryError: Error, Equatable, LocalizedError {
        case protectedBundle
        case containerUnavailable
        case unsupportedFormat
        case fileTooLarge
        case unreadableSource
        case invalidFileName
        case symlinkRejected
        case noOriginalBackup

        var errorDescription: String? {
            switch self {
            case .protectedBundle: return "appaudio.error.protected"
            case .containerUnavailable: return "appaudio.error.container"
            case .unsupportedFormat: return "appaudio.error.format"
            case .fileTooLarge: return "appaudio.error.too_large"
            case .unreadableSource: return "appaudio.error.unreadable"
            case .invalidFileName: return "appaudio.error.filename"
            case .symlinkRejected: return "appaudio.error.symlink"
            case .noOriginalBackup: return "appaudio.error.no_backup"
            }
        }
    }

    static func soundsDirectoryPath(for containerPath: String) -> String {
        (containerPath as NSString).appendingPathComponent("Library/Sounds")
    }

    static func listSounds(containerPath: String) -> [SoundEntry] {
        guard ContainerStore.isApplicationContainerPath(containerPath) else { return [] }
        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        let dirPath = soundsDirectoryPath(for: containerPath)
        let dirGrant = ContainerStore.grantContainerAccess(dirPath)
        defer {
            if dirGrant >= 0 { SandboxAccess.release(dirGrant) }
        }

        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dirPath) else { return [] }
        let originalPaths = Set(
            BackupCenter.shared.records(feature: .file)
                .filter { $0.kind == .original }
                .map(\.targetPath)
        )

        var entries: [SoundEntry] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let ext = (name as NSString).pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { continue }
            let full = (dirPath as NSString).appendingPathComponent(name)
            var st = stat()
            guard lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let canonical = URL(fileURLWithPath: full).standardizedFileURL.path
            entries.append(
                SoundEntry(
                    path: full,
                    name: name,
                    byteCount: Int64(st.st_size),
                    hasOriginalBackup: originalPaths.contains(canonical)
                )
            )
        }
        return entries
    }

    static func readSoundData(at path: String, containerPath: String) throws -> Data {
        guard ContainerStore.isApplicationContainerPath(containerPath) else {
            throw AudioLibraryError.containerUnavailable
        }
        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        let parent = (path as NSString).deletingLastPathComponent
        let parentGrant = ContainerStore.grantContainerAccess(parent)
        defer {
            if parentGrant >= 0 { SandboxAccess.release(parentGrant) }
        }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw AudioLibraryError.symlinkRejected
        }
        guard Int64(st.st_size) <= maxAudioBytes else {
            throw AudioLibraryError.fileTooLarge
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else {
            throw AudioLibraryError.unreadableSource
        }
        return data
    }

    static func replaceSound(
        at targetPath: String,
        with sourceURL: URL,
        containerPath: String,
        bundleID: String
    ) throws {
        try validateEligibility(bundleID: bundleID, containerPath: containerPath)
        let data = try readValidatedSourceAudio(at: sourceURL)

        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        let soundsDir = soundsDirectoryPath(for: containerPath)
        let dirGrant = ContainerStore.grantContainerAccess(soundsDir)
        defer {
            if dirGrant >= 0 { SandboxAccess.release(dirGrant) }
        }

        let targetURL = URL(fileURLWithPath: targetPath).standardizedFileURL
        let expectedDir = URL(fileURLWithPath: soundsDir).standardizedFileURL
        guard targetURL.deletingLastPathComponent().path == expectedDir.path else {
            throw AudioLibraryError.invalidFileName
        }

        var st = stat()
        if lstat(targetURL.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFREG {
            throw AudioLibraryError.symlinkRejected
        }

        try VerifiedFileWriter.write(
            data,
            to: targetURL,
            feature: .file,
            reason: "app-audio:\(bundleID):\(targetURL.lastPathComponent)",
            containerPath: containerPath,
            bundleID: bundleID
        )
        ActivityHistory.log(.write, feature: "app-audio", "\(bundleID) · \(targetURL.lastPathComponent)")
        SoundEffects.play(.success)
    }

    static func addSound(
        from sourceURL: URL,
        toContainerPath containerPath: String,
        bundleID: String
    ) throws -> String {
        try validateEligibility(bundleID: bundleID, containerPath: containerPath)
        let fileName = sourceURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fileName.isEmpty,
              !fileName.hasPrefix("."),
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("..") else {
            throw AudioLibraryError.invalidFileName
        }
        let data = try readValidatedSourceAudio(at: sourceURL)

        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        let libraryDir = (containerPath as NSString).appendingPathComponent("Library")
        let libGrant = ContainerStore.grantContainerAccess(libraryDir)
        defer {
            if libGrant >= 0 { SandboxAccess.release(libGrant) }
        }
        let soundsDir = soundsDirectoryPath(for: containerPath)
        let fm = FileManager.default
        if !fm.fileExists(atPath: soundsDir) {
            try fm.createDirectory(atPath: soundsDir, withIntermediateDirectories: true)
        }
        var dirStat = stat()
        guard lstat(soundsDir, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw AudioLibraryError.symlinkRejected
        }
        let dirGrant = ContainerStore.grantContainerAccess(soundsDir)
        defer {
            if dirGrant >= 0 { SandboxAccess.release(dirGrant) }
        }

        let targetURL = URL(fileURLWithPath: soundsDir, isDirectory: true)
            .appendingPathComponent(fileName)
        var targetStat = stat()
        if lstat(targetURL.path, &targetStat) == 0 {
            guard (targetStat.st_mode & S_IFMT) == S_IFREG else {
                throw AudioLibraryError.symlinkRejected
            }
            try VerifiedFileWriter.write(
                data,
                to: targetURL,
                feature: .file,
                reason: "app-audio:\(bundleID):\(fileName)",
                containerPath: containerPath,
                bundleID: bundleID
            )
        } else {
            try data.write(to: targetURL, options: .atomic)
        }
        ActivityHistory.log(.write, feature: "app-audio", "\(bundleID) + \(fileName)")
        SoundEffects.play(.success)
        return fileName
    }

    static func restoreOriginal(for targetPath: String, containerPath: String) throws {
        guard ContainerStore.isApplicationContainerPath(containerPath) else {
            throw AudioLibraryError.containerUnavailable
        }
        let canonical = URL(fileURLWithPath: targetPath).standardizedFileURL.path
        guard let record = BackupCenter.shared.records(feature: .file).first(where: {
            $0.kind == .original && $0.targetPath == canonical
        }) else {
            throw AudioLibraryError.noOriginalBackup
        }
        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        let soundsDir = soundsDirectoryPath(for: containerPath)
        let dirGrant = ContainerStore.grantContainerAccess(soundsDir)
        defer {
            if dirGrant >= 0 { SandboxAccess.release(dirGrant) }
        }
        try BackupCenter.shared.restore(record)
        ActivityHistory.log(.restore, feature: "app-audio", record.fileName)
        SoundEffects.play(.success)
    }

    static func deleteSound(at targetPath: String, containerPath: String, bundleID: String) throws {
        try validateEligibility(bundleID: bundleID, containerPath: containerPath)
        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        let soundsDir = soundsDirectoryPath(for: containerPath)
        let dirGrant = ContainerStore.grantContainerAccess(soundsDir)
        defer {
            if dirGrant >= 0 { SandboxAccess.release(dirGrant) }
        }
        let targetURL = URL(fileURLWithPath: targetPath).standardizedFileURL
        let expectedDir = URL(fileURLWithPath: soundsDir).standardizedFileURL
        guard targetURL.deletingLastPathComponent().path == expectedDir.path else {
            throw AudioLibraryError.invalidFileName
        }
        var st = stat()
        guard lstat(targetURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw AudioLibraryError.symlinkRejected
        }
        try FileManager.default.removeItem(at: targetURL)
        ActivityHistory.log(.clean, feature: "app-audio", "\(bundleID) - \(targetURL.lastPathComponent)")
        SoundEffects.play(.warning)
    }

    // MARK: - Validation

    private static func validateEligibility(bundleID: String, containerPath: String) throws {
        guard !AppSaveBackupService.protectedBundleIDs.contains(bundleID) else {
            throw AudioLibraryError.protectedBundle
        }
        guard ContainerStore.isApplicationContainerPath(containerPath) else {
            throw AudioLibraryError.containerUnavailable
        }
    }

    private static func readValidatedSourceAudio(at sourceURL: URL) throws -> Data {
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw AudioLibraryError.unsupportedFormat
        }
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let values = try? sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
            throw AudioLibraryError.symlinkRejected
        }
        let size = Int64(values?.fileSize ?? 0)
        guard size > 0 else {
            throw AudioLibraryError.unreadableSource
        }
        guard size <= maxAudioBytes else {
            throw AudioLibraryError.fileTooLarge
        }
        guard let data = try? Data(contentsOf: sourceURL), !data.isEmpty else {
            throw AudioLibraryError.unreadableSource
        }
        return data
    }
}
