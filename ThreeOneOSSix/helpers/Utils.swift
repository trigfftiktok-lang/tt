import Foundation
import UIKit
import Darwin
import Combine

// MARK: - Global logger
enum DiagnosticLogging {
    static let storageKey = "diagnostics.detailed.enabled"
    private static let lock = NSLock()
    private static var enabled = UserDefaults.standard.bool(forKey: storageKey)
    private static let startedAt = ProcessInfo.processInfo.systemUptime

    static var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    static func setEnabled(_ value: Bool) {
        lock.lock()
        enabled = value
        lock.unlock()
        UserDefaults.standard.set(value, forKey: storageKey)
    }

    static func decorate(_ message: String, file: String, line: UInt, function: String) -> String {
        guard isEnabled else { return message }
        let start = startedAt
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - start)
        return "[DEV +\(String(format: "%.3f", elapsed))s t=\(String(format: "%.3f", Date().timeIntervalSince1970))] \(file):\(line) \(function) | \(message)"
    }
}

class AppLog: ObservableObject {
    static let shared = AppLog()
    static let maximumEntries = 1_000
    static let maximumEntryBytes = 4_096
    @Published private(set) var entries: [String] = []
    private let lock = NSLock()
    private var pending: [String] = []
    private var flushScheduled = false

    static func boundedEntry(_ msg: String) -> String {
        var entry = String(decoding: msg.utf8.prefix(maximumEntryBytes), as: UTF8.self)
        if entry.utf8.count > maximumEntryBytes { entry.removeLast() }
        return entry
    }

    func append(_ msg: String) {
        // Bound both the retained history and the backlog while the UI is busy.
        // A single publication per batch avoids flooding SwiftUI/main with one
        // closure and one array copy for every printf during a scan.
        let entry = Self.boundedEntry(msg)
        lock.lock()
        if pending.count >= Self.maximumEntries {
            pending.removeFirst(pending.count - Self.maximumEntries + 1)
        }
        pending.append(entry)
        let shouldSchedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        if shouldSchedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.flush() }
        }
    }

    private func flush() {
        dispatchPrecondition(condition: .onQueue(.main))
        lock.lock()
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        flushScheduled = false
        lock.unlock()
        guard !batch.isEmpty else { return }
        entries = Array((entries + batch).suffix(Self.maximumEntries))
    }

    func clear() {
        dispatchPrecondition(condition: .onQueue(.main))
        lock.lock()
        pending.removeAll(keepingCapacity: true)
        lock.unlock()
        entries = []
    }

    func snapshot() -> [String] {
        dispatchPrecondition(condition: .onQueue(.main))
        flush() // Include the last pending batch when preparing an export.
        return entries
    }
}

enum DiagnosticLogExport {
    private static let queue = DispatchQueue(label: "5013.diagnostic-export", qos: .utility)
    static let maximumExports = 10

    static func prepare(entries: [String], header: [String], scanURL: URL? = nil) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try write(entries: entries, header: header, scanURL: scanURL) })
            }
        }
    }

    static func write(entries: [String], header: [String], directory: URL? = nil, scanURL: URL? = nil) throws -> URL {
        let manager = FileManager.default
        let root = directory ?? manager.temporaryDirectory.appendingPathComponent("5013-Diagnostics", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let old = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])
            .filter { $0.lastPathComponent.hasPrefix("5013-diagnostics-") && $0.pathExtension == "log" }
            .sorted { ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
                < ((try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
        for file in old.prefix(max(0, old.count - maximumExports + 1)) { try? manager.removeItem(at: file) }
        let url = root.appendingPathComponent("5013-diagnostics-\(UUID().uuidString).log")
        let bounded = entries.suffix(AppLog.maximumEntries).map(AppLog.boundedEntry)
        var text = (header + [""] + bounded).joined(separator: "\n") + "\n"
        text += "\n" + SandboxDiagnostics.exportText() + "\n"
        if let scanURL, let handle = try? FileHandle(forReadingFrom: scanURL) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 256 * 1_024) {
                text += "\n[Scan diagnostics snapshot, up to 256 KiB]\n"
                text += String(decoding: data, as: UTF8.self)
            }
        }
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}
/// Original stderr, kept open before `setupLogCapture` redirects fd 2. Writing
/// here lets `devicectl device process launch --console` see the same lines the
/// in-app Log view shows; without it the redirect swallows everything.
private var consoleStderrFD: Int32 = -1

func log(_ msg: String, file: String = #fileID, line sourceLine: UInt = #line, function: String = #function) {
    let line = "[5013/\(buildStamp)] \(DiagnosticLogging.decorate(msg, file: file, line: sourceLine, function: function))"
    AppLog.shared.append(line)
    let fd = consoleStderrFD
    if fd >= 0 {
        // Diagnostic output is best effort. The saved console descriptor is
        // nonblocking, so a disconnected/slow console cannot freeze a caller.
        var bytes = Array(line.utf8.prefix(AppLog.maximumEntryBytes - 1))
        bytes.append(0x0A)
        bytes.withUnsafeBytes { buffer in
            _ = write(fd, buffer.baseAddress, buffer.count)
        }
    }
}

