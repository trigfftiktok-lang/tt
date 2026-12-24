import Foundation
import Security

public struct ATHLicenseResult: Decodable {
    public let ok: Bool
    public let error: String?
    public let status: String?
    public let expires: String?
    public let request_nonce: String?
    public let server_timestamp: Int?
    public let response_signature: String?
    public let package: String?
    public let key: String?
    public let device_id: String?
}

/// License verification is performed by the ATH ELITE Worker proxy.
/// No upstream package token or HMAC secret is shipped in the app bundle.
public final class ATHAPILicenseSDK {
    private let clockSkew: TimeInterval = 300
    public init() {}

    @discardableResult
    public func verify(licenseKey: String, completion: @escaping (Result<ATHLicenseResult, Error>) -> Void) -> URLSessionDataTask? {
        let deviceID = keychainDeviceID()
        guard let base = Bundle.main.object(forInfoDictionaryKey: "ATHMaintenanceAPIBaseURL") as? String,
              let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/license/verify") else {
            completion(.failure(ATHError.invalidRequest))
            return nil
        }

        let body: [String: Any] = [
            "key": licenseKey,
            "device_id": deviceID,
            "device_name": "iOS Device",
            "os_info": ProcessInfo.processInfo.operatingSystemVersionString,
            "dylibs": 0
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            completion(.failure(ATHError.invalidRequest))
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ATH-ELITE-iOS/1.0", forHTTPHeaderField: "X-ATH-Client")

        let task = URLSession.shared.dataTask(with: request) { data, response, transportError in
            if let transportError {
                return completion(.failure(ATHError.network(transportError.localizedDescription)))
            }
            guard let data,
                  let result = try? JSONDecoder().decode(ATHLicenseResult.self, from: data) else {
                return completion(.failure(ATHError.untrustedResponse))
            }
            if let code = result.error, !result.ok {
                return completion(.failure(ATHError.from(serverCode: code)))
            }
            guard result.ok, result.status != nil, result.expires != nil, result.device_id != nil else {
                return completion(.failure(ATHError.untrustedResponse))
            }
            if let serverTime = result.server_timestamp,
               abs(Date().timeIntervalSince1970 - Double(serverTime)) > self.clockSkew {
                return completion(.failure(ATHError.untrustedResponse))
            }
            if let http = response as? HTTPURLResponse, http.statusCode == 429 {
                return completion(.failure(ATHError.unavailable))
            }
            completion(.success(result))
        }
        task.resume()
        return task
    }

    private func keychainDeviceID() -> String {
        let service = "com.ath.elite.device"
        let account = "primary"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let value = String(data: data, encoding: .utf8) {
            return value
        }
        let value = UUID().uuidString
        SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8)
        ] as CFDictionary, nil)
        return value
    }
}

public enum ATHError: LocalizedError {
    case invalidRequest, untrustedResponse, keyExpired, keyDeleted, keyNotFound, unavailable
    case network(String)

    static func from(serverCode: String) -> ATHError {
        switch serverCode {
        case "key_expired": return .keyExpired
        case "key_deleted", "key_revoked": return .keyDeleted
        case "key_not_found": return .keyNotFound
        default: return .unavailable
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidRequest: return "Invalid verification request. Please try again."
        case .untrustedResponse: return "The server response could not be verified. Check the connection and try again."
        case .keyExpired: return "License expired — enter a valid access key."
        case .keyDeleted: return "This license key was deleted. Contact the key provider."
        case .keyNotFound: return "License key not found. Check the key and try again."
        case .unavailable: return "License verification is temporarily unavailable. Try again later."
        case .network(let detail): return "Network error: \(detail)"
        }
    }
}
