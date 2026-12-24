import Foundation

/// A bounded in-memory diagnostic ring. No raw paths or bundle/App Group
/// identifiers are retained, even when detailed logging is enabled: private
/// patches share this grant layer with ordinary file browsing.
enum SandboxDiagnostics {
    struct GrantRecord: Identifiable, Equatable {
        let id = UUID()
        let code: Int64
        let backend: String
        let scope: String
        let writable: Bool
        let appGroupMissing: Bool
        let at: Date
    }

    static let ringLimit = 50
    private static let lock = NSLock()
    private static var ring: [GrantRecord] = []

    static func record(
        code: Int64,
        path: String,
        backend: String,
        writable: Bool = false,
        appGroupMissing: Bool = false
    ) {
        let allowedBackends = ["mha_container", "kernel", "bad_query", "worse_query", "AirLift (pairing)", "unsupported"]
        let safeBackend = allowedBackends.contains(backend) ? backend : "other"
        let clean = path.hasPrefix("/var/") ? "/private" + path : path
        let scope: String
        if clean.hasPrefix("/private/var/mobile/Containers/Data/Application/") {
            scope = "application-data"
        } else if clean.hasPrefix("/private/var/mobile/Containers/Shared/AppGroup/") {
            scope = "app-group"
        } else if clean.hasPrefix("/private/var/containers/Shared/SystemGroup/") {
            scope = "system-group"
        } else {
            scope = "other"
        }
        let entry = GrantRecord(
            code: code, backend: safeBackend, scope: scope, writable: writable,
            appGroupMissing: appGroupMissing, at: Date()
        )
        lock.lock()
        ring.append(entry)
        if ring.count > ringLimit { ring.removeFirst(ring.count - ringLimit) }
        lock.unlock()
    }

    static var recentGrants: [GrantRecord] {
        lock.lock()
        defer { lock.unlock() }
        return ring
    }

    static var lastGrant: GrantRecord? { recentGrants.last }

    static func reset() {
        lock.lock()
        ring.removeAll()
        lock.unlock()
    }

    /// Standalone and safe to append to existing worker-produced reports.
    /// A successful token is a grant result, not proof a later write succeeded.
    static func exportText() -> String {
        let snapshot = recentGrants
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        var lines = ["5013 sandbox grant diagnostics (paths and identifiers redacted)"]
        for entry in snapshot {
            let outcome = entry.code >= 0 ? "granted" : GrantRetry.failureKey(
                for: entry.code, backend: entry.backend, appGroupMissing: entry.appGroupMissing
            )
            lines.append(
                "[\(formatter.string(from: entry.at))] backend=\(entry.backend) code=\(entry.code) "
                    + "scope=\(entry.scope) writable=\(entry.writable) result=\(outcome)"
            )
        }
        if snapshot.isEmpty { lines.append("(no grant results recorded)") }
        return lines.joined(separator: "\n")
    }
}
