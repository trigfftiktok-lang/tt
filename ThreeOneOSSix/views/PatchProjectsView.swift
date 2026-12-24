import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Coalesces byte-copy callbacks before they reach SwiftUI. Large patches can
/// emit hundreds of callbacks; one main-actor update per callback makes the
/// detail screen redraw more often than the user can see.
private final class PatchProgressMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private let update: (PatchTransactionProgress) -> Void
    private var latest: PatchTransactionProgress?
    private var scheduled = false
    private var cancelled = false

    init(update: @escaping (PatchTransactionProgress) -> Void) {
        self.update = update
    }

    func submit(_ value: PatchTransactionProgress) {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        latest = value
        let shouldSchedule = !scheduled
        scheduled = true
        lock.unlock()

        guard shouldSchedule else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.flush()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        latest = nil
        lock.unlock()
    }

    private func flush() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        let value = latest
        latest = nil
        scheduled = false
        lock.unlock()

        if let value {
            update(value)
        }
    }
}

private enum PatchPackagePickerPolicy {
    // New exports use .5013; .3106 and .3105 stay importable so existing
    // patch repositories keep working.
    static let packageType = UTType(filenameExtension: "5013")
        ?? UTType(filenameExtension: "3106")
        ?? UTType(filenameExtension: "3105")
        ?? .data
    static let allowedContentTypes: [UTType] = {
        let specific = ["5013", "3106", "3105"].compactMap { UTType(filenameExtension: $0) }
        return specific.isEmpty ? [.data] : specific + [.data]
    }()
    static let copiesSelectedDocument = true
}

private enum WallpaperPackagePickerPolicy {
    static let packageType = UTType(filenameExtension: "tendies") ?? .data
    static let allowedContentTypes: [UTType] = [packageType, .data]
}

