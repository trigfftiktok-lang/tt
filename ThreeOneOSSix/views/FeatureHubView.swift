import SwiftUI

/// A local feature dashboard that adapts to the actual window width.
struct FeatureHubView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appTheme) private var theme
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var draftCoordinator: PatchDraftCoordinator
    @EnvironmentObject private var taskCenter: MigrationTaskCenter
    @ObservedObject private var airLift = AirLiftService.shared
    let onOpenSettings: () -> Void
    let onOpenLogs: () -> Void

    var body: some View {
        AppNavigationView {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        heroTelemetryCard(availableWidth: geometry.size.width)
                        LazyVGrid(columns: featureColumns(for: geometry.size.width), spacing: 14) {
                            if AirLiftService.usesAirLiftHomeMode {
                                NavigationLink {
                                    AirLiftView(wrapsInNavigation: false)
                                } label: {
                                    card(
                                        "airlift.title",
                                        detail: SandboxAccess.needsAirLift ? "airlift.description" : "airlift.fallback_note",
                                        icon: "link",
                                        tint: airLift.isConnected ? theme.telemetryGreen : theme.accent
                                    )
                                }
                            } else {
                                deviceFeatures
                                appFeatures
                                dataFeatures
                            }
                        }
                        .buttonStyle(FeatureCardButtonStyle())
                    }
                    .padding(.horizontal, horizontalSizeClass == .regular ? 24 : 16)
                    .padding(.top, 16)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 1152)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .background { LiquidGlassBackdrop() }
                .navigationTitle(language.text("tab.features"))
                .navigationBarTitleDisplayMode(.inline)
                .appNavigationDestination(isPresented: Binding(
                    get: { draftCoordinator.sharedDestination != nil },
                    set: { if !$0 { draftCoordinator.sharedDestination = nil } }
                )) {
                    sharedDocumentDestination
                }
                .onAppear {
                    taskCenter.refreshPendingResumes()
                    if AirLiftService.usesAirLiftHomeMode {
                        airLift.checkTunnel()
                    }
                }
                .toolbar {
                    AppUtilityToolbar(language: language, onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
                }
            }
        }
    }

    private var deviceFeatures: some View {
        Section {
            NavigationLink { GestaltCardsView() } label: {
                card("home.card.gestalt", detail: "home.card.gestalt_detail", icon: "cpu.fill", tint: theme.accent)
            }
            NavigationLink { KeypadThemeView() } label: {
                card("home.card.keypad", detail: "home.card.keypad_detail", icon: "circle.grid.3x3.fill", tint: theme.accent)
            }
            NavigationLink { SupervisedModeView() } label: {
                card("home.card.supervised", detail: "home.card.supervised_detail", icon: "checkmark.shield.fill", tint: theme.accent)
            }
            NavigationLink { SystemSettingsView() } label: {
                card("home.card.systemsettings", detail: "home.card.systemsettings_detail", icon: "text.bubble.fill", tint: theme.accent)
            }
            NavigationLink { LaunchArtworkView() } label: {
                card("home.card.launchartwork", detail: "home.card.launchartwork_detail", icon: "photo.on.rectangle.angled", tint: theme.accent)
            }
            NavigationLink { AppAudioLibraryView() } label: {
                card("home.card.appaudio", detail: "home.card.appaudio_detail", icon: "speaker.wave.3.fill", tint: theme.accent)
            }
            NavigationLink {
                WallpaperLabView(wrapsInNavigation: false, onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
            } label: {
                card("home.card.wallpapers", detail: "home.card.wallpapers_detail", icon: "photo.stack.fill", tint: theme.accent)
            }
        } header: {
            sectionHeader("home.section.device", count: 7)
        }
    }

    private var appFeatures: some View {
        Section {
            NavigationLink {
                PatchProjectsView(wrapsInNavigation: false, onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
            } label: {
                card("home.card.patches", detail: "home.card.patches_detail", icon: "square.stack.3d.up.fill", tint: theme.accentSecondary)
            }
            NavigationLink {
                RepositoryNewView(wrapsInNavigation: false, onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
            } label: {
                card("home.card.market", detail: "home.card.market_detail", icon: "sparkles", tint: theme.accentSecondary)
            }
            NavigationLink {
                RepositorySourcesView(wrapsInNavigation: false, onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
            } label: {
                card("home.card.sources", detail: "home.card.sources_detail", icon: "shippingbox.fill", tint: theme.accentSecondary)
            }
        } header: {
            sectionHeader("home.section.apps", count: 3)
        }
    }

    private var dataFeatures: some View {
        Section {
            NavigationLink { BackupCenterView() } label: {
                card("home.card.backups", detail: "home.card.backups_detail", icon: "externaldrive.fill", tint: theme.telemetryGreen)
            }
            NavigationLink { AppSaveBackupView() } label: {
                card("home.card.savebackups", detail: "home.card.savebackups_detail", icon: "arrow.down.doc.fill", tint: theme.telemetryGreen)
            }
            NavigationLink { FileReplaceView() } label: {
                card("home.card.filereplace", detail: "home.card.filereplace_detail", icon: "arrowshape.replace.forward.fill", tint: theme.telemetryGreen)
            }
            NavigationLink { MigrationView() } label: {
                card("home.card.migration", detail: "home.card.migration_detail", icon: "arrow.left.arrow.right.square.fill", tint: theme.telemetryGreen, count: taskCenter.pendingResumes.count)
            }
        } header: {
            sectionHeader("home.section.data", count: 4)
        }
    }

    private func sectionHeader(_ key: String, count: Int) -> some View {
        TitaniumSectionHeader(title: language.text(key), countText: "\(count)")
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func featureColumns(for width: CGFloat) -> [GridItem] {
        // Container width also accounts for the sidebar, Split View and Stage Manager.
        let inset: CGFloat = horizontalSizeClass == .regular ? 48 : 32
        let available = max(0, min(width, 1152) - inset)
        let count = dynamicTypeSize >= .xxxLarge ? 1 : max(1, min(3, Int((available + 14) / 314)))
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
    }

    private func card(
        _ titleKey: String,
        detail: String,
        icon: String,
        tint: Color? = nil,
        count: Int = 0
    ) -> some View {
        let resolvedTint = tint ?? theme.accent
        return HStack(alignment: .top, spacing: 14) {
            if !dynamicTypeSize.isAccessibilitySize {
                AppRowIcon(systemName: icon, tint: resolvedTint, symbolSize: 20, frameSize: 46)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(language.text(titleKey))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(language.text(detail))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if count > 0 {
                    Label("\(count)", systemImage: "arrow.clockwise.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(resolvedTint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(resolvedTint.opacity(0.12), in: Capsule())
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 5)
                    .accessibilityHidden(true)
            }
        }
        .padding(17)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .titaniumCard(cornerRadius: 22)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var sharedDocumentDestination: some View {
        switch draftCoordinator.sharedDestination {
        case .some(.patches):
            PatchProjectsView(wrapsInNavigation: false, onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
        case .some(.configurations):
            MigrationConfigBackupView()
        case .some(.backups):
            BackupTabView(wrapsInNavigation: false)
        case .some(.pairing):
            AirLiftView(wrapsInNavigation: false)
        case .some(.files(let directory)):
            FileBrowserView(containerPath: directory.path, title: language.text("shared.received_files"), bundleID: nil)
                .id(directory)
        case .none:
            EmptyView()
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    private func heroTelemetryCard(availableWidth: CGFloat) -> some View {
        let missingGroup = SandboxAccess.needsWorseQuery && SandboxAccess.appGroup == nil
        let usesPairing = AirLiftService.usesAirLiftHomeMode
        let pairingReady = usesPairing && airLift.isConnected
        let needsAttention = usesPairing
            ? !pairingReady
            : (missingGroup || !appState.isSupported || !appState.exploitStatus.isSuccess)
        let statusColor = (!appState.isSupported && !usesPairing) ? theme.telemetryRed : (needsAttention ? theme.telemetryAmber : theme.telemetryGreen)
        let statusLabel = language.text(needsAttention ? "home.hero.attention" : "home.hero.ready")
        let telemetryColumns = Array(
            repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
            count: dynamicTypeSize >= .xxxLarge || availableWidth < 360 ? 1 : 2
        )
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                if dynamicTypeSize < .xxxLarge {
                    AppLogo(size: 62)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("5013")
                            .font(.title.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("v\(appVersion) · \(appBuild)")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(theme.accentSoft, in: Capsule())
                    }
                    Text(language.text("home.hero.suite"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: statusColor.opacity(0.65), radius: 4)
                    .accessibilityHidden(true)
                Text(statusLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(statusColor.opacity(0.12), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(statusColor.opacity(0.28), lineWidth: 0.75)
            )

            LazyVGrid(columns: telemetryColumns, alignment: .leading, spacing: 10) {
                telemetryCell(label: language.text("home.hero.system"), value: "iOS \(AppInfo.osVersion)")
                telemetryCell(label: language.text("home.backend"), value: SandboxAccess.backend.displayName)
            }
            if usesPairing {
                LazyVGrid(columns: telemetryColumns, alignment: .leading, spacing: 10) {
                    telemetryCell(
                        label: language.text("airlift.pairing"),
                        value: language.text(airLift.hasPairing ? "airlift.pairing.present" : "airlift.pairing.missing")
                    )
                    telemetryCell(
                        label: language.text("airlift.tunnel.header"),
                        value: airLift.tunnelState.isReady
                            ? airLift.effectiveTargetHost
                            : language.text("airlift.tunnel.missing")
                    )
                }
            }
            if SandboxAccess.needsWorseQuery {
                telemetryCell(label: language.text("home.app_group"), value: SandboxAccess.appGroup ?? language.text("home.app_group_missing"))
            }
            if missingGroup {
                Label {
                    Text(language.text("home.app_group_warning"))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(theme.telemetryAmber)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.telemetryAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.telemetryAmber.opacity(0.28), lineWidth: 0.75)
                )
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 26, tint: theme.accent)
    }

    private func telemetryCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.footnote, design: .monospaced).weight(.semibold))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(theme.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 0.65)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct FeatureCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
    }
}
