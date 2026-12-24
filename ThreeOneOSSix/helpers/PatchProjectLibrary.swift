import Foundation

struct PatchLibraryItem: Identifiable {
    let summary: PatchPackageSummary
    var project: PatchProject?
    var contentKey: Data?
    var packageURL: URL
    let isAuthorCopy: Bool
    let origin: PatchPackageOrigin?

    var id: UUID { summary.packageID }
    var isLocked: Bool { project == nil }
    var canInspectContents: Bool {
        guard let project else { return false }
        return PatchProjectAccessPolicy.canInspectContents(
            project: project,
            isAuthorCopy: isAuthorCopy
        )
    }
    var canExport: Bool {
        guard let project else { return false }
        return PatchProjectAccessPolicy.canExport(
            project: project,
            isAuthorCopy: isAuthorCopy
        )
    }
    var workspaceURL: URL? {
        guard canInspectContents else { return nil }
        return PatchWorkspaceService.workspaceURL(projectID: id)
    }
}

struct PatchPasswordRequest: Identifiable {
    let summary: PatchPackageSummary
    let origin: PatchPackageOrigin?
    var id: UUID { summary.packageID }

    init(summary: PatchPackageSummary, origin: PatchPackageOrigin? = nil) {
        self.summary = summary
        self.origin = origin
    }
}

enum PatchProjectLibrary {
    private static let authorCopiesDirectoryName = ".AuthorCopies"
    private static let originsDirectoryName = ".Origins"
    private static let primaryExtension = "5013"
    private static let acceptedExtensions: Set<String> = ["5013", "3106", "3105"]

    static func outputSchemaVersion(for item: PatchLibraryItem) -> Int {
        if item.summary.schemaVersion == PatchPackageCodec.legacyV9SchemaVersion {
            return PatchPackageCodec.legacyV9SchemaVersion
        }
        return item.packageURL.pathExtension.lowercased() == primaryExtension
            ? PatchPackageCodec.latestSchemaVersion
            : item.summary.schemaVersion
    }

    private struct CachedPackageEntry {
        let modificationDate: Date?
        let fileSize: Int?
        let item: PatchLibraryItem
    }

    private static let cacheLock = NSLock()
    private static var packageCacheByPath: [String: CachedPackageEntry] = [:]

    static func invalidateCache(for url: URL? = nil) {
        cacheLock.lock()
        if let url {
            packageCacheByPath.removeValue(forKey: url.standardizedFileURL.path)
        } else {
            packageCacheByPath.removeAll()
        }
        cacheLock.unlock()
    }

