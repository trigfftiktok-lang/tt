import Foundation

/// The container-access backend selected for the running OS.
///
/// - `legacyContainer`: iOS 15 MHA-C2 container mode (no kernel exploit).
/// - `kernel`: iOS 17/18 kernel exploit chain (unchanged from 3105).
/// - `badQuery`: the original bad_query grant for iOS 26.0–26.6.1.
/// - `worseQuery`: worse_query sandbox escape for iOS 26.7+ and 27.x.
enum SandboxBackend: String {
    case legacyContainer
    case kernel
    case badQuery
    case worseQuery
    case airLift
    case unsupported

    var displayName: String {
        switch self {
        case .legacyContainer: return "mha_container"
        case .kernel: return "kernel"
        case .badQuery: return "bad_query"
        case .worseQuery: return "worse_query"
        case .airLift: return "AirLift (pairing)"
        case .unsupported: return "unsupported"
        }
    }
}

/// One place for every sandbox grant. Callers keep treating the return value as
/// an opaque `Int64` handle, so the rest of the app did not need to change.
enum SandboxAccess {
    private static let probeCacheLock = NSLock()
    private static let probeCacheTTL: TimeInterval = 30
    private static var probeCache: (value: Bool, at: Date)?
    private static var probeCacheGeneration: UInt64 = 0

    /// Last actual probe outcome only. Safe for UI readiness checks: this
    /// accessor never requests access, reads the filesystem or runs a probe.
    static var lastProbeResult: Bool? {
        probeCacheLock.lock()
        defer { probeCacheLock.unlock() }
        return probeCache?.value
    }

    static var backend: SandboxBackend {
        let v = AppInfo.versionTuple
        if ExploitSupportPolicy.supportsLegacyContainer(major: v.major, minor: v.minor, patch: v.patch) {
            return .legacyContainer
        }
        if ExploitSupportPolicy.supportsKernelExploit(major: v.major, minor: v.minor, patch: v.patch) {
            return .kernel
        }
        if ExploitSupportPolicy.supportsAirLift(major: v.major, minor: v.minor, patch: v.patch) {
            return .airLift
        }
        if ExploitSupportPolicy.supportsWorseQuery(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        ) ||
            ExploitSupportPolicy.isExperimental(major: v.major, minor: v.minor) {
            return .worseQuery
        }
        if ExploitSupportPolicy.supportsBadQuery(major: v.major, minor: v.minor, patch: v.patch) {
            return .badQuery
        }
        return .unsupported
    }

    static var appGroup: String? {
        worse_query_app_group()
    }

    static var hasAppGroup: Bool { appGroup != nil }

    static var needsWorseQuery: Bool { backend == .worseQuery }
    static var needsAirLift: Bool { backend == .airLift }
    static var hasDirectFileAccessBackend: Bool { backend != .airLift && backend != .unsupported }

    /// System Data and System Groups are only reachable through worse_query on
    /// iOS 27; iOS 26 (either backend) and the kernel path keep their old
    /// visibility rules.
    static var systemAreasReachable: Bool {
        switch backend {
        case .legacyContainer, .airLift:
            return false
        case .kernel, .badQuery:
            return true
        case .worseQuery:
            return AppInfo.versionTuple.major >= 27
        case .unsupported:
            return false
        }
    }

    /// True when the current backend can reach Shared/SystemGroup containers
    /// (MobileGestalt cache, ConfigurationProfiles → Supervised Mode, …).
    /// Only worse_query grants those on iOS 26.7+; the bad_query backend
    /// (iOS 26.0–26.6.1) covers app/daemon/group containers only, and the
    /// kernel backend reaches whatever the kernel permits but historically
    /// the 3105 lineage used it without SystemGroup writes.
    static var systemGroupWritable: Bool {
        // kernel (iOS 17/18) escapes the sandbox entirely and reaches system
        // groups; worse_query grants them on 26.7+/27. Only bad_query
        // (26.0-26.6.1) cannot.
        backend == .worseQuery || backend == .kernel
    }

    /// True when worse_query's App-Group technique is REQUIRED but the
    /// device cannot run it (e.g. iOS 26.0–26.6.1 on bad_query, or a
    /// missing App Group entitlement).
    static var systemGroupFeaturesUnavailable: Bool {
        !systemGroupWritable
    }

    /// System Groups' parent cannot be listed on 27.0.1; callers fall back to
    /// probing known container names.
    static var systemGroupParentListable: Bool {
        let v = AppInfo.versionTuple
        return !(v.major == 27 && v.minor == 0 && v.patch == 1)
    }

    /// Heals an interrupted Caches swap. Called once at launch.
    static func prepare() {
        guard backend == .worseQuery else { return }
        if !worse_query_recover() {
            log("sandbox: worse_query recovery skipped or needs attention")
        }
    }

