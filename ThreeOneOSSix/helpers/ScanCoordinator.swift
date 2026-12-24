import SwiftUI
import UIKit

/// Shared model for long scans: progress, ETA, hide/stop and background time.
final class ScanCoordinator: ObservableObject {
    @Published var isPresented = false
    @Published var isRunning = false
    @Published var title = ""
    @Published var message = ""
    @Published var completed: Int64 = 0
    @Published var total: Int64 = 0
    @Published var startedAt = Date()

    private(set) var token = ScanToken()
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func begin(title: String, message: String, token: ScanToken = ScanToken()) {
        self.token = token
        self.title = title
        self.message = message
        completed = 0
        total = 0
        startedAt = Date()
        isRunning = true
        isPresented = true
        beginBackgroundTask()
    }

    func update(done: Int64, total: Int64) {
        guard isRunning else { return }
        completed = max(0, done)
        self.total = max(0, total)
    }

    func hide() {
        isPresented = false
    }

    func show() {
        guard isRunning else { return }
        isPresented = true
    }

    func stop() {
        token.cancel()
        finish()
    }

    func finish() {
        isRunning = false
        isPresented = false
        endBackgroundTask()
    }

    var fraction: Double? {
        guard total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    var etaSeconds: Int64? {
        guard total > completed, completed > 0 else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        guard elapsed > 0 else { return nil }
        let perItem = elapsed / Double(completed)
        return Int64(max(1, perItem * Double(total - completed)))
    }

    func statusText(_ language: AppLanguage) -> String {
        guard total > 0 else { return language.text("scan.preparing") }
        var text = language.text("scan.progress", completed, total)
        if let eta = etaSeconds {
            text += " · " + language.text("scan.eta", eta)
        }
        return text
    }

    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "5013 scan") { [weak self] in
            DispatchQueue.main.async {
                self?.finish()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

struct ScanProgressSheet: View {
    @EnvironmentObject private var scan: ScanCoordinator
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme

    var body: some View {
        ZStack {
            theme.canvasBackground.ignoresSafeArea()

            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(theme.accentSoft)
                        .frame(width: 68, height: 68)
                    Circle()
                        .strokeBorder(theme.accent.opacity(0.35), lineWidth: 1.0)
                        .frame(width: 68, height: 68)
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(theme.accent)
                }

                VStack(spacing: 6) {
                    Text(scan.title)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)

                    Text(scan.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 8) {
                    if let fraction = scan.fraction {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .tint(theme.accent)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(theme.accent)
                    }

                    Text(scan.statusText(language))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.accentSoft, in: Capsule())
                }
                .padding(14)
                .glassSurface(cornerRadius: 16, tint: theme.accent)

                HStack(spacing: 12) {
                    Button {
                        scan.hide()
                    } label: {
                        Label(language.text("scan.hide"), systemImage: "eye.slash")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .glassSurface(cornerRadius: 14, tint: theme.accent)
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        scan.stop()
                    } label: {
                        Label(language.text("scan.stop"), systemImage: "stop.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(theme.telemetryRed, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
        .appPresentationMediumDetent()
        .interactiveDismissDisabled()
    }
}

struct ScanRunningBanner: View {
    @EnvironmentObject private var scan: ScanCoordinator
    @Environment(\.appLanguage) private var language
    @Environment(\.appTheme) private var theme

    var body: some View {
        Button {
            scan.show()
        } label: {
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                    .tint(theme.accent)
                Text(language.text("scan.banner"))
                    .font(.caption.weight(.semibold))
                if scan.total > 0 {
                    Text("\(scan.completed)/\(scan.total)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(theme.accentSoft, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .glassSurface(cornerRadius: 99, tint: theme.accent)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
    }
}