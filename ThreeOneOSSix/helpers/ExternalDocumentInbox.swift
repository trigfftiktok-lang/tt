import Foundation

enum ExternalDocumentKind: String {
    case patch, wallpaper, configuration, saveBackup, fullBackup, pairing, file

    static func classify(_ url: URL) -> Self {
        // Content wins over an arbitrary provider extension, including .plist.
        if case .file = PatchImportRoute.resolve(url) { return .patch }
        switch url.pathExtension.lowercased() {
        case "tendies": return .wallpaper
        case "5013cfg", "3106cfg": return .configuration
        case "5013save", "3106save": return .saveBackup
        case "5013fullbackup", "3106fullbackup": return .fullBackup
        case "mobiledevicepairing", "mobilepair", "mobilepairing": return .pairing
        case "plist":
            return (try? AirLiftPolicy.readPairing(at: url)) != nil ? .pairing : .file
        default: return .file
        }
    }
}

/// Start access synchronously inside the system URL callback, rather than
/// waiting until the UI, onboarding or an earlier password prompt is ready.
final class SharedURLAccess: @unchecked Sendable {
    private let url: URL
    private let scoped: Bool
    init(_ url: URL) {
        self.url = url
        scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

/// Hold queued providers' scope immediately, but copy only the active request.
/// This avoids prefetching up to seventeen large archives onto the device.
final class SharedFilePreparation: @unchecked Sendable {
    private let source: URL
    private let identifier: UUID
    private let storageRoot: URL?
    private let access: SharedURLAccess
    private let lock = NSLock()
    private var task: Task<URL, Error>?

    init(source: URL, identifier: UUID, storageRoot: URL?) {
        self.source = source
        self.identifier = identifier
        self.storageRoot = storageRoot
        access = SharedURLAccess(source)
    }

    func start() -> Task<URL, Error> {
        lock.lock()
        defer { lock.unlock() }
        if let task { return task }
        let source = source, identifier = identifier, access = access, storageRoot = storageRoot
        let job = Task { try await ExternalDocumentInbox.prepare(source, id: identifier, access: access, storageRoot: storageRoot) }
        task = job
        return job
    }
}

enum ExternalDocumentInbox {
    private static let queue = DispatchQueue(label: "5013.shared-document-io", qos: .userInitiated)
    static let maximumFileBytes: Int64 = 2 * 1_024 * 1_024 * 1_024

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("IncomingDocuments", isDirectory: true)
    }

    /// Snapshot the active provider URL independently of UI readiness.
    /// The request owns this unstructured task; view-task cancellation cannot
    /// revoke its source access or lose an already received file.
    static func prepare(_ source: URL, id: UUID, access: SharedURLAccess, storageRoot: URL? = nil) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                withExtendedLifetime(access) {
                    continuation.resume(with: Result { try snapshot(source, id: id, storageRoot: storageRoot ?? root) })
                }
            }
        }
    }

    private static var systemInboxRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    private static func systemInboxDirectories() -> [URL] {
        let manager = FileManager.default
        var directories: [URL] = []
        let docsInbox = systemInboxRoot
        if manager.fileExists(atPath: docsInbox.path) {
            directories.append(docsInbox)
        }
        let tmpRoot = manager.temporaryDirectory
        if let tmpItems = try? manager.contentsOfDirectory(
            at: tmpRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for item in tmpItems {
                let name = item.lastPathComponent
                guard name == "Inbox" || name.hasSuffix("-Inbox") else { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if isDir {
                    directories.append(item)
                }
            }
        }
        return directories
    }

    /// Lists files placed by iOS into `Documents/Inbox` or `tmp/*-Inbox`
    /// (including nested per-transfer subfolders created by QuickLook/ShareSheet)
    /// in case a scene URL callback was missed.
    static func pendingSystemInboxFiles() -> [URL] {
        let manager = FileManager.default
        var found: [URL] = []
        var seen = Set<String>()
        for inbox in systemInboxDirectories() {
            guard let enumerator = manager.enumerator(
                at: inbox,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                let resolved = url.resolvingSymlinksInPath()
                let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let key = url.standardizedFileURL.path
                if seen.insert(key).inserted {
                    found.append(url)
                }
            }
        }
        return found.sorted { lhs, rhs in
            let leftDate = (try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let rightDate = (try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return leftDate < rightDate
        }
    }

    static func inboxDiagnosticSummary() -> String {
        let manager = FileManager.default
        let docsInbox = systemInboxRoot
        let docsCount = (try? manager.contentsOfDirectory(atPath: docsInbox.path).count) ?? -1
        let tmpEntries = ((try? manager.contentsOfDirectory(atPath: manager.temporaryDirectory.path)) ?? [])
            .filter { $0 == "Inbox" || $0.hasSuffix("-Inbox") }
            .sorted()
        let tmpDetail = tmpEntries.map { name -> String in
            let path = manager.temporaryDirectory.appendingPathComponent(name).path
            let count = (try? manager.contentsOfDirectory(atPath: path).count) ?? -1
            return "\(name):\(count)"
        }.joined(separator: ",")
        return "docsInbox=\(docsCount) tmpInboxes=[\(tmpDetail)]"
    }

    private static func isInsideSystemInbox(_ url: URL) -> Bool {
        let candidate = url.resolvingSymlinksInPath().standardizedFileURL.path
        for inbox in systemInboxDirectories() {
            let inboxPath = inbox.resolvingSymlinksInPath().standardizedFileURL.path
            if candidate.hasPrefix(inboxPath + "/") {
                return true
            }
        }
        return false
    }

    private static func snapshot(_ source: URL, id: UUID, storageRoot: URL) throws -> URL {
        let manager = FileManager.default
        let directory = storageRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = storageRoot
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        var error: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: source,
            options: [.withoutChanges],
            error: &error
        ) { coordinated in
            result = Result {
                // QuickLook and messaging apps (e.g. Telegram) may hand off a
                // temporary symlink named with the original filename pointing
                // to the downloaded media blob. Resolve to verify the real
                // regular file while keeping `source.lastPathComponent`.
                let readable = coordinated.resolvingSymlinksInPath()
                let attributes = try readable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                      let size = attributes.fileSize, size >= 0, Int64(size) <= maximumFileBytes else {
                    throw CocoaError(.fileReadTooLarge)
                }
                // Retain the original name for package extension handling and
                // diagnostics. Per-request directories prevent overwrites.
                let name = source.lastPathComponent.isEmpty ? "Shared File" : source.lastPathComponent
                let destination = directory.appendingPathComponent(name)
                try manager.copyItem(at: readable, to: destination)
                return destination
            }
        }
        do {
            if let result {
                let destination = try result.get()
                if isInsideSystemInbox(source) {
                    try? manager.removeItem(at: source)
                }
                return destination
            }
            if let error { throw error }
            throw CocoaError(.fileReadUnknown)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    static func discard(id: UUID, storageRoot: URL? = nil) {
        queue.async {
            // Only generated request directories under our private inbox.
            try? FileManager.default.removeItem(at: (storageRoot ?? root).appendingPathComponent(id.uuidString, isDirectory: true))
        }
    }

    private static var receivedFilesRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Received Files", isDirectory: true)
    }

    /// Search only app-created receipt directories, never arbitrary user paths.
    static func receivedFile(named name: String, storageRoot: URL? = nil) throws -> URL? {
        let manager = FileManager.default
        let root = storageRoot ?? receivedFilesRoot
        guard manager.fileExists(atPath: root.path) else { return nil }
        let directories = try manager.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        for directory in directories.sorted(by: { $0.path < $1.path }) {
            guard UUID(uuidString: directory.lastPathComponent) != nil else { continue }
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { continue }
            let files = try manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [])
            for file in files.sorted(by: { $0.path < $1.path }) {
                guard file.lastPathComponent.compare(name, options: [.caseInsensitive, .literal]) == .orderedSame else { continue }
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true { return file }
            }
        }
        return nil
    }

    /// Stage the incoming bytes before atomically replacing a confirmed receipt.
    static func replaceReceivedFile(_ source: URL, existing: URL, storageRoot: URL? = nil) throws -> URL {
        let manager = FileManager.default
        let root = (storageRoot ?? receivedFilesRoot).standardizedFileURL
        let directory = existing.deletingLastPathComponent().standardizedFileURL
        // Directory enumeration may return absolute URLs while the saved
        // receipt URL retains a base URL (and macOS also aliases /var).
        // Compare resolved filesystem paths, not URL representation identity.
        guard directory.deletingLastPathComponent().resolvingSymlinksInPath().path
                == root.resolvingSymlinksInPath().path,
              UUID(uuidString: directory.lastPathComponent) != nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let directoryInfo = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let fileInfo = try existing.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard directoryInfo.isDirectory == true, directoryInfo.isSymbolicLink != true,
              fileInfo.isRegularFile == true, fileInfo.isSymbolicLink != true else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let staged = directory.appendingPathComponent(".incoming-" + UUID().uuidString)
        defer { try? manager.removeItem(at: staged) }
        try manager.copyItem(at: source, to: staged)
        _ = try manager.replaceItemAt(existing, withItemAt: staged)
        return directory
    }

    static func keepForBrowsing(_ file: URL, storageRoot: URL? = nil) throws -> URL {
        let manager = FileManager.default
        let parent = storageRoot ?? receivedFilesRoot
        let identifier = UUID().uuidString
        let staging = parent.appendingPathComponent("." + identifier, isDirectory: true)
        let directory = parent.appendingPathComponent(identifier, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try manager.copyItem(at: file, to: staging.appendingPathComponent(file.lastPathComponent))
            try manager.moveItem(at: staging, to: directory)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
        return directory
    }
}
