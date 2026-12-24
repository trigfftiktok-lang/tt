import Foundation

/// One-time migration for user data stored under legacy `3106` directories in
/// `Documents/3106` and `Application Support/3106` into the active `5013` layout.
enum LegacyStorageMigration {
    private static let lock = NSLock()
    private static var didRun = false

    static func migrateIfNeeded(fileManager: FileManager = .default) {
        lock.lock()
        if didRun {
            lock.unlock()
            return
        }
        didRun = true
        lock.unlock()

        if let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            migrateDirectory(
                from: docs.appendingPathComponent("3106", isDirectory: true),
                to: docs.appendingPathComponent("5013", isDirectory: true),
                fileManager: fileManager
            )
        }

        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            migrateDirectory(
                from: appSupport.appendingPathComponent("3106", isDirectory: true),
                to: appSupport.appendingPathComponent("5013", isDirectory: true),
                fileManager: fileManager
            )
        }
    }

    static func migrateDirectory(from legacy: URL, to modern: URL, fileManager: FileManager = .default) {
        var legacyIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: legacy.path, isDirectory: &legacyIsDir), legacyIsDir.boolValue else {
            return
        }

        if !fileManager.fileExists(atPath: modern.path) {
            let parent = modern.deletingLastPathComponent()
            try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            do {
                try fileManager.moveItem(at: legacy, to: modern)
                return
            } catch {
                // Fall back to child-by-child merge below if moveItem fails.
            }
        }

        mergeContents(from: legacy, to: modern, fileManager: fileManager)
        if let remaining = try? fileManager.contentsOfDirectory(atPath: legacy.path), remaining.isEmpty {
            try? fileManager.removeItem(at: legacy)
        }
    }

    private static func mergeContents(from sourceDir: URL, to destinationDir: URL, fileManager: FileManager) {
        try? fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        guard let children = try? fileManager.contentsOfDirectory(
            at: sourceDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return
        }

        for child in children {
            let target = destinationDir.appendingPathComponent(child.lastPathComponent)
            if !fileManager.fileExists(atPath: target.path) {
                try? fileManager.moveItem(at: child, to: target)
                continue
            }

            let srcIsDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            var dstIsDir: ObjCBool = false
            let dstExists = fileManager.fileExists(atPath: target.path, isDirectory: &dstIsDir)
            if srcIsDir, dstExists, dstIsDir.boolValue {
                mergeContents(from: child, to: target, fileManager: fileManager)
                if let left = try? fileManager.contentsOfDirectory(atPath: child.path), left.isEmpty {
                    try? fileManager.removeItem(at: child)
                }
            }
        }
    }
}
