import SwiftUI
import UIKit

struct AppDataBrowserView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var scanCoordinator: ScanCoordinator
    @EnvironmentObject private var appState: AppState
    @State private var apps: [InstalledApp] = []
    @State private var unidentifiedApps: [InstalledApp] = []
    @State private var isLoading = false
    @State private var isResolving = false
    @State private var searchText = ""
    @State private var errorMessage: String?
    @State private var hasLoaded = false
    @State private var didEnterBackground = false
    @State private var workspaceURL: URL?
    @State private var catalogCreatedAt: Date?
    @State private var sortByName = true
    @State private var containerSizes: [String: Int64] = [:]
    @State private var resolvingBundleID: String?
    @AppStorage("browser.containerSizes") private var containerSizesJSON: String = "{}"
    @Binding private var tabSession: FilesTabSession
    let onOpenSettings: () -> Void
    let onOpenLogs: () -> Void

    init(
        tabSession: Binding<FilesTabSession>,
        onOpenSettings: @escaping () -> Void = {},
        onOpenLogs: @escaping () -> Void = {}
    ) {
        _tabSession = tabSession
        self.onOpenSettings = onOpenSettings
        self.onOpenLogs = onOpenLogs
    }

    private var filteredApps: [InstalledApp] {
        let base: [InstalledApp]
        if searchText.isEmpty {
            base = apps
        } else {
            let q = searchText.lowercased()
            base = apps.filter {
                $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
            }
        }
        if sortByName {
            // Every publication is already name-sorted on the worker queue.
            // Filtering preserves that order; do not sort again per UI render.
            return base
        }
        let sizes = containerSizes
        return base.sorted { left, right in
            let leftSize = sizes[left.bundleID] ?? -1
            let rightSize = sizes[right.bundleID] ?? -1
            if leftSize != rightSize { return leftSize > rightSize }
            return left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
        }
    }

    private var decodedContainerSizes: [String: Int64] {
        guard let data = containerSizesJSON.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: Int64].self, from: data)
        else { return [:] }
        return dict
    }

    private var catalogAgeText: String? {
        guard let catalogCreatedAt else { return nil }
        let minutes = max(0, Int(Date().timeIntervalSince(catalogCreatedAt) / 60))
        if minutes < 1 {
            return language.text("browser.index_just_now")
        }
        return language.text("browser.index_age", minutes)
    }

    private var filteredUnidentifiedApps: [InstalledApp] {
        guard !searchText.isEmpty else { return unidentifiedApps }
        let q = searchText.lowercased()
        return unidentifiedApps.filter {
            $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
        }
    }

    private var overlayState: AppBrowserOverlayState {
        let total = apps.count + unidentifiedApps.count
        let filtered = filteredApps.count + filteredUnidentifiedApps.count
        if (isLoading || isResolving) && total == 0 { return .loading }
        if total == 0 { return .empty }
        if filtered == 0 { return .noResults }
        return .none
    }

    private var interfaceAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.20)
    }

    var body: some View {
        navigationContent(tabID: tabSession.selectedTabID)
            .id(tabSession.selectedTabID)
            .onChange(of: appState.exploitStatus.isSuccess) { ready in
                if ready && !hasLoaded && !isResolving { reload() }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .background {
                    didEnterBackground = true
                } else if phase == .active && didEnterBackground {
                    didEnterBackground = false
                    if hasLoaded && !isResolving && !isLoading
                        && tabSession.navigationPath(for: tabSession.selectedTabID).isEmpty {
                        reload(refreshLaunchServices: true)
                    }
                }
            }
    }

    private func navigationContent(tabID: UUID) -> some View {
        AppPathNavigation(path: navigationPath(for: tabID)) {
            appList
            .navigationTitle(language.text("browser.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    FilesTabToolbarButton(session: $tabSession)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { reload(refreshLaunchServices: true) } label: {
                        Group {
                            if isResolving {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(isResolving)
                    .accessibilityLabel(language.text("browser.retry"))
                }
                AppUtilityToolbar(
                    language: language,
                    onOpenSettings: onOpenSettings,
                    onOpenLogs: onOpenLogs
                )
            }
            .onAppear {
                // Decode the persisted size map once per view instance, not
                // per row render (rows used to JSON-decode it every body).
                if containerSizes.isEmpty {
                    containerSizes = decodedContainerSizes
                }
                if workspaceURL == nil {
                    workspaceURL = try? PatchWorkspaceService.documentsRootURL()
                    _ = try? PatchWorkspaceService.patchesRootURL()
                }
                if !hasLoaded {
                    hasLoaded = true
                    reload()
                }
            }
        } destination: { destination in
            browserDestinationView(for: destination)
        }
    }

    @ViewBuilder
    private func browserDestinationView(for destination: FileBrowserDestination) -> some View {
        if destination.startPath == destination.containerPath {
            FileBrowserView(
                containerPath: destination.containerPath,
                title: destination.title,
                bundleID: destination.bundleID,
                readOnly: destination.readOnly,
                filesTabSession: $tabSession
            )
        } else {
            FileBrowserView(
                containerPath: destination.containerPath,
                startPath: destination.startPath,
                title: destination.title,
                bundleID: destination.bundleID,
                readOnly: destination.readOnly,
                filesTabSession: $tabSession
            )
        }
    }

    private var activeNavigationPath: Binding<[FileBrowserDestination]> {
        navigationPath(for: tabSession.selectedTabID)
    }

    private func navigationPath(for tabID: UUID) -> Binding<[FileBrowserDestination]> {
        Binding(
            get: { tabSession.navigationPath(for: tabID) },
            set: { tabSession.setNavigationPath($0, for: tabID) }
        )
    }

    private var appList: some View {
        VStack(spacing: 0) {
            if horizontalSizeClass == .regular {
                FilesTabStrip(session: $tabSession)
            }
            AppSearchField(
                text: $searchText,
                prompt: language.text("browser.search"),
                clearLabel: language.text("common.clear")
            )
            appRows
                .appScrollContentBackgroundHidden()
                .frame(maxWidth: 1120)
                .frame(maxWidth: .infinity)
        }
        .background { LiquidGlassBackdrop() }
    }

    private var appRows: some View {
        List {
            if let workspaceURL {
                Section(language.text("browser.workspace")) {
                    let workspaceDestination = FileBrowserDestination(
                        containerPath: workspaceURL.path,
                        startPath: workspaceURL.path,
                        title: "5013",
                        bundleID: nil
                    )
                    AppPathPush(value: workspaceDestination, path: activeNavigationPath) {
                        browserDestinationView(for: workspaceDestination)
                    } label: {
                        HStack(spacing: 10) {
                            AppRowIcon(systemName: "folder.fill")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("5013")
                                    .font(.subheadline.weight(.semibold))
                                Text(language.text("browser.workspace_subtitle"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .contextMenu {
                        openInNewTabButton(workspaceDestination)
                    }
                }
            }
            Section {
                ForEach(filteredApps) { app in
                    if app.containerPath.isEmpty {
                        Button { resolveAndOpen(app) } label: { appRow(app) }
                            .buttonStyle(.plain)
                            .disabled(resolvingBundleID != nil)
                    } else {
                        let appDestination = FileBrowserDestination(
                            containerPath: app.containerPath,
                            startPath: app.containerPath,
                            title: app.displayName,
                            bundleID: app.bundleID
                        )
                        AppPathPush(value: appDestination, path: activeNavigationPath) {
                            browserDestinationView(for: appDestination)
                        } label: {
                            appRow(app)
                        }
                        .contextMenu {
                            openInNewTabButton(appDestination)
                        }
                    }
                }
            } header: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(language.text("browser.apps_count", Int64(filteredApps.count)))
                            .font(.caption.weight(.medium))
                        if let catalogAgeText {
                            Text(catalogAgeText)
                        }
                        if isResolving {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(language.text("browser.scanning_data"))
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    sortMenu
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .textCase(nil)
            }
            if !filteredUnidentifiedApps.isEmpty {
                Section {
                    ForEach(filteredUnidentifiedApps) { app in
                        let destination = FileBrowserDestination(
                            containerPath: app.containerPath,
                            startPath: app.containerPath,
                            title: app.displayName,
                            bundleID: nil,
                            readOnly: true
                        )
                        AppPathPush(value: destination, path: activeNavigationPath) {
                            browserDestinationView(for: destination)
                        } label: {
                            unidentifiedAppRow(app)
                        }
                        .contextMenu {
                            openInNewTabButton(destination)
                        }
                    }
                } header: {
                    Text(language.text(
                        "browser.unidentified_count",
                        Int64(filteredUnidentifiedApps.count)
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                } footer: {
                    Text(language.text("browser.unidentified_footer"))
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, AppTheme.fileRowHeight)
        .appScrollDismissesKeyboardInteractively()
        .overlay {
            Group {
                switch overlayState {
                case .loading:
                    ProgressView(language.text("browser.loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .empty:
                    emptyView
                case .noResults:
                    searchEmptyView
                case .none:
                    EmptyView()
                }
            }
            .transition(.opacity)
            .animation(interfaceAnimation, value: overlayState)
        }
    }

    private func unidentifiedAppRow(_ app: InstalledApp) -> some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            BrowserAppIcon(app: app)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(app.bundleID)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                Text(language.text("browser.unidentified_badge"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func appRow(_ app: InstalledApp) -> some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            BrowserAppIcon(app: app)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(app.bundleID)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                if usesStackedAppMetadata {
                    appMetadata(app)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)

            Spacer(minLength: 4)

            if !usesStackedAppMetadata {
                appMetadata(app)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 200, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var usesStackedAppMetadata: Bool {
        horizontalSizeClass != .regular || dynamicTypeSize.isAccessibilitySize
    }

    private func appMetadata(_ app: InstalledApp) -> some View {
        let size = app.containerPath.isEmpty
            ? language.text("browser.container_unavailable")
            : containerSizeText(for: app)
        let components = app.version.isEmpty ? [size] : [app.version, size]
        return Text(components.joined(separator: " · "))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func containerSizeText(for app: InstalledApp) -> String {
        guard !app.containerPath.isEmpty else { return "·" }
        guard let bytes = containerSizes[app.bundleID], bytes > 0 else { return "·" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func resolveAndOpen(_ app: InstalledApp) {
        guard resolvingBundleID == nil else { return }
        resolvingBundleID = app.bundleID
        let tabID = tabSession.selectedTabID
        let failureMessage = language.text("browser.scan_unavailable")
        DispatchQueue.global(qos: .userInitiated).async {
            var path = ContainerStore.resolveAppContainerPath(bundleID: app.bundleID)
            if path == nil {
                ContainerStore.refreshLaunchServicesSnapshot()
                path = ContainerStore.resolveAppContainerPath(bundleID: app.bundleID)
            }
            DispatchQueue.main.async {
                resolvingBundleID = nil
                guard let path else {
                    AppNoticeCenter.shared.show(kind: .warning, title: app.displayName, message: failureMessage)
                    return
                }
                if let index = apps.firstIndex(where: { $0.bundleID == app.bundleID }) {
                    apps[index] = InstalledApp(bundleID: app.bundleID, name: app.name, containerPath: path, version: app.version, icon: app.icon)
                }
                let destination = FileBrowserDestination(containerPath: path, startPath: path, title: app.displayName, bundleID: app.bundleID)
                tabSession.setNavigationPath(tabSession.navigationPath(for: tabID) + [destination], for: tabID)
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Button {
                sortByName = true
            } label: {
                Label(
                    language.text("browser.sort_by_name"),
                    systemImage: sortByName ? "checkmark" : "textformat.abc"
                )
            }
            Button {
                sortByName = false
                scheduleContainerSizeMeasurement()
            } label: {
                Label(
                    language.text("browser.sort_by_size"),
                    systemImage: sortByName ? "arrow.up.arrow.down" : "checkmark"
                )
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(language.text("browser.sort"))
    }

    /// Kick off a background pass measuring every identified container so the
    /// size column and size-sort fill in (WQ deferred-measure parity).
    /// Results accumulate on the measuring queue and commit ONCE at
    /// completion — per-app commits used to decode+encode the whole JSON map
    /// and scan the app list O(n) per event on the main thread.
    private func scheduleContainerSizeMeasurement() {
        let targets = apps.filter { !$0.containerPath.isEmpty }
        guard !targets.isEmpty else { return }
        let pathToBundleID = Dictionary(
            targets.map { ($0.containerPath, $0.bundleID) },
            uniquingKeysWith: { first, _ in first }
        )
        DispatchQueue.global(qos: .utility).async {
            var collected: [String: Int64] = [:]
            let collectLock = NSLock()
            ContainerSizeMeter.measureBatch(targets.map(\.containerPath)) { _, path, bytes in
                guard let bytes, bytes > 0, let bundleID = pathToBundleID[path] else { return }
                collectLock.lock()
                collected[bundleID] = bytes
                collectLock.unlock()
            } completion: {
                DispatchQueue.main.async {
                    for (bundleID, bytes) in collected {
                        containerSizes[bundleID] = bytes
                    }
                    containerSizesJSON = encodeSizes(containerSizes)
                }
            }
        }
    }

    private func encodeSizes(_ sizes: [String: Int64]) -> String {
        guard let data = try? JSONEncoder().encode(sizes) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func openInNewTabButton(_ destination: FileBrowserDestination) -> some View {
        Button {
            tabSession.openTab(navigationPath: [destination])
        } label: {
            Label(language.text("browser.open_new_tab"), systemImage: "square.on.square")
        }
    }

    private var emptyView: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(errorMessage ?? language.text("browser.empty"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
            Button(language.text("browser.retry")) { reload(refreshLaunchServices: true) }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private var searchEmptyView: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("browser.search_empty"))
                .font(.subheadline.weight(.medium))
            Text(language.text("browser.search_apps_empty_message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func reload(refreshLaunchServices: Bool = false) {
        guard !isResolving else { return }
        let backend = SandboxAccess.backend
        let needsVerifiedAccess = backend == .kernel || backend == .badQuery || backend == .worseQuery
        guard appState.isSupported,
              !needsVerifiedAccess || appState.exploitStatus.isSuccess,
              !SandboxAccess.needsWorseQuery || SandboxAccess.hasAppGroup else {
            hasLoaded = false
            isLoading = false
            errorMessage = language.text("browser.scan_unavailable")
            // Cached metadata can paint while the query probe is pending,
            // but must not consume the initial scan. The success observer
            // retries discovery only while hasLoaded remains false.
            if !refreshLaunchServices, apps.isEmpty,
               backend == .badQuery || backend == .worseQuery,
               let catalog = ContainerStore.cachedLaunchServicesCatalog() {
                apps = ContainerStore.installedAppsFromCatalog(catalog).sorted {
                    $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                }
                catalogCreatedAt = catalog.createdAt
            }
            return
        }
        isLoading = true
        isResolving = true
        hasLoaded = true
        errorMessage = nil
        let reloadStarted = CFAbsoluteTimeGetCurrent()
        let emptyMessage = language.text("browser.scan_unavailable")

        // Dedicated-thread diagnostics for this scan (WQ watchdog parity).
        ScanDiagnostics.beginSession(backend: SandboxAccess.backend.rawValue)
        ScanDiagnostics.stage("enumerate")

        // Phase A: publish the LaunchServices catalog immediately. This is the
        // WQ Files 0.8 fast path: no filesystem scan, no 18 MB parse on the
        // main thread, no waiting for MCM.
        let cachedCatalogSnapshot = refreshLaunchServices ? nil : ContainerStore.cachedLaunchServicesCatalog()
        catalogCreatedAt = cachedCatalogSnapshot?.createdAt
        let cachedCatalogApps = cachedCatalogSnapshot.map {
            AppDataCatalogMerger.merge(
                identified: ContainerStore.installedAppsFromCatalog($0).filter {
                    !ContainerStore.isMissingContainer(at: $0.containerPath)
                },
                fallback: [],
                identifier: { $0.bundleID },
                path: { $0.containerPath }
            )
        } ?? []
        if !cachedCatalogApps.isEmpty {
            let sortedCatalog = cachedCatalogApps.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            apps = sortedCatalog
            unidentifiedApps = []
            isLoading = false
            hasLoaded = true
            log(
                "browser: catalog cache published \(sortedCatalog.count) apps " +
                    "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - reloadStarted))s"
            )
        }

        // Cached entries are a first paint, not proof of a complete app list.
        // Reconcile installed-app metadata and unpaired store paths off-main.
        DispatchQueue.global(qos: .userInitiated).async {
            if refreshLaunchServices {
                ContainerStore.refreshLaunchServicesSnapshot()
            }
            var catalogApps = cachedCatalogApps
            let catalogGroup = DispatchGroup()
            let catalogBox = NSLock()
            var discoveredCatalog: [InstalledApp] = []
            // Always verify/refresh the LaunchServices catalog off-main:
            // when lsd rotates to a newer sibling .csstore after a new app
            // install, the fast-path cache check alone won't see the sibling.
            catalogGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let discovered = ContainerStore.installedAppsFromCatalog().filter {
                    !ContainerStore.isMissingContainer(at: $0.containerPath)
                }
                catalogBox.lock()
                discoveredCatalog = discovered
                catalogBox.unlock()
                if !discovered.isEmpty {
                    let sortedCatalog = AppDataCatalogMerger.merge(
                        identified: discovered,
                        fallback: [],
                        identifier: { $0.bundleID },
                        path: { $0.containerPath }
                    ).sorted {
                        $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                    }
                    DispatchQueue.main.async {
                        let combined = refreshLaunchServices
                            ? sortedCatalog
                            : AppDataCatalogMerger.combining(
                                primary: sortedCatalog,
                                fallback: apps + unidentifiedApps,
                                identifier: { $0.bundleID }, path: { $0.containerPath }
                            ).sorted {
                                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                            }
                        apps = combined.filter { ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID) }
                        unidentifiedApps = combined.filter { !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID) }
                        isLoading = false
                        hasLoaded = true
                    }
                    log(
                        "browser: catalog discovered and published \(sortedCatalog.count) apps " +
                            "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - reloadStarted))s"
                    )
                }
                catalogGroup.leave()
            }
            // Publish installed-app metadata without first doing an MCM query
            // for every app or waiting for the LaunchServices database search.
            let apiRecords = ContainerStore.installedAppsFromAPI(resolveContainers: false, includeUnresolved: true)
            if !apiRecords.isEmpty {
                let earlyApps = apiRecords.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
                DispatchQueue.main.async {
                    let combined = AppDataCatalogMerger.combining(
                        primary: earlyApps,
                        fallback: apps + unidentifiedApps,
                        identifier: { $0.bundleID }, path: { $0.containerPath }
                    ).sorted {
                        $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                    }
                    apps = combined.filter { ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID) }
                    unidentifiedApps = combined.filter { !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID) }
                    isLoading = false
                }
            }
            catalogGroup.wait()
            catalogBox.lock()
            if !discoveredCatalog.isEmpty {
                catalogApps = discoveredCatalog
            }
            catalogBox.unlock()

            // A user refresh also checks app bundles when the store/API list
            // is only partial. Keep missing apps searchable before resolving
            // their containers; an empty path never grants write access.
            let bundleMetadata: [String: ApplicationBundleMetadata] = refreshLaunchServices || (catalogApps.isEmpty && apiRecords.isEmpty)
                ? ContainerStore.applicationBundleMetadataCatalog() : [:]
            let namedAPIApps = ContainerStore.applyingBundleMetadata(
                to: apiRecords,
                catalog: bundleMetadata
            )
            let metadataApps = bundleMetadata.keys.sorted().compactMap { bundleID -> InstalledApp? in
                guard let metadata = bundleMetadata[bundleID] else { return nil }
                return InstalledApp(
                    bundleID: bundleID, name: metadata.displayName,
                    containerPath: "", version: metadata.version, icon: nil
                )
            }
            let apiApps = AppDataCatalogMerger.combining(
                primary: namedAPIApps, fallback: metadataApps,
                identifier: { $0.bundleID }, path: { $0.containerPath }
            )

            let dynamicIdentifiers: [String]
            let mcmApps: [InstalledApp]
            let attemptedIdentifiers: Set<String>
            if catalogApps.isEmpty {
                if apiApps.isEmpty {
                    log("browser: installed-app API unavailable; trying MCM class-2 enumeration...")
                }
                dynamicIdentifiers = ContainerStore.dynamicAppIdentifiers()
                let accessibleIDs = Set(apiApps.filter {
                    !$0.containerPath.isEmpty && ContainerStore.canListDirectory(at: $0.containerPath)
                }.map(\.bundleID))
                let activationIDs = MHAIdentifierCatalog.untried(dynamicIdentifiers + apiApps.map(\.bundleID), attempted: accessibleIDs)
                attemptedIdentifiers = Set(activationIDs).union(accessibleIDs)
                mcmApps = ContainerStore.installedAppsFromMCM(
                    identifiers: activationIDs,
                    bundleMetadata: bundleMetadata,
                    knownApps: Dictionary(apiApps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
                )
                if !apiApps.isEmpty || !mcmApps.isEmpty {
                    let readable = AppDataCatalogMerger.merge(
                        identified: apiApps + mcmApps,
                        fallback: [],
                        identifier: { $0.bundleID },
                        path: { $0.containerPath }
                    )
                    let preliminary = AppDataCatalogMerger.includingUnresolved(
                        readable, candidates: apiApps,
                        identifier: { $0.bundleID }, path: { $0.containerPath }
                    ).filter {
                        !ContainerStore.isMissingContainer(at: $0.containerPath)
                    }.sorted {
                        $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                    }
                    if !preliminary.isEmpty {
                        DispatchQueue.main.async {
                            apps = preliminary.filter {
                                ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
                            }
                            unidentifiedApps = preliminary.filter {
                                !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
                            }
                            isLoading = false
                            hasLoaded = true
                        }
                        log("browser: API/MCM preliminary catalog published")
                    }
                }
            } else {
                dynamicIdentifiers = []
                let catalogIDs = Set(catalogApps.map(\.bundleID))
                let missingIDs = apiApps.filter {
                    $0.containerPath.isEmpty && !catalogIDs.contains($0.bundleID)
                }.map(\.bundleID)
                attemptedIdentifiers = catalogIDs.union(missingIDs)
                mcmApps = ContainerStore.installedAppsFromMCM(
                    identifiers: missingIDs,
                    bundleMetadata: bundleMetadata,
                    knownApps: Dictionary(apiApps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
                )
                log("browser: partial-catalog supplement requested=\(missingIDs.count) resolved=\(mcmApps.count)")
            }

            // Drop entries whose container directory positively returns ENOENT
            // BEFORE deduplicating/merging so a deleted old UUID never shadows
            // a live reinstalled UUID for the same bundle ID.
            let liveAPIApps = apiApps.filter { !ContainerStore.isMissingContainer(at: $0.containerPath) }
            let liveMCMApps = mcmApps.filter { !ContainerStore.isMissingContainer(at: $0.containerPath) }
            let liveCatalogApps = catalogApps.filter { !ContainerStore.isMissingContainer(at: $0.containerPath) }
            let knownAppsMap = Dictionary(apiApps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
            let filesystemApps: [InstalledApp]
            var newAppSupplementIdentified: [InstalledApp] = []
            // Restore 3106's filesystem supplement: MCM can return a partial
            // list. Finding one app does not mean every container was found.
            if catalogApps.isEmpty {
                let token = ScanToken()
                DispatchQueue.main.async {
                    scanCoordinator.begin(
                        title: language.text("scan.title.apps"),
                        message: language.text("scan.message.apps"),
                        token: token
                    )
                }
                filesystemApps = ContainerStore.containersFromFilesystem(token: token) { done, total in
                    DispatchQueue.main.async {
                        scanCoordinator.update(done: done, total: total)
                    }
                }
                DispatchQueue.main.async {
                    scanCoordinator.finish()
                }
            } else {
                // WQ Files retains UUID paths that its store parser cannot
                // pair with an identity. Probe both extra store paths and any
                // newly created app containers not yet in .csstore.
                let excludedPaths = (liveCatalogApps + liveMCMApps + liveAPIApps).map(\.containerPath)
                let newAppSupplement = ContainerStore.supplementNewAppContainers(
                    excluding: excludedPaths,
                    bundleMetadata: bundleMetadata,
                    knownApps: knownAppsMap
                )
                newAppSupplementIdentified = newAppSupplement.filter {
                    ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
                }
                let newAppSupplementUnidentified = newAppSupplement.filter {
                    !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
                }
                let storeSupplement = ContainerStore.catalogPathSupplement(
                    excluding: excludedPaths + newAppSupplement.map(\.containerPath)
                )
                filesystemApps = newAppSupplementUnidentified + storeSupplement
            }
            // Live API paths supersede catalog paths left by a previous install.
            // Use the same identity/path deduplication for every publication.
            let baseIdentifiedApps = liveAPIApps + liveMCMApps + newAppSupplementIdentified
            var result = AppDataCatalogMerger.merge(
                identified: baseIdentifiedApps + liveCatalogApps,
                fallback: filesystemApps,
                identifier: { $0.bundleID },
                path: { $0.containerPath }
            )
            result = AppDataCatalogMerger.includingUnresolved(result, candidates: apiApps, identifier: { $0.bundleID }, path: { $0.containerPath })
            result.removeAll { ContainerStore.isMissingContainer(at: $0.containerPath) }
            log(
                "browser: merged catalog=\(liveCatalogApps.count), api=\(liveAPIApps.count), " +
                    "MCM=\(liveMCMApps.count), new=\(newAppSupplementIdentified.count), filesystem=\(filesystemApps.count) -> \(result.count)"
            )
            result.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

            let preliminaryIdentified = result.filter {
                ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
            }
            let preliminaryUnidentified = result.filter {
                !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
            }
            DispatchQueue.main.async {
                apps = preliminaryIdentified
                unidentifiedApps = preliminaryUnidentified
                isLoading = false
            }

            let launchServicesIdentifiers: [String] = catalogApps.isEmpty
                ? ContainerStore.launchServicesStoreIdentifiers()
                : Array(Set(catalogApps.map(\.bundleID)))
            let resolvedContainerCount = filesystemApps.reduce(0) { count, app in
                count + (UUID(uuidString: app.bundleID) == nil ? 1 : 0)
            }
            // The LaunchServices snapshot already names almost every
            // filesystem container. The MHA-C2 pass activates each candidate
            // through MCM and costs several seconds; only run it when the
            // filesystem list is mostly unidentified.
            let shouldScanMHA = catalogApps.isEmpty && (filesystemApps.isEmpty
                || resolvedContainerCount * 4 < filesystemApps.count * 3)
            var mhaApps: [InstalledApp] = []
            if shouldScanMHA {
                let mhaIdentifiers = MHAIdentifierCatalog.untried(MHAIdentifierCatalog.identifiers(
                    dynamic: dynamicIdentifiers,
                    installed: apiApps.map(\.bundleID),
                    research: ContainerStore.researchAppIdentifiers,
                    custom: bundleMetadata.keys.sorted(),
                    launchServices: launchServicesIdentifiers
                ), attempted: attemptedIdentifiers)
                log(
                    "browser: MHA catalog dynamic=\(dynamicIdentifiers.count), " +
                    "installed=\(apiApps.count), research=\(ContainerStore.researchAppIdentifiers.count), " +
                    "LaunchServices=\(launchServicesIdentifiers.count) -> \(mhaIdentifiers.count) candidates"
                )
                mhaApps = ContainerStore.installedAppsFromMHACandidates(
                    identifiers: mhaIdentifiers,
                    bundleMetadata: bundleMetadata
                ) { discoveredApps in
                    // Keep the filesystem fallback in the progressive result:
                    // replacing the list with identified-only entries made the
                    // browser visibly shrink while the MHA scan was running.
                    var progressiveResult = AppDataCatalogMerger.merge(
                        identified: baseIdentifiedApps + discoveredApps + liveCatalogApps,
                        fallback: filesystemApps,
                        identifier: { $0.bundleID },
                        path: { $0.containerPath }
                    )
                    progressiveResult = AppDataCatalogMerger.includingUnresolved(progressiveResult, candidates: apiApps, identifier: { $0.bundleID }, path: { $0.containerPath })
                    progressiveResult.removeAll { ContainerStore.isMissingContainer(at: $0.containerPath) }
                    progressiveResult.sort {
                        $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                    }
                    let identified = progressiveResult.filter {
                        ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
                    }
                    let unidentified = progressiveResult.filter {
                        !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
                    }
                    DispatchQueue.main.async {
                        apps = identified
                        unidentifiedApps = unidentified
                    }
                }
            } else {
                log(
                    "browser: skipping MHA scan — filesystem resolved " +
                        "\(resolvedContainerCount)/\(filesystemApps.count) containers"
                )
            }

            let allKnownApps = baseIdentifiedApps + mhaApps + liveCatalogApps
            let identifiedPaths = Set(allKnownApps.map {
                ContainerDiscoveryMerger.canonicalPath($0.containerPath)
            })
            let unmatchedFilesystemApps = filesystemApps.filter {
                !identifiedPaths.contains(
                    ContainerDiscoveryMerger.canonicalPath($0.containerPath)
                )
            }
            // Catalog hints were already checked against authoritative store
            // mappings or live metadata. Leave any remaining UUIDs read-only;
            // content-based guesses must not promote these new path hints.
            let inferredFilesystemApps = catalogApps.isEmpty
                ? ContainerStore.inferUnidentifiedApps(
                    in: unmatchedFilesystemApps,
                    knownApps: allKnownApps,
                    launchServicesIdentifiers: Set(launchServicesIdentifiers)
                )
                : unmatchedFilesystemApps
            result = AppDataCatalogMerger.merge(
                identified: allKnownApps,
                fallback: inferredFilesystemApps,
                identifier: { $0.bundleID },
                path: { $0.containerPath }
            )
            result = AppDataCatalogMerger.includingUnresolved(result, candidates: apiApps, identifier: { $0.bundleID }, path: { $0.containerPath })
            result.removeAll { ContainerStore.isMissingContainer(at: $0.containerPath) }
            result.sort {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            let identified = result.filter {
                ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
            }
            let unidentified = result.filter {
                !ContainerPresentationPolicy.isIdentified(bundleID: $0.bundleID)
            }

            DispatchQueue.main.async {
                apps = identified
                unidentifiedApps = unidentified
                isLoading = false
                isResolving = false
                if result.isEmpty {
                    errorMessage = emptyMessage
                }
                log(
                    "browser: app data ready apps=\(identified.count + unidentified.count) " +
                        "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - reloadStarted))s"
                )
                ScanDiagnostics.endSession(
                    summary: "apps=\(identified.count + unidentified.count) " +
                        "elapsed=\(String(format: "%.3f", CFAbsoluteTimeGetCurrent() - reloadStarted))s"
                )
            }
        }
    }
}

private enum AppBrowserOverlayState: Equatable {
    case loading
    case empty
    case noResults
    case none
}

struct BrowserAppIcon: View {
    let app: InstalledApp
    @State private var resolvedIcon: UIImage?
    @State private var didRequestIcon = false

    init(app: InstalledApp) {
        self.app = app
        _resolvedIcon = State(initialValue: app.icon)
    }

    var body: some View {
        Group {
            if let resolvedIcon {
                Image(uiImage: resolvedIcon)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "app")
                    .font(.system(size: AppTheme.rowIconSize, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: AppTheme.appIconSize, height: AppTheme.appIconSize)
        .background(Color(uiColor: .tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.appIconSize * 0.23, style: .continuous))
        .accessibilityHidden(true)
        .onAppear {
            guard resolvedIcon == nil, !didRequestIcon else { return }
            didRequestIcon = true
            let bundleID = app.bundleID
            DispatchQueue.global(qos: .utility).async {
                let icon = iconForBundleID(bundleID)
                DispatchQueue.main.async {
                    resolvedIcon = icon
                }
            }
        }
    }
}
