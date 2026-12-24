import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

/// App Audio Library (GestaltX v1.1.1 parity): inspect, preview, replace, add,
/// and restore custom notification sounds inside any eligible third-party app's
/// `Library/Sounds/` directory.
struct AppAudioLibraryView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme

    @StateObject private var player = AudioPreviewPlayer()
    @State private var selectedApp: InstalledApp?
    @State private var sounds: [AppAudioLibraryService.SoundEntry] = []
    @State private var isLoadingSounds = false
    @State private var isBusy = false
    @State private var showAppPicker = false
    @State private var importTarget: ImportTarget?

    private enum ImportTarget: Identifiable {
        case addNew
        case replace(AppAudioLibraryService.SoundEntry)

        var id: String {
            switch self {
            case .addNew: return "add-new"
            case .replace(let entry): return "replace-\(entry.path)"
            }
        }
    }

    private static let audioTypes: [UTType] = {
        var list: [UTType] = [.audio]
        for ext in ["caf", "wav", "aiff", "m4a", "mp3"] {
            if let type = UTType(filenameExtension: ext), !list.contains(type) {
                list.append(type)
            }
        }
        return list
    }()

    var body: some View {
        List {
            appSection
            if selectedApp != nil {
                soundsSection
            }
            guideSection
        }
        .listStyle(.insetGrouped)
        .appScrollContentBackgroundHidden()
        .background { LiquidGlassBackdrop() }
        .navigationTitle(language.text("appaudio.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if selectedApp != nil {
                    Button {
                        importTarget = .addNew
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(isBusy)
                    .accessibilityLabel(language.text("appaudio.add_sound"))
                }
            }
        }
        .sheet(isPresented: $showAppPicker) {
            AppAudioAppPicker { picked in
                showAppPicker = false
                selectApp(picked)
            }
            .environment(\.appLanguage, language)
            .environment(\.appTheme, theme)
        }
        .sheet(item: $importTarget) { target in
            FileDocumentPicker(
                allowedContentTypes: Self.audioTypes,
                copiesSelectedDocument: true,
                allowsMultipleSelection: false,
                onSelection: { result in
                    importTarget = nil
                    if case .success(let urls) = result, let url = urls.first {
                        handlePickedAudio(url: url, target: target)
                    }
                },
                onCancel: { importTarget = nil }
            )
            .ignoresSafeArea()
        }
        .overlay {
            if isBusy {
                GlassProgressHUD(title: language.text("appaudio.title"))
            }
        }
        .onDisappear {
            player.stop()
        }
    }

    // MARK: - Sections

    private var appSection: some View {
        Section {
            Button {
                showAppPicker = true
            } label: {
                if let app = selectedApp {
                    HStack(spacing: 10) {
                        AppCardRowIcon(image: app.icon)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.displayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(app.bundleID)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Label(language.text("appaudio.pick_app"), systemImage: "square.grid.2x2")
                        .foregroundStyle(theme.accent)
                }
            }
        } header: {
            Text(language.text("appaudio.section.app"))
        }
    }

    private var soundsSection: some View {
        Section {
            if isLoadingSounds {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(language.text("appaudio.loading"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if sounds.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(language.text("appaudio.empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        importTarget = .addNew
                    } label: {
                        Label(language.text("appaudio.add_sound"), systemImage: "plus.circle.fill")
                            .foregroundStyle(theme.accent)
                    }
                    .disabled(isBusy)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(sounds) { sound in
                    soundRow(sound)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteSound(sound)
                            } label: {
                                Label(language.text("common.delete"), systemImage: "trash")
                            }
                            .disabled(isBusy)
                            if sound.hasOriginalBackup {
                                Button {
                                    restoreSound(sound)
                                } label: {
                                    Label(language.text("appaudio.restore"), systemImage: "arrow.uturn.backward")
                                }
                                .tint(theme.accent)
                                .disabled(isBusy)
                            }
                        }
                }
                Button {
                    importTarget = .addNew
                } label: {
                    Label(language.text("appaudio.add_sound"), systemImage: "plus.circle")
                        .foregroundStyle(theme.accent)
                }
                .disabled(isBusy)
            }
        } header: {
            Text(language.text("appaudio.section.sounds"))
        } footer: {
            Text(language.text("appaudio.sounds_footer"))
        }
    }

    private func soundRow(_ sound: AppAudioLibraryService.SoundEntry) -> some View {
        let isPlayingThis = player.playingPath == sound.path
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    togglePlayback(for: sound)
                } label: {
                    Image(systemName: isPlayingThis ? "stop.circle.fill" : "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(isPlayingThis ? Color.orange : theme.accent)
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)

                VStack(alignment: .leading, spacing: 2) {
                    Text(sound.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(sound.fileExtension.uppercased())
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.accentSoft, in: Capsule())
                            .foregroundStyle(theme.accent)
                        Text(ByteCountFormatter.string(fromByteCount: sound.byteCount, countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            HStack(spacing: 14) {
                Button {
                    importTarget = .replace(sound)
                } label: {
                    Label(language.text("appaudio.replace"), systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(theme.accent)
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)

                if sound.hasOriginalBackup {
                    Button {
                        restoreSound(sound)
                    } label: {
                        Label(language.text("appaudio.restore"), systemImage: "arrow.uturn.backward")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var guideSection: some View {
        Section {
            Text(language.text("appaudio.guide_body"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Label(language.text("appaudio.guide_header"), systemImage: "waveform")
        }
    }

    // MARK: - Actions

    private func selectApp(_ app: InstalledApp) {
        player.stop()
        selectedApp = app
        sounds = []
        isLoadingSounds = true
        let containerPath = app.containerPath
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = AppAudioLibraryService.listSounds(containerPath: containerPath)
            DispatchQueue.main.async {
                guard selectedApp?.bundleID == app.bundleID else { return }
                sounds = loaded
                isLoadingSounds = false
            }
        }
    }

    private func togglePlayback(for sound: AppAudioLibraryService.SoundEntry) {
        if player.playingPath == sound.path {
            player.stop()
            return
        }
        guard let containerPath = selectedApp?.containerPath else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try AppAudioLibraryService.readSoundData(
                    at: sound.path, containerPath: containerPath
                )
                DispatchQueue.main.async {
                    player.play(data: data, path: sound.path)
                }
            } catch {
                DispatchQueue.main.async {
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("appaudio.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }

    private func handlePickedAudio(url: URL, target: ImportTarget) {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("appaudio.title"),
                message: language.text("airlift.error.unavailable")
            )
            return
        }
        guard !isBusy, let app = selectedApp else { return }
        player.stop()
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let message: String
                switch target {
                case .addNew:
                    let addedName = try AppAudioLibraryService.addSound(
                        from: url,
                        toContainerPath: app.containerPath,
                        bundleID: app.bundleID
                    )
                    message = language.text("appaudio.added_done", addedName)
                case .replace(let entry):
                    try AppAudioLibraryService.replaceSound(
                        at: entry.path,
                        with: url,
                        containerPath: app.containerPath,
                        bundleID: app.bundleID
                    )
                    message = language.text("appaudio.replaced_done", entry.name)
                }
                DispatchQueue.main.async {
                    isBusy = false
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("appaudio.title"),
                        message: message
                    )
                    selectApp(app)
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("appaudio.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }

    private func restoreSound(_ entry: AppAudioLibraryService.SoundEntry) {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("appaudio.title"),
                message: language.text("airlift.error.unavailable")
            )
            return
        }
        guard !isBusy, let app = selectedApp else { return }
        player.stop()
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try AppAudioLibraryService.restoreOriginal(
                    for: entry.path, containerPath: app.containerPath
                )
                DispatchQueue.main.async {
                    isBusy = false
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("appaudio.title"),
                        message: language.text("appaudio.restored_done", entry.name)
                    )
                    selectApp(app)
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("appaudio.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }

    private func deleteSound(_ entry: AppAudioLibraryService.SoundEntry) {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("appaudio.title"),
                message: language.text("airlift.error.unavailable")
            )
            return
        }
        guard !isBusy, let app = selectedApp else { return }
        player.stop()
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try AppAudioLibraryService.deleteSound(
                    at: entry.path,
                    containerPath: app.containerPath,
                    bundleID: app.bundleID
                )
                DispatchQueue.main.async {
                    isBusy = false
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("appaudio.title"),
                        message: language.text("appaudio.deleted_done", entry.name)
                    )
                    selectApp(app)
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("appaudio.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }
}

// MARK: - Audio Preview Player

@MainActor
private final class AudioPreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingPath: String?
    private var audioPlayer: AVAudioPlayer?

    func play(data: Data, path: String) {
        stop()
        do {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            let instance = try AVAudioPlayer(data: data)
            instance.delegate = self
            instance.prepareToPlay()
            if instance.play() {
                audioPlayer = instance
                playingPath = path
            }
        } catch {
            stop()
        }
    }

    func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingPath = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playingPath = nil
            self.audioPlayer = nil
        }
    }
}

// MARK: - App Picker

private struct AppAudioAppPicker: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [InstalledApp] = []
    @State private var query = ""
    @State private var hasLoaded = false
    let onPick: (InstalledApp) -> Void

    private var filteredApps: [InstalledApp] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return apps }
        return apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.bundleID.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        AppNavigationView {
            List {
                if !hasLoaded {
                    HStack { ProgressView().controlSize(.small) }
                } else if filteredApps.isEmpty {
                    Text(language.text("savebackup.no_apps"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(filteredApps) { app in
                    Button {
                        onPick(app)
                    } label: {
                        HStack(spacing: 10) {
                            AppCardRowIcon(image: app.icon)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(app.bundleID)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(language.text("appaudio.pick_app"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(language.text("common.cancel")) { dismiss() }
                }
            }
            .onAppear {
                guard !hasLoaded else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let loaded = AppSaveBackupService.eligibleApps()
                    DispatchQueue.main.async {
                        apps = loaded
                        hasLoaded = true
                    }
                }
            }
        }
    }
}
