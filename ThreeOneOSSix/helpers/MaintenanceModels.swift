import Foundation

enum MaintenanceJSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: MaintenanceJSONValue])
    case array([MaintenanceJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([String: MaintenanceJSONValue].self) { self = .object(value); return }
        if let value = try? container.decode([MaintenanceJSONValue].self) { self = .array(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
}

struct RemoteMaintenanceState: Codable, Equatable {
    var enabled: Bool
    var message: String
    var version: String?
}

struct RemoteFeatureButton: Codable, Identifiable, Equatable {
    var keyName: String
    var displayName: String
    var icon: String?
    var action: String
    var sortOrder: Int
    var hidden: Int

    var id: String { keyName }
    var isHidden: Bool { hidden != 0 }

    enum CodingKeys: String, CodingKey {
        case keyName = "key_name"
        case displayName = "display_name"
        case icon, action
        case sortOrder = "sort_order"
        case hidden
    }
}

struct MaintenanceCommand: Codable, Identifiable, Equatable {
    var id: String
    var type: String
    var payload: [String: MaintenanceJSONValue]
}

struct MaintenanceSyncResponse: Codable {
    var serverTime: String?
    var maintenance: RemoteMaintenanceState
    var buttons: [RemoteFeatureButton]
    var commands: [MaintenanceCommand]

    enum CodingKeys: String, CodingKey {
        case serverTime = "server_time"
        case maintenance, buttons, commands
    }
}

struct MaintenanceDeviceRegistration: Codable {
    var token: String
    var expiresAt: String
    var deviceID: String

    enum CodingKeys: String, CodingKey {
        case token
        case expiresAt = "expires_at"
        case deviceID = "device_id"
    }
}
