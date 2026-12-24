import Foundation

struct ContainerMetadata: Equatable {
    let bundleID: String
    let displayName: String
}

enum ContainerResolution: Equatable {
    case resolved(ContainerMetadata)
    case accessFailed(Int64)
    case metadataUnavailable
    case unsupportedIdentifier(String)

    var logDescription: String {
        switch self {
        case .resolved(let metadata):
            return "resolved \(metadata.bundleID)"
        case .accessFailed(let code):
            return "access failed (\(code))"
        case .metadataUnavailable:
            return "metadata unavailable"
        case .unsupportedIdentifier(let identifier):
            return "identifier '\(identifier)' skipped"
        }
    }
}

enum ContainerIdentityResolver {
    static func fallbackIdentity(containerPath: String) -> ContainerMetadata {
        let identifier = (containerPath as NSString).lastPathComponent
        let shortIdentifier = String(identifier.prefix(8))
        return ContainerMetadata(
            bundleID: identifier,
            displayName: "Container \(shortIdentifier)"
        )
    }

    static func resolve(
        containerPath: String,
        grantAccess: (String) -> Int64,
        releaseAccess: (Int64) -> Void,
        loadMetadata: (String) -> ContainerMetadata?
    ) -> ContainerResolution {
        let handle = grantAccess(containerPath)
        guard handle >= 0 else { return .accessFailed(handle) }
        defer { releaseAccess(handle) }

        guard let metadata = loadMetadata(containerPath) else {
            return .metadataUnavailable
        }

        let bundleID = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return .metadataUnavailable }
        guard !bundleID.hasPrefix("systemgroup.") else {
            return .unsupportedIdentifier(bundleID)
        }

        return .resolved(ContainerMetadata(bundleID: bundleID, displayName: metadata.displayName))
    }
}

/// Validated mappings may survive relaunch. Every reuse must still validate the
/// directory identity so reinstall/removal cannot reuse a stale path.
/// Validation may acquire sandbox grants, so it runs outside the cache lock.
final class ContainerPathCache {
    struct Identity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64
    }

    private struct PersistedEntry: Codable {
        let path: String
        let identity: Identity
    }

    private struct PersistedStore: Codable {
        let schemaVersion: Int
        let entries: [String: PersistedEntry]
    }

    private struct Entry {
        let token = UUID()
        let path: String
        let identity: Identity
        let persistent: Bool
    }

    private let lock = NSLock()
    private let persistenceURL: URL?
    private var entries: [String: Entry] = [:]

    init(persistenceURL: URL? = nil) {
        self.persistenceURL = persistenceURL
        guard let persistenceURL,
              let data = try? Data(contentsOf: persistenceURL),
              let store = try? PropertyListDecoder().decode(PersistedStore.self, from: data),
              store.schemaVersion == 1,
              store.entries.count <= 4096 else { return }
        for (bundleID, entry) in store.entries {
            guard !bundleID.isEmpty,
                  bundleID.utf8.count <= 255,
                  entry.path.hasPrefix("/"),
                  entry.path.utf8.count <= 4096 else { continue }
            entries[bundleID] = Entry(
                path: entry.path,
                identity: entry.identity,
                persistent: true
            )
        }
    }

    func store(
        bundleID: String,
        path: String,
        identity: Identity,
        persist: Bool = false
    ) {
        lock.lock()
        defer { lock.unlock() }
        let shouldPersist = persist || entries[bundleID]?.persistent == true
        entries[bundleID] = Entry(
            path: path,
            identity: identity,
            persistent: shouldPersist
        )
        if shouldPersist { persistLocked() }
    }

    func path(
        for bundleID: String,
        currentPath: String? = nil,
        validate: (String, Identity) -> Bool
    ) -> String? {
        lock.lock()
        let candidate = entries[bundleID]
        lock.unlock()
        guard let candidate else { return nil }

        // A reinstall may leave the old directory alive with the same inode.
        // A fresh daemon mapping takes precedence over that leftover directory.
        let valid = (currentPath == nil || candidate.path == currentPath)
            && validate(candidate.path, candidate.identity)

        lock.lock()
        defer { lock.unlock() }
        // A refresh or newer lookup can replace the entry during validation.
        // Neither return the old path nor evict that newer mapping in that case.
        guard entries[bundleID]?.token == candidate.token else { return nil }
        guard valid else {
            entries.removeValue(forKey: bundleID)
            if candidate.persistent { persistLocked() }
            return nil
        }
        return candidate.path
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        if let persistenceURL { try? FileManager.default.removeItem(at: persistenceURL) }
    }

    private func persistLocked() {
        guard let persistenceURL else { return }
        let persistedEntries = entries.compactMapValues { entry -> PersistedEntry? in
            guard entry.persistent else { return nil }
            return PersistedEntry(path: entry.path, identity: entry.identity)
        }
        guard let data = try? PropertyListEncoder().encode(
            PersistedStore(schemaVersion: 1, entries: persistedEntries)
        ) else { return }
        do {
            try FileManager.default.createDirectory(
                at: persistenceURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: persistenceURL, options: .atomic)
        } catch {
            // The process-local cache remains available if disk caching fails.
        }
    }
}