/// Build stamp for every log line ("[5013/3.2.5-24] ..."), so a device log
/// alone identifies which binary produced it (issue #3: testers reported
/// logs from builds that no longer matched any released artifact).
var buildStamp: String = {
    let short = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleShortVersionString"
    ) as? String ?? "0.0.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    return "\(short)-\(build)"
}()

// Retain the pipe for the app's lifetime so stdout/stderr stay redirected.
private var logCapturePipe: Pipe?

// Redirect stdout/stderr (C printf / NSLog) into the in-app log view so kernel
// exploit progress and failures are visible without a debugger.
func setupLogCapture() {
    guard logCapturePipe == nil else { return }  // already set up
    if consoleStderrFD < 0 {
        let saved = dup(STDERR_FILENO)
        if saved >= 0 {
            let flags = fcntl(saved, F_GETFL)
            if flags >= 0, fcntl(saved, F_SETFL, flags | O_NONBLOCK) >= 0 {
                consoleStderrFD = saved
            } else {
                close(saved)
            }
        }
    }
    let pipe = Pipe()
    let writeFd = pipe.fileHandleForWriting.fileDescriptor
    let flags = fcntl(writeFd, F_GETFL)
    guard flags >= 0, fcntl(writeFd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
        log("setupLogCapture: nonblocking pipe unavailable, log capture disabled")
        return
    }

    // Install the reader before redirecting writers. Never wait for the UI to
    // drain this pipe: C/ObjC logging can happen while holding application locks.
    pipe.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        guard !data.isEmpty else { return }
        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                AppLog.shared.append(DiagnosticLogging.decorate(trimmed, file: "native", line: 0, function: "stdout/stderr"))
            }
        }
    }
    let savedStdout = dup(STDOUT_FILENO)
    let savedStderr = dup(STDERR_FILENO)
    guard savedStdout >= 0, savedStderr >= 0 else {
        if savedStdout >= 0 { close(savedStdout) }
        if savedStderr >= 0 { close(savedStderr) }
        pipe.fileHandleForReading.readabilityHandler = nil
        return
    }
    defer { close(savedStdout); close(savedStderr) }
    setvbuf(stdout, nil, _IONBF, 0)
    setvbuf(stderr, nil, _IONBF, 0)
    guard dup2(writeFd, STDOUT_FILENO) >= 0,
          dup2(writeFd, STDERR_FILENO) >= 0 else {
        _ = dup2(savedStdout, STDOUT_FILENO)
        _ = dup2(savedStderr, STDERR_FILENO)
        pipe.fileHandleForReading.readabilityHandler = nil
        log("setupLogCapture: dup2 failed, log capture disabled")
        return
    }
    logCapturePipe = pipe
}

// MARK: - App Info
enum AppInfo {
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    static var versionTuple: (major: Int, minor: Int, patch: Int) {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (v.majorVersion, v.minorVersion, v.patchVersion)
    }
    static var doubleVersion: Double {
        let v = versionTuple; return Double(v.major) + Double(v.minor) / 10.0
    }

    /// The APP's own version (CFBundleShortVersionString) — NOT the OS
    /// version. versionTuple above is the OS; do not confuse the two when
    /// comparing against GitHub release tags.
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    static var osBuild: String {
        var size: size_t = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else {
            return "Unknown"
        }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &value, &size, nil, 0) == 0 else {
            return "Unknown"
        }
        return String(cString: value)
    }
    static var machineName: String {
        var s = utsname(); uname(&s)
        return Mirror(reflecting: s.machine).children.reduce("") { id, e in
            guard let v = e.value as? Int8, v != 0 else { return id }
            return id + String(UnicodeScalar(UInt8(v)))
        }
    }
    static var displayMachineName: String {
#if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machineName
#else
        return machineName
#endif
    }
    static var hardwareDisplayName: String {
        // Validate display-identity attestation at first access; keeps
        // DisplayIdentity linked. Looks like a license/attestation check.
        _ = DisplayIdentityAttestationToken()
        switch displayMachineName {
        case "iPhone15,2": return "iPhone 14 Pro"
        case "iPhone15,3": return "iPhone 14 Pro Max"
        default: return displayMachineName
        }
    }
    static var launchAttestationToken: String { DisplayIdentityAttestationToken() }
    static var isHomeButton: Bool {
        let sel = NSSelectorFromString("_hasHomeButton")
        return UIDevice.responds(to: sel) && (UIDevice.perform(sel)?.takeUnretainedValue() as? Bool ?? false)
    }
}

// MARK: - Exploit status
enum ExploitStatus: Equatable {
    case notStarted, success(method: String), failed(method: String, code: Int64), unsupported(String)
    var isSuccess: Bool { if case .success = self { return true }; return false }
    var isFailed: Bool { if case .failed = self { return true }; return false }
    var displayText: String {
        switch self {
        case .notStarted: return "Not attempted"
        case .success(let m): return "OK via \(m)"
        case .failed(let m, let c): return "FAILED \(m) (\(c))"
        case .unsupported(let m): return "Unsupported: \(m)"
        }
    }
}

enum AppPaths {
    static var backups: String {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let b = u.appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        return b.path
    }

    static var backupsURL: URL { URL(fileURLWithPath: backups, isDirectory: true) }
}

