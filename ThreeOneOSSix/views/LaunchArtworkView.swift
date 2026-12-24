import SwiftUI
import PhotosUI
import CoreGraphics
import UIKit

/// Launch-artwork customization: replaces the app's SpringBoard snapshot
/// cache images with a user photo rendered at each snapshot's dimensions.
/// The app bundle is untouched; respring (or a launcher restart) refreshes
/// what the launcher shows.
struct LaunchArtworkView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var showPicker = false
    @State private var app: InstalledApp?
    @State private var groups: [LaunchArtworkService.SnapshotGroup] = []
    @State private var isLoadingGroups = false
    @State private var isShowingPhotoPicker = false
    @State private var selectedImage: CGImage?
    @State private var riskShowing = false
    @State private var isRunning = false
    @State private var resultMessage: String?

    var body: some View {
        List {
            appSection
            if let app = app {
                healthSection
                photoSection
            }
            if let message = resultMessage {
                Section {
                    GlassInlineNoticeCard(
                        kind: .success,
                        title: language.text("launchartwork.title"),
                        message: message
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .appScrollContentBackgroundHidden()
        .background { LiquidGlassBackdrop() }
        .navigationTitle(language.text("launchartwork.title"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPicker) {
            LaunchArtworkAppPicker { picked in
                showPicker = false
                selectApp(picked)
            }
        }
        .sheet(isPresented: $riskShowing) {
            RiskConfirmationView(
                titleKey: "launchartwork.title",
                riskKey: "risk.launchArtwork",
                confirmActionKey: "risk.launchArtwork.confirm_action",
                onCancel: nil,
                onConfirm: { run() }
            )
            .environment(\.appLanguage, language)
            .environment(\.appTheme, theme)
        }
        .overlay {
            if isRunning {
                GlassProgressHUD(title: language.text("launchartwork.title"))
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var appSection: some View {
        Section {
            Button {
                showPicker = true
            } label: {
                if let app = app {
                    HStack(spacing: 10) {
                        AppCardRowIcon(image: app.icon)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.displayName).font(.subheadline.weight(.medium))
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
                    Label(language.text("launchartwork.pick_app"), systemImage: "square.grid.2x2")
                }
            }
        } header: {
            Text(language.text("launchartwork.section.app"))
        }
    }

    @ViewBuilder
    private var healthSection: some View {
        Section {
            if isLoadingGroups {
                HStack { ProgressView().controlSize(.small) }
            } else if groups.isEmpty {
                Text(language.text("launchartwork.no_snapshots"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text((group.directoryPath as NSString).lastPathComponent)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(language.text("launchartwork.group_files", Int64(group.files.count)))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 14) {
                            Button {
                                saveToPhotos(group: group)
                            } label: {
                                Label(language.text("launchartwork.save_photos"), systemImage: "square.and.arrow.down")
                                    .font(.caption)
                                    .foregroundStyle(theme.accent)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isRunning || !group.isEditable)

                            Button(role: .destructive) {
                                restore(group: group)
                            } label: {
                                Label(language.text("launchartwork.restore_group"), systemImage: "arrow.uturn.backward")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isRunning)
                        }
                    }
                }
            }
        } header: {
            Text(language.text("launchartwork.section.snapshots"))
        } footer: {
            Text(language.text("launchartwork.snapshots_footer"))
        }
    }

    @ViewBuilder
    private var photoSection: some View {
        Section {
            Button {
                isShowingPhotoPicker = true
            } label: {
                Label(language.text("launchartwork.pick_photo"), systemImage: "photo")
            }
            .disabled(groups.allSatisfy { !$0.isEditable })
            .sheet(isPresented: $isShowingPhotoPicker) {
                LaunchArtworkPhotoPicker { cgImage in
                    if let cgImage {
                        selectedImage = cgImage
                    }
                    isShowingPhotoPicker = false
                }
            }

            if selectedImage != nil {
                Button {
                    riskShowing = true
                } label: {
                    Label(language.text("launchartwork.apply"), systemImage: "paintbrush.fill")
                        .font(.body.weight(.semibold))
                }
                .disabled(isRunning)
            }
        } footer: {
            Text(language.text("launchartwork.apply_footer"))
        }
    }

    // MARK: - Actions

    private func selectApp(_ picked: InstalledApp) {
        app = picked
        groups = []
        resultMessage = nil
        isLoadingGroups = true
        let container = picked.containerPath
        let bundleID = picked.bundleID
        DispatchQueue.global(qos: .userInitiated).async {
            let grant = ContainerStore.grantContainerAccess(container)
            defer {
                if grant >= 0 { SandboxAccess.release(grant) }
            }
            let found = LaunchArtworkService.locateSnapshotGroups(
                containerPath: container, bundleID: bundleID
            )
            DispatchQueue.main.async {
                groups = found
                isLoadingGroups = false
            }
        }
    }

    private func restore(group: LaunchArtworkService.SnapshotGroup) {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("launchartwork.title"),
                message: language.text("airlift.error.unavailable")
            )
            return
        }
        guard !isRunning else { return }
        isRunning = true
        let target = group
        let containerPath = app?.containerPath
        DispatchQueue.global(qos: .userInitiated).async {
            let grant = containerPath.map { ContainerStore.grantContainerAccess($0) } ?? -1
            defer {
                if grant >= 0 { SandboxAccess.release(grant) }
            }
            let count = LaunchArtworkService.restoreGroup(target)
            DispatchQueue.main.async {
                isRunning = false
                let msg = language.text("launchartwork.restored", Int64(count))
                resultMessage = msg
                AppNoticeCenter.shared.show(
                    kind: .success,
                    title: language.text("launchartwork.title"),
                    message: msg
                )
                if let currentApp = app {
                    selectApp(currentApp)
                }
            }
        }
    }

    private func saveToPhotos(group: LaunchArtworkService.SnapshotGroup) {
        guard !isRunning, let containerPath = app?.containerPath else { return }
        isRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let grant = ContainerStore.grantContainerAccess(containerPath)
            defer {
                if grant >= 0 { SandboxAccess.release(grant) }
            }
            var images: [UIImage] = []
            for file in group.files {
                if let data = try? Data(contentsOf: URL(fileURLWithPath: file.path)),
                   let image = UIImage(data: data) {
                    images.append(image)
                }
            }
            DispatchQueue.main.async {
                isRunning = false
                guard !images.isEmpty else {
                    AppNoticeCenter.shared.show(
                        kind: .warning,
                        title: language.text("launchartwork.title"),
                        message: language.text("launchartwork.no_snapshots")
                    )
                    return
                }
                for image in images {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                }
                SoundEffects.play(.success)
                let msg = language.text("launchartwork.saved_photos", Int64(images.count))
                resultMessage = msg
                AppNoticeCenter.shared.show(
                    kind: .success,
                    title: language.text("launchartwork.title"),
                    message: msg
                )
            }
        }
    }

    private func run() {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("launchartwork.title"),
                message: language.text("airlift.error.unavailable")
            )
            return
        }
        let editableGroups = groups.filter { $0.isEditable }
        guard !isRunning, let app = app, let image = selectedImage, !editableGroups.isEmpty else {
            return
        }
        isRunning = true
        let token = CancellationToken()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let grant = ContainerStore.grantContainerAccess(app.containerPath)
                defer {
                    if grant >= 0 { SandboxAccess.release(grant) }
                }
                var totalReplaced = 0
                for group in editableGroups {
                    totalReplaced += try LaunchArtworkService.replaceAll(
                        with: image, in: group, token: token
                    )
                }
                let count = totalReplaced
                DispatchQueue.main.async {
                    isRunning = false
                    let msg = language.text("launchartwork.done", Int64(count))
                    resultMessage = msg
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("launchartwork.title"),
                        message: msg
                    )
                    selectApp(app)
                }
            } catch {
                DispatchQueue.main.async {
                    isRunning = false
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("launchartwork.error.title"),
                        message: String(describing: error)
                    )
                }
            }
        }
    }
}

