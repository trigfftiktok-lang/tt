import Darwin
import Foundation
import CryptoKit

enum PatchWorkspaceService {
    private struct Manifest: Codable {
        let schemaVersion: Int
        let projectID: UUID
        var displayName: String
        var workspaceFingerprint: Data?
    }

    private struct FingerprintEntry {
        let path: String
        let mode: UInt64
        let device: UInt64
        let inode: UInt64
        let size: UInt64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64
    }

    private static let manifestFilename = ".5013-project.plist"
    private static let legacyManifestFilename = ".3106-project.plist"
    private static let manifestFilenames: Set<String> = [manifestFilename, legacyManifestFilename]
    private static let manifestSchemaVersion = 1
    private static let workspacePathDefaultsPrefix = "patch.workspace.path."
    private static let cacheLock = NSLock()
    private static var cachedWorkspaceByProjectID: [UUID: URL] = [:]

    static func documentsRootURL(fileManager: FileManager = .default) throws -> URL {
        try fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
    }

    static func patchesRootURL(fileManager: FileManager = .default) throws -> URL {
        let documents = try documentsRootURL(fileManager: fileManager)
        let root = documents.appendingPathComponent("Patches", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func createWorkspace(
        for project: PatchProject,
        patchesRoot: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        try PatchPackageCodec.validate(project)
        if let existing = workspaceURL(
            projectID: project.id,
            patchesRoot: patchesRoot,
            fileManager: fileManager
        ) {
            return existing
        }

        let root = try patchesRoot ?? patchesRootURL(fileManager: fileManager)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let destination = uniqueWorkspaceURL(
            named: project.name,
            in: root,
            fileManager: fileManager
        )
        let staging = root.appendingPathComponent(
            ".5013-workspace-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: staging) }

        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
            for bundleID in project.allBundleIdentifiers {
                let canonical = try PatchPathValidator.canonicalBundleIdentifier(bundleID)
                guard canonical == bundleID else { throw PatchPackageError.invalidProject }
                try fileManager.createDirectory(
                    at: staging.appendingPathComponent(bundleID, isDirectory: true),
                    withIntermediateDirectories: false
                )
            }
            var createdDirs = Set<String>()
            createdDirs.reserveCapacity(project.directories.count + project.rules.count)
            for directory in project.directories {
                let target = try workspaceTarget(
                    bundleID: directory.bundleID,
                    relativePath: directory.relativePath,
                    workspaceRoot: staging,
                    isDirectory: true
                )
                if createdDirs.insert(target.path).inserted {
                    try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                }
            }
            var pendingWrites: [(target: URL, data: Data)] = []
            pendingWrites.reserveCapacity(project.rules.count)
            var seenTargets = Set<String>()
            seenTargets.reserveCapacity(project.rules.count)
            for rule in project.rules {
                let target = try workspaceTarget(
                    bundleID: rule.bundleID,
                    relativePath: rule.relativePath,
                    workspaceRoot: staging,
                    isDirectory: false
                )
                guard seenTargets.insert(target.path).inserted else {
                    throw PatchPackageError.duplicateTarget
                }
                let parent = target.deletingLastPathComponent()
                if createdDirs.insert(parent.path).inserted {
                    try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                pendingWrites.append((target: target, data: rule.replacementData))
            }
            try forEachWorkspaceItem(count: pendingWrites.count, parallelThreshold: 8) { index in
                let entry = pendingWrites[index]
                try entry.data.write(to: entry.target, options: [.completeFileProtection])
            }
            try writeManifest(
                Manifest(
                    schemaVersion: manifestSchemaVersion,
                    projectID: project.id,
                    displayName: project.name,
                    workspaceFingerprint: try workspaceFingerprint(at: staging, fileManager: fileManager)
                ),
                workspaceURL: staging
            )
            try fileManager.moveItem(at: staging, to: destination)
            if patchesRoot == nil {
                cacheWorkspace(destination, for: project.id)
            }
            return destination
        } catch let error as PatchPackageError {
            throw error
        } catch {
            throw PatchPackageError.invalidProject
        }
    }

    static func ensureWorkspace(
        for project: PatchProject,
        patchesRoot: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        if let existing = workspaceURL(
            projectID: project.id,
            patchesRoot: patchesRoot,
            fileManager: fileManager
        ) {
            return existing
        }
        return try createWorkspace(for: project, patchesRoot: patchesRoot, fileManager: fileManager)
    }

    static func replaceWorkspace(
        with project: PatchProject,
        patchesRoot: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let existing = workspaceURL(
            projectID: project.id,
            patchesRoot: patchesRoot,
            fileManager: fileManager
        )
        let root = try patchesRoot ?? patchesRootURL(fileManager: fileManager)
        let displaced = root.appendingPathComponent(
            ".5013-displaced-workspace-\(UUID().uuidString)",
            isDirectory: true
        )

        if let existing {
            try fileManager.moveItem(at: existing, to: displaced)
        }
        do {
            let replacement = try createWorkspace(
                for: project,
                patchesRoot: root,
                fileManager: fileManager
            )
            if patchesRoot == nil {
                cacheWorkspace(replacement, for: project.id)
            }
            if fileManager.fileExists(atPath: displaced.path) {
                try fileManager.removeItem(at: displaced)
            }
            return replacement
        } catch {
            if let replacement = workspaceURL(
                projectID: project.id,
                patchesRoot: root,
                fileManager: fileManager
            ) {
                try? fileManager.removeItem(at: replacement)
            }
            if let existing, fileManager.fileExists(atPath: displaced.path) {
                try? fileManager.moveItem(at: displaced, to: existing)
                if patchesRoot == nil {
                    cacheWorkspace(existing, for: project.id)
                }
            }
            throw error
        }
    }

    static func workspaceURL(
        projectID: UUID,
        patchesRoot: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        if patchesRoot == nil {
            cacheLock.lock()
            let cached = cachedWorkspaceByProjectID[projectID]
            cacheLock.unlock()
            if let cached {
                if manifestMatches(projectID: projectID, workspaceURL: cached) {
                    return cached
                }
                cacheLock.lock()
                if cachedWorkspaceByProjectID[projectID] == cached {
                    cachedWorkspaceByProjectID.removeValue(forKey: projectID)
                }
                cacheLock.unlock()
            }

            if let path = UserDefaults.standard.string(forKey: workspacePathDefaultsKey(projectID)) {
                let persisted = URL(fileURLWithPath: path, isDirectory: true)
                if manifestMatches(projectID: projectID, workspaceURL: persisted) {
                    cacheWorkspace(persisted, for: projectID)
                    return persisted
                }
                UserDefaults.standard.removeObject(forKey: workspacePathDefaultsKey(projectID))
            }
        }

        guard let root = try? patchesRoot ?? patchesRootURL(fileManager: fileManager),
              let candidates = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              ) else { return nil }

        for candidate in candidates {
            guard let values = try? candidate.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            ), values.isDirectory == true, values.isSymbolicLink != true,
                  manifestMatches(projectID: projectID, workspaceURL: candidate) else { continue }
            if patchesRoot == nil {
                cacheWorkspace(candidate, for: projectID)
            }
            return candidate
        }
        return nil
    }

    static func snapshot(
        baseProject: PatchProject,
        workspaceURL: URL,
        fileManager: FileManager = .default
    ) throws -> PatchProject {
        let root = workspaceURL.standardizedFileURL
        let rootValues = try root.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw PatchPackageError.invalidProject
        }
        let manifest = try readManifest(workspaceURL: root)
        guard manifest.schemaVersion == manifestSchemaVersion,
              manifest.projectID == baseProject.id else {
            throw PatchPackageError.invalidProject
        }
        if isInDefaultPatchesRoot(root, fileManager: fileManager) {
            cacheWorkspace(root, for: baseProject.id)
        }

        let oldRuleIDs = Dictionary(uniqueKeysWithValues: baseProject.rules.map {
            (targetKey(bundleID: $0.bundleID, relativePath: $0.relativePath), $0.id)
        })
        let oldDirectoryIDs = Dictionary(uniqueKeysWithValues: baseProject.directories.map {
            (targetKey(bundleID: $0.bundleID, relativePath: $0.relativePath), $0.id)
        })

        let topLevel = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey
            ],
            options: []
        ).filter { !manifestFilenames.contains($0.lastPathComponent) }

        var discoveredBundles: [String] = []
        var directories: [PatchDirectory] = []
        var rules: [PatchRule] = []
        for bundleURL in topLevel.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try bundleURL.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            )
            guard values.isDirectory == true,
                  values.isSymbolicLink != true,
                  values.isRegularFile != true else {
                throw PatchPackageError.invalidProject
            }
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(bundleURL.lastPathComponent)
            guard bundleID == bundleURL.lastPathComponent else {
                throw PatchPackageError.invalidBundleIdentifier
            }
            discoveredBundles.append(bundleID)

            var pendingFileEntries: [(
                id: UUID,
                bundleID: String,
                relativePath: String,
                filename: String,
                url: URL
            )] = []

            var stack: [(dirPath: String, relativePrefix: String)] = [
                (bundleURL.standardizedFileURL.path, "")
            ]
            while let current = stack.popLast() {
                try forEachDirectoryEntry(at: current.dirPath) { name in
                    let childPath = (current.dirPath as NSString).appendingPathComponent(name)
                    var st = stat()
                    guard lstat(childPath, &st) == 0 else {
                        throw PatchPackageError.invalidProject
                    }
                    let mode = st.st_mode & S_IFMT
                    if mode == S_IFLNK {
                        throw PatchPackageError.symbolicLinkUnsupported
                    }

                    let rawRelative = current.relativePrefix.isEmpty ? name : "\(current.relativePrefix)/\(name)"
                    let relativePath = try PatchPathValidator.canonicalRelativePath(rawRelative)
                    let key = targetKey(bundleID: bundleID, relativePath: relativePath)

                    if mode == S_IFDIR {
                        directories.append(PatchDirectory(
                            id: oldDirectoryIDs[key] ?? UUID(),
                            bundleID: bundleID,
                            relativePath: relativePath
                        ))
                        stack.append((childPath, relativePath))
                    } else if mode == S_IFREG {
                        pendingFileEntries.append((
                            id: oldRuleIDs[key] ?? UUID(),
                            bundleID: bundleID,
                            relativePath: relativePath,
                            filename: name,
                            url: URL(fileURLWithPath: childPath, isDirectory: false)
                        ))
                    } else {
                        throw PatchPackageError.invalidProject
                    }
                }
            }

            if pendingFileEntries.count < 4 {
                for entry in pendingFileEntries {
                    rules.append(PatchRule(
                        id: entry.id,
                        bundleID: entry.bundleID,
                        relativePath: entry.relativePath,
                        replacementFilename: entry.filename,
                        replacementData: try Data(contentsOf: entry.url, options: .mappedIfSafe)
                    ))
                }
            } else {
                let dataLock = NSLock()
                var loadedPayloads = [Data?](repeating: nil, count: pendingFileEntries.count)
                try forEachWorkspaceItem(count: pendingFileEntries.count, parallelThreshold: 4) { index in
                    let payload = try Data(
                        contentsOf: pendingFileEntries[index].url,
                        options: .mappedIfSafe
                    )
                    dataLock.lock()
                    loadedPayloads[index] = payload
                    dataLock.unlock()
                }
                for (index, entry) in pendingFileEntries.enumerated() {
                    guard let payload = loadedPayloads[index] else {
                        throw PatchPackageError.invalidProject
                    }
                    rules.append(PatchRule(
                        id: entry.id,
                        bundleID: entry.bundleID,
                        relativePath: entry.relativePath,
                        replacementFilename: entry.filename,
                        replacementData: payload
                    ))
                }
            }
        }

        var orderedBundles: [String] = []
        let discoveredSet = Set(discoveredBundles)
        for bundleID in baseProject.bundleIdentifiers where discoveredSet.contains(bundleID) {
            if !orderedBundles.contains(bundleID) { orderedBundles.append(bundleID) }
        }
        for bundleID in discoveredBundles where !orderedBundles.contains(bundleID) {
            orderedBundles.append(bundleID)
        }

        let project = PatchProject(
            id: baseProject.id,
            name: manifest.displayName,
            author: baseProject.author,
            isPrivate: baseProject.isPrivate,
            isShareLocked: baseProject.isShareLocked,
            createdAt: baseProject.createdAt,
            updatedAt: Date(),
            bundleIdentifiers: orderedBundles,
            directories: directories.sorted {
                targetKey(bundleID: $0.bundleID, relativePath: $0.relativePath)
                    < targetKey(bundleID: $1.bundleID, relativePath: $1.relativePath)
            },
            rules: rules.sorted {
                targetKey(bundleID: $0.bundleID, relativePath: $0.relativePath)
                    < targetKey(bundleID: $1.bundleID, relativePath: $1.relativePath)
            }
        )
        try PatchPackageCodec.validate(project)
        var updatedManifest = manifest
        updatedManifest.displayName = project.name
        updatedManifest.workspaceFingerprint = try workspaceFingerprint(
            at: root,
            fileManager: fileManager
        )
        try writeManifest(updatedManifest, workspaceURL: root)
        return project
    }

    static func workspaceIsUnchanged(
        for project: PatchProject,
        workspaceURL: URL,
        fileManager: FileManager = .default
    ) throws -> Bool {
        let manifest = try readManifest(workspaceURL: workspaceURL)
        guard manifest.schemaVersion == manifestSchemaVersion,
              manifest.projectID == project.id,
              let expected = manifest.workspaceFingerprint else { return false }
        return expected == (try workspaceFingerprint(
            at: workspaceURL.standardizedFileURL,
            fileManager: fileManager
        ))
    }

    static func deleteWorkspace(
        projectID: UUID,
        fileManager: FileManager = .default
    ) throws {
        let workspace = workspaceURL(projectID: projectID, fileManager: fileManager)
        cacheLock.lock()
        cachedWorkspaceByProjectID.removeValue(forKey: projectID)
        cacheLock.unlock()
        UserDefaults.standard.removeObject(forKey: workspacePathDefaultsKey(projectID))
        guard let workspace else {
            return
        }
        try fileManager.removeItem(at: workspace)
    }

    private static func workspacePathDefaultsKey(_ projectID: UUID) -> String {
        workspacePathDefaultsPrefix + projectID.uuidString
    }

    private static func cacheWorkspace(_ workspaceURL: URL, for projectID: UUID) {
        cacheLock.lock()
        cachedWorkspaceByProjectID[projectID] = workspaceURL
        cacheLock.unlock()
        UserDefaults.standard.set(
            workspaceURL.standardizedFileURL.path,
            forKey: workspacePathDefaultsKey(projectID)
        )
    }

    private static func manifestMatches(projectID: UUID, workspaceURL: URL) -> Bool {
        guard let values = try? workspaceURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ), values.isDirectory == true, values.isSymbolicLink != true,
           let manifest = try? readManifest(workspaceURL: workspaceURL) else { return false }
        return manifest.schemaVersion == manifestSchemaVersion && manifest.projectID == projectID
    }

    private static func isInDefaultPatchesRoot(
        _ workspaceURL: URL,
        fileManager: FileManager
    ) -> Bool {
        guard let root = try? patchesRootURL(fileManager: fileManager) else { return false }
        let rootPath = root.standardizedFileURL.path
        return workspaceURL.standardizedFileURL.path.hasPrefix(rootPath + "/")
    }

    private static func workspaceTarget(
        bundleID: String,
        relativePath: String,
        workspaceRoot: URL,
        isDirectory: Bool
    ) throws -> URL {
        let bundle = try PatchPathValidator.canonicalBundleIdentifier(bundleID)
        let path = try PatchPathValidator.canonicalRelativePath(relativePath)
        let bundleRoot = workspaceRoot.appendingPathComponent(bundle, isDirectory: true)
        let target = bundleRoot.appendingPathComponent(path, isDirectory: isDirectory).standardizedFileURL
        guard target.path.hasPrefix(bundleRoot.path + "/") else {
            throw PatchPackageError.unsafeTargetPath
        }
        return target
    }

    private static func relativePath(for item: URL, bundleRoot: URL) throws -> String {
        let rootPath = bundleRoot.standardizedFileURL.path
        let itemPath = item.standardizedFileURL.path
        guard itemPath.hasPrefix(rootPath + "/") else {
            throw PatchPackageError.unsafeTargetPath
        }
        return try PatchPathValidator.canonicalRelativePath(
            String(itemPath.dropFirst(rootPath.count + 1))
        )
    }

    private static func targetKey(bundleID: String, relativePath: String) -> String {
        bundleID + "\0" + relativePath
    }

    private static func forEachWorkspaceItem(
        count: Int,
        parallelThreshold: Int,
        _ work: (Int) throws -> Void
    ) throws {
        // Keep large workspaces from flooding storage with one work item per file.
        let workerCount = min(4, count, ProcessInfo.processInfo.activeProcessorCount)
        guard count >= parallelThreshold, workerCount > 1 else {
            for index in 0..<count {
                try autoreleasepool { try work(index) }
            }
            return
        }

        let lock = NSLock()
        var nextIndex = 0
        var firstError: Error?
        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            while true {
                lock.lock()
                guard firstError == nil, nextIndex < count else {
                    lock.unlock()
                    return
                }
                let index = nextIndex
                nextIndex += 1
                lock.unlock()

                do {
                    try autoreleasepool { try work(index) }
                } catch {
                    lock.lock()
                    if firstError == nil { firstError = error }
                    lock.unlock()
                    return
                }
            }
        }
        if let firstError { throw firstError }
    }

    private static func forEachDirectoryEntry(at path: String, _ visit: (String) throws -> Void) throws {
        guard let directory = opendir(path) else { throw PatchPackageError.invalidProject }
        defer { closedir(directory) }

        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw PatchPackageError.invalidProject }
                return
            }
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer -> String in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." { try visit(name) }
        }
    }

    private static func workspaceFingerprint(
        at root: URL,
        fileManager: FileManager
    ) throws -> Data {
        let topLevel = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ).filter { !manifestFilenames.contains($0.lastPathComponent) }

        var entries: [FingerprintEntry] = []
        var stack: [(path: String, bundleID: String, relativePrefix: String)] = []
        for bundleURL in topLevel.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try bundleURL.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw PatchPackageError.invalidProject
            }
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(bundleURL.lastPathComponent)
            guard bundleID == bundleURL.lastPathComponent else {
                throw PatchPackageError.invalidBundleIdentifier
            }
            var info = stat()
            guard lstat(bundleURL.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFDIR else {
                throw PatchPackageError.invalidProject
            }
            entries.append(fingerprintEntry(
                path: bundleID,
                info: info
            ))
            stack.append((bundleURL.path, bundleID, ""))
        }

        while let current = stack.popLast() {
            try forEachDirectoryEntry(at: current.path) { name in
                let childPath = (current.path as NSString).appendingPathComponent(name)
                var info = stat()
                guard lstat(childPath, &info) == 0 else {
                    throw PatchPackageError.invalidProject
                }
                let mode = info.st_mode & S_IFMT
                guard mode == S_IFDIR || mode == S_IFREG else {
                    if mode == S_IFLNK { throw PatchPackageError.symbolicLinkUnsupported }
                    throw PatchPackageError.invalidProject
                }
                let relativePath = current.relativePrefix.isEmpty
                    ? name
                    : current.relativePrefix + "/" + name
                _ = try PatchPathValidator.canonicalRelativePath(relativePath)
                entries.append(fingerprintEntry(
                    path: current.bundleID + "/" + relativePath,
                    info: info
                ))
                if mode == S_IFDIR {
                    stack.append((childPath, current.bundleID, relativePath))
                }
            }
        }

        entries.sort { $0.path < $1.path }
        // Hash the same ordered bytes as prior manifests without keeping a
        // second copy of the full directory index in memory.
        let batchSize = 64 * 1024
        var hasher = SHA256()
        var encoded = Data()
        encoded.reserveCapacity(batchSize)
        for entry in entries {
            append(entry.path, to: &encoded)
            append(entry.mode, to: &encoded)
            append(entry.device, to: &encoded)
            append(entry.inode, to: &encoded)
            append(entry.size, to: &encoded)
            append(UInt64(bitPattern: entry.modifiedSeconds), to: &encoded)
            append(UInt64(bitPattern: entry.modifiedNanoseconds), to: &encoded)
            append(UInt64(bitPattern: entry.changedSeconds), to: &encoded)
            append(UInt64(bitPattern: entry.changedNanoseconds), to: &encoded)
            if encoded.count >= batchSize {
                hasher.update(data: encoded)
                encoded.removeAll(keepingCapacity: true)
            }
        }
        hasher.update(data: encoded)
        return Data(hasher.finalize())
    }

    private static func fingerprintEntry(path: String, info: stat) -> FingerprintEntry {
        FingerprintEntry(
            path: path,
            mode: UInt64(info.st_mode),
            device: UInt64(truncatingIfNeeded: info.st_dev),
            inode: UInt64(truncatingIfNeeded: info.st_ino),
            size: UInt64(max(0, info.st_size)),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            changedSeconds: Int64(info.st_ctimespec.tv_sec),
            changedNanoseconds: Int64(info.st_ctimespec.tv_nsec)
        )
    }

    private static func append(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        append(UInt64(bytes.count), to: &data)
        data.append(bytes)
    }

    private static func append(_ value: UInt64, to data: inout Data) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }

    private static func uniqueWorkspaceURL(
        named rawName: String,
        in root: URL,
        fileManager: FileManager
    ) -> URL {
        let base = sanitizedName(rawName)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    private static func sanitizedName(_ rawName: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\0").union(.controlCharacters)
        let scalars = rawName.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }
        let result = scalars.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(80)
        return result.isEmpty ? "Patch" : String(result)
    }

    private static func manifestURLIfPresent(workspaceURL: URL) -> URL? {
        let modern = workspaceURL.appendingPathComponent(manifestFilename)
        if access(modern.path, F_OK) == 0 {
            return modern
        }
        let legacy = workspaceURL.appendingPathComponent(legacyManifestFilename)
        if access(legacy.path, F_OK) == 0 {
            return legacy
        }
        return nil
    }

    private static func writeManifest(_ manifest: Manifest, workspaceURL: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(manifest)
        try data.write(
            to: workspaceURL.appendingPathComponent(manifestFilename),
            options: [.atomic, .completeFileProtection]
        )
        let legacy = workspaceURL.appendingPathComponent(legacyManifestFilename)
        if access(legacy.path, F_OK) == 0 {
            try? FileManager.default.removeItem(at: legacy)
        }
    }

    private static func readManifest(workspaceURL: URL) throws -> Manifest {
        let manifestURL = manifestURLIfPresent(workspaceURL: workspaceURL)
            ?? workspaceURL.appendingPathComponent(manifestFilename)
        let data = try Data(
            contentsOf: manifestURL,
            options: .mappedIfSafe
        )
        return try PropertyListDecoder().decode(Manifest.self, from: data)
    }
}
