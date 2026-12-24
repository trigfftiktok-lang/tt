import Foundation
import Darwin
import UIKit

// MARK: - Models

struct InstalledApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let containerPath: String
    let version: String
    let icon: UIImage?

    var id: String { bundleID }
    var displayName: String {
        AppDisplayNamePolicy.resolve(bundleID: bundleID, candidates: [name])
    }

    static func == (lhs: InstalledApp, rhs: InstalledApp) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct FileEntry: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: Date?
    let childCount: Int?

    var id: String { path }
    var sizeText: String {
        guard size >= 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    init(
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date? = nil,
        childCount: Int? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.childCount = childCount
    }

    func withDirectorySummary(_ summary: FileBrowserDirectorySummary?) -> FileEntry {
        FileEntry(
            name: name,
            path: path,
            isDirectory: isDirectory,
            size: summary?.byteCount ?? -2,
            modifiedAt: modifiedAt,
            childCount: summary?.childCount
        )
    }
}

// MARK: - Store

enum ContainerStore {
    static let appDataRoot = "/var/mobile/Containers/Data/Application"
    static let systemDataRoot = "/var/mobile/Containers/Data/System"
    private static var requiresSandboxGrant: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    }
    private static let applicationBundleRoots: [(path: String, nested: Bool)] = [
        ("/var/containers/Bundle/Application", true),
        ("/Applications", false),
        ("/System/Applications", false)
    ]
    static let researchAppIdentifiers = [
        "com.apple.mobilesafari", "com.apple.mobilenotes", "com.apple.Maps",
        "com.apple.facetime", "com.apple.iBooks", "com.apple.podcasts",
        "com.apple.PosterBoard", "com.apple.mobilemail", "com.apple.weather",
        "com.apple.camera", "com.apple.Health", "com.apple.Fitness",
        "com.apple.tips", "com.apple.Passbook", "com.apple.reminders",
        "com.apple.stocks", "com.apple.news", "com.apple.Home", "com.apple.tv",
        "com.apple.shortcuts", "com.apple.freeform", "com.apple.calculator",
        "com.apple.MobileSMS", "com.apple.InCallService", "com.apple.Preferences",
        "com.apple.springboard", "com.apple.Photos", "com.apple.AppStore",
        "com.apple.Music", "com.apple.Bridge", "com.apple.Clock",
        "com.apple.VoiceMemos", "com.apple.Translate", "com.apple.measure",
        "com.apple.compass", "com.apple.Magnifier", "com.apple.DocumentsApp"
    ]

    private static let resolvedPathCache: ContainerPathCache = {
        let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return ContainerPathCache(
            persistenceURL: base?.appendingPathComponent("5013", isDirectory: true)
                .appendingPathComponent("container-paths.plist")
        )
    }()

    // Persist successful identities across launches. Every reuse validates the
    // directory inode; an explicit app-list refresh clears both cache layers.
    private static func containerPathIdentity(_ path: String) -> ContainerPathCache.Identity? {
        guard isApplicationContainerPath(path) else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return ContainerPathCache.Identity(
            device: UInt64(truncatingIfNeeded: info.st_dev),
            inode: UInt64(info.st_ino)
        )
    }

    private static func rememberResolvedContainer(bundleID: String, path: String) {
        guard (try? PatchPathValidator.canonicalBundleIdentifier(bundleID)) == bundleID else { return }
        let canonical = ContainerDiscoveryMerger.canonicalPath(path)
        guard let identity = containerPathIdentity(canonical) else { return }
        resolvedPathCache.store(bundleID: bundleID, path: canonical, identity: identity)
    }

    /// Query live services before consulting persisted directory identities.
    /// The old UUID can remain on disk after uninstall and still pass stat().
    static func currentAppContainerPath(bundleID: String) -> String? {
        // The container daemon owns the live UUID association; a LaunchServices
        // proxy can briefly retain the previous installation's data URL.
        var error: NSString?
        if let path = MCMContainerPathForIdentifier(2, bundleID, false, &error),
           isApplicationContainerPath(path) {
            return ContainerDiscoveryMerger.canonicalPath(path)
        }
        if let path = appDataContainerPathForBundleID(bundleID),
           isApplicationContainerPath(path) {
            return ContainerDiscoveryMerger.canonicalPath(path)
        }
        return nil
    }

    /// Only positive removal evidence may prune a discovery hint. EACCES is
    /// an access problem, not proof the user's saved data no longer exists.
    static func isMissingContainer(at path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var info = stat()
        guard lstat(path, &info) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    static func resolveAppContainerPath(
        bundleID: String,
        prepareAccess: ((String) -> Void)? = nil
    ) -> String? {
        guard (try? PatchPathValidator.canonicalBundleIdentifier(bundleID)) == bundleID else {
            return nil
        }

        let currentPath = currentAppContainerPath(bundleID: bundleID)

        func readableIdentity(_ path: String) -> ContainerPathCache.Identity? {
            guard let identity = containerPathIdentity(path) else { return nil }
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard descriptor >= 0 else { return nil }
            defer { close(descriptor) }
            var opened = stat()
            guard fstat(descriptor, &opened) == 0,
                  UInt64(truncatingIfNeeded: opened.st_dev) == identity.device,
                  UInt64(opened.st_ino) == identity.inode else { return nil }
            return identity
        }

        func accessibleIdentity(_ path: String) -> ContainerPathCache.Identity? {
            if let identity = readableIdentity(path) { return identity }
            // A metadata/stat success is not proof the sandbox permits listing.
            // Try the app's MCM activation, then the selected token backend.
            var error: NSString?
            _ = MCMActivateContainerPath(2, bundleID, false, &error)
            if let identity = readableIdentity(path) { return identity }
            if let prepareAccess {
                prepareAccess(path)
                return readableIdentity(path)
            }
            let grant = grantContainerAccess(path)
            defer { if grant >= 0 { SandboxAccess.release(grant) } }
            return readableIdentity(path)
        }

        if let cached = resolvedPathCache.path(for: bundleID, currentPath: currentPath, validate: { path, identity in
            accessibleIdentity(path) == identity
        }) {
            log("patch: validated current container cache hit \(bundleID)")
            return cached
        }

        func cacheAndReturn(_ path: String) -> String? {
            let canonical = ContainerDiscoveryMerger.canonicalPath(path)
            guard isApplicationContainerPath(canonical),
                  let identity = accessibleIdentity(canonical) else { return nil }
            resolvedPathCache.store(
                bundleID: bundleID,
                path: canonical,
                identity: identity,
                persist: true
            )
            return canonical
        }

        if let currentPath {
            // Do not fall back to an older, readable UUID when the live
            // container exists but its grant is denied. Report access failure.
            return cacheAndReturn(currentPath)
        }

        let steps: [ContainerPathLookup.Step] = [
            .init(source: "targeted LaunchServices", lookup: {
                appDataContainerPathForBundleID(bundleID)
            }),
            .init(source: "compact catalog", lookup: {
                let matches = cachedLaunchServicesCatalog()?.entries.filter {
                    $0.kind == .application && $0.bundleID == bundleID
                } ?? []
                return matches.first { !isMissingContainer(at: $0.containerPath) }?.containerPath
                    ?? matches.first?.containerPath
            }),
            .init(source: "MHA-C2", lookup: {
                var error: NSString?
                return MCMActivateContainerPath(2, bundleID, false, &error)
            }),
            .init(source: "LaunchServices store", lookup: {
                launchServicesSnapshot()?.containerPath(forBundleID: bundleID)
            }),
            .init(source: "container index", lookup: {
                worse_query_identifier_paths()[bundleID]
            }),
            .init(source: "filesystem metadata", lookup: {
                resolveAppContainerPathByMetadataScan(bundleID: bundleID)
            })
        ]
        guard let match = ContainerPathLookup.resolve(steps, validate: cacheAndReturn) else { return nil }
        log("patch: \(match.source) resolved \(bundleID)")
        return match.path
    }

    static func resolveAppContainerPathByMetadataScan(bundleID: String) -> String? {
        if KernelExploit.requiresSandboxEscape, !KernelExploit.hasSandboxAccess() {
            log("patch: metadata scan skipped — sandbox access not active")
            return nil
        }
        let dirs = enumerateDirectoriesWithTraversalGrant(path: appDataRoot)
        guard !dirs.isEmpty else {
            log("patch: metadata scan unavailable — no containers enumerated")
            return nil
        }
        let indexPathToID = requiresSandboxGrant ? worse_query_path_identifiers() : [:]
        let snapshot = launchServicesSnapshot()
        var unmappedDirs: [String] = []
        // First pass: check authoritative index/snapshot mappings with zero
        // per-container sandbox grants. Skip containers already known to belong
        // to other apps so a miss does not stall granting 200+ directories.
        for dir in dirs {
            let canonical = ContainerDiscoveryMerger.canonicalPath(dir)
            guard isApplicationContainerPath(canonical),
                  !isMissingContainer(at: canonical) else { continue }
            let knownID = indexPathToID[canonicalLookupPath(canonical)]
                ?? snapshot?.bundleID(forContainerPath: canonical)
            if let knownID,
               ContainerBundleCandidateResolver.isValidBundleIdentifier(knownID),
               !knownID.hasPrefix("group."),
               !knownID.hasPrefix("systemgroup.") {
                if knownID == bundleID {
                    let handle = requiresSandboxGrant ? grantContainerAccess(canonical) : -1
                    defer { if handle >= 0 { SandboxAccess.release(handle) } }
                    rememberResolvedContainer(bundleID: knownID, path: canonical)
                    return canonical
                }
                continue
            }
            unmappedDirs.append(canonical)
        }

        // Second pass: probe only unmapped/newly created containers.
        var matchedPath: String?
        var seenBundleIDs = Set<String>()
        let fm = FileManager.default
        let expectedSavedState = "\(bundleID).savedState"
        let expectedPrefs = "\(bundleID).plist"
        for canonical in unmappedDirs {
            let handle = requiresSandboxGrant ? grantContainerAccess(canonical) : -1
            defer { if handle >= 0 { SandboxAccess.release(handle) } }
            if let metadata = readContainerMetadata(containerPath: canonical),
               !metadata.bundleID.isEmpty,
               seenBundleIDs.insert(metadata.bundleID).inserted {
                rememberResolvedContainer(bundleID: metadata.bundleID, path: canonical)
                if metadata.bundleID == bundleID {
                    matchedPath = canonical
                    break
                }
                continue
            }
            // On iOS 27.2+, the root-owned metadata plist is unreadable;
            // check direct saved-state / preference markers for the target.
            let libraryPath = (canonical as NSString).appendingPathComponent("Library")
            let savedStateMarker = ((libraryPath as NSString)
                .appendingPathComponent("Saved Application State") as NSString)
                .appendingPathComponent(expectedSavedState)
            let prefsMarker = ((libraryPath as NSString)
                .appendingPathComponent("Preferences") as NSString)
                .appendingPathComponent(expectedPrefs)
            if fm.fileExists(atPath: savedStateMarker) || fm.fileExists(atPath: prefsMarker) {
                rememberResolvedContainer(bundleID: bundleID, path: canonical)
                matchedPath = canonical
                break
            }
        }
        return matchedPath
    }

    // MARK: Primary — MobileInstallation / LSApplicationWorkspace

    static func installedAppsFromAPI(resolveContainers: Bool = true, includeUnresolved: Bool = false) -> [InstalledApp] {
        let raw = installedAppInfo() as? [String: [String: Any]] ?? [:]
        let snapshot = resolveContainers ? launchServicesSnapshot() : nil
        var apps: [InstalledApp] = []
        var missingContainer = 0
        for (bundleID, info) in raw {
            var containerPath = info["container"] as? String ?? ""
            // `containerURL` can be the bundle container, which is not app
            // data. Prefer the LaunchServices store's data-container path.
            if !containerPath.isEmpty && !isApplicationContainerPath(containerPath) {
                containerPath = ""
            }
            if containerPath.isEmpty,
               let mapped = snapshot?.containerPath(forBundleID: bundleID),
               isApplicationContainerPath(mapped) {
                containerPath = mapped
            }
            if containerPath.isEmpty && resolveContainers {
                var lookupError: NSString?
                if let resolved = MCMActivateContainerPath(2, bundleID, false, &lookupError),
                   isApplicationContainerPath(resolved) {
                    containerPath = resolved
                }
            }
            if containerPath.isEmpty { missingContainer += 1 }
            // Skip entries we cannot browse — empty path is dropped by mergers anyway.
            guard !containerPath.isEmpty || includeUnresolved else { continue }
            if !containerPath.isEmpty { rememberResolvedContainer(bundleID: bundleID, path: containerPath) }
            apps.append(InstalledApp(
                bundleID: bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [info["name"] as? String, snapshot?.displayName(forBundleID: bundleID)]
                ),
                containerPath: containerPath,
                version: info["version"] as? String ?? "",
                icon: info["icon"] as? UIImage
            ))
        }
        log("browser: LS/API apps=\(apps.count) raw=\(raw.count) missingContainer=\(missingContainer) launchServices=\(snapshot?.mappedContainerCount ?? 0)")
        return apps
    }

    static func applicationBundleMetadataCatalog() -> [String: ApplicationBundleMetadata] {
        var catalog: [String: ApplicationBundleMetadata] = [:]
        for root in applicationBundleRoots {
            for metadata in applicationBundleMetadata(at: root.path, nested: root.nested) {
                catalog[metadata.bundleID] = metadata
            }
        }
        log("browser: app-bundle metadata resolved \(catalog.count) names")
        return catalog
    }

    static func applyingBundleMetadata(
        to apps: [InstalledApp],
        catalog: [String: ApplicationBundleMetadata]
    ) -> [InstalledApp] {
        apps.map { app in
            guard let metadata = catalog[app.bundleID] else { return app }
            return InstalledApp(
                bundleID: app.bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: app.bundleID,
                    candidates: [metadata.displayName, app.name]
                ),
                containerPath: app.containerPath,
                version: app.version.isEmpty ? metadata.version : app.version,
                icon: app.icon
            )
        }
    }

    static func dynamicAppIdentifiers() -> [String] {
        var enumerationError: NSString?
        let identifiers = MCMEnumerateIdentifiersForClass(2, 1_024, &enumerationError)
        let enumerationDetail = enumerationError.map { String($0) } ?? "none"
        log("browser: MCM class-2 identifiers=\(identifiers.count) detail=\(enumerationDetail)")
        return identifiers
    }

    /// Activate class-2 containers for many bundle IDs concurrently. The MCM
    /// XPC round-trip (containermanagerd) is the dominant cost of a cold
    /// scan; a bounded concurrent pool (conservative cap 4 — the private
    /// framework's reentrancy is unverified, so keep parallelism modest)
    /// cuts wall-clock roughly 3-4x on a device with 150+ apps. Returns
    /// activation results keyed by bundle ID (failures map to nil) plus the
    /// containermanagerd error strings for the stage-2 failure logs.
    static func activateContainersParallel(
        _ identifiers: [String],
        maxConcurrent: Int = 4
    ) -> (paths: [String: String?], errors: [String: String]) {
        var results = [String: String?]()
        var errors = [String: String]()
        guard !identifiers.isEmpty else { return (results, errors) }
        let lock = NSLock()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, maxConcurrent)
        for bundleID in identifiers {
            queue.addOperation {
                var lookupError: NSString?
                let activatedPath = MCMActivateContainerPath(2, bundleID, false, &lookupError)
                if let activatedPath {
                    rememberResolvedContainer(bundleID: bundleID, path: activatedPath)
                }
                lock.lock()
                results[bundleID] = activatedPath
                if activatedPath == nil, let detail = lookupError as String?, !detail.isEmpty {
                    errors[bundleID] = detail
                }
                lock.unlock()
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return (results, errors)
    }

    static func installedAppsFromMCM(
        identifiers: [String]? = nil,
        bundleMetadata: [String: ApplicationBundleMetadata] = [:],
        knownApps: [String: InstalledApp] = [:]
    ) -> [InstalledApp] {
        let identifiers = identifiers ?? dynamicAppIdentifiers()
        let snapshot = launchServicesSnapshot()
        let indexPaths = requiresSandboxGrant ? worse_query_identifier_paths() : [:]

        // Stage 1 (parallel): activate every class-2 container. The XPC round
        // trips dominate; LSApplicationProxy lookups stay serial afterwards
        // because the private-framework query is not concurrency-safe.
        let activation = activateContainersParallel(identifiers)
        let activations = activation.paths

        // Stage 2 (serial): validate paths and assemble app records.
        var apps: [InstalledApp] = []
        for (index, bundleID) in identifiers.enumerated() {
            let activatedPath = activations[bundleID] ?? nil
            let containerPath = activatedPath.flatMap {
                isApplicationContainerPath($0) ? $0 : nil
            } ?? indexPaths[bundleID].flatMap {
                isApplicationContainerPath($0) ? $0 : nil
            } ?? snapshot?.containerPath(forBundleID: bundleID)
            guard let containerPath,
                  isApplicationContainerPath(containerPath) else {
                let detail = activation.errors[bundleID] ?? "no path"
                if index < 3 { log("mcm[\(index)]: \(bundleID) -> \(detail)") }
                continue
            }
            if index < 3 { log("mcm[\(index)]: \(bundleID) -> \(containerPath)") }

            if activatedPath == nil && requiresSandboxGrant {
                let handle = grantContainerAccess(containerPath)
                defer { if handle >= 0 { SandboxAccess.release(handle) } }
                rememberResolvedContainer(bundleID: bundleID, path: containerPath)
            } else {
                rememberResolvedContainer(bundleID: bundleID, path: containerPath)
            }
            let known = knownApps[bundleID]
            let rawInfo = known == nil ? (appInfoForBundleID(bundleID) as? [String: Any] ?? [:]) : [:]
            let metadata = bundleMetadata[bundleID]
            apps.append(InstalledApp(
                bundleID: bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [
                        known?.name,
                        metadata?.displayName,
                        rawInfo["name"] as? String,
                        snapshot?.displayName(forBundleID: bundleID),
                    ]
                ),
                containerPath: containerPath,
                version: known?.version ?? rawInfo["version"] as? String ?? metadata?.version ?? "",
                icon: known?.icon ?? rawInfo["icon"] as? UIImage
            ))
        }
        log("browser: MCM resolved \(apps.count)/\(identifiers.count) app paths")
        return apps
    }

    // MARK: LaunchServices store discovery

    static func installedAppsFromMHACandidates(
        identifiers: [String],
        bundleMetadata: [String: ApplicationBundleMetadata] = [:],
        progress: (([InstalledApp]) -> Void)? = nil
    ) -> [InstalledApp] {
        guard !identifiers.isEmpty else {
            log("browser: MHA catalog returned no bundle candidates")
            return []
        }

        let snapshot = launchServicesSnapshot()
        // Two-stage pass (same rationale as installedAppsFromMCM): parallel
        // MCM activation, then serial metadata assembly. Progress callbacks
        // fire per batch of 8 resolved apps as before.
        let activation = activateContainersParallel(identifiers)
        let activations = activation.paths
        var apps: [InstalledApp] = []
        for (index, bundleID) in identifiers.enumerated() {
            let activatedPath = activations[bundleID] ?? nil
            let containerPath = activatedPath.flatMap {
                isApplicationContainerPath($0) ? $0 : nil
            } ?? snapshot?.containerPath(forBundleID: bundleID)
            guard let containerPath,
                  isApplicationContainerPath(containerPath) else {
                if index < 3 {
                    let detail = activation.errors[bundleID]
                        ?? (activatedPath == nil ? "no path" : "invalid app-data path")
                    log("mha-candidate[\(index)]: \(bundleID) -> \(detail)")
                }
                continue
            }

            rememberResolvedContainer(bundleID: bundleID, path: containerPath)
            let rawInfo = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
            let metadata = bundleMetadata[bundleID]
            apps.append(InstalledApp(
                bundleID: bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [
                        metadata?.displayName,
                        rawInfo["name"] as? String,
                        snapshot?.displayName(forBundleID: bundleID),
                    ]
                ),
                containerPath: containerPath,
                version: rawInfo["version"] as? String ?? metadata?.version ?? "",
                icon: rawInfo["icon"] as? UIImage
            ))
            if apps.count <= 5 {
                log("browser: MHA-C2 resolved \(bundleID) -> \(containerPath)")
            }
            if apps.count.isMultiple(of: 8) {
                progress?(apps)
            }
        }

        progress?(apps)
        log("browser: MHA-C2 resolved \(apps.count)/\(identifiers.count) bundle candidates")
        return apps
    }

    private static func applicationBundleMetadata(
        at rootPath: String,
        nested: Bool
    ) -> [ApplicationBundleMetadata] {
        let handle = grantContainerAccess(rootPath)
        defer {
            if handle >= 0 { SandboxAccess.release(handle) }
        }

        let fileManager = FileManager.default
        guard let rootEntries = try? fileManager.contentsOfDirectory(atPath: rootPath) else {
            log("browser: app-bundle metadata unavailable root=\(rootPath) grant=\(handle)")
            return []
        }

        let bundlePaths: [String]
        if nested {
            bundlePaths = rootEntries.prefix(2_048).flatMap { entry -> [String] in
                guard UUID(uuidString: entry) != nil else { return [] }
                let containerPath = (rootPath as NSString).appendingPathComponent(entry)
                let children = (try? fileManager.contentsOfDirectory(atPath: containerPath)) ?? []
                return children.prefix(16).compactMap { child in
                    guard child.hasSuffix(".app") else { return nil }
                    return (containerPath as NSString).appendingPathComponent(child)
                }
            }
        } else {
            bundlePaths = rootEntries.prefix(2_048).compactMap { entry in
                guard entry.hasSuffix(".app") else { return nil }
                return (rootPath as NSString).appendingPathComponent(entry)
            }
        }

        return bundlePaths.compactMap { bundlePath in
            let infoPath = (bundlePath as NSString).appendingPathComponent("Info.plist")
            let infoSize = (try? fileManager.attributesOfItem(atPath: infoPath)[.size] as? NSNumber)?
                .int64Value ?? 0
            guard infoSize > 0, infoSize <= 2 * 1_024 * 1_024 else { return nil }
            guard let plistData = try? Data(contentsOf: URL(fileURLWithPath: infoPath)) else {
                return nil
            }
            return ApplicationBundleMetadataReader.metadata(
                from: plistData,
                localizedInfo: Bundle(path: bundlePath)?.localizedInfoDictionary
            )
        }
    }

    // MARK: LaunchServices store snapshot
    //
    // On iOS 27.2+ the container identifier xattr and the root-owned metadata
    // plist are no longer readable, and MCM cannot always pair a path with its
    // bundle id. lsd's CSStore keeps that pairing and lives in an Internal
    // Daemon container, so read it there first. The parser is a Swift port of
    // WQ Files' WQLaunchServices.m (GPL-3.0-or-later); see NOTICE.md.

    private struct LaunchServicesStoreCandidate {
        let url: URL
        let parentPath: String
        let modifiedAt: Date
        let size: Int
    }

    private static let launchServicesSnapshotLock = NSLock()
    private static let launchServicesCatalogLock = NSLock()
    private static var launchServicesSnapshotCache: (signature: String, snapshot: LaunchServicesSnapshot?)?
    private static var launchServicesActiveCandidate: LaunchServicesStoreCandidate?
    private static var launchServicesSnapshotMissAt: Date?
    private static let launchServicesSnapshotMissRetry: TimeInterval = 60 * 60

    private static let launchServicesStorePathKey = "browser.launchServicesStorePath"
    private static let launchServicesStoreMissKey = "browser.launchServicesStoreMissedAt"
    private static let launchServicesStoreMissRetry: TimeInterval = 24 * 60 * 60

    /// Drops the in-memory snapshot and the "store not found" backoff. Call
    /// when the user explicitly refreshes a screen.
    static func refreshLaunchServicesSnapshot(forgetStoreLocation: Bool = false) {
        // These locks can be held throughout filesystem discovery and parsing.
        // Refresh must never wait for them on the UI thread.
        dispatchPrecondition(condition: .notOnQueue(.main))
        resolvedPathCache.removeAll()
        worse_query_forget_identifier_maps()

        launchServicesSnapshotLock.lock()
        launchServicesSnapshotCache = nil
        launchServicesActiveCandidate = nil
        launchServicesSnapshotMissAt = nil
        launchServicesSnapshotLock.unlock()

        launchServicesCatalogLock.lock()
        // An explicit refresh must rebuild a partial catalog even when the
        // store signature has not changed. Keep its location for a cheap retry.
        ContainerCatalogCache.clear()
        if forgetStoreLocation {
            UserDefaults.standard.removeObject(forKey: launchServicesStorePathKey)
        }
        UserDefaults.standard.removeObject(forKey: launchServicesStoreMissKey)
        launchServicesCatalogLock.unlock()

        filesystemContainerCacheLock.lock()
        filesystemCacheGeneration &+= 1
        filesystemContainerCache = nil
        filesystemContainerCacheLock.unlock()
    }

    static func launchServicesSnapshot() -> LaunchServicesSnapshot? {
        launchServicesSnapshotLock.lock()
        defer { launchServicesSnapshotLock.unlock() }

        let now = Date()
        if launchServicesSnapshotCache == nil,
           let missAt = launchServicesSnapshotMissAt,
           now.timeIntervalSince(missAt) < launchServicesSnapshotMissRetry {
            return nil
        }
        if launchServicesSnapshotCache == nil,
           let missedAt = UserDefaults.standard.object(forKey: launchServicesStoreMissKey) as? Date,
           now.timeIntervalSince(missedAt) < launchServicesStoreMissRetry {
            return nil
        }

        let candidates = launchServicesStoreCandidates()
        guard let newest = candidates.max(by: { left, right in
            if left.modifiedAt != right.modifiedAt {
                return left.modifiedAt < right.modifiedAt
            }
            return left.size < right.size
        }) else {
            launchServicesSnapshotCache = nil
            launchServicesActiveCandidate = nil
            launchServicesSnapshotMissAt = now
            log("browser: LaunchServices store not found")
            return nil
        }
        launchServicesActiveCandidate = newest

        var signature = "\(newest.url.path)|\(newest.size)|\(newest.modifiedAt.timeIntervalSince1970)"
        if let cached = launchServicesSnapshotCache, cached.signature == signature {
            return cached.snapshot
        }

        let handle = requiresSandboxGrant ? grantContainerAccess(newest.parentPath) : -1
        defer {
            if handle >= 0 { SandboxAccess.release(handle) }
        }
        guard let read = readStableRegularFile(
            atPath: newest.url.path,
            maximumBytes: LaunchServicesStore.maximumStoreBytes
        ), read.data.count >= LaunchServicesStore.minimumStoreBytes else {
            log("browser: LaunchServices store read failed or changed \(newest.url.lastPathComponent)")
            // A concurrent lsd rewrite is transient, not a cached parse failure.
            launchServicesSnapshotCache = nil
            launchServicesActiveCandidate = nil
            return nil
        }
        let data = read.data
        let stableCandidate = LaunchServicesStoreCandidate(
            url: newest.url,
            parentPath: newest.parentPath,
            modifiedAt: modificationDate(read.status),
            size: data.count
        )
        launchServicesActiveCandidate = stableCandidate
        signature = "\(stableCandidate.url.path)|\(stableCandidate.size)|\(stableCandidate.modifiedAt.timeIntervalSince1970)"
        guard let snapshot = LaunchServicesStore.parse(data) else {
            log("browser: LaunchServices store parse failed \(newest.url.lastPathComponent) bytes=\(data.count)")
            launchServicesSnapshotCache = (signature, nil)
            return nil
        }

        launchServicesSnapshotCache = (signature, snapshot)
        launchServicesSnapshotMissAt = nil
        log("browser: LaunchServices layout=\(snapshot.layoutLabel) containers=\(snapshot.mappedContainerCount) names=\(snapshot.decodedNameCount) bytes=\(data.count)")
        return snapshot
    }

    private static func activeLaunchServicesStoreCandidate() -> LaunchServicesStoreCandidate? {
        launchServicesSnapshotLock.lock()
        defer { launchServicesSnapshotLock.unlock() }
        return launchServicesActiveCandidate
    }

    private static func modificationDate(_ status: stat) -> Date {
        Date(timeIntervalSince1970: Double(status.st_mtimespec.tv_sec)
            + Double(status.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// Bounded, nonmapped reads reject replacement, symlinks and concurrent
    /// rewrites before callers parse or cache bytes from private-service files.
    private static func readStableRegularFile(
        atPath path: String,
        maximumBytes: Int
    ) -> (data: Data, status: stat)? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0,
              (before.st_mode & S_IFMT) == S_IFREG,
              before.st_size >= 0, before.st_size <= Int64(maximumBytes) else { return nil }

        var data = Data()
        data.reserveCapacity(Int(before.st_size))
        do {
            while data.count <= maximumBytes {
                guard let chunk = try file.read(upToCount: min(65_536, maximumBytes + 1 - data.count)),
                      !chunk.isEmpty else { break }
                data.append(chunk)
            }
        } catch {
            return nil
        }
        guard data.count == Int(before.st_size), data.count <= maximumBytes else { return nil }

        func unchanged(_ current: stat) -> Bool {
            (current.st_mode & S_IFMT) == S_IFREG
                && current.st_dev == before.st_dev && current.st_ino == before.st_ino
                && current.st_size == before.st_size
                && current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec
                && current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
        }
        var after = stat()
        var pathStatus = stat()
        guard fstat(descriptor, &after) == 0, unchanged(after),
              lstat(path, &pathStatus) == 0, unchanged(pathStatus) else { return nil }
        return (data, before)
    }

    private static func launchServicesStoreCandidate(atPath path: String) -> LaunchServicesStoreCandidate? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0,
              (status.st_mode & S_IFMT) == S_IFREG,
              status.st_size >= Int64(LaunchServicesStore.minimumStoreBytes),
              status.st_size <= Int64(LaunchServicesStore.maximumStoreBytes),
              (try? file.read(upToCount: 4)) == Data([0x62, 0x64, 0x73, 0x6c]) else { return nil }
        return LaunchServicesStoreCandidate(
            url: URL(fileURLWithPath: path),
            parentPath: (path as NSString).deletingLastPathComponent,
            modifiedAt: modificationDate(status),
            size: Int(status.st_size)
        )
    }

    private static func rememberedLaunchServicesStoreCandidate(
        inspectSiblings: Bool = false
    ) -> LaunchServicesStoreCandidate? {
        guard let path = UserDefaults.standard.string(forKey: launchServicesStorePathKey) else {
            return nil
        }
        let directory = (path as NSString).deletingLastPathComponent
        let handle = inspectSiblings && requiresSandboxGrant ? grantContainerAccess(directory) : -1
        defer { if handle >= 0 { SandboxAccess.release(handle) } }
        var candidates = [LaunchServicesStoreCandidate]()
        if let remembered = launchServicesStoreCandidate(atPath: path) {
            candidates.append(remembered)
        }
        // Worker callers inspect only this known directory, never all daemon
        // containers. lsd can leave the old valid store beside a newer one.
        if inspectSiblings {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for name in names.sorted() where name.hasPrefix("com.apple.LaunchServices-")
                && name.hasSuffix(".csstore") {
                let sibling = (directory as NSString).appendingPathComponent(name)
                guard sibling != path, let candidate = launchServicesStoreCandidate(atPath: sibling) else { continue }
                candidates.append(candidate)
            }
        }
        guard let newest = candidates.max(by: { left, right in
            if left.modifiedAt != right.modifiedAt { return left.modifiedAt < right.modifiedAt }
            return left.size < right.size
        }) else {
            // A first-paint miss may just lack a grant. Keep the directory hint
            // so a worker can inspect its siblings before whole-device discovery.
            if inspectSiblings { UserDefaults.standard.removeObject(forKey: launchServicesStorePathKey) }
            return nil
        }
        if newest.url.path != path {
            UserDefaults.standard.set(newest.url.path, forKey: launchServicesStorePathKey)
            log("browser: LaunchServices newer sibling selected candidates=\(candidates.count)")
        }
        return newest
    }

    private static func launchServicesStoreCandidates() -> [LaunchServicesStoreCandidate] {
        if let remembered = rememberedLaunchServicesStoreCandidate(inspectSiblings: true) {
            return [remembered]
        }
        if let missedAt = UserDefaults.standard.object(forKey: launchServicesStoreMissKey) as? Date,
           Date().timeIntervalSince(missedAt) < launchServicesStoreMissRetry {
            return []
        }

        var candidates: [LaunchServicesStoreCandidate] = []
        var visited = Set<String>()

        // lsd's store lives under the Internal Daemon containers on iOS 27.
        // System containers and the legacy locations remain as fallbacks.
        // Container inspection runs concurrently: each probe is an
        // independent stat/read sequence and a device can carry dozens of
        // daemon containers, so the serial walk was a measurable chunk of
        // the cold scan.
        let inspectLock = NSLock()
        func inspectDirectoryConcurrent(_ rawPath: String) {
            let directory = canonicalLookupPath(rawPath)
            inspectLock.lock()
            guard visited.insert(directory).inserted else {
                inspectLock.unlock()
                return
            }
            inspectLock.unlock()

            // A root traversal grant is enough to enumerate the daemon
            // container; the per-container Caches path may need its own.
            let handle = requiresSandboxGrant ? grantContainerAccess(directory) : -1
            defer {
                if handle >= 0 { SandboxAccess.release(handle) }
            }

            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for name in names where name.hasPrefix("com.apple.LaunchServices-")
                && name.hasSuffix(".csstore") {
                let path = (directory as NSString).appendingPathComponent(name)
                guard let candidate = launchServicesStoreCandidate(atPath: path) else { continue }
                inspectLock.lock()
                candidates.append(candidate)
                inspectLock.unlock()
            }
        }

        let daemonRoots = [
            "/var/mobile/Containers/Data/InternalDaemon",
            systemDataRoot,
        ]
        for root in daemonRoots {
            let containers = enumerateDirectoriesWithTraversalGrant(path: root)
            let cachePaths = containers.map {
                ($0 as NSString).appendingPathComponent("Library/Caches")
            }
            DispatchQueue.concurrentPerform(iterations: cachePaths.count) { index in
                inspectDirectoryConcurrent(cachePaths[index])
            }
        }
        inspectDirectoryConcurrent("/var/db/lsd")
        inspectDirectoryConcurrent("/var/mobile/Library/Caches")

        if let best = candidates.max(by: { left, right in
            if left.modifiedAt != right.modifiedAt {
                return left.modifiedAt < right.modifiedAt
            }
            return left.size < right.size
        }) {
            UserDefaults.standard.set(best.url.path, forKey: launchServicesStorePathKey)
            UserDefaults.standard.removeObject(forKey: launchServicesStoreMissKey)
        } else {
            UserDefaults.standard.set(Date(), forKey: launchServicesStoreMissKey)
        }
        return candidates
    }

    /// Cache-only lookup used for the first paint. Never searches for the store,
    /// so it cannot block the main thread on a cold start.
    static func cachedLaunchServicesCatalog() -> ContainerCatalogSnapshot? {
        // Deliberately lock-free: this runs on the first paint and must never
        // wait for a background catalog rebuild. The cache file is written
        // atomically, and a missing/mid-write file simply returns nil.
        let started = CFAbsoluteTimeGetCurrent()
        guard let newest = rememberedLaunchServicesStoreCandidate() else { return nil }
        let signature = "\(newest.url.path)|\(newest.size)|\(newest.modifiedAt.timeIntervalSince1970)|\(AppInfo.osBuild)"
        let snapshot = ContainerCatalogCache.load(signature: signature)
        if let snapshot {
            log(
                "browser: catalog cache load entries=\(snapshot.entries.count) " +
                    "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - started))s"
            )
        }
        return snapshot
    }

    /// The instant path for App Data and the cleaner: build the list straight
    /// from lsd's database and reuse a compact on-disk catalog when the store
    /// has not changed. No filesystem enumeration is performed here.
    static func launchServicesCatalog() -> ContainerCatalogSnapshot? {
        launchServicesCatalogLock.lock()
        defer { launchServicesCatalogLock.unlock() }
        let started = CFAbsoluteTimeGetCurrent()

        // Fast path: a remembered store plus a matching compact cache needs
        // neither a store search nor an 18 MB parse.
        if let remembered = rememberedLaunchServicesStoreCandidate(inspectSiblings: true) {
            let signature = "\(remembered.url.path)|\(remembered.size)|\(remembered.modifiedAt.timeIntervalSince1970)|\(AppInfo.osBuild)"
            if let cached = ContainerCatalogCache.load(signature: signature) {
                log(
                    "browser: catalog cache hit entries=\(cached.entries.count) " +
                        "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - started))s"
                )
                return cached
            }
        }

        guard let snapshot = launchServicesSnapshot() else {
            log("browser: catalog unavailable — LaunchServices store not found")
            return nil
        }
        guard let newest = activeLaunchServicesStoreCandidate() else {
            log("browser: catalog unavailable — no active LaunchServices store")
            return nil
        }

        let signature = "\(newest.url.path)|\(newest.size)|\(newest.modifiedAt.timeIntervalSince1970)|\(AppInfo.osBuild)"
        if let cached = ContainerCatalogCache.load(signature: signature) {
            log(
                "browser: catalog cache hit entries=\(cached.entries.count) " +
                    "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - started))s"
            )
            return cached
        }

        let catalog = ContainerCatalogBuilder.build(
            from: snapshot,
            signature: signature,
            osBuild: AppInfo.osBuild
        )
        guard !catalog.entries.isEmpty else {
            log("browser: catalog empty — database mapped no app containers")
            return nil
        }
        do {
            try ContainerCatalogCache.save(catalog)
            log(
                "browser: catalog built entries=\(catalog.entries.count) " +
                    "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - started))s"
            )
        } catch {
            log("browser: catalog cache write failed error=\(error.localizedDescription)")
        }
        return catalog
    }

    /// App Data rows straight from the LaunchServices catalog. Version and
    /// icon are filled in later by the API/MCM passes.
    static func installedAppsFromCatalog(
        _ catalog: ContainerCatalogSnapshot? = nil,
        includeExtensions: Bool = false
    ) -> [InstalledApp] {
        guard let catalog = catalog ?? launchServicesCatalog() else { return [] }
        return apps(from: catalog, includeExtensions: includeExtensions)
    }

    static func installedAppsFromCachedCatalog(
        includeExtensions: Bool = false
    ) -> [InstalledApp] {
        guard let catalog = cachedLaunchServicesCatalog() else { return [] }
        return apps(from: catalog, includeExtensions: includeExtensions)
    }

    /// Supplements a partial compact catalog from paths in the already-read
    /// store. It never enumerates inodes or activates every installed app.
    static func catalogPathSupplement(excluding paths: [String]) -> [InstalledApp] {
        guard let snapshot = launchServicesSnapshot() else { return [] }
        let root = ContainerDiscoveryMerger.canonicalPath(appDataRoot)
        var seen = Set(paths.filter { !$0.isEmpty }.map {
            ContainerDiscoveryMerger.canonicalPath($0).uppercased()
        })
        let maximumCandidates = 4_096
        var checked = 0
        var rejected = 0
        var identified = 0
        var truncated = false
        var result: [InstalledApp] = []

        func validIdentifier(_ identifier: String) -> Bool {
            ContainerBundleCandidateResolver.isValidBundleIdentifier(identifier)
                && !identifier.hasPrefix("group.") && !identifier.hasPrefix("systemgroup.")
        }
        for rawPath in snapshot.containerPaths {
            let path = ContainerDiscoveryMerger.canonicalPath(rawPath)
            guard isApplicationContainerPath(path),
                  (path as NSString).deletingLastPathComponent == root,
                  seen.insert(path.uppercased()).inserted else { continue }
            guard checked < maximumCandidates else { truncated = true; break }
            checked += 1
            if isMissingContainer(at: path) {
                rejected += 1
                continue
            }
            let handle = grantContainerAccess(path)
            defer { if handle >= 0 { SandboxAccess.release(handle) } }
            var before = stat()
            guard lstat(path, &before) == 0, (before.st_mode & S_IFMT) == S_IFDIR else {
                rejected += 1
                continue
            }

            let identity: ContainerMetadata
            if let bundleID = snapshot.bundleID(forContainerPath: path), validIdentifier(bundleID) {
                identity = ContainerMetadata(
                    bundleID: bundleID,
                    displayName: snapshot.displayName(forBundleID: bundleID) ?? ""
                )
            } else if let read = readStableRegularFile(atPath: metadataPath(for: path), maximumBytes: 1_048_576),
                      let plist = try? PropertyListSerialization.propertyList(
                        from: read.data, options: [], format: nil
                      ) as? [String: Any],
                      let bundleID = plist["MCMMetadataIdentifier"] as? String,
                      validIdentifier(bundleID) {
                let info = plist["MCMMetadataInfo"] as? [String: Any]
                identity = ContainerMetadata(
                    bundleID: bundleID,
                    displayName: info?["CFBundleDisplayName"] as? String
                        ?? info?["CFBundleName"] as? String ?? ""
                )
            } else {
                // A raw UUID path is only a location hint, never a bundle-ID
                // association. Existing presentation policy makes it read-only.
                identity = ContainerIdentityResolver.fallbackIdentity(containerPath: path)
            }
            var after = stat()
            guard lstat(path, &after) == 0, (after.st_mode & S_IFMT) == S_IFDIR,
                  after.st_dev == before.st_dev, after.st_ino == before.st_ino else {
                rejected += 1
                continue
            }
            if UUID(uuidString: identity.bundleID) == nil {
                identified += 1
                rememberResolvedContainer(bundleID: identity.bundleID, path: path)
            }
            result.append(InstalledApp(
                bundleID: identity.bundleID,
                name: identity.displayName,
                containerPath: path,
                version: "",
                icon: nil
            ))
        }
        log(
            "browser: catalog path supplement checked=\(checked) identified=\(identified) "
                + "unknown=\(result.count - identified) rejected=\(rejected) truncated=\(truncated)"
        )
        return result
    }

    /// Additive-only discovery for newly installed or reinstalled apps whose
    /// data containers are not yet present in the LaunchServices catalog.
    /// Uses the live containermanager identifier index and a fast direct
    /// directory listing of `appDataRoot` (never an inode brute-force scan),
    /// and never removes or prunes any already-discovered apps.
    static func supplementNewAppContainers(
        excluding paths: [String],
        bundleMetadata: [String: ApplicationBundleMetadata] = [:],
        knownApps: [String: InstalledApp] = [:]
    ) -> [InstalledApp] {
        let root = ContainerDiscoveryMerger.canonicalPath(appDataRoot)
        var seenPaths = Set(paths.filter { !$0.isEmpty }.map {
            ContainerDiscoveryMerger.canonicalPath($0).uppercased()
        })
        let snapshot = launchServicesSnapshot()
        let indexIDToPath = requiresSandboxGrant ? worse_query_identifier_paths() : [:]
        let indexPathToID = requiresSandboxGrant ? worse_query_path_identifiers() : [:]
        var result: [InstalledApp] = []

        func validIdentifier(_ identifier: String) -> Bool {
            ContainerBundleCandidateResolver.isValidBundleIdentifier(identifier)
                && !identifier.hasPrefix("group.")
                && !identifier.hasPrefix("systemgroup.")
        }

        func makeIdentifiedApp(
            bundleID: String,
            path: String,
            metadataDisplayName: String? = nil
        ) -> InstalledApp {
            let known = knownApps[bundleID]
            let bundle = bundleMetadata[bundleID]
            let rawInfo = known == nil ? (appInfoForBundleID(bundleID) as? [String: Any] ?? [:]) : [:]
            return InstalledApp(
                bundleID: bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [
                        known?.name,
                        bundle?.displayName,
                        metadataDisplayName,
                        rawInfo["name"] as? String,
                        snapshot?.displayName(forBundleID: bundleID)
                    ]
                ),
                containerPath: path,
                version: known?.version ?? rawInfo["version"] as? String ?? bundle?.version ?? "",
                icon: known?.icon ?? rawInfo["icon"] as? UIImage
            )
        }

        // Pass 1: Live container-manager identifier index (catches newly
        // downloaded apps immediately before LaunchServices flushes .csstore).
        var fromIndex = 0
        for (bundleID, rawPath) in indexIDToPath {
            let path = ContainerDiscoveryMerger.canonicalPath(rawPath)
            guard validIdentifier(bundleID),
                  isApplicationContainerPath(path),
                  (path as NSString).deletingLastPathComponent == root,
                  seenPaths.insert(path.uppercased()).inserted else {
                continue
            }
            let handle = grantContainerAccess(path)
            defer { if handle >= 0 { SandboxAccess.release(handle) } }
            var info = stat()
            if lstat(path, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            } else if errno == ENOENT || errno == ENOTDIR {
                continue
            }
            rememberResolvedContainer(bundleID: bundleID, path: path)
            result.append(makeIdentifiedApp(bundleID: bundleID, path: path))
            fromIndex += 1
        }

        // Pass 2: Fast direct listing of `appDataRoot` (no inode walk) to pick
        // up any freshly created container directories missed by both .csstore
        // and the index.
        let rootHandle = requiresSandboxGrant ? grantContainerAccess(appDataRoot) : -1
        let rootEntries = (try? FileManager.default.contentsOfDirectory(atPath: appDataRoot)) ?? []
        if rootHandle >= 0 { SandboxAccess.release(rootHandle) }

        var fromDisk = 0
        var diskIdentified = 0
        for entry in rootEntries.prefix(4_096) {
            guard UUID(uuidString: entry) != nil else { continue }
            let path = ContainerDiscoveryMerger.canonicalPath(
                (appDataRoot as NSString).appendingPathComponent(entry)
            )
            guard isApplicationContainerPath(path),
                  seenPaths.insert(path.uppercased()).inserted else {
                continue
            }
            let handle = requiresSandboxGrant ? grantContainerAccess(path) : -1
            defer { if handle >= 0 { SandboxAccess.release(handle) } }
            var info = stat()
            if lstat(path, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            } else if errno == ENOENT || errno == ENOTDIR {
                continue
            }

            if let mappedID = indexPathToID[canonicalLookupPath(path)], validIdentifier(mappedID) {
                rememberResolvedContainer(bundleID: mappedID, path: path)
                result.append(makeIdentifiedApp(bundleID: mappedID, path: path))
                diskIdentified += 1
            } else if let mappedID = snapshot?.bundleID(forContainerPath: path), validIdentifier(mappedID) {
                rememberResolvedContainer(bundleID: mappedID, path: path)
                result.append(makeIdentifiedApp(bundleID: mappedID, path: path))
                diskIdentified += 1
            } else if let metadata = readContainerMetadata(containerPath: path),
                      validIdentifier(metadata.bundleID) {
                rememberResolvedContainer(bundleID: metadata.bundleID, path: path)
                result.append(makeIdentifiedApp(
                    bundleID: metadata.bundleID,
                    path: path,
                    metadataDisplayName: metadata.displayName
                ))
                diskIdentified += 1
            } else {
                let libraryPath = (path as NSString).appendingPathComponent("Library")
                let savedStates = (try? FileManager.default.contentsOfDirectory(
                    atPath: (libraryPath as NSString).appendingPathComponent("Saved Application State")
                )) ?? []
                let preferences = (try? FileManager.default.contentsOfDirectory(
                    atPath: (libraryPath as NSString).appendingPathComponent("Preferences")
                )) ?? []
                let candidates = ContainerBundleCandidateResolver.candidates(
                    savedStateNames: savedStates,
                    preferenceFileNames: preferences
                )
                let matchedCandidate = candidates.first {
                    validIdentifier($0) && (knownApps[$0] != nil || bundleMetadata[$0] != nil)
                } ?? ContainerBundleCandidateResolver.candidates(
                    savedStateNames: savedStates,
                    preferenceFileNames: []
                ).first { validIdentifier($0) }
                if let matchedCandidate {
                    rememberResolvedContainer(bundleID: matchedCandidate, path: path)
                    result.append(makeIdentifiedApp(bundleID: matchedCandidate, path: path))
                    diskIdentified += 1
                } else {
                    let fallback = ContainerIdentityResolver.fallbackIdentity(containerPath: path)
                    result.append(InstalledApp(
                        bundleID: fallback.bundleID,
                        name: fallback.displayName,
                        containerPath: path,
                        version: "",
                        icon: nil
                    ))
                }
            }
            fromDisk += 1
        }

        if fromIndex > 0 || fromDisk > 0 {
            log(
                "browser: new-app supplement index=\(fromIndex) disk=\(fromDisk) " +
                    "diskIdentified=\(diskIdentified)"
            )
        }
        return result
    }

    private static func apps(
        from catalog: ContainerCatalogSnapshot,
        includeExtensions: Bool
    ) -> [InstalledApp] {
        catalog.entries.compactMap { entry in
            if !includeExtensions, entry.kind != .application { return nil }
            return InstalledApp(
                bundleID: entry.bundleID,
                name: entry.displayName,
                containerPath: entry.containerPath,
                version: "",
                icon: nil
            )
        }
    }

    static func launchServicesStoreIdentifiers() -> [String] {
        var identifiers: [String] = []
        var seenIdentifiers = Set<String>()
        if let snapshot = launchServicesSnapshot(), !snapshot.containerBundleIDs.isEmpty {
            for bundleID in snapshot.containerBundleIDs.values where seenIdentifiers.insert(bundleID).inserted {
                guard ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID),
                      !bundleID.hasPrefix("group."),
                      !bundleID.hasPrefix("systemgroup.") else {
                    continue
                }
                identifiers.append(bundleID)
            }
            // The snapshot already gives us the path->id mapping. Re-reading
            // the same 18 MB store here cost several seconds on every tab
            // switch; only fall back to the raw store scan if the snapshot
            // produced nothing.
            if !identifiers.isEmpty {
                log(
                    "browser: LaunchServices identifiers=\(identifiers.count) " +
                        "layout=\(snapshot.layoutLabel) (snapshot)"
                )
                return identifiers
            }
        }

        var cachePaths: [String] = []
        var seenCachePaths = Set<String>()

        func addCachePath(_ rawPath: String) {
            let path = ContainerDiscoveryMerger.canonicalPath(rawPath)
            guard !path.isEmpty, seenCachePaths.insert(path).inserted else { return }
            cachePaths.append(path)
        }

        var leasedCachePaths = Set<String>()
        var serviceLookupError: NSString?
        if let servicePath = MCMActivateContainerPath(
            10,
            "com.apple.lsd",
            false,
            &serviceLookupError
        ) {
            let cachePath = (servicePath as NSString).appendingPathComponent("Library/Caches")
            addCachePath(cachePath)
            leasedCachePaths.insert(ContainerDiscoveryMerger.canonicalPath(cachePath))
        } else if requiresSandboxGrant {
            let detail = serviceLookupError.map { String($0) } ?? "no path"
            log("browser: MCM com.apple.lsd activation unavailable detail=\(detail)")
        }

        let systemDirectories = enumerateDirectoriesWithTraversalGrant(path: systemDataRoot)
        for directory in systemDirectories {
            // Attempt the raw metadata read even without a traversal grant:
            // it succeeds when the sandbox escape is active, which is the
            // only path left when MCM/bad_query grants are denied.
            guard readContainerMetadata(containerPath: directory)?.bundleID == "com.apple.lsd" else {
                continue
            }
            addCachePath((directory as NSString).appendingPathComponent("Library/Caches"))
        }

        // Older and Simulator layouts keep the same store outside the MCM
        // service-container layout. They are harmless fallbacks on device.
        addCachePath("/var/db/lsd")
        addCachePath("/var/mobile/Library/Caches")

        let maximumCandidateCount = 65_536

        for cachePath in cachePaths where identifiers.count < maximumCandidateCount {
            let hasLease = leasedCachePaths.contains(
                ContainerDiscoveryMerger.canonicalPath(cachePath)
            )
            let handle: Int64
            if hasLease || !requiresSandboxGrant {
                handle = -1
            } else {
                handle = grantContainerAccess(cachePath)
                if handle < 0 {
                    log("browser: LaunchServices traversal grant failed \(cachePath) -> \(handle)")
                    continue
                }
            }
            defer {
                if handle >= 0 { SandboxAccess.release(handle) }
            }

            let names = (try? FileManager.default.contentsOfDirectory(atPath: cachePath)) ?? []
            for name in names where identifiers.count < maximumCandidateCount {
                guard name.hasPrefix("com.apple.LaunchServices-"),
                      name.hasSuffix("-v2.csstore") else {
                    continue
                }
                let storePath = (cachePath as NSString).appendingPathComponent(name)
                guard let size = (try? FileManager.default.attributesOfItem(atPath: storePath)[.size]) as? NSNumber,
                      size.uint64Value > 0,
                      size.uint64Value <= 64 * 1_024 * 1_024,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: storePath), options: .mappedIfSafe) else {
                    continue
                }
                let remaining = maximumCandidateCount - identifiers.count
                let extracted = LaunchServicesCandidateExtractor.identifiers(from: data, limit: remaining)
                for identifier in extracted where seenIdentifiers.insert(identifier).inserted {
                    identifiers.append(identifier)
                }
                log("browser: LaunchServices store \(name) bytes=\(data.count) candidates=\(identifiers.count)")
            }
        }

        log("browser: LaunchServices store total candidates=\(identifiers.count)")
        return identifiers
    }

    /// Canonical form used by the container-manager identifier map, which
    /// spells the /var alias as /private/var.
    static func canonicalLookupPath(_ path: String) -> String {
        let clean = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        if clean == "/var" || clean.hasPrefix("/var/") {
            return "/private" + clean
        }
        return clean
    }

    static func isApplicationContainerPath(_ path: String) -> Bool {
        let canonicalRoot = ContainerDiscoveryMerger.canonicalPath(appDataRoot)
        let canonicalPath = ContainerDiscoveryMerger.canonicalPath(path)
        // A container is one UUID directly under the application root.
        // A UUID-named descendant is app content, not another container.
        guard (canonicalPath as NSString).deletingLastPathComponent == canonicalRoot else {
            return false
        }
        return UUID(uuidString: (canonicalPath as NSString).lastPathComponent) != nil
    }

    // MARK: Filesystem discovery

    static func enumerateDirectories(
        path: String,
        maxInode: Int64 = 2_000_000,
        token: ScanToken? = nil,
        progress: ((Int64, Int64) -> Void)? = nil
    ) -> [String] {
        let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard clean.hasPrefix("/") else { return [] }
        if token?.isCancelled == true { return [] }

        if let names = try? FileManager.default.contentsOfDirectory(atPath: clean) {
            return names.map { (clean as NSString).appendingPathComponent($0) }
        }

        // Same directory/inode fallback as 3106, with bounded parallel workers.
        // Sparse fsgetpath samples cannot prove a safe lower scan ceiling.
        let wantsPrivatePrefix = clean.hasPrefix("/private/")
        let leaked = Pathleak.list(
            directory: clean,
            maxInode: UInt64(max(1, maxInode)),
            token: token,
            progress: progress
        )
        // bad_query_list uses the same fsgetpath range; repeating it after an
        // empty result only doubles the scan and removes cancellation support.
        log("enumerate: pathleak for \(clean) -> \(leaked.count) entries")
        return wantsPrivatePrefix ? leaked.map { "/private" + $0 } : leaked
    }

    static func enumerateDirectoriesWithTraversalGrant(
        path: String,
        token: ScanToken? = nil,
        progress: ((Int64, Int64) -> Void)? = nil
    ) -> [String] {
        if !requiresSandboxGrant {
            return enumerateDirectories(path: path, token: token, progress: progress)
        }

        let handle = grantContainerAccess(path)
        defer { if handle >= 0 { SandboxAccess.release(handle) } }
        if handle < 0 {
            log("browser: root traversal grant failed \(path) -> \(handle)")
        }

        return enumerateDirectories(path: path, token: token, progress: progress)
    }

    static func readContainerMetadata(containerPath: String) -> ContainerMetadata? {
        let metadataPath = metadataPath(for: containerPath)

        var data: Data?
        if let fd = fopen(metadataPath, "r") {
            var buffer = [UInt8](repeating: 0, count: 65536)
            var bytes: [UInt8] = []
            while true {
                let n = fread(&buffer, 1, buffer.count, fd)
                if n <= 0 { break }
                bytes.append(contentsOf: buffer[0..<n])
            }
            fclose(fd)
            if !bytes.isEmpty { data = Data(bytes) }
        }
        if data == nil { data = try? Data(contentsOf: URL(fileURLWithPath: metadataPath)) }

        guard let validData = data,
              let plist = try? PropertyListSerialization.propertyList(from: validData, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        let bundleID = plist["MCMMetadataIdentifier"] as? String ?? ""
        var displayName = ""
        if let info = plist["MCMMetadataInfo"] as? [String: Any] {
            displayName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? ""
        }
        return ContainerMetadata(bundleID: bundleID, displayName: displayName)
    }

    static func metadataPath(for containerPath: String) -> String {
        (containerPath as NSString).appendingPathComponent(
            ".com.apple.mobile_container_manager.metadata.plist"
        )
    }

    static func grantContainerAccess(_ containerPath: String) -> Int64 {
        guard requiresSandboxGrant else { return -1 }
        return SandboxAccess.grant(path: containerPath)
    }

    private static let filesystemContainerCacheLock = NSLock()
    private static let filesystemDiscoveryLock = NSLock()
    private static var filesystemContainerCache: (timestamp: Date, apps: [InstalledApp])?
    private static var filesystemCacheGeneration: UInt64 = 0
    private static let filesystemContainerCacheTTL: TimeInterval = 10

    /// The Files tab and the Cleaner both need the same app list. Without a
    /// short cache, switching tabs re-runs the 6-13 second inode scan twice.
    static func containersFromFilesystem(
        refresh: Bool = false,
        token: ScanToken? = nil,
        progress: ((Int64, Int64) -> Void)? = nil
    ) -> [InstalledApp] {
        // Files and Cleaner can request discovery at the same time. Only one
        // expensive sweep runs; the second caller rechecks the completed cache.
        filesystemDiscoveryLock.lock()
        defer { filesystemDiscoveryLock.unlock() }
        if token?.isCancelled == true { return [] }
        filesystemContainerCacheLock.lock()
        let generation = filesystemCacheGeneration
        if !refresh,
           let cache = filesystemContainerCache,
           Date().timeIntervalSince(cache.timestamp) < filesystemContainerCacheTTL {
            let apps = cache.apps
            filesystemContainerCacheLock.unlock()
            log("browser: filesystem cache hit \(apps.count) containers")
            return apps
        }
        filesystemContainerCacheLock.unlock()

        let apps = discoverFilesystemContainers(token: token, progress: progress)
        if token?.isCancelled == true { return apps }
        filesystemContainerCacheLock.lock()
        if generation == filesystemCacheGeneration {
            filesystemContainerCache = apps.isEmpty ? nil : (Date(), apps)
        }
        filesystemContainerCacheLock.unlock()
        return apps
    }

    private static func discoverFilesystemContainers(
        token: ScanToken? = nil,
        progress: ((Int64, Int64) -> Void)? = nil
    ) -> [InstalledApp] {
        var dirs = enumerateDirectoriesWithTraversalGrant(
            path: appDataRoot,
            token: token,
            progress: progress
        )
        log("browser: filesystem root=\(appDataRoot) enumerated \(dirs.count) containers")
        if token?.isCancelled == true { return [] }

        let snapshot = launchServicesSnapshot()
        if let snapshot {
            let root = canonicalLookupPath(appDataRoot)
            var seen = Set(dirs.map { canonicalLookupPath($0) })
            var added = 0
            for path in snapshot.containerPaths where path.hasPrefix(root + "/") {
                let canonical = canonicalLookupPath(path)
                guard seen.insert(canonical).inserted,
                      FileManager.default.fileExists(atPath: path) else {
                    continue
                }
                dirs.append(path)
                added += 1
            }
            if added > 0 {
                log("browser: LaunchServices added \(added) containers missed by the scan")
            }
        }

        let apps = dirs.compactMap { dir -> InstalledApp? in
            let uuid = (dir as NSString).lastPathComponent
            guard UUID(uuidString: uuid) != nil else { return nil }
            var info = stat()
            if lstat(dir, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
            } else if errno == ENOENT || errno == ENOTDIR {
                // Inode enumeration can race with uninstall/removal.
                return nil
            }
            if let bundleID = snapshot?.bundleID(forContainerPath: dir),
               ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID),
               !bundleID.hasPrefix("systemgroup.") {
                return InstalledApp(
                    bundleID: bundleID,
                    name: snapshot?.displayName(forBundleID: bundleID) ?? "",
                    containerPath: dir,
                    version: "",
                    icon: nil
                )
            }
            let fallback = ContainerIdentityResolver.fallbackIdentity(containerPath: dir)
            return InstalledApp(
                bundleID: fallback.bundleID,
                name: fallback.displayName,
                containerPath: dir,
                version: "",
                icon: nil
            )
        }
        log("browser: filesystem accepted \(apps.count)/\(dirs.count) app containers")
        return apps
    }

    static func inferredApp(
        for fallback: InstalledApp,
        knownAppsByBundleID: [String: InstalledApp],
        launchServicesIdentifiers: Set<String>
    ) -> InstalledApp? {
        guard UUID(uuidString: fallback.bundleID) != nil else { return fallback }

        // LaunchServices is the strongest source on iOS 27.2+: it pairs the
        // container path with its bundle id directly, without MCM, the
        // identifier xattr, or the root-owned metadata plist.
        if let snapshot = launchServicesSnapshot(),
           let mappedID = snapshot.bundleID(forContainerPath: fallback.containerPath),
           ContainerBundleCandidateResolver.isValidBundleIdentifier(mappedID),
           !mappedID.hasPrefix("systemgroup.") {
            let info = appInfoForBundleID(mappedID) as? [String: Any] ?? [:]
            return InstalledApp(
                bundleID: mappedID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: mappedID,
                    candidates: [snapshot.displayName(forBundleID: mappedID), info["name"] as? String]
                ),
                containerPath: fallback.containerPath,
                version: info["version"] as? String ?? "",
                icon: info["icon"] as? UIImage
            )
        }

        // iOS 27.2: path → identifier from containermanager is the most
        // reliable source once the xattr and metadata plist are unavailable.
        if let mappedID = worse_query_path_identifiers()[canonicalLookupPath(fallback.containerPath)],
           ContainerBundleCandidateResolver.isValidBundleIdentifier(mappedID),
           !mappedID.hasPrefix("systemgroup.") {
            let info = appInfoForBundleID(mappedID) as? [String: Any] ?? [:]
            return InstalledApp(
                bundleID: mappedID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: mappedID,
                    candidates: [info["name"] as? String ?? ""]
                ),
                containerPath: fallback.containerPath,
                version: info["version"] as? String ?? "",
                icon: info["icon"] as? UIImage
            )
        }

        // Read the MCM metadata plist directly. With the sandbox escape
        // active the raw read succeeds even when every MCM/bad_query grant
        // is denied; without it the read simply fails and we fall through.
        if let metadata = readContainerMetadata(containerPath: fallback.containerPath) {
            let bundleID = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID),
               !bundleID.hasPrefix("systemgroup.") {
                let info = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
                let resolvedName = metadata.displayName.isEmpty
                    ? (info["name"] as? String ?? bundleID)
                    : metadata.displayName
                return InstalledApp(
                    bundleID: bundleID,
                    name: resolvedName,
                    containerPath: fallback.containerPath,
                    version: info["version"] as? String ?? "",
                    icon: info["icon"] as? UIImage
                )
            }
        }

        let handle = grantContainerAccess(fallback.containerPath)
        defer {
            if handle >= 0 { SandboxAccess.release(handle) }
        }

        if handle >= 0, let metadata = readContainerMetadata(containerPath: fallback.containerPath) {
            let bundleID = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID),
               !bundleID.hasPrefix("systemgroup.") {
                rememberResolvedContainer(bundleID: bundleID, path: fallback.containerPath)
                let known = knownAppsByBundleID[bundleID]
                let info = known == nil ? (appInfoForBundleID(bundleID) as? [String: Any] ?? [:]) : [:]
                let resolvedName = AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [known?.name, metadata.displayName, info["name"] as? String]
                )
                return InstalledApp(
                    bundleID: bundleID,
                    name: resolvedName,
                    containerPath: fallback.containerPath,
                    version: known?.version ?? info["version"] as? String ?? "",
                    icon: known?.icon ?? info["icon"] as? UIImage
                )
            }
        }

        let libraryPath = (fallback.containerPath as NSString).appendingPathComponent("Library")
        let savedStatePath = (libraryPath as NSString).appendingPathComponent("Saved Application State")
        let preferencesPath = (libraryPath as NSString).appendingPathComponent("Preferences")
        let savedStates = (try? FileManager.default.contentsOfDirectory(atPath: savedStatePath)) ?? []
        let preferences = (try? FileManager.default.contentsOfDirectory(atPath: preferencesPath)) ?? []
        let strongCandidates = ContainerBundleCandidateResolver.candidates(
            savedStateNames: savedStates,
            preferenceFileNames: []
        )
        let candidates = ContainerBundleCandidateResolver.candidates(
            savedStateNames: savedStates,
            preferenceFileNames: preferences
        )

        func resolvedApp(from candidates: [String], source: String) -> InstalledApp? {
            for bundleID in candidates {
                if let known = knownAppsByBundleID[bundleID] {
                    return InstalledApp(
                        bundleID: bundleID,
                        name: known.name,
                        containerPath: fallback.containerPath,
                        version: known.version,
                        icon: known.icon
                    )
                }

                let info = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
                guard info["found"] as? Bool == true else { continue }
                return InstalledApp(
                    bundleID: bundleID,
                    name: info["name"] as? String ?? bundleID,
                    containerPath: fallback.containerPath,
                    version: info["version"] as? String ?? "",
                    icon: info["icon"] as? UIImage
                )
            }

            guard let bundleID = ContainerBundleCandidateResolver.confirmedCandidate(
                candidates: candidates,
                launchServicesIdentifiers: launchServicesIdentifiers
            ) else {
                return nil
            }
            let uuid = (fallback.containerPath as NSString).lastPathComponent
            log("browser: content+LaunchServices confirmed \(uuid) -> \(bundleID) source=\(source)")
            return InstalledApp(
                bundleID: bundleID,
                name: bundleID,
                containerPath: fallback.containerPath,
                version: "",
                icon: nil
            )
        }

        if let app = resolvedApp(from: candidates, source: "state/preferences") {
            return app
        }
        if let bundleID = strongCandidates.first {
            return InstalledApp(
                bundleID: bundleID,
                name: bundleID,
                containerPath: fallback.containerPath,
                version: "",
                icon: nil
            )
        }

        let artifactPaths = [
            (libraryPath as NSString).appendingPathComponent("SplashBoard/Snapshots"),
            (libraryPath as NSString).appendingPathComponent("Caches/Snapshots"),
            (libraryPath as NSString).appendingPathComponent("Cookies"),
            (libraryPath as NSString).appendingPathComponent("WebKit")
        ]
        let artifactNames = artifactPaths.flatMap {
            (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? []
        }
        let artifactCandidates = ContainerBundleCandidateResolver.candidates(
            savedStateNames: [],
            preferenceFileNames: [],
            artifactNames: artifactNames
        )
        if let app = resolvedApp(from: artifactCandidates, source: "artifacts") {
            return app
        }

        let uuid = (fallback.containerPath as NSString).lastPathComponent
        let preview = (candidates + artifactCandidates).prefix(6).joined(separator: ",")
        log("browser: unresolved \(uuid) metadata=unavailable savedStates=\(savedStates.count) preferences=\(preferences.count) artifacts=\(artifactNames.count) candidates=[\(preview)]")
        return nil
    }

    static func inferUnidentifiedApps(
        in apps: [InstalledApp],
        knownApps: [InstalledApp],
        launchServicesIdentifiers: Set<String> = []
    ) -> [InstalledApp] {
        // A paths-only snapshot has no compact catalog. Protect its hints here
        // too, rather than relying on the caller's nonempty-catalog fast path.
        // Preference/state filenames must not turn an unpaired or conflicting
        // store path into a trusted application identity.
        let unverifiedStorePaths: Set<String>
        if let snapshot = launchServicesSnapshot() {
            unverifiedStorePaths = Set(snapshot.containerPaths.filter {
                snapshot.bundleID(forContainerPath: $0) == nil
            }.map { ContainerDiscoveryMerger.canonicalPath($0).uppercased() })
        } else {
            unverifiedStorePaths = []
        }
        let knownByBundleID = Dictionary(knownApps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        var inferredCount = 0
        let result = apps.enumerated().map { index, app -> InstalledApp in
            guard UUID(uuidString: app.bundleID) != nil,
                  !unverifiedStorePaths.contains(ContainerDiscoveryMerger.canonicalPath(app.containerPath).uppercased()),
                  let inferred = autoreleasepool(invoking: {
                      inferredApp(
                        for: app,
                        knownAppsByBundleID: knownByBundleID,
                        launchServicesIdentifiers: launchServicesIdentifiers
                      )
                  }) else {
                return app
            }
            inferredCount += 1
            if inferredCount <= 5 {
                log("browser: inferred \((app.containerPath as NSString).lastPathComponent) -> \(inferred.bundleID)")
            }
            return inferred
        }
        let unresolvedCount = result.filter { UUID(uuidString: $0.bundleID) != nil }.count
        log("browser: inferred identities for \(inferredCount)/\(apps.count) merged containers; unresolved=\(unresolvedCount)")
        return result
    }

    // MARK: File browsing

    static func canListDirectory(at path: String) -> Bool {
        guard let directory = opendir(path) else { return false }
        closedir(directory)
        return true
    }

    static func listFiles(at path: String) -> [FileEntry] {
        (try? listFilesChecked(at: path)) ?? []
    }

    static func listFilesChecked(at path: String) throws -> [FileEntry] {
        guard let dir = opendir(path) else {
            let code = errno
            log("listFiles: FAILED for \(path) errno=\(code)")
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        defer { closedir(dir) }

        let basePath = path.hasSuffix("/") ? path : path + "/"
        var entries: [FileEntry] = []
        entries.reserveCapacity(32)

        while true {
            errno = 0
            guard let entryPtr = readdir(dir) else {
                if errno != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                break
            }
            let nameLen = Int(entryPtr.pointee.d_namlen)
            guard nameLen > 0 else { continue }
            let isHiddenOrDot: Bool = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) { $0[0] == 46 }
            }
            if isHiddenOrDot { continue }

            let name: String = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) {
                    String(cString: $0)
                }
            }
            let full = basePath + name
            var st = stat()
            guard stat(full, &st) == 0 else {
                // read-directory permission does not imply permission to stat
                // each child. Preserve names instead of inventing an empty dir.
                entries.append(FileEntry(name: name, path: full,
                    isDirectory: entryPtr.pointee.d_type == UInt8(DT_DIR), size: -1))
                continue
            }

            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            let size: Int64 = isDir ? -1 : max(0, Int64(st.st_size))
            let modTime = TimeInterval(st.st_mtimespec.tv_sec)
                + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
            entries.append(
                FileEntry(
                    name: name,
                    path: full,
                    isDirectory: isDir,
                    size: size,
                    modifiedAt: Date(timeIntervalSince1970: modTime)
                )
            )
        }
        return entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func readTextFile(at path: String, limit: Int = 200_000) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return "Unable to read file."
        }
        let truncated = data.prefix(limit)
        if let text = String(data: truncated, encoding: .utf8) {
            return data.count > limit ? text + "\n… [truncated]" : text
        }
        if let text = String(data: truncated, encoding: .utf16) {
            return data.count > limit ? text + "\n… [truncated]" : text
        }
        return "Binary data (\(data.count) bytes) — not text."
    }
}
