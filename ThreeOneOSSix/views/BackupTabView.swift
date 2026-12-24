import SwiftUI

/// The backup tab: automatic per-write snapshots, manual backups, full
/// workspace archives and one-tap restore, with a unified activity timeline
/// (WQManager History parity). Snapshot-level flows live in
/// BackupCenterView; save archives in AppSaveBackupView.
struct BackupTabView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var taskCenter: MigrationTaskCenter
    @EnvironmentObject private var draftCoordinator: PatchDraftCoordinator
    var wrapsInNavigation = true
    private let backupCenter = BackupCenter.shared
    @State private var records: [BackupRecord] = []
    @State private var fullBackups: [FullBackupService.ArchivedBackup] = []
    @State private var saveBackups: [AppSaveBackupService.BackupEntry] = []
    @State private var activity: [ActivityEvent] = []
    @State private var storageUsage: Int64 = 0
    @State private var isBusy = false
    @State private var hasLoaded = false

    init(wrapsInNavigation: Bool = true) {
        self.wrapsInNavigation = wrapsInNavigation
    }

    var body: some View {
        AppNavigationView(enabled: wrapsInNavigation) {
            List {
                migrationSection
                autoBackupSection
                snapshotSection
                fullBackupSection
                saveArchiveSection
                activitySection
            }
            .listStyle(.insetGrouped)
            .appScrollContentBackgroundHidden()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
            .background { LiquidGlassBackdrop() }
            .navigationTitle(language.text("backup.tab.title"))
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                reload()
                taskCenter.refreshPendingResumes()
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            createFullBackup()
                        } label: {
                            Label(language.text("fullbackup.create"), systemImage: "externaldrive.badge.plus")
                        }
                        .disabled(isBusy)
                    } label: {
                        Image(systemName: "plus.circle")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(language.text("fullbackup.create"))
                }
            }
            .overlay {
                if isBusy {
                    GlassProgressHUD(title: language.text("backup.tab.title"))
                }
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                reload()
            }
            .onChange(of: draftCoordinator.sharedNavigationID) { _ in
                if draftCoordinator.sharedDestination == .backups { reload() }
            }
        }
    }

    // MARK: - Sections

    /// Interrupted migrations ("check and continue"), surfaced above the
    /// backup sections — resuming is the most time-sensitive action here.
    @ViewBuilder
    private var migrationSection: some View {
        if !taskCenter.pendingResumes.isEmpty {
            Section {
                ForEach(taskCenter.pendingResumes) { receipt in
                    NavigationLink {
                        MigrationResumeView(receipt: receipt)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(language.text("migration.resume.pending"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("\(receipt.plan.sourceBundleID) → \(receipt.plan.targetBundleID) · \(language.text("migration.mode.\(receipt.plan.mode.rawValue)"))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } header: {
                Text(language.text("migration.section.pending"))
            }
        }
    }

    private var autoBackupSection: some View {
        Section {
            Label(language.text("backup.tab.auto_note"), systemImage: "checkmark.seal")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
        } header: {
            Label(language.text("backup.tab.auto_header"), systemImage: "arrow.triangle.2.circlepath")
        } footer: {
            Text(language.text("backup.tab.auto_footer"))
        }
    }

    private var snapshotSection: some View {
        Section {
            LazyVGrid(
                columns: dynamicTypeSize >= .xxxLarge
                    ? [GridItem(.flexible(minimum: 0), alignment: .leading)]
                    : [GridItem(.flexible(minimum: 0), alignment: .leading), GridItem(.flexible(minimum: 0), alignment: .leading)],
                alignment: .leading,
                spacing: 20
            ) {
                snapshotMetric(
                    language.text("backup.tab.snapshot_count"),
                    value: "\(records.count)"
                )
                snapshotMetric(
                    language.text("backup.tab.storage_usage"),
                    value: ByteCountFormatter.string(fromByteCount: storageUsage, countStyle: .file)
                )
            }
            .padding(.vertical, 12)
            NavigationLink {
                BackupCenterView()
            } label: {
                Label(language.text("backup.tab.manage_snapshots"), systemImage: "list.bullet")
            }
        } header: {
            Label(language.text("backup.tab.snapshots_header"), systemImage: "archivebox")
        }
    }

    private var fullBackupSection: some View {
        Section {
            if fullBackups.isEmpty {
                Text(language.text("fullbackup.empty"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(fullBackups) { backup in
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(theme.accent)
                        .frame(width: 40, height: 40)
                        .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(backup.createdAt, style: .date)
                            .font(.subheadline.weight(.medium))
                        Text(ByteCountFormatter.string(fromByteCount: backup.sizeBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        restoreFull(backup)
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle")
                            .font(.system(size: 24, weight: .medium))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
                    .accessibilityLabel(language.text("backup.restore"))
                }
                .contextMenu {
                    Button(role: .destructive) {
                        FullBackupService.delete(backup)
                        reload()
                    } label: {
                        Label(language.text("common.delete"), systemImage: "trash")
                    }
                }
            }
            Button {
                createFullBackup()
            } label: {
                Label(language.text("fullbackup.create"), systemImage: "externaldrive.badge.plus")
            }
            .disabled(isBusy)
        } header: {
            Label(language.text("fullbackup.header"), systemImage: "externaldrive.badge.timemachine")
        } footer: {
            Text(language.text("fullbackup.footer"))
        }
    }

    private var saveArchiveSection: some View {
        Section {
            if saveBackups.isEmpty {
                Text(language.text("savebackup.empty"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(saveBackups.prefix(5)) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.manifest.appName.isEmpty
                         ? entry.manifest.bundleID : entry.manifest.appName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    Text(entry.manifest.bundleID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .truncationMode(.middle)
                    Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.accent)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 5)
            }
            if saveBackups.count > 5 {
                Text(language.text("backup.tab.more_archives", saveBackups.count - 5))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            NavigationLink {
                AppSaveBackupView()
            } label: {
                Label(language.text("savebackup.title"), systemImage: "arrow.down.doc")
            }
        } header: {
            Label(language.text("savebackup.archives_header"), systemImage: "arrow.down.doc.fill")
        }
    }

    private var activitySection: some View {
        Section {
            if activity.isEmpty {
                Text(language.text("backup.tab.activity_empty"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(activity.prefix(20)) { event in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon(for: event.kind))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(tint(for: event.kind))
                        .frame(width: 36, height: 36)
                        .background(tint(for: event.kind).opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(language.text("activity.kind.\(event.kind.rawValue)"))
                            .font(.subheadline.weight(.medium))
                        Text(event.detail)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .truncationMode(.middle)
                        Text(event.date, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Label(language.text("backup.tab.activity_header"), systemImage: "clock.arrow.circlepath")
        }
    }

    // MARK: - Helpers

    private func snapshotMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .foregroundStyle(theme.accent)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func icon(for kind: ActivityEvent.Kind) -> String {
        switch kind {
        case .backup: return "arrow.down.doc"
        case .restore: return "arrow.uturn.backward.circle"
        case .clean: return "sparkles"
        case .write: return "pencil.and.outline"
        }
    }

    private func tint(for kind: ActivityEvent.Kind) -> Color {
        switch kind {
        case .backup: return .blue
        case .restore: return theme.accent
        case .clean: return .green
        case .write: return .orange
        }
    }

    // MARK: - Actions

    private func reload() {
        DispatchQueue.global(qos: .userInitiated).async {
            let loadedRecords = backupCenter.records()
            let loadedUsage = backupCenter.storageUsage()
            let loadedFull = FullBackupService.listBackups()
            let loadedSaves = AppSaveBackupService.listBackups()
            let loadedActivity = ActivityHistory.load()
            DispatchQueue.main.async {
                records = loadedRecords
                storageUsage = loadedUsage
                fullBackups = loadedFull
                saveBackups = loadedSaves
                activity = loadedActivity
            }
        }
    }

    private func createFullBackup() {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(kind: .warning, title: language.text("backup.tab.title"), message: language.text("airlift.error.unavailable"))
            return
        }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try FullBackupService.createFullBackup()
                ActivityHistory.log(
                    .backup,
                    feature: "fullbackup",
                    url.lastPathComponent
                )
                DispatchQueue.main.async {
                    isBusy = false
                    reload()
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("backup.created_title"),
                        message: url.lastPathComponent
                    )
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("backup.tab.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }

    private func restoreFull(_ backup: FullBackupService.ArchivedBackup) {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(kind: .warning, title: language.text("backup.tab.title"), message: language.text("airlift.error.unavailable"))
            return
        }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FullBackupService.restore(backup)
                ActivityHistory.log(
                    .restore,
                    feature: "fullbackup",
                    backup.fileURL.lastPathComponent
                )
                DispatchQueue.main.async {
                    isBusy = false
                    reload()
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("backup.tab.title"),
                        message: language.text("fullbackup.restore_done")
                    )
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("backup.tab.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }
}