    /// Run activation on a worker queue. worse_query verifies its actual
    /// App Group grant is writable; bad_query verifies its existing grant path.
    static func probe() -> Bool {
        probeCacheLock.lock()
        let generation = probeCacheGeneration
        probeCacheLock.unlock()
        let value = performProbe()
        probeCacheLock.lock()
        if generation == probeCacheGeneration { probeCache = (value, Date()) }
        probeCacheLock.unlock()
        return value
    }

    /// Worker-only activation check. Only actual probe outcomes are cached;
    /// token invalidation prevents an in-flight old probe repopulating it.
    static func probeCached() -> Bool {
        probeCacheLock.lock()
        if let cached = probeCache, Date().timeIntervalSince(cached.at) < probeCacheTTL {
            probeCacheLock.unlock()
            return cached.value
        }
        probeCacheLock.unlock()
        return probe()
    }

    private static func performProbe() -> Bool {
        switch backend {
        case .legacyContainer:
            return true
        case .kernel:
            return KernelExploit.hasKernelSandboxAccess()
        case .airLift:
            // AirLift readiness requires an explicit canary/readback, not the
            // presence of a pairing file. Never manufacture a local grant.
            return false
        case .badQuery:
            let handle = grant(path: ContainerStore.appDataRoot)
            if handle >= 0 {
                release(handle)
                return true
            }
            return false
        case .worseQuery:
            guard let group = appGroup,
                  let groupURL = FileManager.default.containerURL(
                    forSecurityApplicationGroupIdentifier: group
                  ) else {
                log("sandbox: no App Group entitlement — worse_query cannot run")
                SandboxDiagnostics.record(
                    code: -1, path: "", backend: "worse_query", appGroupMissing: true
                )
                return false
            }
            // Exercise the real query path on our own group container first;
            // the parent container root is not grantable on every iOS 26 build.
            let groupHandle = grant(path: groupURL.path, writable: true)
            if groupHandle >= 0 {
                release(groupHandle)
                return true
            }
            let handle = grant(path: ContainerStore.appDataRoot, writable: true)
            if handle >= 0 {
                release(handle)
                return true
            }
            log("sandbox: worse_query probe failed on the App Group and app-data root")
            return false
        case .unsupported:
            return false
        }
    }

    static func grant(path: String, writable: Bool = false) -> Int64 {
        let clean = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let selectedBackend = backend
        let handle: Int64
        switch selectedBackend {
        case .legacyContainer, .kernel, .airLift:
            return -1
        case .badQuery:
            var pathC = clean.utf8CString.map { Int8($0) }
            handle = bad_query(&pathC, true, nil, false)
        case .worseQuery:
            var pathC = clean.utf8CString.map { Int8($0) }
            handle = writable ? worse_query_grant_ex(&pathC, 1) : worse_query_grant(&pathC)
        case .unsupported:
            return -1
        }
        let missingGroup = selectedBackend == .worseQuery && !hasAppGroup
        SandboxDiagnostics.record(
            code: handle, path: clean, backend: selectedBackend.displayName,
            writable: writable, appGroupMissing: missingGroup
        )
        if handle < 0 {
            let reason = GrantRetry.failureKey(
                for: handle, backend: selectedBackend.displayName, appGroupMissing: missingGroup
            )
            log("sandbox: grant failed backend=\(selectedBackend.displayName) code=\(handle) writable=\(writable) reason=\(reason)")
        }
        return handle
    }

    static func invalidateWorseQueryCache() {
        guard backend == .worseQuery else { return }
        worse_query_forget_all()
        probeCacheLock.lock()
        probeCacheGeneration &+= 1
        probeCache = nil
        probeCacheLock.unlock()
        log("sandbox: worse_query token and activation cache invalidated")
    }

    /// For idempotent reads only. Existing MCM access is tried first; a real
    /// permission denial renews one worse_query grant and retries once.
    static func withReadGrant<T>(directory: String, body: () throws -> T) throws -> T {
        guard backend == .worseQuery else { return try body() }
#if os(iOS)
        return try GrantRetry.withReadRetry(
            directory: directory,
            backend: SandboxBackend.worseQuery.displayName,
            appGroupMissing: { !hasAppGroup },
            grant: { grant(path: $0) },
            release: { release($0) },
            // A denial at one directory must not revoke another operation's
            // root grant. Renew only this normalized path; native leases keep
            // outstanding borrowers alive until their matching release.
            invalidate: {
                directory.withCString { worse_query_forget_path($0) }
            },
            body: body
        )
#else
        return try body()
#endif
    }

    static func release(_ handle: Int64) {
        guard handle >= 0 else { return }
        switch backend {
        case .legacyContainer, .kernel, .airLift:
            break
        case .badQuery:
            bad_query_release(handle)
        case .worseQuery:
            worse_query_release(handle)
        case .unsupported:
            break
        }
    }
}