    static func packageRootURL(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = base.appendingPathComponent("PatchProjects", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func backupRootURL(fileManager: FileManager = .default) throws -> URL {
        let root = try packageRootURL(fileManager: fileManager)
            .appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func load(fileManager: FileManager = .default) -> [PatchLibraryItem] {
        loadInternal(fileManager: fileManager, materializeWorkspaces: true)
    }

    private static func loadInternal(
        fileManager: FileManager,
        materializeWorkspaces: Bool
    ) -> [PatchLibraryItem] {
        guard let root = try? packageRootURL(fileManager: fileManager),
              let urls = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
              ) else { return [] }

        let packageURLs = urls.filter {
            acceptedExtensions.contains($0.pathExtension.lowercased())
        }
        guard !packageURLs.isEmpty else { return [] }

        let decodeOne: (URL) -> PatchLibraryItem? = { url in
            let workerFM = FileManager()
            let cacheKey = url.standardizedFileURL.path
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate
            let size = values?.fileSize

            cacheLock.lock()
            let cached = packageCacheByPath[cacheKey]
            cacheLock.unlock()

            if let cached,
               cached.modificationDate == mtime,
               cached.fileSize == size,
               !cached.item.isLocked {
                if materializeWorkspaces,
                   cached.item.summary.schemaVersion >= 2,
                   let project = cached.item.project {
                    if PatchProjectAccessPolicy.shouldMaterializeWorkspace(
                        project: project,
                        isAuthorCopy: cached.item.isAuthorCopy
                    ) {
                        _ = try? PatchWorkspaceService.ensureWorkspace(for: project, fileManager: workerFM)
                    } else {
                        try? PatchWorkspaceService.deleteWorkspace(
                            projectID: project.id,
                            fileManager: workerFM
                        )
                    }
                }
                return cached.item
            }

            do {
                let data = try readPackage(at: url)
                let summary = try PatchPackageCodec.inspect(data)
                let decoded: DecodedPatchPackage?
                if summary.isPasswordProtected {
                    if let contentKey = try PatchKeyStore.load(for: summary) {
                        decoded = try PatchPackageCodec.decode(data, contentKey: contentKey)
                    } else {
                        decoded = nil
                    }
                } else {
                    decoded = try PatchPackageCodec.decode(data, password: nil)
                }
                let isAuthorCopy = isAuthorCopy(
                    packageID: summary.packageID,
                    fileManager: workerFM
                )
                let item = PatchLibraryItem(
                    summary: summary,
                    project: decoded?.project,
                    contentKey: decoded?.contentKey,
                    packageURL: url,
                    isAuthorCopy: isAuthorCopy,
                    origin: loadOrigin(
                        packageID: summary.packageID,
                        fileManager: workerFM
                    )
                )
                if decoded != nil {
                    cacheLock.lock()
                    packageCacheByPath[cacheKey] = CachedPackageEntry(
                        modificationDate: mtime,
                        fileSize: size,
                        item: item
                    )
                    cacheLock.unlock()
                }
                if materializeWorkspaces, summary.schemaVersion >= 2, let project = decoded?.project {
                    if PatchProjectAccessPolicy.shouldMaterializeWorkspace(
                        project: project,
                        isAuthorCopy: isAuthorCopy
                    ) {
                        do {
                            _ = try PatchWorkspaceService.ensureWorkspace(for: project, fileManager: workerFM)
                        } catch {
                            log("patch: workspace unavailable for \(project.id.uuidString)")
                        }
                    } else {
                        try? PatchWorkspaceService.deleteWorkspace(
                            projectID: project.id,
                            fileManager: workerFM
                        )
                    }
                }
                return item
            } catch {
                log("patch: skipped invalid local package \(url.lastPathComponent)")
                return nil
            }
        }

        let decodedItems: [PatchLibraryItem]
        if packageURLs.count == 1 {
            decodedItems = decodeOne(packageURLs[0]).map { [$0] } ?? []
        } else {
            let lock = NSLock()
            var slots = [PatchLibraryItem?](repeating: nil, count: packageURLs.count)
            DispatchQueue.concurrentPerform(iterations: packageURLs.count) { index in
                let result = decodeOne(packageURLs[index])
                lock.lock()
                slots[index] = result
                lock.unlock()
            }
            decodedItems = slots.compactMap { $0 }
        }

        var byID: [UUID: PatchLibraryItem] = [:]
        byID.reserveCapacity(decodedItems.count)
        for item in decodedItems {
            byID[item.summary.packageID] = item
        }
        return byID.values.sorted {
            ($0.project?.updatedAt ?? .distantPast) > ($1.project?.updatedAt ?? .distantPast)
        }
    }

    static func readPackage(at url: URL) throws -> Data {
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: url,
            options: [],
            error: &coordinationError
        ) { coordinatedURL in
            readResult = Result {
                let values = try coordinatedURL.resourceValues(
                    forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
                )
                guard values.isDirectory != true,
                      values.isSymbolicLink != true,
                      values.isRegularFile == true else {
                    throw PatchPackageError.invalidProject
                }
                return try Data(contentsOf: coordinatedURL, options: .mappedIfSafe)
            }
        }
        if let readResult { return try readResult.get() }
        if let coordinationError { throw coordinationError }
        throw PatchPackageError.invalidProject
    }

    static func save(
        data: Data,
        projectName: String,
        existingURL: URL? = nil,
        packageExtension: String = "5013",
        fileManager: FileManager = .default
    ) throws -> URL {
        let destination: URL
        if let existingURL {
            destination = existingURL
        } else {
            let root = try packageRootURL(fileManager: fileManager)
            let baseName = sanitizedFilename(projectName)
            let fileExtension = acceptedExtensions.contains(packageExtension.lowercased())
                ? packageExtension.lowercased() : primaryExtension
            var candidate = root.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
            var suffix = 2
            while fileManager.fileExists(atPath: candidate.path) {
                candidate = root.appendingPathComponent("\(baseName)-\(suffix)").appendingPathExtension(fileExtension)
                suffix += 1
            }
            destination = candidate
        }
        try data.write(to: destination, options: [.atomic, .completeFileProtection])
        invalidateCache(for: destination)
        return destination
    }

    static func markAsAuthorCopy(
        packageID: UUID,
        fileManager: FileManager = .default
    ) throws {
        let root = try authorCopiesRootURL(fileManager: fileManager)
        try Data().write(
            to: root.appendingPathComponent(packageID.uuidString),
            options: [.atomic, .completeFileProtection]
        )
        invalidateCache()
    }

    static func isAuthorCopy(
        packageID: UUID,
        fileManager: FileManager = .default
    ) -> Bool {
        guard let root = try? authorCopiesRootURL(fileManager: fileManager) else {
            return false
        }
        return fileManager.fileExists(
            atPath: root.appendingPathComponent(packageID.uuidString).path
        )
    }

    static func installImportedPackage(
        data: Data,
        decoded: DecodedPatchPackage,
        summary: PatchPackageSummary,
        existingURL: URL?,
        origin: PatchPackageOrigin? = nil,
        sourceExtension: String? = nil,
        fileManager: FileManager = .default
    ) throws {
        let authorCopy = isAuthorCopy(
            packageID: summary.packageID,
            fileManager: fileManager
        )
        let previousData = try existingURL.map { try readPackage(at: $0) }
        let originURL = try originFileURL(
            packageID: summary.packageID,
            fileManager: fileManager
        )
        let previousOriginData = try? Data(contentsOf: originURL)
        var savedURL: URL?
        do {
            if let origin {
                try saveOrigin(origin, to: originURL)
            }
            savedURL = try save(
                data: data,
                projectName: decoded.project.name,
                existingURL: existingURL,
                packageExtension: summary.schemaVersion == PatchPackageCodec.latestSchemaVersion
                    ? primaryExtension
                    : (summary.schemaVersion == PatchPackageCodec.legacyV9SchemaVersion
                        ? "3105" : (sourceExtension ?? "3106")),
                fileManager: fileManager
            )
            if summary.schemaVersion >= 2 {
                if PatchProjectAccessPolicy.shouldMaterializeWorkspace(
                    project: decoded.project,
                    isAuthorCopy: authorCopy
                ) {
                    _ = try PatchWorkspaceService.replaceWorkspace(
                        with: decoded.project,
                        fileManager: fileManager
                    )
                } else {
                    try PatchWorkspaceService.deleteWorkspace(
                        projectID: decoded.project.id,
                        fileManager: fileManager
                    )
                }
            } else {
                try? PatchWorkspaceService.deleteWorkspace(
                    projectID: decoded.project.id,
                    fileManager: fileManager
                )
            }
        } catch {
            if let previousData, let existingURL {
                try? previousData.write(
                    to: existingURL,
                    options: [.atomic, .completeFileProtection]
                )
            } else if let savedURL, fileManager.fileExists(atPath: savedURL.path) {
                try? fileManager.removeItem(at: savedURL)
            }
            if let existingURL {
                invalidateCache(for: existingURL)
            }
            if let savedURL {
                invalidateCache(for: savedURL)
            }
            if let previousOriginData {
                try? previousOriginData.write(
                    to: originURL,
                    options: [.atomic, .completeFileProtection]
                )
            } else if origin != nil, fileManager.fileExists(atPath: originURL.path) {
                try? fileManager.removeItem(at: originURL)
            }
            throw error
        }
    }

    static func delete(_ item: PatchLibraryItem, fileManager: FileManager = .default) throws {
        let backupRoot = try backupRootURL(fileManager: fileManager)
        guard PatchTransaction.latestReceipt(
            projectID: item.id,
            backupRoot: backupRoot,
            fileManager: fileManager
        ) == nil else {
            throw PatchPackageError.activePatchCannotBeDeleted
        }
        if fileManager.fileExists(atPath: item.packageURL.path) {
            try fileManager.removeItem(at: item.packageURL)
        }
        invalidateCache(for: item.packageURL)
        try? PatchWorkspaceService.deleteWorkspace(projectID: item.id, fileManager: fileManager)
        try? PatchKeyStore.delete(for: item.summary)
        if let originURL = try? originFileURL(
            packageID: item.id,
            fileManager: fileManager
        ), fileManager.fileExists(atPath: originURL.path) {
            try? fileManager.removeItem(at: originURL)
        }
        if let marker = try? authorCopyMarkerURL(
            packageID: item.id,
            fileManager: fileManager
        ), fileManager.fileExists(atPath: marker.path) {
            try? fileManager.removeItem(at: marker)
        }
    }

    struct WorkspaceSynchronizationResult {
        let project: PatchProject
        let packageChanged: Bool
    }

    static func synchronizeWorkspace(
        item: PatchLibraryItem,
        fileManager: FileManager = .default
    ) throws -> PatchProject {
        try synchronizeWorkspaceWithResult(item: item, fileManager: fileManager).project
    }

    static func synchronizeWorkspaceWithResult(
        item: PatchLibraryItem,
        fileManager: FileManager = .default
    ) throws -> WorkspaceSynchronizationResult {
        guard item.summary.schemaVersion >= 2,
              item.canInspectContents,
              let baseProject = item.project,
              let contentKey = item.contentKey else {
            throw PatchPackageError.invalidProject
        }
        let workspace = try PatchWorkspaceService.ensureWorkspace(
            for: baseProject,
            fileManager: fileManager
        )
        if try PatchWorkspaceService.workspaceIsUnchanged(
            for: baseProject,
            workspaceURL: workspace,
            fileManager: fileManager
        ) {
            log("patch: workspace unchanged; skipped payload scan for \(baseProject.id.uuidString)")
            return WorkspaceSynchronizationResult(
                project: baseProject,
                packageChanged: false
            )
        }
        let project = try PatchWorkspaceService.snapshot(
            baseProject: baseProject,
            workspaceURL: workspace,
            fileManager: fileManager
        )
        if item.summary.schemaVersion == outputSchemaVersion(for: item),
           project.name == baseProject.name,
           Set(project.bundleIdentifiers) == Set(baseProject.bundleIdentifiers),
           project.directories.count == baseProject.directories.count,
           Set(project.directories) == Set(baseProject.directories),
           project.rules.count == baseProject.rules.count,
           Set(project.rules) == Set(baseProject.rules) {
            return WorkspaceSynchronizationResult(project: baseProject, packageChanged: false)
        }
        let original = try readPackage(at: item.packageURL)
        let updated = try PatchPackageCodec.update(
            original,
            project: project,
            contentKey: contentKey,
            schemaVersion: outputSchemaVersion(for: item)
        )
        _ = try save(
            data: updated,
            projectName: project.name,
            existingURL: item.packageURL,
            fileManager: fileManager
        )
        return WorkspaceSynchronizationResult(project: project, packageChanged: true)
    }

    private static func sanitizedFilename(_ rawName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let scalars = rawName.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "-" }
        let result = String(scalars)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(80)
        return result.isEmpty ? "Patch" : String(result)
    }

