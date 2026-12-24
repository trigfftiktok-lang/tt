import Foundation
import Combine
import Darwin

/// AirLift operates over a paired device service. It never grants the host
/// local file access. Keep every native session and pairing mutation serialized.
@MainActor
final class AirLiftService: ObservableObject {
    enum TunnelState: Equatable {
        case unknown
        case checking
        case connected(interface: String, ip: String, lockdowndReachable: Bool)
        case vpnMissing
        case hostUnreachable(interface: String)

        var isReady: Bool {
            if case .connected(_, _, let reachable) = self { return reachable }
            return false
        }
    }

    static let shared = AirLiftService()
    static let defaultTargetHost = "10.7.0.1"
    private static let targetHostDefaultsKey = "airlift.target_host"
    private static let lockdowndPort: UInt16 = 62078

    @Published private(set) var isBusy = false
    @Published private(set) var hasPairing = false
    @Published private(set) var pairingFormat: AirLiftPolicy.PairingFormat?
    @Published private(set) var statusKey = "airlift.status.not_checked"
    @Published private(set) var errorMessage: String?
    @Published private(set) var tunnelState: TunnelState = .unknown
    @Published var targetHost: String {
        didSet {
            let trimmed = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                UserDefaults.standard.set(trimmed, forKey: Self.targetHostDefaultsKey)
            }
        }
    }

    private let queue = DispatchQueue(label: "5013.airlift", qos: .userInitiated)
    private let tunnelQueue = DispatchQueue(label: "5013.airlift.tunnel", qos: .userInitiated)

    var isConnected: Bool {
        statusKey == "airlift.status.ready" || statusKey == "airlift.status.sent"
    }

    var effectiveTargetHost: String {
        let trimmed = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isValidHost(trimmed) ? trimmed : Self.defaultTargetHost
    }

    /// True when this OS has no direct local sandbox backend and should surface
    /// AirLift pairing directly as the primary mode on Home (iOS 18.7.2–18.7.10,
    /// iOS 18.7.11+/18.8+, and iOS 26.7.3+/26.8+).
    static var usesAirLiftHomeMode: Bool {
        if SandboxAccess.needsAirLift { return true }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return ExploitSupportPolicy.supportsAirLiftFallback(
            major: os.majorVersion, minor: os.minorVersion, patch: os.patchVersion
        )
    }

    /// True on any iOS version where the AirLift AirTraffic transport can
    /// connect when a pairing file and LocalDevVPN/StosVPN are active
    /// (iOS 18.0–27.2, before Apple's iOS 27.2 beta 3 patch).
    static var canConnectOnCurrentOS: Bool {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return ExploitSupportPolicy.supportsAirLiftTransport(
            major: os.majorVersion, minor: os.minorVersion, patch: os.patchVersion
        )
    }

    private nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AirLift", isDirectory: true)
    }
    private nonisolated static var pairingURL: URL { root.appendingPathComponent("pairing.plist") }

    private nonisolated static func detectPairingFormat() -> AirLiftPolicy.PairingFormat? {
        guard let data = try? AirLiftPolicy.readPairing(at: pairingURL) else { return nil }
        return try? AirLiftPolicy.pairingFormat(data)
    }

    nonisolated static func isValidHost(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count < 120, !value.utf8.contains(0) else { return false }
        var addr4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 { return true }
        var addr6 = in6_addr()
        if value.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 { return true }
        return false
    }

    private init() {
        let savedHost = UserDefaults.standard.string(forKey: Self.targetHostDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        targetHost = (savedHost.flatMap { Self.isValidHost($0) ? $0 : nil }) ?? Self.defaultTargetHost
        hasPairing = FileManager.default.fileExists(atPath: Self.pairingURL.path)
        pairingFormat = hasPairing ? Self.detectPairingFormat() : nil
    }

    func resetTargetHost() {
        targetHost = Self.defaultTargetHost
        checkTunnel()
    }

    func checkTunnel() {
        let host = effectiveTargetHost
        tunnelState = .checking
        tunnelQueue.async {
            let state = Self.inspectTunnel(host: host)
            Task { @MainActor in
                self.tunnelState = state
            }
        }
    }

    func importPairing(at source: URL) {
        perform {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            var failure: Error?
            let coordinator = NSFileCoordinator()
            var coordinationError: NSError?
            coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinated in
                do {
                    let data = try AirLiftPolicy.readPairing(at: coordinated)
                    try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
                    try data.write(to: Self.pairingURL, options: [.atomic, .completeFileProtection])
                    var rootURL = Self.root
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try rootURL.setResourceValues(values)
                } catch { failure = error }
            }
            if let coordinationError { throw coordinationError }
            if let failure { throw failure }
            return "airlift.status.imported"
        }
    }

    func removePairing() {
        perform {
            if FileManager.default.fileExists(atPath: Self.pairingURL.path) {
                try FileManager.default.removeItem(at: Self.pairingURL)
            }
            return "airlift.status.not_checked"
        }
    }

    func probe() {
        let host = effectiveTargetHost
        perform {
            try Self.preflight(host: host)
            let tunnel = Self.inspectTunnel(host: host)
            Task { @MainActor in AirLiftService.shared.tunnelState = tunnel }
            switch tunnel {
            case .vpnMissing:
                throw Self.namedError("airlift.error.tunnel_missing")
            case .hostUnreachable:
                throw Self.namedError("airlift.error.lockdownd_unreachable")
            case .connected(_, _, let reachable) where !reachable:
                throw Self.namedError("airlift.error.lockdownd_unreachable")
            default:
                break
            }
            host.withCString { OS5013AirLiftSetHost($0) }
            var result: UnsafeMutablePointer<CChar>?
            var error: UnsafeMutablePointer<CChar>?
            defer { OS5013AirLiftFree(result); OS5013AirLiftFree(error) }
            let rc = OS5013AirLiftRun(Self.pairingURL.path, "/var/tmp", &result, &error)
            guard rc == 0, let result,
                  let data = String(cString: result).data(using: .utf8),
                  let record = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  record["exactBytesRecovered"] as? Bool == true,
                  record["cleanupComplete"] as? Bool == true else {
                throw Self.transportError(error, fallback: .probeFailed)
            }
            return "airlift.status.ready"
        }
    }

    /// Explicit, limited flat-directory transfer. Existing local transactional
    /// patch/backup/cleaner paths remain disabled on AirLift: this API cannot
    /// verify arbitrary existing contents or create their original backups.
    func writeDirectory(from source: URL, to target: String) {
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = effectiveTargetHost
        perform {
            try Self.preflight(host: host)
            let tunnel = Self.inspectTunnel(host: host)
            Task { @MainActor in AirLiftService.shared.tunnelState = tunnel }
            switch tunnel {
            case .vpnMissing:
                throw Self.namedError("airlift.error.tunnel_missing")
            case .hostUnreachable:
                throw Self.namedError("airlift.error.lockdownd_unreachable")
            case .connected(_, _, let reachable) where !reachable:
                throw Self.namedError("airlift.error.lockdownd_unreachable")
            default:
                break
            }
            let destination = try AirLiftPolicy.targetDirectory(trimmedTarget)
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("airlift-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            var accessError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &accessError) { coordinated in
                do { try Self.stageFiles(from: coordinated, to: staging) }
                catch { copyError = error }
            }
            if let accessError { throw accessError }
            if let copyError { throw copyError }
            host.withCString { OS5013AirLiftSetHost($0) }
            var error: UnsafeMutablePointer<CChar>?
            defer { OS5013AirLiftFree(error) }
            let rc = OS5013AirLiftWrite(Self.pairingURL.path, staging.path, destination, &error)
            guard rc == 0 else { throw Self.transportError(error, fallback: .sourceInvalid) }
            return "airlift.status.sent"
        }
    }

    private nonisolated static func stageFiles(from source: URL, to staging: URL) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys))
        guard !files.isEmpty, files.count <= AirLiftPolicy.maximumFiles else { throw AirLiftError.sourceInvalid }
        var total: Int64 = 0
        for file in files {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  !file.lastPathComponent.hasPrefix("."),
                  !file.lastPathComponent.contains("\\"),
                  !file.lastPathComponent.utf8.contains(0), let size = values.fileSize,
                  size >= 0, Int64(size) <= AirLiftPolicy.maximumPayloadBytes - total else {
                throw AirLiftError.sourceInvalid
            }
            // A changing provider file cannot make this allocate without bound.
            let remaining = Int(AirLiftPolicy.maximumPayloadBytes - total)
            let data: Data
            do { data = try AirLiftPolicy.readBounded(at: file, maximumBytes: remaining) }
            catch AirLiftError.pairingTooLarge { throw AirLiftError.sourceInvalid }
            guard data.count == size else { throw AirLiftError.sourceInvalid }
            total += Int64(data.count)
            try data.write(to: staging.appendingPathComponent(file.lastPathComponent), options: [.atomic, .completeFileProtection])
        }
    }

    private nonisolated static func preflight(host: String) throws {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard ExploitSupportPolicy.supportsAirLiftTransport(
            major: os.majorVersion, minor: os.minorVersion, patch: os.patchVersion
        ) else {
            throw AirLiftError.unavailable
        }
        guard isValidHost(host) else {
            throw Self.namedError("airlift.error.host_invalid")
        }
        guard FileManager.default.fileExists(atPath: pairingURL.path) else { throw AirLiftError.pairingMissing }
        _ = try AirLiftPolicy.readPairing(at: pairingURL)
        // Force-reference the token callback: Rust resolves it with dlsym and
        // dead stripping would otherwise break the native sync session.
        _ = ALGetGrappaToken
    }

    private nonisolated static func inspectTunnel(host: String) -> TunnelState {
        let tunnelInterface = activeTunnelInterface()
        let reachable = canConnectTCP(host: host, port: lockdowndPort, timeoutMs: 1_200)
        if let iface = tunnelInterface {
            if reachable {
                return .connected(interface: iface.name, ip: iface.ip, lockdowndReachable: true)
            }
            return .hostUnreachable(interface: iface.name)
        }
        if reachable {
            return .connected(interface: "loopback", ip: host, lockdowndReachable: true)
        }
        return .vpnMissing
    }

    private nonisolated static func activeTunnelInterface() -> (name: String, ip: String)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var fallback: (name: String, ip: String)?
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = current {
            defer { current = ptr.pointee.ifa_next }
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0,
                  let namePtr = ptr.pointee.ifa_name,
                  let addr = ptr.pointee.ifa_addr else { continue }
            let name = String(cString: namePtr)
            guard name.hasPrefix("utun") else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            guard inet_ntop(AF_INET, &sin, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: buffer)
            if ip.hasPrefix("10.7.") {
                return (name, ip)
            }
            if fallback == nil {
                fallback = (name, ip)
            }
        }
        return fallback
    }

    private nonisolated static func canConnectTCP(host: String, port: UInt16, timeoutMs: Int32) -> Bool {
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            sin.sin_port = port.bigEndian
            sin.sin_addr = addr4
            return nonBlockingConnect(fd: fd, timeoutMs: timeoutMs) {
                withUnsafePointer(to: &sin) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let fd = socket(AF_INET6, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sin6.sin6_family = sa_family_t(AF_INET6)
            sin6.sin6_port = port.bigEndian
            sin6.sin6_addr = addr6
            return nonBlockingConnect(fd: fd, timeoutMs: timeoutMs) {
                withUnsafePointer(to: &sin6) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
            }
        }

        return false
    }

    private nonisolated static func nonBlockingConnect(
        fd: Int32,
        timeoutMs: Int32,
        initiate: () -> Int32
    ) -> Bool {
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        let rc = initiate()
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, timeoutMs)
        guard ready > 0 else { return false }
        var soError: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &errLen) == 0 else { return false }
        return soError == 0
    }

    private nonisolated static func namedError(_ key: String) -> Error {
        NSError(domain: "AirLift", code: 2, userInfo: [NSLocalizedDescriptionKey: key])
    }

    private nonisolated static func transportError(_ pointer: UnsafeMutablePointer<CChar>?, fallback: AirLiftError) -> Error {
        // Surface the native reason in the UI; never write pairing records,
        // native JSON diagnostics or low-level Rust logs into app history.
        guard let pointer else { return fallback }
        let message = String(cString: pointer).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return fallback }
        return NSError(domain: "AirLift", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func perform(_ work: @escaping @Sendable () throws -> String) {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        statusKey = "airlift.status.running"
        queue.async {
            let outcome = Result { try work() }
            let hasPairing = FileManager.default.fileExists(atPath: Self.pairingURL.path)
            let detectedFormat = hasPairing ? Self.detectPairingFormat() : nil
            DispatchQueue.main.async {
                self.isBusy = false
                self.hasPairing = hasPairing
                self.pairingFormat = detectedFormat
                switch outcome {
                case .success(let key): self.statusKey = key
                case .failure(let error):
                    self.statusKey = "airlift.status.not_checked"
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
