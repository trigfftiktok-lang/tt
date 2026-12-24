import SwiftUI
import UIKit

@main
struct ThreeOneOSSixApp: App {
    @UIApplicationDelegateAdaptor(ThreeOneOSSixAppDelegate.self) private var appDelegate
	    @StateObject private var appState = AppState()
	    @StateObject private var licenseManager = LicenseManager()
	    @StateObject private var maintenanceSync = MaintenanceSyncService()
    @StateObject private var incomingURLRouter = IncomingURLRouter.shared
    @StateObject private var patchDraftCoordinator = PatchDraftCoordinator()
    @StateObject private var fileOperationCoordinator = FileOperationCoordinator()
    @StateObject private var patchStore = PatchProjectStore()
    @StateObject private var repositoryStore = PackageRepositoryStore()
    @StateObject private var migrationTaskCenter = MigrationTaskCenter()
    @StateObject private var themeManager = AppThemeManager()
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    @State private var showOnboarding = OnboardingStore.shouldShow()
    @State private var showAttribution = false
    @State private var showSharedDuplicate = false
    @State private var sharedDuplicateName = ""
    @State private var sharedDuplicateChoice: Int?
    @State private var updateOffer: AppUpdateChecker.Offer?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {
        setupLogCapture()
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        log("app: 5013 \(appVersion) (\(appBuild)) launching — iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) \(AppInfo.machineName)")
        LegacyStorageMigration.migrateIfNeeded()
        SandboxAccess.prepare()
        TempSpaceRegistry.purgeExpired()
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    private func checkForUpdate() {
        Task {
            guard let offer = await AppUpdateChecker.check() else { return }
            await MainActor.run {
                if updateOffer == nil { updateOffer = offer }
            }
        }
    }

    /// Foreground-switch variant: 30-minute throttle lives in the checker
    /// (persisted), so repeated quick app switches cost nothing.
    private func checkForUpdateThrottled() {
        Task {
            guard let offer = await AppUpdateChecker.throttledForegroundCheck() else { return }
            await MainActor.run {
                if updateOffer == nil { updateOffer = offer }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if licenseManager.isActive || licenseManager.hasCachedActivation {
                    ContentView()
                    .environmentObject(appState)
	                    .environmentObject(licenseManager)
	                    .environmentObject(maintenanceSync)
                    .environmentObject(patchDraftCoordinator)
                    .environmentObject(fileOperationCoordinator)
                    .environmentObject(patchStore)
                    .environmentObject(repositoryStore)
                    .environmentObject(migrationTaskCenter)
                    .environmentObject(themeManager)
                    .environment(\.appTheme, themeManager.palette)
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .opacity(showOnboarding ? 0 : 1)
                    .allowsHitTesting(!showOnboarding)

                if showOnboarding {
                    OnboardingView {
                        OnboardingStore.markCompleted()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                            showOnboarding = false
                        }
                        appState.detectSupport()
                        checkForUpdate()
                    }
                    .environmentObject(themeManager)
                    .environment(\.appTheme, themeManager.palette)
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.98))
                    )
                    .zIndex(1)
                } else {
                    ATHExternalLoginView(manager: licenseManager)
                }
            }
            .tint(themeManager.palette.accent)
            .safeAreaInset(edge: .top) {
                if !showOnboarding, let request = incomingURLRouter.currentRequest {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(language.text("shared.receiving"))
                        Text(request.url.isFileURL ? request.url.lastPathComponent : language.text("patch.title"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.caption)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.thinMaterial)
                }
            }
            .task(id: patchDraftCoordinator.importRequest?.id) {
                await consumeExternalImport()
            }
            .task(id: incomingURLRouter.currentRequest?.id) {
                await consumeIncomingURL()
            }
            .displayIdentityAttribution(isPresented: $showAttribution, enabled: !showOnboarding)
            .sheet(isPresented: $showAttribution) {
                DisplayAttributionSheet()
                    .environment(\.appTheme, themeManager.palette)
                    .environment(\.appLanguage, language)
            }
            .background {
                Color.clear
                    .sheet(item: $updateOffer) { offer in
                        AppUpdateOfferSheet(
                            currentVersion: AppUpdateChecker.currentVersion,
                            remoteVersion: offer.version,
                            onDownload: {
                                updateOffer = nil
                                UIApplication.shared.open(offer.url)
                            },
                            onDismissForever: {
                                AppUpdateChecker.dismiss(version: offer.version)
                                updateOffer = nil
                            },
                            onClose: {
                                updateOffer = nil
                            }
                        )
                        .environment(\.appTheme, themeManager.palette)
                        .environment(\.appLanguage, language)
                        .environment(\.locale, language.locale)
                    }
            }
            .onAppear {
                licenseManager.beginLaunchSession()
                AppNoticeCenter.shared.bind(themeManager: themeManager)
	                if !showOnboarding {
	                    appState.detectSupport()
	                    checkForUpdate()
	                    maintenanceSync.start()
	                }
                migrationTaskCenter.refreshPendingResumes()
                Self.sweepSystemInbox()
            }
	            .onChange(of: scenePhase) { phase in
	                guard phase == .active else {
	                    maintenanceSync.stop()
	                    return
	                }
                licenseManager.enforceExpiryIfNeeded()
                AppNoticeCenter.shared.bind(themeManager: themeManager)
                Self.sweepSystemInbox(logEmpty: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    Self.sweepSystemInbox(logEmpty: false)
                }
	                guard !showOnboarding else { return }
	                appState.detectSupport()
	                maintenanceSync.start()
                // 3.2.4: also probe for updates on foreground switches —
                // the cold-start check alone misses releases published
                // while the app idles in the background. Throttled to one
                // probe per 30 minutes; failures stay silent here.
	                checkForUpdateThrottled()
            }
            .alert(language.text("shared.duplicate_title"), isPresented: $showSharedDuplicate) {
                Button(language.text("shared.replace"), role: .destructive) { sharedDuplicateChoice = 1 }
                Button(language.text("shared.keep_both")) { sharedDuplicateChoice = 2 }
                Button(language.text("common.cancel"), role: .cancel) { sharedDuplicateChoice = 0 }
            } message: {
                Text(language.text("shared.duplicate_message", sharedDuplicateName))
            }
            .onOpenURL { url in
                log("app: SwiftUI onOpenURL isFile=\(url.isFileURL) extension=\(url.pathExtension)")
                incomingURLRouter.enqueue(url)
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                ThreeOneOSSixSceneDelegate.forwardUserActivity(activity)
            }
            .onChange(of: incomingURLRouter.overflowID) { _ in
                AppNoticeCenter.shared.show(kind: .warning, title: language.text("shared.failed"), message: language.text("shared.queue_full"))
            }
        }
    }

    @MainActor
    private static func sweepSystemInbox(logEmpty: Bool = false) {
        let pending = ExternalDocumentInbox.pendingSystemInboxFiles()
        if !pending.isEmpty {
            for url in pending {
                log("app: sweeping system inbox file=\(url.lastPathComponent) parent=\(url.deletingLastPathComponent().lastPathComponent)")
                IncomingURLRouter.shared.enqueue(url)
            }
        } else if logEmpty {
            log("app: inbox sweep empty (\(ExternalDocumentInbox.inboxDiagnosticSummary()))")
        }
    }

    private func consumeIncomingURL() async {
        guard let request = incomingURLRouter.currentRequest else { return }
        let v = AppInfo.versionTuple
        let deviceAllowed = ExploitSupportPolicy.isSupported(
            major: v.major, minor: v.minor, patch: v.patch, build: AppInfo.osBuild
        ) || AirLiftService.usesAirLiftHomeMode
        if !deviceAllowed {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("dashboard.unsupported_device"),
                message: language.text("dashboard.unsupported_message", AppInfo.osVersion)
            )
            incomingURLRouter.finish(request.id)
            return
        }
        do {
            // The request already started copying while onboarding/store setup
            // was running. Presentation and errors wait until the UI is ready.
            while showOnboarding { try await Task.sleep(nanoseconds: 100_000_000) }
            showAttribution = false
            patchDraftCoordinator.prepareForSharedReceipt()
            let url = try await request.preparedURL()
            try Task.checkCancellation()
            let kind: ExternalDocumentKind
            if url.isFileURL { kind = await Task.detached { ExternalDocumentKind.classify(url) }.value }
            else { kind = .patch }
            log("app: processing shared document kind=\(kind.rawValue)")
            switch kind {
            case .patch:
                try await presentSharedDestination(.patches)
                try Task.checkCancellation()
                patchStore.importPackage(from: PatchImportRoute.resolve(url))
                // Keep our private snapshot until the detached reader has
                // finished. An encrypted package then owns its pending Data.
                while patchStore.isBusy { try await Task.sleep(nanoseconds: 100_000_000) }
            case .wallpaper:
                _ = try await Task.detached { try WallpaperPackageStore.importPackage(from: url) }.value
                try await presentSharedDestination(.patches)
                showSharedImportSuccess(request.url)
            case .configuration:
                _ = try await Task.detached { try MigrationConfigBackupService.importPackage(at: url) }.value
                migrationTaskCenter.refreshStoredSets()
                try await presentSharedDestination(.configurations)
                showSharedImportSuccess(request.url)
            case .saveBackup:
                _ = try await Task.detached { try AppSaveBackupService.importArchive(at: url) }.value
                try await presentSharedDestination(.backups)
                showSharedImportSuccess(request.url)
            case .fullBackup:
                _ = try await Task.detached { try FullBackupService.importArchive(at: url) }.value
                try await presentSharedDestination(.backups)
                showSharedImportSuccess(request.url)
            case .pairing:
                while AirLiftService.shared.isBusy { try await Task.sleep(nanoseconds: 100_000_000) }
                AirLiftService.shared.importPairing(at: url)
                try await presentSharedDestination(.pairing)
                while AirLiftService.shared.isBusy { try await Task.sleep(nanoseconds: 100_000_000) }
                if AirLiftService.shared.errorMessage == nil {
                    showSharedImportSuccess(request.url)
                }
            case .file:
                let existing = try await Task.detached {
                    try ExternalDocumentInbox.receivedFile(named: url.lastPathComponent)
                }.value
                var replaceExisting = false
                if let existing {
                    while hasBlockingPresentation { try await Task.sleep(nanoseconds: 100_000_000) }
                    try Task.checkCancellation()
                    sharedDuplicateName = existing.lastPathComponent
                    sharedDuplicateChoice = nil
                    showSharedDuplicate = true
                    defer { showSharedDuplicate = false }
                    while sharedDuplicateChoice == nil {
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    try Task.checkCancellation()
                    if sharedDuplicateChoice == 0 {
                        incomingURLRouter.finish(request.id)
                        return
                    }
                    replaceExisting = sharedDuplicateChoice == 1
                }
                let shouldReplace = replaceExisting
                let directory = try await Task.detached {
                    if shouldReplace, let existing {
                        return try ExternalDocumentInbox.replaceReceivedFile(url, existing: existing)
                    }
                    return try ExternalDocumentInbox.keepForBrowsing(url)
                }.value
                try await presentSharedDestination(.files(directory))
                showSharedImportSuccess(request.url)
            }
        } catch is CancellationError {
            // Leave the request and its snapshot queued for the next root task.
            return
        } catch {
            log("app: shared document import failed — \(error.localizedDescription)")
            AppNoticeCenter.shared.show(kind: .error, title: language.text("shared.failed"), message: language.errorText(error))
        }
        incomingURLRouter.finish(request.id)
    }

    private func showSharedImportSuccess(_ source: URL) {
        AppNoticeCenter.shared.show(kind: .success, title: language.text("shared.imported"), message: source.lastPathComponent)
    }

    private func presentSharedDestination(_ destination: PatchDraftCoordinator.SharedDestination) async throws {
        patchDraftCoordinator.prepareForSharedReceipt()
        while patchStore.isBusy || patchStore.passwordRequest != nil || hasBlockingPresentation {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try Task.checkCancellation()
        patchDraftCoordinator.showSharedDestination(destination)
    }

    private var hasBlockingPresentation: Bool {
        // A password sheet must not race dismissal of Settings/Logs or replace
        // an editor containing unsaved work. Keep the file queued until that
        // controller actually leaves, rather than only checking its binding.
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }.first(where: { $0.isKeyWindow })?
            .rootViewController?.presentedViewController != nil
    }

    private func consumeExternalImport() async {
        guard let request = patchDraftCoordinator.importRequest else { return }
        let v = AppInfo.versionTuple
        let deviceAllowed = ExploitSupportPolicy.isSupported(
            major: v.major, minor: v.minor, patch: v.patch, build: AppInfo.osBuild
        ) || AirLiftService.usesAirLiftHomeMode
        guard deviceAllowed else {
            patchDraftCoordinator.clearImport()
            return
        }
        let sharedFileURL: URL? = {
            guard case .file(let url) = request.source else { return nil }
            return url
        }()
        let retainedAccess = sharedFileURL?.startAccessingSecurityScopedResource() ?? false
        defer {
            if retainedAccess, let sharedFileURL {
                sharedFileURL.stopAccessingSecurityScopedResource()
            }
        }

        while patchStore.isBusy || patchStore.passwordRequest != nil {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !Task.isCancelled,
              patchDraftCoordinator.importRequest?.id == request.id else { return }

        let sourceKind: String
        switch request.source {
        case .file: sourceKind = "file"
        case .remote: sourceKind = "remote"
        case .invalid: sourceKind = "invalid"
        }
        log("app: processing external patch import source=\(sourceKind)")
        patchDraftCoordinator.clearImport()
	        patchStore.importPackage(from: request.source)
	    }
}

}