// MARK: - App picker (single pick)

private struct LaunchArtworkPhotoPicker: UIViewControllerRepresentable {
    let onComplete: (CGImage?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onComplete: (CGImage?) -> Void

        init(onComplete: @escaping (CGImage?) -> Void) {
            self.onComplete = onComplete
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else {
                DispatchQueue.main.async {
                    self.onComplete(nil)
                }
                return
            }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                let uiImage = object as? UIImage
                let cgImage = uiImage.flatMap(Self.normalizedCGImage(from:))
                DispatchQueue.main.async {
                    self.onComplete(cgImage)
                }
            }
        }

        private static func normalizedCGImage(from image: UIImage) -> CGImage? {
            if image.imageOrientation == .up, let cgImage = image.cgImage {
                return cgImage
            }
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = image.scale
            let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
            let rendered = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
            return rendered.cgImage
        }
    }
}

struct LaunchArtworkAppPicker: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [InstalledApp] = []
    @State private var hasLoaded = false
    let onPick: (InstalledApp) -> Void

    var body: some View {
        AppNavigationView {
            List {
                if apps.isEmpty {
                    HStack { ProgressView().controlSize(.small) }
                }
                ForEach(apps) { app in
                    Button {
                        onPick(app)
                    } label: {
                        HStack(spacing: 10) {
                            AppCardRowIcon(image: app.icon)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName).font(.subheadline.weight(.medium))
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
            .navigationTitle(language.text("launchartwork.pick_app"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(language.text("common.cancel")) { dismiss() }
                }
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                DispatchQueue.global(qos: .userInitiated).async {
                    let loaded = AppSaveBackupService.eligibleApps()
                    DispatchQueue.main.async { apps = loaded }
                }
            }
        }
    }
}
