import Foundation
#if canImport(Darwin)
import Darwin
#endif

enum AirLiftError: String, LocalizedError {
    case pairingInvalid = "airlift.error.pairing"
    case pairingTooLarge = "airlift.error.size"
    case pairingMissing = "airlift.error.missing"
    case targetInvalid = "airlift.error.target"
    case sourceInvalid = "airlift.error.source"
    case probeFailed = "airlift.error.probe"
    case unavailable = "airlift.error.unavailable"
    var errorDescription: String? { rawValue }
}

/// Pure validation shared by the import UI, transport and regression tests.
enum AirLiftPolicy {
    static let maximumPairingBytes = 1_048_576
    static let maximumPayloadBytes: Int64 = 64 * 1_024 * 1_024
    static let maximumFiles = 64
    static let pairingExtensions = ["mobiledevicepairing", "mobilepair", "mobilepairing", "plist"]

    enum PairingFormat: String { case lockdown, remotePairing }

    static func pairingFormat(_ data: Data) throws -> PairingFormat {
        guard !data.isEmpty else { throw AirLiftError.pairingInvalid }
        guard data.count <= maximumPairingBytes else { throw AirLiftError.pairingTooLarge }
        guard let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AirLiftError.pairingInvalid
        }
        if let publicKey = dictionary["public_key"] as? Data, publicKey.count == 32,
           let privateKey = dictionary["private_key"] as? Data, privateKey.count == 32,
           let identifier = dictionary["identifier"] as? String, !identifier.isEmpty {
            return .remotePairing
        }
        let blobs = ["DeviceCertificate", "HostPrivateKey", "HostCertificate", "RootPrivateKey", "RootCertificate"]
        let strings = ["HostID", "SystemBUID", "WiFiMACAddress"]
        guard blobs.allSatisfy({ (dictionary[$0] as? Data)?.isEmpty == false }),
              strings.allSatisfy({ (dictionary[$0] as? String)?.isEmpty == false }) else {
            throw AirLiftError.pairingInvalid
        }
        return .lockdown
    }

    static func targetDirectory(_ value: String) throws -> String {
        let path = value.hasPrefix("/private/var/") ? String(value.dropFirst(8)) : value
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let inScope = ["/var/mobile/Documents", "/var/mobile/Library/Caches"]
            .contains(where: { path == $0 || path.hasPrefix($0 + "/") })
            || path.hasPrefix("/var/mobile/Containers/Data/Application/")
        guard !path.utf8.contains(0), !path.contains("\\"),
              !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              inScope else {
            throw AirLiftError.targetInvalid
        }
        return path
    }

    /// Uses bounded reads rather than allocating according to an untrusted size.
    static func readPairing(at url: URL) throws -> Data {
        let data = try readBounded(at: url, maximumBytes: maximumPairingBytes)
        _ = try pairingFormat(data)
        return data
    }

    static func readBounded(at url: URL, maximumBytes: Int) throws -> Data {
        guard maximumBytes >= 0 else { throw AirLiftError.sourceInvalid }
#if canImport(Darwin)
        // Avoid following a substituted symlink, and never block opening a FIFO
        // that replaced a provider's previously ordinary file.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
#else
        let handle = try FileHandle(forReadingFrom: url)
#endif
        defer { try? handle.close() }
#if canImport(Darwin)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw AirLiftError.sourceInvalid }
#endif
        var data = Data()
        while true {
            let remaining = maximumBytes - data.count
            let chunk = try handle.read(upToCount: min(65_536, remaining + 1)) ?? Data()
            if chunk.isEmpty { break }
            guard chunk.count <= remaining else { throw AirLiftError.pairingTooLarge }
            data.append(chunk)
        }
        return data
    }
}
