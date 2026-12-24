import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct AirLiftView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var service = AirLiftService.shared
    @State private var showPairingImporter = false
    @State private var showDirectoryImporter = false
    @State private var sourceDirectory: URL?
    @State private var targetDirectory = "/var/mobile/Documents"
    @State private var showRisk = false
    @State private var pickerError: String?
    var wrapsInNavigation = true

    private var canConnect: Bool {
        AirLiftService.canConnectOnCurrentOS
    }

    private var trimmedTarget: String {
        targetDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hostValid: Bool {
        AirLiftService.isValidHost(service.targetHost.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var statusAccent: Color {
        switch service.statusKey {
        case "airlift.status.ready", "airlift.status.sent":
            return .green
        case "airlift.status.imported", "airlift.status.running":
            return theme.accent
        default:
            return .secondary
        }
    }

    private var tunnelColor: Color {
        switch service.tunnelState {
        case .connected(_, _, true): return .green
        case .connected(_, _, false), .hostUnreachable: return .orange
        case .vpnMissing: return .red
        case .checking: return theme.accent
        case .unknown: return .secondary
        }
    }

    private var tunnelStatusText: String {
        switch service.tunnelState {
        case .unknown, .checking:
            return language.text("airlift.tunnel.checking")
        case .connected(let iface, let ip, true):
            return language.text("airlift.tunnel.connected", iface, ip)
        case .connected(let iface, _, false), .hostUnreachable(let iface):
            return language.text("airlift.tunnel.unreachable", iface)
        case .vpnMissing:
            return language.text("airlift.tunnel.missing")
        }
    }

    private var pairingFormatBadge: String? {
        guard let format = service.pairingFormat else { return nil }
        switch format {
        case .remotePairing: return "Remote Pairing"
        case .lockdown: return "Lockdown"
        }
    }

    var body: some View {
        AppNavigationView(enabled: wrapsInNavigation) {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        AppRowIcon(
                            systemName: canConnect ? "link.circle.fill" : "key.icloud.fill",
                            tint: canConnect ? theme.accent : Color.secondary,
                            symbolSize: 22,
                            frameSize: 46
                        )
                        VStack(alignment: .leading, spacing: 6) {
                            if SandboxAccess.needsAirLift {
                                Text(language.text("airlift.description"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if AirLiftService.usesAirLiftHomeMode {
                                Text(language.text("airlift.fallback_note"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if canConnect {
                                Text(language.text("airlift.not_needed"))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(language.text("airlift.storage_only"))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if canConnect {
                                Text(language.text("airlift.requirements"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(language.text("airlift.limits"))
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section(language.text("airlift.pairing")) {
                    HStack(spacing: 10) {
                        Image(systemName: service.hasPairing ? "checkmark.seal.fill" : "exclamationmark.circle")
                            .foregroundStyle(service.hasPairing ? Color.green : Color.orange)
                        Text(language.text(service.hasPairing ? "airlift.pairing.present" : "airlift.pairing.missing"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if let badge = pairingFormatBadge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(theme.accentSoft, in: Capsule())
                                .foregroundStyle(theme.accent)
                        }
                    }
                    Button {
                        pickerError = nil
                        showPairingImporter = true
                    } label: {
                        Label(language.text("airlift.import"), systemImage: "square.and.arrow.down")
                            .foregroundStyle(theme.accent)
                    }
                    Button(role: .destructive) {
                        service.removePairing()
                    } label: {
                        Label(language.text("airlift.remove"), systemImage: "trash")
                    }
                    .disabled(!service.hasPairing)
                }
                .disabled(service.isBusy)

                Section(language.text("airlift.tunnel.header")) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(tunnelColor)
                            .frame(width: 9, height: 9)
                        Text(tunnelStatusText)
                            .font(.subheadline.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if service.tunnelState == .checking {
                            ProgressView().controlSize(.small)
                        }
                    }
                    HStack(spacing: 10) {
                        TextField(language.text("airlift.host.label"), text: $service.targetHost)
                            .font(.system(.footnote, design: .monospaced))
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if service.effectiveTargetHost != AirLiftService.defaultTargetHost || !hostValid {
                            Button(language.text("airlift.host.reset")) {
                                service.resetTargetHost()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                        }
                    }
                    if !hostValid {
                        Label(language.text("airlift.error.host_invalid"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Button {
                        service.checkTunnel()
                    } label: {
                        Label(language.text("airlift.tunnel.check"), systemImage: "network")
                            .foregroundStyle(theme.accent)
                    }
                    .disabled(service.isBusy || service.tunnelState == .checking)
                }

                Section(language.text("airlift.connection")) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(statusAccent)
                            .frame(width: 9, height: 9)
                        Text(language.text(service.statusKey))
                            .font(.subheadline.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if service.isBusy {
                            ProgressView().controlSize(.small)
                        }
                    }
                    Button {
                        service.probe()
                    } label: {
                        Label(language.text("airlift.probe"), systemImage: "antenna.radiowaves.left.and.right")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(service.isBusy || !service.hasPairing || !canConnect || !hostValid)
                    Text(language.text("airlift.probe.detail"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = service.errorMessage ?? pickerError {
                        Label(language.hasText(error) ? language.text(error) : error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }

                Section(language.text("airlift.transfer")) {
                    Button {
                        pickerError = nil
                        showDirectoryImporter = true
                    } label: {
                        Label(language.text("airlift.source"), systemImage: "folder.badge.plus")
                    }
                    if let sourceDirectory {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill")
                                .font(.caption)
                                .foregroundStyle(theme.accent)
                            Text(sourceDirectory.lastPathComponent)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    TextField(language.text("airlift.target"), text: $targetDirectory)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text(language.text("airlift.transfer.detail"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        showRisk = true
                    } label: {
                        Label(language.text("airlift.write"), systemImage: "arrow.up.doc.fill")
                    }
                    .disabled(!service.hasPairing || sourceDirectory == nil || trimmedTarget.isEmpty || !hostValid)
                }
                .disabled(service.isBusy || !canConnect)

                if canConnect {
                    Section(language.text("airlift.quick_apps")) {
                        Button {
                            openExternalApp(["localdevvpn://", "stosvpn://"])
                        } label: {
                            Label(language.text("airlift.open_vpn"), systemImage: "lock.shield")
                                .foregroundStyle(theme.accent)
                        }
                        Button {
                            openExternalApp(["ibooks://"])
                        } label: {
                            Label(language.text("airlift.open_books"), systemImage: "books.vertical")
                                .foregroundStyle(theme.accent)
                        }
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label(language.text("airlift.open_settings"), systemImage: "gear")
                                .foregroundStyle(theme.accent)
                        }
                    }
                }

            }
            .appGroupedFormStyle()
            .appScrollContentBackgroundHidden()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .background { LiquidGlassBackdrop() }
            .navigationTitle(language.text("airlift.title"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                service.checkTunnel()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    service.checkTunnel()
                }
            }
            .sheet(isPresented: $showPairingImporter) {
                // Providers can assign pairing records different UTIs. Let
                // users select the file, then validate its contents on import.
                // Copy it locally so provider access survives picker dismissal.
                FileDocumentPicker(
                    allowedContentTypes: [.item],
                    copiesSelectedDocument: true,
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showPairingImporter = false
                        do {
                            guard let url = try result.get().first else { return }
                            pickerError = nil
                            service.importPairing(at: url)
                        } catch { pickerError = error.localizedDescription }
                    },
                    onCancel: { showPairingImporter = false }
                )
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $showDirectoryImporter,
                          allowedContentTypes: [.folder],
                          allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first else { return }
                    pickerError = nil
                    sourceDirectory = url
                } catch { pickerError = error.localizedDescription }
            }
            .sheet(isPresented: $showRisk) {
                RiskConfirmationView(titleKey: "airlift.write", riskKey: "airlift.risk", confirmActionKey: "airlift.write") {
                    guard let sourceDirectory else { return }
                    service.writeDirectory(from: sourceDirectory, to: trimmedTarget)
                }
                .environment(\.appLanguage, language)
                .environment(\.appTheme, theme)
            }
        }
    }

    private func openExternalApp(_ candidates: [String]) {
        guard let first = candidates.first, let url = URL(string: first) else { return }
        UIApplication.shared.open(url) { opened in
            if !opened, candidates.count > 1 {
                openExternalApp(Array(candidates.dropFirst()))
            } else if !opened, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(settingsURL)
            }
        }
    }
}