@MainActor
final class ThreeOneOSSixAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let url = options?[.url] as? URL {
            log("app: didFinishLaunching URL isFile=\(url.isFileURL) extension=\(url.pathExtension)")
            IncomingURLRouter.shared.enqueue(url)
        }
        return true
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        log("app: appDelegate openURL isFile=\(url.isFileURL) extension=\(url.pathExtension)")
        IncomingURLRouter.shared.enqueue(url)
        return true
    }

    func application(
        _ application: UIApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
    ) -> Bool {
        ThreeOneOSSixSceneDelegate.forwardUserActivity(userActivity)
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // Cold URL delivery can precede creation of the SwiftUI root view.
        for context in options.urlContexts {
            log("app: configurationForConnecting URL isFile=\(context.url.isFileURL) extension=\(context.url.pathExtension)")
            IncomingURLRouter.shared.enqueue(context.url)
        }
        for activity in options.userActivities {
            _ = ThreeOneOSSixSceneDelegate.forwardUserActivity(activity)
        }
        let configuration = UISceneConfiguration(
            name: nil,
            sessionRole: connectingSceneSession.role
        )
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = ThreeOneOSSixSceneDelegate.self
        }
        return configuration
    }
}

@MainActor
final class ThreeOneOSSixSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        forward(connectionOptions.urlContexts)
        for activity in connectionOptions.userActivities {
            _ = Self.forwardUserActivity(activity)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        forward(URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        _ = Self.forwardUserActivity(userActivity)
    }

    private func forward(_ contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            log("app: scene forwarded URL isFile=\(context.url.isFileURL) extension=\(context.url.pathExtension) openInPlace=\(context.options.openInPlace)")
            IncomingURLRouter.shared.enqueue(context.url)
        }
    }

    @discardableResult
    static func forwardUserActivity(_ activity: NSUserActivity) -> Bool {
        var urls: [URL] = []
        if let webURL = activity.webpageURL { urls.append(webURL) }
        if let refURL = activity.referrerURL, !urls.contains(refURL) { urls.append(refURL) }
        if let userInfo = activity.userInfo {
            for value in userInfo.values {
                if let url = value as? URL, !urls.contains(url) {
                    urls.append(url)
                } else if let raw = value as? String,
                          let url = URL(string: raw),
                          url.isFileURL,
                          !urls.contains(url) {
                    urls.append(url)
                }
            }
        }
        guard !urls.isEmpty else { return false }
        for url in urls {
            log("app: userActivity forwarded URL type=\(activity.activityType) isFile=\(url.isFileURL) extension=\(url.pathExtension)")
            IncomingURLRouter.shared.enqueue(url)
        }
        return true
    }
}

