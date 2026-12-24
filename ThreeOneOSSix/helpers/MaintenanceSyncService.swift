import Foundation
import SwiftUI

@MainActor
final class MaintenanceSyncService: ObservableObject {
    @Published private(set) var maintenance = RemoteMaintenanceState(enabled: false, message: "", version: nil)
    @Published private(set) var buttons: [RemoteFeatureButton] = []
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var isSyncing = false
    @Published private(set) var stagedPackageName: String?

    private let session: URLSession
    private var pollTask: Task<Void, Never>?
    private var deviceToken: String?
    private var deviceTokenExpiry: Date?
    private let deviceID: String
    private let baseURL: URL
    private let fileManager = FileManager.default

    init(session: URLSession = .shared) {
        self.session = session
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "ATHMaintenanceDeviceID"), !saved.isEmpty {
            deviceID = saved
        } else {
            let value = UUID().uuidString.lowercased()
            defaults.set(value, forKey: "ATHMaintenanceDeviceID")
            deviceID = value
        }
        deviceToken = defaults.string(forKey: "ATHMaintenanceDeviceToken")
        if let expiry = defaults.object(forKey: "ATHMaintenanceDeviceTokenExpiry") as? Date { deviceTokenExpiry = expiry }
        let configured = (Bundle.main.object(forInfoDictionaryKey: "ATHMaintenanceAPIBaseURL") as? String) ?? ""
        baseURL = URL(string: configured.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) ?? URL(string: "https://invalid.local")!
    }

    var isConfigured: Bool { baseURL.host != "invalid.local" }
    var maintenanceSummary: String {
        maintenance.enabled ? (maintenance.message.isEmpty ? "Maintenance active" : maintenance.message) : "Online"
    }

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.syncNow()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func syncNow() async {
        guard isConfigured, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await ensureDeviceToken()
            var request = URLRequest(url: baseURL.appendingPathComponent("api/device/sync"))
            request.httpMethod = "POST"
            request.setValue("Bearer \(deviceToken ?? "")", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
            let (data, response) = try await session.data(for: request)
            try validate(response, data: data)
            let decoded = try JSONDecoder().decode(MaintenanceSyncResponse.self, from: data)
            maintenance = decoded.maintenance
            buttons = decoded.buttons.filter { !$0.isHidden }.sorted { $0.sortOrder < $1.sortOrder }
            lastSync = Date()
            lastError = nil
            for command in decoded.commands { await handle(command) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func ensureDeviceToken() async throws {
        if let deviceToken, let expiry = deviceTokenExpiry, expiry.timeIntervalSinceNow > 60, !deviceToken.isEmpty { return }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/device/register"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let body: [String: String] = [
            "device_id": deviceID,
            "device_name": AppInfo.displayMachineName,
            "app_version": appVersion,
            "platform": "iOS"
        ]
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        try validate(response, data: data)
        let registration = try JSONDecoder().decode(MaintenanceDeviceRegistration.self, from: data)
        deviceToken = registration.token
        deviceTokenExpiry = ISO8601DateFormatter().date(from: registration.expiresAt)
        UserDefaults.standard.set(registration.token, forKey: "ATHMaintenanceDeviceToken")
        if let deviceTokenExpiry { UserDefaults.standard.set(deviceTokenExpiry, forKey: "ATHMaintenanceDeviceTokenExpiry") }
    }

    private func handle(_ command: MaintenanceCommand) async {
        do {
            switch command.type {
            case "maintenance":
                if let value = command.payload["enabled"]?.boolValue { maintenance.enabled = value }
                if let value = command.payload["message"]?.stringValue { maintenance.message = value }
                if let value = command.payload["version"]?.stringValue { maintenance.version = value }
            case "refresh_config", "button_refresh":
                break
            case "patch_package", "restore_package":
                try await stagePackage(command)
            default:
                throw SyncError.unsupportedCommand(command.type)
            }
            try await acknowledge(command, status: "acked", message: command.type == "patch_package" || command.type == "restore_package" ? "Package staged in the mutable maintenance workspace." : "Applied")
        } catch {
            try? await acknowledge(command, status: "failed", message: error.localizedDescription)
        }
    }

    private func stagePackage(_ command: MaintenanceCommand) async throws {
        // A signed app bundle is read-only at runtime. This client deliberately stages
        // the package into Application Support and never claims to rewrite its own bundle.
        guard let fileID = command.payload["file_id"]?.stringValue else { throw SyncError.missingFileID }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/device/file/\(fileID)"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(deviceToken ?? "")", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try validate(response, data: data)
        let workspace = try maintenanceWorkspace()
        let backup = workspace.appendingPathComponent("backups", isDirectory: true)
        try fileManager.createDirectory(at: backup, withIntermediateDirectories: true)
        let name = command.payload["name"]?.stringValue ?? "package-\(fileID).bin"
        let safeName = name.replacingOccurrences(of: "/", with: "_")
        let destination = workspace.appendingPathComponent(safeName)
        if fileManager.fileExists(atPath: destination.path) {
            let previous = backup.appendingPathComponent("\(safeName).\(Int(Date().timeIntervalSince1970)).bak")
            try fileManager.copyItem(at: destination, to: previous)
        }
        try data.write(to: destination, options: .atomic)
        stagedPackageName = safeName
    }

    private func maintenanceWorkspace() throws -> URL {
        let root = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ATHMaintenance", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func acknowledge(_ command: MaintenanceCommand, status: String, message: String) async throws {
        guard let deviceToken else { return }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/device/ack"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(deviceToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["command_id": command.id, "status": status, "message": message])
        let (data, response) = try await session.data(for: request)
        try validate(response, data: data)
    }

    private func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw SyncError.server(message ?? "HTTP request failed")
        }
    }

    enum SyncError: LocalizedError {
        case server(String)
        case unsupportedCommand(String)
        case missingFileID
        var errorDescription: String? {
            switch self {
            case .server(let message): return message
            case .unsupportedCommand(let type): return "Unsupported maintenance command: \(type)"
            case .missingFileID: return "Package command did not include a file ID"
            }
        }
    }
}
