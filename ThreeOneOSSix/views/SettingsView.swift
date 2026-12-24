import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var themeManager: AppThemeManager
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    // Mirrors SoundEffects.isEnabled so the effect player reads one source of
    // truth (UserDefaults) while the toggle gets @AppStorage semantics.
    @AppStorage("sound.effects.enabled") private var soundEffectsEnabled = true
    @AppStorage(DiagnosticLogging.storageKey) private var detailedDiagnosticsEnabled = false
    // Gates high-risk experimental flows (Siri AI experimental mode) behind
    // an explicit opt-in; the flows stay hidden until this is on.
    @AppStorage(FeatureVisibility.developerModeStorageKey) private var experimentalFeaturesEnabled = false
    @State private var updateStatus: String?
    @State private var isCheckingUpdate = false

    private func checkUpdateManually() {
        isCheckingUpdate = true
        updateStatus = nil
        Task {
            // Manual check uses the outcome-bearing probe: "already latest"
            // and "the probe itself failed" must not collapse into one line.
            let outcome = await AppUpdateChecker.checkWithOutcome()
            await MainActor.run {
                isCheckingUpdate = false
                switch outcome {
                case .updateAvailable(let offer):
                    updateStatus = language.text("settings.update_new", offer.version)
                case .upToDate:
                    updateStatus = language.text("settings.update_latest")
                case .failure(let reason):
                    switch reason {
                    case .offline:
                        updateStatus = language.text("update.failure.offline")
                    case .httpStatus(let code):
                        updateStatus = language.text("update.failure.http", Int64(code))
                    case .badResponse:
                        updateStatus = language.text("update.failure.bad_response")
                    case .other(let detail):
                        updateStatus = language.text("update.failure.other") + " " + detail
                    }
                }
            }
        }
    }

    var body: some View {
        AppNavigationView {
            Form {
                Section {
                    HStack(alignment: .center, spacing: 16) {
                        AppLogo(size: 62)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("5013")
                                    .font(.title2.weight(.bold))
                                Text("v\(appVersion)")
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(theme.accentSoft, in: Capsule())
                            }
                            Text(Bundle.main.bundleIdentifier ?? "bannei.id.vn")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(language.text("home.hero.suite"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 10)
                }

                Section {
                    TitaniumThemeSwatchStrip(selectedPreset: themeManager.selectedPreset) { preset in
                        themeManager.select(preset)
                    }
                    .environment(\.appTheme, themeManager.palette)
                    .padding(.vertical, 4)
                } header: {
                    Text(language.text("settings.theme"))
                } footer: {
                    Text(language.text("settings.theme_footer"))
                }

                Section(language.text("settings.language")) {
                    languagePicker
                }

                Section {
                    NavigationLink {
                        BackupCenterView()
                    } label: {
                        Label(
                            language.text("backup.title"),
                            systemImage: "externaldrive.badge.timemachine"
                        )
                    }

                    NavigationLink {
                        AcknowledgementsView()
                    } label: {
                        Label(
                            language.text("ack.title"),
                            systemImage: "heart.text.square.fill"
                        )
                    }

                    RespringButton()
                } header: {
                    Text(language.text("settings.backup"))
                }

                Section {
                    Toggle(isOn: $soundEffectsEnabled) {
                        Label(
                            language.text("settings.sound_effects"),
                            systemImage: "speaker.wave.2"
                        )
                    }
                    // W5d: store-artwork fallback for icon-less migration
                    // rows; off keeps the app fully offline.
                    Toggle(isOn: Binding(
                        get: { StoreIconFallbackService.isEnabled },
                        set: { StoreIconFallbackService.setEnabled($0) }
                    )) {
                        Label(
                            language.text("settings.storeicon_fallback"),
                            systemImage: "network"
                        )
                    }
                } header: {
                    Text(language.text("settings.sound_effects"))
                } footer: {
                    Text(language.text("settings.sound_effects_footer"))
                }

                Section {
                    Button {
                        checkUpdateManually()
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                Label(
                                    language.text("settings.check_update"),
                                    systemImage: "arrow.triangle.down.circle"
                                )
                                Spacer(minLength: 8)
                                if isCheckingUpdate {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            if let updateStatus {
                                Text(updateStatus)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .disabled(isCheckingUpdate)

                } header: {
                    Text(language.text("settings.update_header"))
                } footer: {
                    Text(language.text("settings.update_footer"))
                }

                Section {
                    Toggle(isOn: $experimentalFeaturesEnabled) {
                        Label(
                            language.text("settings.experimental"),
                            systemImage: "flask"
                        )
                    }
                } header: {
                    Text(language.text("settings.experimental_header"))
                } footer: {
                    Text(language.text("settings.experimental_footer"))
                }

                Section {
                    Toggle(isOn: Binding(
                        get: { detailedDiagnosticsEnabled },
                        set: {
                            detailedDiagnosticsEnabled = $0
                            DiagnosticLogging.setEnabled($0)
                            log("Detailed diagnostics \($0 ? "enabled" : "disabled")")
                        }
                    )) {
                        Label(language.text("devlogs.toggle"), systemImage: "hammer.fill")
                    }
                    NavigationLink {
                        LogView(wrapsInNavigation: false)
                    } label: {
                        Label(language.text("devlogs.open"), systemImage: "apple.terminal")
                    }
                    DiagnosticLogExportButton()
                } header: {
                    Text(language.text("devlogs.section"))
                } footer: {
                    Text(language.text("devlogs.footer"))
                }

                if WallpaperFeatureSupportPolicy.isSupported(
                    major: AppInfo.versionTuple.major
                ) {
                    Section {
                        NavigationLink {
                            WallpaperResetSettingsView()
                        } label: {
                            Label(
                                language.text("wallpaper.reset"),
                                systemImage: "arrow.counterclockwise"
                            )
                        }
                    } header: {
                        Text(language.text("tab.wallpapers"))
                    } footer: {
                        Text(language.text("wallpaper.reset_settings_footer"))
                    }
                }

                Section(language.text("common.device")) {
                    NavigationLink(language.text("airlift.title")) {
                        AirLiftView(wrapsInNavigation: false)
                    }
                    LabeledContent(language.text("dashboard.hardware_model"), value: AppInfo.displayMachineName)
                    LabeledContent(language.text("settings.ios_version"), value: "\(AppInfo.osVersion) (\(AppInfo.osBuild))")
                    LabeledContent(language.text("settings.access_backend"), value: SandboxAccess.backend.displayName)
                    LabeledContent(language.text("settings.app_group"), value: appGroupStatus)
                }

                Section {
                    LabeledContent(language.text("settings.current_version")) {
                        Text(language.text(appState.isSupported ? "settings.supported" : "settings.unsupported"))
                            .foregroundStyle(appState.isSupported ? Color.green : Color.red)
                    }
                    LabeledContent("iOS 15", value: ExploitSupportPolicy.verifiedIOS15Range)
                    LabeledContent("iOS 16", value: ExploitSupportPolicy.verifiedIOS16Range)
                    LabeledContent("iOS 17", value: ExploitSupportPolicy.verifiedIOS17Range)
                    LabeledContent("iOS 18", value: ExploitSupportPolicy.verifiedIOS18Range)
                    LabeledContent(
                        "iOS 26",
                        value: "\(ExploitSupportPolicy.verifiedIOS26BadQueryRange) · \(ExploitSupportPolicy.verifiedIOS26WorseQueryRange) · \(ExploitSupportPolicy.verifiedIOS26AirLiftFallbackRange)"
                    )
                    LabeledContent("iOS 27", value: ExploitSupportPolicy.verifiedIOS27Range)
                    LabeledContent("iOS 27.3", value: ExploitSupportPolicy.verifiedIOS27BuildGatedRange)
                } header: {
                    Text(language.text("settings.verified_versions"))
                } footer: {
                    Text(language.text("settings.supported_versions_footer"))
                }

            }
            .appGroupedFormStyle()
            .appScrollContentBackgroundHidden()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .background { LiquidGlassBackdrop() }
            .environment(\.appTheme, themeManager.palette)
            .tint(theme.accent)
            .navigationTitle(language.text("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    RespringButton {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(theme.accent)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(language.text("respring.title"))
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: {
                        Text(language.text("common.done"))
                            .fontWeight(.semibold)
                            .frame(minHeight: 44)
                    }
                }
            }
        }
    }


    @ViewBuilder
    private var languagePicker: some View {
        // Four translated names need more room than a compact phone allows.
        if horizontalSizeClass == .regular && dynamicTypeSize < .xxxLarge {
            Picker(language.text("settings.language"), selection: $languageCode) {
                languageOptions
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minHeight: 44)
        } else {
            Picker(language.text("settings.language"), selection: $languageCode) {
                languageOptions
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
        }
    }

    private var languageOptions: some View {
        ForEach(AppLanguage.allCases) { option in
            Text(option.displayName).tag(option.rawValue)
        }
    }

    private func contactLabel(_ title: String, systemImage: String, account: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: systemImage)
            Text(account)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "AppReleaseDisplayVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "1.0"
    }

    private var appGroupStatus: String {
        guard SandboxAccess.needsWorseQuery else { return "—" }
        return SandboxAccess.appGroup ?? language.text("settings.app_group_missing")
    }

}