class AppState: ObservableObject {
    @Published var exploitStatus: ExploitStatus = .notStarted
    @Published var unsupportedMessage: String?
    @Published var kernelExploitRunning = false

    private var autoRunAttempted = false

    var kernelExploitApplicable: Bool {
        KernelExploit.isApplicable(
            major: AppInfo.versionTuple.major,
            minor: AppInfo.versionTuple.minor,
            patch: AppInfo.versionTuple.patch,
            build: AppInfo.osBuild
        )
    }

    var isSupported: Bool { unsupportedMessage == nil }

    func detectSupport() {
        let v = AppInfo.versionTuple
        let supported = ExploitSupportPolicy.isSupported(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
#if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--simulate-access") {
            exploitStatus = .success(method: "Simulator preview")
        }
#endif

        unsupportedMessage = supported ? nil : "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))"
        if let unsupportedMessage {
            exploitStatus = .unsupported(unsupportedMessage)
            return
        }

        if KernelExploit.isLegacyContainerMode {
            if !exploitStatus.isSuccess {
                exploitStatus = .success(method: "MHA container mode")
                log("app: iOS \(AppInfo.osVersion) running in MHA/TrollStore container mode (kernel exploit skipped)")
            }
            return
        }

        if SandboxAccess.needsAirLift {
            exploitStatus = .notStarted
            return
        }

        let backend = SandboxAccess.backend
        if backend == .badQuery || backend == .worseQuery {
            runQueryAccessSetup(backend: backend, forceFresh: false)
            return
        }

        let applicable = KernelExploit.isApplicable(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
        guard applicable else { return }

        refreshKernelExploitStatus()
        maybeAutoRunKernelExploit()
    }

    private func maybeAutoRunKernelExploit() {
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed,
              !autoRunAttempted else { return }
        autoRunAttempted = true
        log("app: starting kernel exploit automatically")
        runKernelExploitIfNeeded()
    }

    private func refreshKernelExploitStatus() {
        guard !kernelExploitRunning else { return }

        // iOS < 26: kernel R/W success persists (no sandbox probe)
        // iOS >= 26: verify full sandbox escape is still active
        if KernelExploit.requiresSandboxEscape {
            if KernelExploit.hasSandboxAccess() {
                if !exploitStatus.isSuccess {
                    exploitStatus = .success(method: SandboxAccess.backend.displayName)
                    log("app: existing \(SandboxAccess.backend.displayName) access is still active")
                }
            } else if exploitStatus.isSuccess {
                exploitStatus = .notStarted
                log("app: sandbox access is no longer active")
            }
        }
    }

    func runKernelExploitIfNeeded() {
        guard !SandboxAccess.needsAirLift else { return }
        let selectedBackend = SandboxAccess.backend
        if selectedBackend == .badQuery || selectedBackend == .worseQuery {
            // Query setup is safe to retry after a failed grant. A manual
            // retry always performs the real probe, including a cached miss.
            runQueryAccessSetup(backend: selectedBackend, forceFresh: true)
            return
        }
        refreshKernelExploitStatus()
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed else { return }
        kernelExploitRunning = true
        exploitStatus = .notStarted
        let backend = SandboxAccess.backend
        log("app: running \(backend.displayName) access setup on background...")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = KernelExploit.run()
            DispatchQueue.main.async {
                self.kernelExploitRunning = false
                if ok {
                    self.exploitStatus = .success(method: backend.displayName)
                    if backend == .kernel {
                        log("app: kernel access active")
                    } else {
                        log("app: \(backend.displayName) access active")
                    }
                } else {
                    self.exploitStatus = .failed(method: backend.displayName, code: -1)
                    if backend == .worseQuery && !SandboxAccess.hasAppGroup {
                        log("app: worse_query needs an App Group; re-sign with a tool that provides one")
                    } else {
                        log("app: \(backend.displayName) setup failed — relaunch the app before retrying")
                    }
                }
            }
        }
    }

