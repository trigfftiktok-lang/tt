import Foundation

struct PatchStoreAlert: Identifiable {
    let id = UUID()
    let titleKey: String
    let messageKey: String
    var messageArgument: String?

    init(titleKey: String, messageKey: String, messageArgument: String? = nil) {
        self.titleKey = titleKey
        self.messageKey = messageKey
        self.messageArgument = messageArgument
    }

    func message(language: AppLanguage) -> String {
        if let messageArgument {
            return language.text(messageKey, messageArgument)
        }
        return language.text(messageKey)
    }
}

@MainActor
final class PatchProjectStore: ObservableObject {
    @Published private(set) var items: [PatchLibraryItem] = []
    @Published private(set) var isBusy = false
    @Published var passwordRequest: PatchPasswordRequest?
    @Published var alert: PatchStoreAlert?
    @Published var unlockErrorKey: String?

    private struct PendingUnlock {
        let data: Data
        let summary: PatchPackageSummary
        let existingURL: URL?
        let origin: PatchPackageOrigin?
        var sourceExtension: String? = nil
    }

    private var pendingUnlock: PendingUnlock?

    init() {
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let loadedItems = PatchProjectLibrary.load()
            await self?.finishInitialLoad(loadedItems)
        }
    }

    // A shared UI lease also prevents imports/edits during device transactions.
    func beginDeviceOperation() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    func finishDeviceOperation() {
        isBusy = false
    }

    func reload() {
        reloadInBackground()
    }

    func applyLoadedItems(_ loadedItems: [PatchLibraryItem]) {
        items = loadedItems
    }

    func reloadInBackground() {
        Task.detached(priority: .userInitiated) { [weak self] in
            let loadedItems = PatchProjectLibrary.load()
            await self?.applyLoadedItems(loadedItems)
        }
    }

    private func finishInitialLoad(_ loadedItems: [PatchLibraryItem]) {
        items = loadedItems
        isBusy = false
    }

    func create(project: PatchProject, password: String?) {
        runOperation(successMessageKey: "patch.created_message") {
            let encoded = try PatchPackageCodec.encodeNew(project: project, password: password)
            let summary = try PatchPackageCodec.inspect(encoded.data)
            let workspace = try PatchWorkspaceService.createWorkspace(for: project)
            var savedURL: URL?
            do {
                if summary.isPasswordProtected {
                    try PatchKeyStore.store(encoded.contentKey, for: summary)
                }
                savedURL = try PatchProjectLibrary.save(
                    data: encoded.data,
                    projectName: project.name
                )
                try PatchProjectLibrary.markAsAuthorCopy(packageID: project.id)
            } catch {
                try? FileManager.default.removeItem(at: workspace)
                if let savedURL {
                    try? FileManager.default.removeItem(at: savedURL)
                }
                try? PatchKeyStore.delete(for: summary)
                throw error
            }
        }
    }

    func update(project: PatchProject) {
        guard let item = items.first(where: { $0.id == project.id }),
              let contentKey = item.contentKey else {
            present(.invalidProject)
            return
        }
        runOperation(successMessageKey: "patch.updated_message") {
            let original = try PatchProjectLibrary.readPackage(at: item.packageURL)
            let updated = try PatchPackageCodec.update(
                original,
                project: project,
                contentKey: contentKey,
                schemaVersion: PatchProjectLibrary.outputSchemaVersion(for: item)
            )
            _ = try PatchProjectLibrary.save(
                data: updated,
                projectName: project.name,
                existingURL: item.packageURL
            )
        }
    }

    func importPackage(at sourceURL: URL) {
        guard !isBusy else {
            log("patch.import: file request deferred because store is busy extension=\(sourceURL.pathExtension)")
            return
        }
        isBusy = true
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        log("patch.import: reading shared file extension=\(sourceURL.pathExtension) scoped=\(hasAccess)")
        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if hasAccess { sourceURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try PatchProjectLibrary.readPackage(at: sourceURL)
                let summary = try PatchPackageCodec.inspect(data)
                log("patch.import: inspected schema=\(summary.schemaVersion) passwordProtected=\(summary.isPasswordProtected) bytes=\(data.count)")
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL,
                    sourceExtension: sourceURL.pathExtension
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    let loadedItems = PatchProjectLibrary.load()
                    await self?.finishOperation(
                        loadedItems: loadedItems,
                        successMessageKey: "patch.imported_message"
                    )
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.unsupportedFormat)
            }
        }
    }

    @discardableResult
    func importPackage(
        data: Data,
        password: String? = nil,
        origin: PatchPackageOrigin? = nil
    ) -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL,
                    password: password,
                    origin: origin
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    let loadedItems = PatchProjectLibrary.load()
                    await self?.finishOperation(
                        loadedItems: loadedItems,
                        successMessageKey: "patch.imported_message"
                    )
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.unsupportedFormat)
            }
        }
        return true
    }

    func presentImportError(_ error: PatchPackageError) {
        present(error)
    }

    func importPackage(from source: PatchImportSource) {
        switch source {
        case .file(let url):
            importPackage(at: url)
        case .remote(let url):
            importPackage(fromRemoteURL: url)
        case .invalid:
            present(.invalidImportLink)
        }
    }

    private func importPackage(fromRemoteURL remoteURL: URL) {
        guard !isBusy,
              PatchImportRoute.validatedRemoteURL(remoteURL) != nil else {
            if !isBusy { present(.invalidImportLink) }
            return
        }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 60
                configuration.timeoutIntervalForResource = 600
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }

                let (temporaryURL, response) = try await session.download(from: remoteURL)
                defer { try? FileManager.default.removeItem(at: temporaryURL) }
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode),
                      let finalURL = response.url,
                      PatchImportRoute.validatedRemoteURL(finalURL) != nil else {
                    throw PatchPackageError.remoteImportFailed
                }

                let data = try PatchProjectLibrary.readPackage(at: temporaryURL)
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    let loadedItems = PatchProjectLibrary.load()
                    await self?.finishOperation(
                        loadedItems: loadedItems,
                        successMessageKey: "patch.imported_message"
                    )
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.remoteImportFailed)
            }
        }
    }

    func requestUnlock(for item: PatchLibraryItem) {
        guard item.isLocked, !isBusy else { return }
        isBusy = true
        let packageURL = item.packageURL
        let summary = item.summary
        let origin = item.origin
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let data = try PatchProjectLibrary.readPackage(at: packageURL)
                await self?.finishPrepareUnlock(
                    data: data,
                    summary: summary,
                    existingURL: packageURL,
                    origin: origin,
                    sourceExtension: packageURL.pathExtension
                )
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.unsupportedFormat)
            }
        }
    }

    private func finishPrepareUnlock(
        data: Data,
        summary: PatchPackageSummary,
        existingURL: URL,
        origin: PatchPackageOrigin?,
        sourceExtension: String? = nil
    ) {
        pendingUnlock = PendingUnlock(
            data: data,
            summary: summary,
            existingURL: existingURL,
            origin: origin,
            sourceExtension: sourceExtension
        )
        passwordRequest = PatchPasswordRequest(
            summary: summary,
            origin: origin
        )
        isBusy = false
    }

    func unlock(password: String) {
        guard let pending = pendingUnlock, !isBusy else { return }
        isBusy = true
        unlockErrorKey = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let decoded = try PatchPackageCodec.decode(pending.data, password: password)
                let normalized = try PatchPackageCodec.normalizeImportedPackage(
                    pending.data,
                    summary: pending.summary,
                    decoded: decoded
                )
                try PatchKeyStore.store(normalized.decoded.contentKey, for: normalized.summary)
                do {
                    try PatchProjectLibrary.installImportedPackage(
                        data: normalized.data,
                        decoded: normalized.decoded,
                        summary: normalized.summary,
                        existingURL: pending.existingURL,
                        origin: pending.origin,
                        sourceExtension: pending.sourceExtension
                    )
                } catch {
                    try? PatchKeyStore.delete(for: normalized.summary)
                    throw error
                }
                let loadedItems = PatchProjectLibrary.load()
                await self?.finishUnlockOperation(loadedItems: loadedItems)
            } catch let error as PatchPackageError {
                await self?.failUnlock(error)
            } catch {
                await self?.failUnlock(.invalidPasswordOrCorruptedPackage)
            }
        }
    }

    func cancelUnlock() {
        clearPendingUnlock()
        isBusy = false
    }

    func clearUnlockError() {
        unlockErrorKey = nil
    }

    func delete(_ item: PatchLibraryItem) {
        guard !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try PatchProjectLibrary.delete(item)
                let loadedItems = PatchProjectLibrary.load()
                await self?.finishDelete(loadedItems: loadedItems)
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func finishUnlockOperation(loadedItems: [PatchLibraryItem]) {
        clearPendingUnlock()
        finishOperation(loadedItems: loadedItems, successMessageKey: "patch.unlocked_message")
    }

    private func finishDelete(loadedItems: [PatchLibraryItem]) {
        items = loadedItems
        isBusy = false
    }

    func synchronizeWorkspace(projectID: UUID, reportsSuccess: Bool = false) {
        guard let item = items.first(where: { $0.id == projectID }),
              item.summary.schemaVersion >= 2,
              !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                _ = try PatchProjectLibrary.synchronizeWorkspace(item: item)
                let loadedItems = PatchProjectLibrary.load()
                await self?.finishWorkspaceSynchronization(
                    loadedItems: loadedItems,
                    reportsSuccess: reportsSuccess
                )
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func finishWorkspaceSynchronization(
        loadedItems: [PatchLibraryItem],
        reportsSuccess: Bool
    ) {
        items = loadedItems
        isBusy = false
        if reportsSuccess {
            alert = PatchStoreAlert(
                titleKey: "common.done",
                messageKey: "patch.workspace_synced_message"
            )
        }
    }

    private func runOperation(
        successMessageKey: String,
        operation: @escaping () throws -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try operation()
                let loadedItems = PatchProjectLibrary.load()
                await self?.finishOperation(
                    loadedItems: loadedItems,
                    successMessageKey: successMessageKey
                )
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func requestPassword(pending: PendingUnlock) {
        pendingUnlock = pending
        passwordRequest = PatchPasswordRequest(
            summary: pending.summary,
            origin: pending.origin
        )
        isBusy = false
    }

    private func existingPackageURL(for packageID: UUID) -> URL? {
        items.first(where: { $0.id == packageID })?.packageURL
    }

    private nonisolated static func persistImportedPackage(
        data: Data,
        summary: PatchPackageSummary,
        existingURL: URL?,
        password: String? = nil,
        origin: PatchPackageOrigin? = nil,
        sourceExtension: String? = nil
    ) throws -> PendingUnlock? {
        if summary.isPasswordProtected {
            if let key = try PatchKeyStore.load(for: summary) {
                let decoded = try PatchPackageCodec.decode(data, contentKey: key)
                let normalized = try normalizeLegacyImport(
                    data: data,
                    summary: summary,
                    decoded: decoded
                )
                try PatchProjectLibrary.installImportedPackage(
                    data: normalized.data,
                    decoded: normalized.decoded,
                    summary: normalized.summary,
                    existingURL: existingURL,
                    origin: origin,
                    sourceExtension: sourceExtension
                )
                return nil
            }
            guard let password else {
                return PendingUnlock(
                    data: data,
                    summary: summary,
                    existingURL: existingURL,
                    origin: origin,
                    sourceExtension: sourceExtension
                )
            }
            let decoded = try PatchPackageCodec.decode(data, password: password)
            let normalized = try normalizeLegacyImport(
                data: data,
                summary: summary,
                decoded: decoded
            )
            try PatchKeyStore.store(normalized.decoded.contentKey, for: normalized.summary)
            do {
                try PatchProjectLibrary.installImportedPackage(
                    data: normalized.data,
                    decoded: normalized.decoded,
                    summary: normalized.summary,
                    existingURL: existingURL,
                    origin: origin,
                    sourceExtension: sourceExtension
                )
            } catch {
                try? PatchKeyStore.delete(for: normalized.summary)
                throw error
            }
            return nil
        }
        let decoded = try PatchPackageCodec.decode(data, password: nil)
        let normalized = try normalizeLegacyImport(
            data: data,
            summary: summary,
            decoded: decoded
        )
        try PatchProjectLibrary.installImportedPackage(
            data: normalized.data,
            decoded: normalized.decoded,
            summary: normalized.summary,
            existingURL: existingURL,
            origin: origin,
            sourceExtension: sourceExtension
        )
        return nil
    }

    private nonisolated static func normalizeLegacyImport(
        data: Data,
        summary: PatchPackageSummary,
        decoded: DecodedPatchPackage
    ) throws -> (data: Data, summary: PatchPackageSummary, decoded: DecodedPatchPackage) {
        try PatchPackageCodec.normalizeImportedPackage(data, summary: summary, decoded: decoded)
    }

    private func clearPendingUnlock() {
        pendingUnlock = nil
        passwordRequest = nil
        unlockErrorKey = nil
    }

    private func finishOperation(
        loadedItems: [PatchLibraryItem],
        successMessageKey: String
    ) {
        items = loadedItems
        isBusy = false
        alert = PatchStoreAlert(titleKey: "common.done", messageKey: successMessageKey)
    }

    private func failOperation(_ error: PatchPackageError) {
        isBusy = false
        present(error)
    }

    private func failUnlock(_ error: PatchPackageError) {
        isBusy = false
        // Keep the password sheet open so the user can retry.
        // Presenting an alert while dismissing the sheet swallows the message.
        if case .invalidPasswordOrCorruptedPackage = error {
            unlockErrorKey = "patch.error.wrong_password"
        } else {
            unlockErrorKey = error.localizationKey
        }
    }

    private func present(_ error: PatchPackageError) {
        alert = PatchStoreAlert(
            titleKey: "common.failed",
            messageKey: error.localizationKey,
            messageArgument: error.localizationArgument
        )
    }
}