    private static func authorCopiesRootURL(
        fileManager: FileManager
    ) throws -> URL {
        let root = try packageRootURL(fileManager: fileManager)
            .appendingPathComponent(authorCopiesDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func authorCopyMarkerURL(
        packageID: UUID,
        fileManager: FileManager
    ) throws -> URL {
        try authorCopiesRootURL(fileManager: fileManager)
            .appendingPathComponent(packageID.uuidString)
    }

    private static func originsRootURL(fileManager: FileManager) throws -> URL {
        let root = try packageRootURL(fileManager: fileManager)
            .appendingPathComponent(originsDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func originFileURL(
        packageID: UUID,
        fileManager: FileManager
    ) throws -> URL {
        try originsRootURL(fileManager: fileManager)
            .appendingPathComponent(packageID.uuidString)
            .appendingPathExtension("plist")
    }

    private static func loadOrigin(
        packageID: UUID,
        fileManager: FileManager
    ) -> PatchPackageOrigin? {
        guard let url = try? originFileURL(
            packageID: packageID,
            fileManager: fileManager
        ), let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? PropertyListDecoder().decode(PatchPackageOrigin.self, from: data)
    }

    private static func saveOrigin(
        _ origin: PatchPackageOrigin,
        to url: URL
    ) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(origin).write(
            to: url,
            options: [.atomic, .completeFileProtection]
        )
    }
}