    /// Query techniques have no kernel exploit to auto-run. Verify them on a
    /// worker and publish only the result of an actual grant probe on main.
    private func runQueryAccessSetup(backend: SandboxBackend, forceFresh: Bool) {
        guard !kernelExploitRunning, isSupported, kernelExploitApplicable,
              SandboxAccess.backend == backend else { return }
        kernelExploitRunning = true
        if forceFresh || SandboxAccess.lastProbeResult == nil {
            exploitStatus = .notStarted
        }
        log("app: verifying \(backend.displayName) access on background fresh=\(forceFresh)")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = forceFresh ? KernelExploit.run() : SandboxAccess.probeCached()
            DispatchQueue.main.async {
                self.kernelExploitRunning = false
                guard self.isSupported, self.kernelExploitApplicable,
                      SandboxAccess.backend == backend else { return }
                // An operation may have invalidated the grant cache while
                // this result waited for main. Do not resurrect that success.
                if ok && SandboxAccess.lastProbeResult != true {
                    self.exploitStatus = .notStarted
                    return
                }
                if ok {
                    self.exploitStatus = .success(method: backend.displayName)
                    log("app: \(backend.displayName) access verified")
                } else {
                    self.exploitStatus = .failed(method: backend.displayName, code: -1)
                    log("app: \(backend.displayName) access verification failed; manual retry is available")
                }
            }
        }
    }
}