struct PatchProjectsView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var draftCoordinator: PatchDraftCoordinator
    @EnvironmentObject private var store: PatchProjectStore
    @State private var showCreate = false
    @State private var showImporter = false
    @State private var showWallpaperImporter = false
    @State private var searchText = ""
    @State private var wallpaperPackages: [WallpaperStagedPackage] = []
    @State private var wallpaperImportFeedback: WallpaperImportFeedback?
    @State private var wallpaperPendingDeletion: WallpaperStagedPackage?
    @State private var isImportingWallpapers = false
    @State private var showSimulatedWallpaperDetail = false
    @State private var simulatedWallpaperDetailGate = OneShotPresentationGate()
    let wrapsInNavigation: Bool
    let onOpenSettings: () -> Void
    let onOpenLogs: () -> Void

    private var filteredItems: [PatchLibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.items }
        return store.items.filter { item in
            if item.packageURL.lastPathComponent.localizedCaseInsensitiveContains(query) {
                return true
            }
            guard let project = item.project else { return false }
            if project.name.localizedCaseInsensitiveContains(query)
                || project.author.localizedCaseInsensitiveContains(query) {
                return true
            }
            guard item.canInspectContents else { return false }
            return project.allBundleIdentifiers.contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
                || project.directories.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                }
                || project.rules.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                        || $0.replacementFilename.localizedCaseInsensitiveContains(query)
                }
        }
    }

    private var filteredWallpaperPackages: [WallpaperStagedPackage] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return wallpaperPackages }
        return wallpaperPackages.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
        }
    }

    private var hasLocalContent: Bool {
        !store.items.isEmpty || !wallpaperPackages.isEmpty
    }

    private var hasSearchResults: Bool {
        !filteredItems.isEmpty || !filteredWallpaperPackages.isEmpty
    }

    init(
        wrapsInNavigation: Bool = true,
        onOpenSettings: @escaping () -> Void = {},
        onOpenLogs: @escaping () -> Void = {}
    ) {
        self.wrapsInNavigation = wrapsInNavigation
        self.onOpenSettings = onOpenSettings
        self.onOpenLogs = onOpenLogs
#if targetEnvironment(simulator)
        _showCreate = State(
            initialValue: ProcessInfo.processInfo.arguments.contains("--simulate-patch-editor")
        )
#endif
    }

    var body: some View {
        AppNavigationView(enabled: wrapsInNavigation) {
            VStack(spacing: 0) {
                AppSearchField(
                    text: $searchText,
                    prompt: language.text("installed.search"),
                    clearLabel: language.text("common.clear")
                )
                Rectangle()
                    .fill(theme.subtleDivider)
                    .frame(height: 0.7)
                List {
                    if !hasLocalContent && (store.isBusy || isImportingWallpapers) {
                        loadingState
                            .listRowSeparator(.hidden)
                    } else if !hasLocalContent {
                        emptyState
                            .listRowSeparator(.hidden)
                    } else if !hasSearchResults && !store.isBusy {
                        searchEmptyState
                            .listRowSeparator(.hidden)
                    } else {
                        if !filteredItems.isEmpty {
                            Section(language.text("patch.title")) {
                                ForEach(filteredItems) { item in
                                    itemRow(item)
                                }
                                .onDelete { offsets in
                                    offsets.map { filteredItems[$0] }.forEach(store.delete)
                                }
                            }
                        }
                        if !filteredWallpaperPackages.isEmpty {
                            Section(language.text("tab.wallpapers")) {
                                ForEach(filteredWallpaperPackages) { package in
                                    NavigationLink {
                                        InstalledWallpaperPackageDetailView(
                                            package: package,
                                            onApplied: reloadWallpaperPackages
                                        )
                                    } label: {
                                        wallpaperRow(package)
                                    }
                                    .swipeActions(
                                        edge: .trailing,
                                        allowsFullSwipe: false
                                    ) {
                                        Button(role: .destructive) {
                                            wallpaperPendingDeletion = package
                                        } label: {
                                            Label(
                                                language.text("common.delete"),
                                                systemImage: "trash"
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .appScrollContentBackgroundHidden()
                .background(theme.canvasBackground)
            }
            .background(theme.canvasBackground)
            .navigationTitle(language.text("tab.installed"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showCreate = true
                        } label: {
                            Label(language.text("patch.new"), systemImage: "doc.badge.plus")
                        }
                        Button {
                            showImporter = true
                        } label: {
                            Label(language.text("patch.import"), systemImage: "square.and.arrow.down")
                        }
                        Button {
                            showWallpaperImporter = true
                        } label: {
                            Label(
                                language.text("wallpaper.import"),
                                systemImage: "photo.badge.plus"
                            )
                        }
                    } label: {
                        if store.isBusy || isImportingWallpapers {
                            ProgressView()
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(store.isBusy || isImportingWallpapers)
                    .accessibilityLabel(language.text("patch.add"))
                }
                AppUtilityToolbar(
                    language: language,
                    onOpenSettings: onOpenSettings,
                    onOpenLogs: onOpenLogs
                )
            }
            .sheet(isPresented: $showImporter) {
                FileDocumentPicker(
                    allowedContentTypes: PatchPackagePickerPolicy.allowedContentTypes,
                    copiesSelectedDocument: PatchPackagePickerPolicy.copiesSelectedDocument,
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showImporter = false
                        if case .success(let urls) = result, let url = urls.first {
                            store.importPackage(at: url)
                        }
                    },
                    onCancel: {
                        showImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCreate) {
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false
                ) { project, password in
                    store.create(project: project, password: password)
                }
            }
            .sheet(item: $draftCoordinator.request) { request in
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false,
                    initialDraft: request.draft
                ) { project, password in
                    store.create(project: project, password: password)
                    draftCoordinator.clear()
                }
            }
            .sheet(isPresented: $showWallpaperImporter) {
                FileDocumentPicker(
                    allowedContentTypes: WallpaperPackagePickerPolicy.allowedContentTypes,
                    copiesSelectedDocument: true,
                    allowsMultipleSelection: true,
                    onSelection: { result in
                        showWallpaperImporter = false
                        if case .success(let urls) = result, !urls.isEmpty {
                            importWallpaperPackages(urls)
                        }
                    },
                    onCancel: {
                        showWallpaperImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .onChange(of: wallpaperImportFeedback?.id) { _ in
                guard let feedback = wallpaperImportFeedback else { return }
                wallpaperImportFeedback = nil
                let kind: AppNoticeKind
                if feedback.titleKey == "wallpaper.import_done_title" {
                    kind = .success
                } else if feedback.titleKey == "wallpaper.import_result_title" {
                    kind = .warning
                } else {
                    kind = .error
                }
                AppNoticeCenter.shared.show(
                    kind: kind,
                    title: language.text(feedback.titleKey),
                    message: feedback.message
                )
            }
            .alert(item: $wallpaperPendingDeletion) { package in
                Alert(
                    title: Text(language.text("wallpaper.delete_title")),
                    message: Text(language.text(
                        "wallpaper.delete_message",
                        package.displayName
                    )),
                    primaryButton: .destructive(
                        Text(language.text("common.delete"))
                    ) {
                        deleteWallpaperPackage(package)
                    },
                    secondaryButton: .cancel(Text(language.text("common.cancel")))
                )
            }
            .onAppear {
                reloadWallpaperPackages()
#if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains(
                    "--simulate-wallpaper-detail"
                ), !wallpaperPackages.isEmpty,
                   simulatedWallpaperDetailGate.claim() {
                    DispatchQueue.main.async {
                        showSimulatedWallpaperDetail = true
                    }
                }
#endif
            }
            .onChange(of: draftCoordinator.sharedNavigationID) { _ in
                if draftCoordinator.sharedDestination == .patches {
                    searchText = ""
                    reloadWallpaperPackages()
                }
            }
            .appNavigationDestination(isPresented: $showSimulatedWallpaperDetail) {
                if let package = wallpaperPackages.first {
                    InstalledWallpaperPackageDetailView(
                        package: package,
                        onApplied: reloadWallpaperPackages
                    )
                }
            }
        }
    }

    private func wallpaperRow(_ package: WallpaperStagedPackage) -> some View {
        HStack(spacing: 12) {
            AppRowIcon(systemName: wallpaperSymbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(package.displayName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                InstalledContentKindBadge(kind: .wallpaper, language: language)
                Text(language.text(
                    "wallpaper.package_summary",
                    Int64(package.payload.descriptors.count),
                    ByteCountFormatter.string(
                        fromByteCount: package.payload.totalBytes,
                        countStyle: .file
                    )
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var wallpaperSymbol: String {
        if #available(iOS 18.0, *) {
            return "photo.on.rectangle.angled.fill"
        }
        return "photo.fill.on.rectangle.fill"
    }

    private func reloadWallpaperPackages() {
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = WallpaperPackageStore.packages()
            DispatchQueue.main.async {
                wallpaperPackages = loaded
            }
        }
    }

    private func deleteWallpaperPackage(_ package: WallpaperStagedPackage) {
        do {
            try WallpaperPackageStore.delete(package)
            reloadWallpaperPackages()
        } catch {
            wallpaperImportFeedback = WallpaperImportFeedback(
                titleKey: "wallpaper.operation_failed",
                message: wallpaperErrorMessage(error)
            )
        }
    }

    private func importWallpaperPackages(_ urls: [URL]) {
        guard !isImportingWallpapers else { return }
        isImportingWallpapers = true
        DispatchQueue.global(qos: .userInitiated).async {
            var imported = 0
            var failures: [String] = []
            for url in urls {
                do {
                    _ = try WallpaperPackageStore.importPackage(from: url)
                    imported += 1
                    log("wallpaper: staged \(url.lastPathComponent)")
                } catch {
                    failures.append(
                        "\(url.lastPathComponent): \(wallpaperErrorMessage(error))"
                    )
                    log("wallpaper: import rejected \(url.lastPathComponent)")
                }
            }
            DispatchQueue.main.async {
                isImportingWallpapers = false
                reloadWallpaperPackages()
                wallpaperImportFeedback = WallpaperImportFeedback(
                    titleKey: failures.isEmpty
                        ? "wallpaper.import_done_title"
                        : "wallpaper.import_result_title",
                    message: failures.isEmpty
                        ? language.text(
                            "wallpaper.import_done_message",
                            Int64(imported)
                        )
                        : failures.joined(separator: "\n")
                )
            }
        }
    }

    private func wallpaperErrorMessage(_ error: Error) -> String {
        if let wallpaperError = error as? WallpaperLabError {
            return language.text(wallpaperError.localizationKey)
        }
        return language.text("wallpaper.error.unknown")
    }

    @ViewBuilder
    private func itemRow(_ item: PatchLibraryItem) -> some View {
        if item.isLocked {
            Button { store.requestUnlock(for: item) } label: {
                PatchProjectRow(item: item, language: language)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                PatchProjectDetailView(store: store, projectID: item.id)
            } label: {
                PatchProjectRow(item: item, language: language)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(AppTheme.accent)
            Text(language.text("installed.empty_title"))
                .font(.headline)
            Text(language.text("installed.empty_message"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(language.text("patch.new")) { showCreate = true }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(language.text("installed.loading"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("patch.search_empty"))
                .font(.headline)
            Text(language.text("patch.search_empty_message"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }
}

private struct WallpaperImportFeedback: Identifiable {
    let id = UUID()
    let titleKey: String
    let message: String
}

private struct PatchProjectRow: View {
    let item: PatchLibraryItem
    let language: AppLanguage

    var body: some View {
        HStack(spacing: 12) {
            AppRowIcon(systemName: item.isLocked ? "lock.doc.fill" : "shippingbox.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.project?.name ?? language.text("patch.locked_project"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                InstalledContentKindBadge(kind: .patch, language: language)
                if let author = item.project?.author, !author.isEmpty {
                    Text(language.text("patch.by_author", author))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(rowDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if item.summary.isPasswordProtected {
                Image(systemName: "key.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(language.text("patch.password_protected"))
            }
            if item.project?.isPrivate == true {
                Image(systemName: "eye.slash.fill")
                    .font(.caption)
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityLabel(language.text("patch.private"))
            }
        }
        .padding(.vertical, 4)
    }

    private var rowDetail: String {
        if item.isLocked {
            return language.text("patch.tap_to_unlock")
        }
        if item.project?.isPrivate == true, !item.isAuthorCopy {
            return language.text("patch.private_received")
        }
        return language.text(
            item.summary.schemaVersion >= 2
                ? "patch.workspace_items_count"
                : "patch.rules_count",
            Int64((item.project?.rules.count ?? 0) + (item.project?.directories.count ?? 0))
        )
    }
}

private enum InstalledContentKind {
    case patch
    case wallpaper

    var localizationKey: String {
        switch self {
        case .patch: return "installed.kind.patch"
        case .wallpaper: return "installed.kind.wallpaper"
        }
    }

    var systemImage: String {
        switch self {
        case .patch: return "shippingbox.fill"
        case .wallpaper: return "photo.fill"
        }
    }
}

private struct InstalledContentKindBadge: View {
    let kind: InstalledContentKind
    let language: AppLanguage

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: kind.systemImage)
                .accessibilityHidden(true)
            Text(language.text(kind.localizationKey))
        }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(AppTheme.accent)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(AppTheme.accent.opacity(0.12), in: Capsule())
            .fixedSize()
            .accessibilityElement(children: .combine)
    }
}

struct PatchUnlockView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PatchProjectStore
    let request: PatchPasswordRequest
    @State private var password = ""

    var body: some View {
        AppNavigationView {
            Form {
                Section {
                    SecureField(language.text("patch.password"), text: $password)
                        .textContentType(.password)
                        .submitLabel(.done)
                        .onSubmit(unlock)
                        .onChange(of: password) { _ in
                            store.clearUnlockError()
                        }
                    if let errorKey = store.unlockErrorKey {
                        Text(language.text(errorKey))
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    if let origin = request.origin {
                        Text(language.text(
                            "patch.password_repo_contact",
                            origin.repositoryName
                        ))
                    } else {
                        Text(language.text("patch.password_once_message"))
                    }
                }
            }
            .navigationTitle(language.text("patch.unlock"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("patch.unlock"), action: unlock)
                        .disabled(password.isEmpty || store.isBusy)
                }
            }
        }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        store.unlock(password: password)
    }
}

private struct PatchStorePresentationModifier: ViewModifier {
    @ObservedObject var store: PatchProjectStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.passwordRequest, onDismiss: store.cancelUnlock) { request in
                PatchUnlockView(store: store, request: request)
            }
    }
}

extension View {
    func patchStorePresentation(_ store: PatchProjectStore) -> some View {
        modifier(PatchStorePresentationModifier(store: store))
    }
}

private struct PatchProjectDetailView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: PatchProjectStore
    let projectID: UUID
    @State private var showEditor = false
    @State private var editingRule: PatchRule?
    @State private var showApplyConfirmation = false
    @State private var showRestoreConfirmation = false
    @State private var showChangedRestoreConfirmation = false
    @State private var showResetConfirmation = false
    @State private var restoreChangedPaths: [String] = []
    @State private var isWorking = false
    @State private var patchProgress: PatchTransactionProgress?
    @State private var operationStartedAt: Date?
    @State private var elapsedSeconds = 0
    @State private var elapsedTask: Task<Void, Never>?
    @State private var operationTitleKey = "patch.title"
    @State private var isRefreshing = true
    @State private var actionAlert: PatchStoreAlert?
    @State private var shareRequest: PatchShareRequest?
    @State private var receipt: PatchTransactionReceipt?
    @State private var cachedWorkspaceURL: URL?

    private var item: PatchLibraryItem? {
        store.items.first(where: { $0.id == projectID })
    }

    private var isWorkspaceProject: Bool {
        (item?.summary.schemaVersion ?? 1) >= 2
    }

    var body: some View {
        detailWithSheets
            .task(id: projectID) {
                await refreshDetailState()
            }
            .onChange(of: store.items.count) { _ in
                Task { await refreshDetailState() }
            }
            .onChange(of: item?.canInspectContents) { _ in
                Task { await refreshDetailState() }
            }
            .onChange(of: actionAlert?.id) { _ in
                guard let alert = actionAlert else { return }
                actionAlert = nil
                AppNoticeCenter.shared.show(
                    kind: alert.titleKey == "common.done" ? .success : .error,
                    title: language.text(alert.titleKey),
                    message: alert.message(language: language)
                )
            }
            .overlay {
                if isWorking {
                    GlassProgressHUD(
                        title: language.text(operationTitleKey),
                        subtitle: progressSubtitle,
                        progress: progressFraction
                    )
                }
            }
            .sheet(item: $shareRequest) { request in
                PatchActivityView(items: [request.url])
                    .ignoresSafeArea()
            }
    }

    private var detailWithSheets: some View {
        detailList
            .navigationTitle(item?.project?.name ?? language.text("patch.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isWorking {
                        ProgressView()
                    } else if !isWorkspaceProject, item?.canInspectContents == true {
                        Button(language.text("patch.edit")) { showEditor = true }
                            .disabled(item?.project == nil)
                    }
                }
            }
            .sheet(isPresented: $showEditor) {
                if let item, let project = item.project {
                    PatchProjectEditorView(
                        existingProject: project,
                        passwordIsProtected: item.summary.isPasswordProtected
                    ) { updatedProject, _ in
                        store.update(project: updatedProject)
                    }
                }
            }
            .sheet(item: $editingRule) { rule in
                PatchRuleEditorView(rule: rule) { updatedRule in
                    updateRule(updatedRule)
                }
            }
    }

    private var detailList: some View {
        List {
            if let item, let project = item.project {
                infoSection(item: item, project: project)
                    .listRowBackground(theme.surfaceBackground)
                contentsSection(item: item, project: project)
                    .listRowBackground(theme.surfaceBackground)
                passwordSection(item: item)
                    .listRowBackground(theme.surfaceBackground)
                actionsSection
                    .listRowBackground(theme.surfaceBackground)
            }
        }
        .listStyle(.insetGrouped)
        .appScrollContentBackgroundHidden()
        .background(theme.canvasBackground)
    }

    @ViewBuilder
    private func infoSection(item: PatchLibraryItem, project: PatchProject) -> some View {
        Section(language.text("patch.information")) {
            if !project.author.isEmpty {
                patchInfoRow(
                    label: language.text("patch.author"),
                    value: project.author
                )
            }
            patchInfoRow(label: language.text("patch.privacy")) {
                Label(
                    language.text(project.isPrivate
                        ? "patch.private"
                        : "patch.public"),
                    systemImage: project.isPrivate
                        ? "eye.slash.fill"
                        : "eye"
                )
                .foregroundStyle(project.isPrivate ? AppTheme.accent : Color.secondary)
            }
            if item.canInspectContents {
                LabeledContent(language.text("patch.files")) {
                    Text("\(project.rules.count)")
                }
                LabeledContent(language.text("patch.folders")) {
                    Text("\(project.directories.count)")
                }
                LabeledContent(language.text("patch.size")) {
                    Text(ByteCountFormatter.string(
                        fromByteCount: project.rules.reduce(Int64(0)) {
                            $0 + Int64($1.replacementData.count)
                        },
                        countStyle: .file
                    ))
                }
            }
            if let origin = item.origin {
                patchInfoRow(
                    label: language.text("repository.source"),
                    value: origin.repositoryName
                )
            }
        }
    }

    @ViewBuilder
    private func contentsSection(item: PatchLibraryItem, project: PatchProject) -> some View {
        if project.isPrivate && !item.canInspectContents {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                    Text(language.text("patch.private_hidden_title"))
                        .font(.headline)
                    Text(language.text("patch.private_hidden_message"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
        } else if isWorkspaceProject {
            Section {
                ForEach(project.allBundleIdentifiers, id: \.self) { bundleID in
                    Label {
                        Text(bundleID)
                            .font(.subheadline.monospaced())
                    } icon: {
                        Image(systemName: "app.dashed")
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                LabeledContent(language.text("patch.files")) {
                    Text("\(project.rules.count)")
                }
                LabeledContent(language.text("patch.folders")) {
                    Text("\(project.directories.count)")
                }
                if let workspaceURL = cachedWorkspaceURL {
                    NavigationLink {
                        FileBrowserView(
                            containerPath: workspaceURL.path,
                            title: project.name,
                            bundleID: nil
                        )
                    } label: {
                        Label(
                            language.text("patch.open_workspace"),
                            systemImage: "folder"
                        )
                    }
                }
            } header: {
                Text(language.text("patch.workspace"))
            } footer: {
                Text(language.text("patch.workspace_detail_footer"))
            }
        } else {
            Section {
                ForEach(project.rules) { rule in
                    Button {
                        editingRule = rule
                    } label: {
                        HStack(spacing: 10) {
                            ruleSummary(rule)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(language.text("patch.edit_rule_hint"))
                }
            } header: {
                Text(language.text("patch.rules"))
            } footer: {
                Text(language.text("patch.legacy_footer"))
            }
        }
    }

    private func passwordSection(item: PatchLibraryItem) -> some View {
        Section(language.text("patch.password")) {
            HStack(spacing: 12) {
                Image(systemName: item.summary.isPasswordProtected ? "lock.fill" : "lock.open")
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 24)
                Text(language.text(item.summary.isPasswordProtected
                    ? "patch.password_locked"
                    : "patch.no_password"))
                    .font(.subheadline)
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                showApplyConfirmation = true
            } label: {
                actionLabel("patch.apply", systemImage: "checkmark.shield.fill")
            }
            .disabled(isWorking || store.isBusy || isRefreshing || receipt != nil)
            .confirmationDialog(
                language.text("patch.apply_confirm_title"),
                isPresented: $showApplyConfirmation,
                titleVisibility: .visible
            ) {
                Button(language.text("patch.apply")) { apply() }
                Button(language.text("common.cancel"), role: .cancel) {}
            } message: {
                Text(language.text("patch.apply_confirm_message"))
            }

            if receipt != nil {
                Button {
                    showResetConfirmation = true
                } label: {
                    actionLabel("patch.reset", systemImage: "arrow.counterclockwise.circle")
                }
                .disabled(isWorking || store.isBusy || isRefreshing)
                .confirmationDialog(
                    language.text("patch.reset_confirm_title"),
                    isPresented: $showResetConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(language.text("patch.reset"), role: .destructive) { resetToAppliedState() }
                    Button(language.text("common.cancel"), role: .cancel) {}
                } message: {
                    Text(language.text("patch.reset_confirm_message"))
                }

                Button(role: .destructive) {
                    showRestoreConfirmation = true
                } label: {
                    actionLabel("patch.restore", systemImage: "arrow.uturn.backward.circle")
                }
                .disabled(isWorking || store.isBusy || isRefreshing)
                .confirmationDialog(
                    language.text("patch.restore_confirm_title"),
                    isPresented: $showRestoreConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(language.text("patch.restore"), role: .destructive) { prepareRestore() }
                    Button(language.text("common.cancel"), role: .cancel) {}
                } message: {
                    Text(language.text("patch.restore_confirm_message"))
                }
                .confirmationDialog(
                    language.text("patch.restore_changed_title"),
                    isPresented: $showChangedRestoreConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(language.text("patch.restore_changed_action"), role: .destructive) {
                        restore(allowChangedTargets: true)
                    }
                    Button(language.text("common.cancel"), role: .cancel) {}
                } message: {
                    Text(changedRestoreMessage)
                }
            }

            if item?.canExport == true {
                Button(action: prepareExport) {
                    actionLabel("patch.export", systemImage: "square.and.arrow.up")
                }
                .disabled(isWorking || store.isBusy || isRefreshing)
            }
        } footer: {
            Text(language.text("patch.apply_footer"))
        }
    }

    private func actionLabel(_ key: String, systemImage: String) -> some View {
        Label(language.text(key), systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func patchInfoRow(
        label: String,
        value: String
    ) -> some View {
        patchInfoRow(label: label) {
            Text(value)
                .foregroundStyle(.primary)
        }
    }

    private func patchInfoRow<Content: View>(
        label: String,
        @ViewBuilder value: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 16)
            value()
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .padding(.vertical, 5)
    }

    private func ruleSummary(_ rule: PatchRule) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(rule.bundleID)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(rule.relativePath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Label(rule.replacementFilename, systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(AppTheme.accent)
        }
        .padding(.vertical, 3)
    }

    private func updateRule(_ updatedRule: PatchRule) {
        guard var project = item?.project,
              let index = project.rules.firstIndex(where: { $0.id == updatedRule.id }) else {
            return
        }
        project.rules[index] = updatedRule
        project.updatedAt = Date()
        do {
            try PatchPackageCodec.validate(project)
            store.update(project: project)
        } catch let error as PatchPackageError {
            actionAlert = PatchStoreAlert(
                titleKey: "common.failed",
                messageKey: error.localizationKey,
                messageArgument: error.localizationArgument
            )
        } catch {
            actionAlert = PatchStoreAlert(
                titleKey: "common.failed",
                messageKey: "patch.error.invalid_project"
            )
        }
    }

    private var progressSubtitle: String? {
        let elapsed = String(format: "%d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
        guard let progress = patchProgress else {
            return language.text("patch.progress.elapsed", elapsed)
        }
        let stage: String
        switch progress.stage {
        case .resolvingContainers: stage = language.text("patch.progress.resolving")
        case .syncingWorkspace: stage = language.text("patch.progress.workspace")
        case .preparingBackups: stage = language.text("patch.progress.backup")
        case .applying: stage = language.text("patch.progress.apply")
        case .snapshotting: stage = language.text("patch.progress.snapshot")
        case .restoring: stage = language.text("patch.progress.restore")
        case .resetting: stage = language.text("patch.progress.reset")
        case .rollingBack: stage = language.text("patch.progress.rollback")
        }
        let files = progress.totalUnits > 0
            ? language.text("patch.progress.files", Int64(progress.completedUnits), Int64(progress.totalUnits))
            : nil
        let byteCount = progress.totalBytes > 0
            ? progress.completedBytes
            : progress.currentFileBytes
        let totalByteCount = progress.totalBytes > 0
            ? progress.totalBytes
            : progress.currentFileTotalBytes
        let bytes = totalByteCount > 0
            ? ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
                + " / " + ByteCountFormatter.string(fromByteCount: totalByteCount, countStyle: .file)
            : nil
        let currentFile = progress.currentFile.map {
            language.text("patch.progress.current_file", $0)
        }
        return [stage, files, bytes, currentFile, language.text("patch.progress.elapsed", elapsed)]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    private var progressFraction: Double? {
        guard let progress = patchProgress else { return nil }
        let total = progress.totalBytes > 0 ? progress.totalBytes : progress.currentFileTotalBytes
        let completed = progress.totalBytes > 0 ? progress.completedBytes : progress.currentFileBytes
        guard total > 0 else { return nil }
        return Double(completed) / Double(total)
    }

    private func beginProgress() {
        operationStartedAt = Date()
        elapsedSeconds = 0
        elapsedTask?.cancel()
        elapsedTask = Task { @MainActor in
            while !Task.isCancelled {
                if let operationStartedAt {
                    elapsedSeconds = max(0, Int(Date().timeIntervalSince(operationStartedAt)))
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func endProgress() {
        elapsedTask?.cancel()
        elapsedTask = nil
        operationStartedAt = nil
        patchProgress = nil
    }

    private func apply() {
        guard !isWorking, !isRefreshing, let item, let baseProject = item.project,
              store.beginDeviceOperation() else { return }
        operationTitleKey = "patch.apply"
        isWorking = true
        beginProgress()
        let targetProjectID = projectID
        let progressMailbox = PatchProgressMailbox { value in
            self.patchProgress = value
        }
        patchProgress = PatchTransactionProgress(
            stage: .syncingWorkspace,
            completedUnits: 0,
            totalUnits: 0,
            completedBytes: 0,
            totalBytes: 0,
            currentFile: nil,
            currentFileBytes: 0,
            currentFileTotalBytes: 0
        )
        Task.detached(priority: .userInitiated) {
            do {
                let workspaceStartedAt = DispatchTime.now().uptimeNanoseconds
                let synchronization = item.summary.schemaVersion >= 2 && item.canInspectContents
                    ? try PatchProjectLibrary.synchronizeWorkspaceWithResult(item: item)
                    : PatchProjectLibrary.WorkspaceSynchronizationResult(
                        project: baseProject,
                        packageChanged: false
                    )
                let workspaceMilliseconds = Double(
                    DispatchTime.now().uptimeNanoseconds - workspaceStartedAt
                ) / 1_000_000
                log("patch.apply: workspace preparation \(String(format: "%.0f", workspaceMilliseconds)) ms; packageChanged=\(synchronization.packageChanged)")

                let updatedReceipt = try DevicePatchService.apply(
                    project: synchronization.project,
                    progress: { value in
                        progressMailbox.submit(value)
                    }
                )
                let refreshStartedAt = DispatchTime.now().uptimeNanoseconds
                let refreshedItems = synchronization.packageChanged ? PatchProjectLibrary.load() : nil
                let updatedWorkspace = PatchWorkspaceService.workspaceURL(projectID: targetProjectID)
                let refreshMilliseconds = Double(
                    DispatchTime.now().uptimeNanoseconds - refreshStartedAt
                ) / 1_000_000
                log("patch.apply: post-apply refresh \(String(format: "%.0f", refreshMilliseconds)) ms")
                await MainActor.run {
                    progressMailbox.cancel()
                    if let refreshedItems {
                        store.applyLoadedItems(refreshedItems)
                    }
                    receipt = updatedReceipt
                    cachedWorkspaceURL = updatedWorkspace
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("common.done"),
                        message: language.text("patch.applied_message")
                    )
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: privateErrorKey(for: error),
                        messageArgument: privateErrorArgument(for: error)
                    )
                }
            } catch {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.apply")
                }
            }
        }
    }

    private func prepareExport() {
        guard !isWorking, let item, item.canExport, store.beginDeviceOperation() else { return }
        operationTitleKey = "patch.export"
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                let didSync = item.summary.schemaVersion >= 2 && item.canInspectContents
                if didSync {
                    _ = try PatchProjectLibrary.synchronizeWorkspace(item: item)
                }
                let refreshedItems = didSync ? PatchProjectLibrary.load() : nil
                await MainActor.run {
                    if let refreshedItems {
                        store.applyLoadedItems(refreshedItems)
                    }
                    isWorking = false
                    store.finishDeviceOperation()
                    shareRequest = PatchShareRequest(url: item.packageURL)
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: privateErrorKey(for: error),
                        messageArgument: privateErrorArgument(for: error)
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.invalid_project"
                    )
                }
            }
        }
    }

    private var changedRestoreMessage: String {
        guard item?.project?.isPrivate != true || item?.isAuthorCopy == true else {
            return language.text(
                "patch.restore_changed_private_message",
                Int64(restoreChangedPaths.count)
            )
        }
        var visiblePaths = restoreChangedPaths.prefix(5).joined(separator: "\n")
        if restoreChangedPaths.count > 5 {
            visiblePaths += "\nâ€¦"
        }
        return language.text(
            "patch.restore_changed_message",
            Int64(restoreChangedPaths.count),
            visiblePaths
        )
    }

    private func prepareRestore() {
        guard !isWorking, let receipt, store.beginDeviceOperation() else { return }
        operationTitleKey = "patch.restore"
        isWorking = true
        beginProgress()
        let targetProjectID = projectID
        let progressMailbox = PatchProgressMailbox { value in
            self.patchProgress = value
        }
        Task.detached(priority: .userInitiated) {
            do {
                try DevicePatchService.restore(
                    receipt: receipt,
                    allowChangedTargets: false,
                    progress: { value in
                        progressMailbox.submit(value)
                    }
                )
                let updatedReceipt = DevicePatchService.latestReceipt(projectID: targetProjectID)
                await MainActor.run {
                    progressMailbox.cancel()
                    self.receipt = updatedReceipt
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.done",
                        messageKey: "patch.restored_message"
                    )
                }
            } catch PatchPackageError.restoreTargetsChanged(let paths) {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    restoreChangedPaths = paths
                    showChangedRestoreConfirmation = true
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: privateErrorKey(for: error),
                        messageArgument: privateErrorArgument(for: error)
                    )
                }
            } catch {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.restore"
                    )
                }
            }
        }
    }

    private func restore(allowChangedTargets: Bool) {
        guard !isWorking, let receipt, store.beginDeviceOperation() else { return }
        operationTitleKey = "patch.restore"
        isWorking = true
        beginProgress()
        let targetProjectID = projectID
        let progressMailbox = PatchProgressMailbox { value in
            self.patchProgress = value
        }
        Task.detached(priority: .userInitiated) {
            do {
                try DevicePatchService.restore(
                    receipt: receipt,
                    allowChangedTargets: allowChangedTargets,
                    progress: { value in
                        progressMailbox.submit(value)
                    }
                )
                let updatedReceipt = DevicePatchService.latestReceipt(projectID: targetProjectID)
                await MainActor.run {
                    progressMailbox.cancel()
                    self.receipt = updatedReceipt
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.restored_message")
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: privateErrorKey(for: error),
                        messageArgument: privateErrorArgument(for: error)
                    )
                }
            } catch {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.restore")
                }
            }
        }
    }

    private func resetToAppliedState() {
        guard !isWorking, let receipt, let project = item?.project,
              store.beginDeviceOperation() else { return }
        operationTitleKey = "patch.reset"
        isWorking = true
        beginProgress()
        let targetProjectID = projectID
        let progressMailbox = PatchProgressMailbox { value in
            self.patchProgress = value
        }
        Task.detached(priority: .userInitiated) {
            do {
                try DevicePatchService.resetToAppliedState(
                    receipt: receipt,
                    project: project,
                    progress: { value in
                        progressMailbox.submit(value)
                    }
                )
                let updatedReceipt = DevicePatchService.latestReceipt(projectID: targetProjectID)
                await MainActor.run {
                    progressMailbox.cancel()
                    self.receipt = updatedReceipt
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.done",
                        messageKey: "patch.reset_message"
                    )
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: privateErrorKey(for: error),
                        messageArgument: privateErrorArgument(for: error)
                    )
                }
            } catch {
                await MainActor.run {
                    progressMailbox.cancel()
                    isWorking = false
                    endProgress()
                    store.finishDeviceOperation()
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.reset"
                    )
                }
            }
        }
    }

    @Sendable
    private func refreshDetailState() async {
        guard !isWorking else { return }
        let targetProjectID = projectID
        let snapshot = await Task.detached(priority: .userInitiated) {
            (
                DevicePatchService.latestReceipt(projectID: targetProjectID),
                PatchWorkspaceService.workspaceURL(projectID: targetProjectID)
            )
        }.value
        await MainActor.run {
            guard !isWorking else { return }
            receipt = snapshot.0
            cachedWorkspaceURL = snapshot.1
            isRefreshing = false
        }
    }

    private func privateErrorKey(for error: PatchPackageError) -> String {
        guard item?.project?.isPrivate == true,
              item?.isAuthorCopy == false else {
            return error.localizationKey
        }
        return "patch.error.private_operation"
    }

    private func privateErrorArgument(for error: PatchPackageError) -> String? {
        guard item?.project?.isPrivate == true,
              item?.isAuthorCopy == false else {
            return error.localizationArgument
        }
        return nil
    }
}

private struct PatchShareRequest: Identifiable {
    let id = UUID()
    let url: URL
}

private struct PatchActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}
