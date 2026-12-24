import SwiftUI

/// Supervised Mode page (Regitela parity): shows the current state, flips
/// it behind the full-screen risk confirmation. The MDM warning is explicit
/// because flipping supervision on an MDM-managed device breaks the
/// management relationship.
struct SupervisedModeView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme
    @State private var isSupervised: Bool?
    @State private var isBusy = false
    @State private var showConfirmation = false
    @State private var pendingValue = false
    @State private var hasLoaded = false

    var body: some View {
        List {
            BackendNoticeBanner(unavailableKey: "backend.notice.supervised")
            Section {
                LabeledContent(language.text("supervised.state")) {
                    Text(stateText)
                        .foregroundStyle(isSupervised == true ? theme.accent : Color.secondary)
                        .font(.headline.monospacedDigit())
                }
            } header: {
                Label(language.text("supervised.header"), systemImage: "checkmark.shield")
            } footer: {
                Text(SupervisedModeService.plistPath)
                    .font(.caption2.monospaced())
            }

            Section {
                Button {
                    pendingValue = true
                    showConfirmation = true
                } label: {
                    Label(language.text("supervised.enable"), systemImage: "shield.lefthalf.filled")
                }
                .disabled(isBusy || isSupervised == true)

                Button(role: .destructive) {
                    pendingValue = false
                    showConfirmation = true
                } label: {
                    Label(language.text("supervised.disable"), systemImage: "shield.slash")
                }
                .disabled(isBusy || isSupervised == false)

                Button {
                    reload()
                } label: {
                    Label(language.text("supervised.refresh"), systemImage: "arrow.clockwise")
                }
                .disabled(isBusy)
            } footer: {
                Text(language.text("supervised.warning"))
            }

            if let errorNote {
                Section {
                    Text(errorNote)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle(language.text("supervised.title"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { reload() }
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            reload()
        }
        .sheet(isPresented: $showConfirmation) {
            RiskConfirmationView(
                titleKey: pendingValue ? "supervised.enable" : "supervised.disable",
                riskKey: "risk.supervised",
                confirmActionKey: "common.confirm"
            ) {
                apply(pendingValue)
            }
            .environment(\.appLanguage, language)
            .environment(\.appTheme, theme)
        }
        .overlay {
            if isBusy {
                GlassProgressHUD(title: language.text("supervised.title"))
            }
        }
    }

    private var stateText: String {
        switch isSupervised {
        case .some(true): return language.text("supervised.on")
        case .some(false): return language.text("supervised.off")
        case .none: return language.text("supervised.unknown")
        }
    }

    private var errorNote: String? {
        nil // reserved: surfaced through alerts for now
    }

    private func reload() {
        isBusy = true
        DispatchQueue.global(qos: .utility).async {
            let state = SupervisedModeService.currentState()
            DispatchQueue.main.async {
                isSupervised = state
                isBusy = false
            }
        }
    }

    private func apply(_ value: Bool) {
        guard SandboxAccess.hasDirectFileAccessBackend else {
            AppNoticeCenter.shared.show(
                kind: .warning,
                title: language.text("supervised.title"),
                message: language.text("airlift.error.unavailable")
            )
            return
        }
        guard !isBusy else { return }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try SupervisedModeService.apply(value)
                let refreshed = SupervisedModeService.currentState()
                DispatchQueue.main.async {
                    isSupervised = refreshed
                    isBusy = false
                    SoundEffects.play(.success)
                    AppNoticeCenter.shared.show(
                        kind: .success,
                        title: language.text("supervised.title"),
                        message: stateText
                    )
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    AppNoticeCenter.shared.show(
                        kind: .error,
                        title: language.text("supervised.title"),
                        message: language.errorText(error)
                    )
                }
            }
        }
    }
}
