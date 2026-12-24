import Combine
import Foundation

struct PatchDraftRequest: Identifiable {
    let id = UUID()
    let draft: PatchProjectDraft
}

enum PatchImportSource: Equatable {
    case file(URL)
    case remote(URL)
    case invalid
}

enum PatchImportRoute {
    static let urlScheme = "fivezeroonethree"
    static let legacyURLSchemes: Set<String> = ["threeoneossix", "threeoneosfive"]
    static let packageExtensions: Set<String> = ["5013", "3106", "3105"]
    private static let patchMagicHeaders = [
        Data("5013PATCH\0".utf8),
        Data("3105PATCH\0".utf8)
    ]

    static func resolve(_ incomingURL: URL) -> PatchImportSource {
        if incomingURL.isFileURL {
            if packageExtensions.contains(incomingURL.pathExtension.lowercased())
                || hasPatchMagicHeader(incomingURL) {
                return .file(incomingURL)
            }
            return .invalid
        }

        if validatedRemoteURL(incomingURL) != nil {
            return .remote(incomingURL)
        }

        let scheme = incomingURL.scheme?.lowercased() ?? ""
        guard scheme == urlScheme || legacyURLSchemes.contains(scheme),
              incomingURL.host?.lowercased() == "import",
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
              let rawRemoteURL = components.queryItems?.first(where: { $0.name == "url" })?.value,
              let remoteURL = URL(string: rawRemoteURL),
              validatedRemoteURL(remoteURL) != nil else {
            return .invalid
        }
        return .remote(remoteURL)
    }

    private static func hasPatchMagicHeader(_ url: URL) -> Bool {
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope { url.stopAccessingSecurityScopedResource() }
        }
        var matches = false
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: url,
            options: [],
            error: &coordinationError
        ) { coordinatedURL in
            guard let handle = try? FileHandle(forReadingFrom: coordinatedURL) else { return }
            defer { try? handle.close() }
            guard let header = try? handle.read(upToCount: patchMagicHeaders[0].count) else { return }
            matches = patchMagicHeaders.contains { $0 == header }
        }
        return coordinationError == nil && matches
    }

    static func validatedRemoteURL(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https",
              url.host != nil,
              url.user == nil,
              url.password == nil else {
            return nil
        }
        return url
    }
}

struct PatchImportRequest: Identifiable, Equatable {
    let id = UUID()
    let source: PatchImportSource
}

final class IncomingURLRouter: ObservableObject {
    struct Request: Identifiable {
        let id: UUID
        let url: URL
        private let preparation: SharedFilePreparation?
        private let inboxRoot: URL?

        init(url: URL, inboxRoot: URL? = nil, preparesFiles: Bool = true) {
            let requestID = UUID()
            id = requestID
            self.url = url
            self.inboxRoot = inboxRoot
            if url.isFileURL && preparesFiles {
                preparation = SharedFilePreparation(source: url, identifier: requestID, storageRoot: inboxRoot)
            } else { preparation = nil }
        }

        func preparedURL() async throws -> URL {
            if let preparation { return try await preparation.start().value }
            return url
        }

        func beginPreparation() { _ = preparation?.start() }

        func discardSnapshot() {
            guard let preparation else { return }
            Task {
                _ = try? await preparation.start().value
                ExternalDocumentInbox.discard(id: id, storageRoot: inboxRoot)
            }
        }
    }

    static let shared = IncomingURLRouter()

    @Published private(set) var currentRequest: Request?
    @Published private(set) var overflowID: UUID?
    private var queuedRequests: [Request] = []
    private var recentlyEnqueued: [String: Date] = [:]
    private let inboxRoot: URL?
    private let preparesFiles: Bool

    init(inboxRoot: URL? = nil, preparesFiles: Bool = true) {
        self.inboxRoot = inboxRoot
        self.preparesFiles = preparesFiles
    }

    func enqueue(_ url: URL, at now: Date = Date()) {
        recentlyEnqueued = recentlyEnqueued.filter { (0..<0.75).contains(now.timeIntervalSince($0.value)) }
        let key = url.isFileURL ? url.standardizedFileURL.absoluteString : url.absoluteString
        let pending = ([currentRequest].compactMap { $0 } + queuedRequests)
        guard !pending.contains(where: {
            ($0.url.isFileURL ? $0.url.standardizedFileURL.absoluteString : $0.url.absoluteString) == key
        }) else { return }
        guard recentlyEnqueued[key] == nil else { return }
        guard currentRequest == nil || queuedRequests.count < 16 else {
            overflowID = UUID()
            log("app: incoming URL queue full")
            return
        }
        recentlyEnqueued[key] = now

        let request = Request(url: url, inboxRoot: inboxRoot, preparesFiles: preparesFiles)
        if currentRequest == nil {
            request.beginPreparation()
            currentRequest = request
        } else if queuedRequests.count < 16 {
            queuedRequests.append(request)
        } else {
            log("app: incoming URL queue full; dropped URL")
        }
    }

    func finish(_ requestID: UUID) {
        guard currentRequest?.id == requestID else { return }
        currentRequest?.discardSnapshot()
        currentRequest = queuedRequests.isEmpty ? nil : queuedRequests.removeFirst()
        currentRequest?.beginPreparation()
    }
}

@MainActor
final class PatchDraftCoordinator: ObservableObject {
    enum SharedDestination: Equatable {
        case patches, configurations, backups, pairing
        case files(URL)
    }
    @Published var sharedDestination: SharedDestination?
    @Published private(set) var sharedNavigationID: UUID?
    @Published private(set) var sharedReceiptID: UUID?

    func prepareForSharedReceipt() { sharedReceiptID = UUID() }
    @Published var request: PatchDraftRequest?
    @Published var importRequest: PatchImportRequest?
    private var queuedImports: [PatchImportRequest] = []

    func present(_ draft: PatchProjectDraft) {
        request = PatchDraftRequest(draft: draft)
        showSharedDestination(.patches)
    }

    func clear() {
        request = nil
    }

    func presentImport(_ url: URL) {
        showSharedDestination(.patches)
        let source = PatchImportRoute.resolve(url)
        if let importRequest, sameImport(importRequest.source, source) { return }
        if queuedImports.contains(where: { sameImport($0.source, source) }) { return }

        let request = PatchImportRequest(source: source)
        if importRequest == nil {
            importRequest = request
        } else if queuedImports.count < 16 {
            queuedImports.append(request)
        } else {
            log("patch: external import queue full; dropped incoming share")
        }
    }

    func showSharedDestination(_ destination: SharedDestination) {
        sharedDestination = destination
        sharedNavigationID = UUID()
    }

    func clearImport() {
        importRequest = queuedImports.isEmpty ? nil : queuedImports.removeFirst()
    }

    private func sameImport(_ lhs: PatchImportSource, _ rhs: PatchImportSource) -> Bool {
        switch (lhs, rhs) {
        case (.file(let left), .file(let right)), (.remote(let left), .remote(let right)):
            return left.standardizedFileURL == right.standardizedFileURL
        case (.invalid, .invalid):
            return false
        default:
            return false
        }
    }
}
