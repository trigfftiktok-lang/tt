import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Grant errors carry localization keys and numeric attribution, never private
/// bundle identifiers or paths. The code meanings apply only to worse_query.
enum GrantFailure: Error, LocalizedError, Equatable {
    case denied(code: Int64, backend: String, appGroupMissing: Bool)
    case readDenied(errno: Int32, backend: String, grantCode: Int64)

    var errorDescription: String? {
        switch self {
        case .denied(let code, let backend, let missing):
            return GrantRetry.failureKey(for: code, backend: backend, appGroupMissing: missing)
        case .readDenied:
            return "sandbox.error.read_denied"
        }
    }

    var diagnosticSummary: String {
        switch self {
        case .denied(let code, let backend, _):
            return "backend=\(backend) grant=\(code)"
        case .readDenied(let code, let backend, let grant):
            return "backend=\(backend) errno=\(code) grant=\(grant)"
        }
    }
}

enum GrantRetry {
    /// Follow a bounded underlying-error chain. Do not infer errno by parsing
    /// localized messages, arbitrary strings or unrelated error-domain codes.
    static func permissionErrno(of error: Error) -> Int32? {
        var current = error as NSError
        var seen = Set<ObjectIdentifier>()
        for _ in 0..<8 {
            guard seen.insert(ObjectIdentifier(current)).inserted else { break }
            if current.domain == NSPOSIXErrorDomain,
               current.code == Int(EPERM) || current.code == Int(EACCES) {
                return Int32(current.code)
            }
            if current.domain == NSCocoaErrorDomain,
               current.code == CocoaError.Code.fileReadNoPermission.rawValue
                || current.code == CocoaError.Code.fileWriteNoPermission.rawValue {
                return Int32(EACCES)
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        return nil
    }

    static func isPermissionDenied(_ error: Error) -> Bool {
        permissionErrno(of: error) != nil
    }

    static func failureKey(
        for code: Int64,
        backend: String,
        appGroupMissing: Bool = false
    ) -> String {
        guard backend == "worse_query" else { return "sandbox.error.grant_denied" }
        switch code {
        case -1:
            return appGroupMissing ? "sandbox.error.no_app_group" : "sandbox.error.grant_denied"
        case -2, -3: return "sandbox.error.query_api"
        case -4: return "sandbox.error.swap_failed"
        case -5, -6, -7: return "sandbox.error.token"
        case -8: return "sandbox.error.token_unopenable"
        case -9: return "sandbox.error.token_read_only"
        case -254: return "sandbox.error.lstat_denied"
        default: return "sandbox.error.grant_denied"
        }
    }

    /// Call only for an idempotent read. The caller may already hold a valid
    /// MCM grant, so first attempt the read without replacing that access. On
    /// EPERM/EACCES, invalidate once, retain one renewed grant across the read,
    /// and release it on every exit. All other errors propagate unchanged.
    static func withReadRetry<T>(
        directory: String,
        backend: String,
        appGroupMissing: () -> Bool = { false },
        grant: (String) -> Int64,
        release: (Int64) -> Void,
        invalidate: () -> Void,
        body: () throws -> T
    ) throws -> T {
        do {
            return try body()
        } catch {
            guard isPermissionDenied(error) else { throw error }
            invalidate()
            let handle = grant(directory)
            guard handle >= 0 else {
                throw GrantFailure.denied(
                    code: handle, backend: backend, appGroupMissing: appGroupMissing()
                )
            }
            defer { release(handle) }
            do {
                return try body()
            } catch {
                guard let code = permissionErrno(of: error) else { throw error }
                throw GrantFailure.readDenied(errno: code, backend: backend, grantCode: handle)
            }
        }
    }
}
