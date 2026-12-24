import SwiftUI

struct LogView: View {
    @ObservedObject var appLog = AppLog.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var language
    @State private var copied = false
    @State private var diagnosticsOnly = false
    var wrapsInNavigation: Bool = true

    private var displayedEntries: [String] {
        diagnosticsOnly ? appLog.entries.filter { $0.contains("[DEV +") } : appLog.entries
    }

    private var shareText: String {
        var lines: [String] = []
        lines.append("5013 Log")
        lines.append("iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) — \(AppInfo.machineName)")
        lines.append("Generated: \(Date())")
        lines.append("")
        lines.append(contentsOf: appLog.entries)
        return lines.joined(separator: "\n")
    }

    var body: some View {
        AppNavigationView(enabled: wrapsInNavigation) {
            Group {
                if displayedEntries.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "apple.terminal")
                            .font(.system(size: AppTheme.emptyIconSize, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(language.text("logs.empty_title"))
                            .font(.title3.bold())
                        Text(language.text(diagnosticsOnly ? "devlogs.empty" : "logs.empty_message"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(32)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(displayedEntries.enumerated()), id: \.offset) { index, entry in
                                    VStack(spacing: 0) {
                                        Text(entry)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.primary)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.vertical, 11)

                                        if index < displayedEntries.count - 1 {
                                            Divider()
                                        }
                                    }
                                    .id(index)
                                    .accessibilityLabel(language.text("accessibility.log_entry", Int64(index + 1), entry))
                                }
                            }
                            .padding(AppTheme.pageInset)
                            .background(AppTheme.consoleBackground)
                        }
                        .onChange(of: displayedEntries.last) { _ in
                            let count = displayedEntries.count
                            guard count > 0 else { return }
                            // Batches may arrive faster than a scroll animation
                            // finishes. Keep live diagnostics responsive.
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker(language.text("logs.title"), selection: $diagnosticsOnly) {
                    Text(language.text("devlogs.all")).tag(false)
                    Text(language.text("devlogs.diagnostics")).tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, AppTheme.pageInset)
                .padding(.vertical, 8)
                .background(AppTheme.consoleBackground)
            }
            .background(AppTheme.consoleBackground.ignoresSafeArea())
            .navigationTitle(language.text("logs.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(language.text("logs.clear"), role: .destructive) { appLog.clear() }
                        .disabled(appLog.entries.isEmpty)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    NavigationLink {
                        PaginatedTextView(text: shareText, titleKey: "logs.title")
                    } label: {
                        Image(systemName: "text.page")
                    }
                    .disabled(appLog.entries.isEmpty)
                    .accessibilityLabel(language.text("logs.paginated"))

                    Button {
                        UIPasteboard.general.string = shareText
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(appLog.entries.isEmpty)
                    .accessibilityLabel(language.text("logs.copy"))

                    DiagnosticLogExportButton(iconOnly: true)

                    Button { dismiss() } label: {
                        Text(language.text("common.done"))
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }
}

struct DiagnosticLogExportButton: View {
    @Environment(\.appLanguage) private var language
    @State private var isPreparing = false
    var iconOnly = false

    var body: some View {
        Button {
            isPreparing = true
            let entries = AppLog.shared.snapshot()
            let header = [
                "5013 diagnostics — \(buildStamp)",
                "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) — \(AppInfo.machineName)",
                "Backend: \(SandboxAccess.backend.displayName)",
                "Generated: \(Date())",
                "Detailed diagnostics: \(DiagnosticLogging.isEnabled)",
                "DEV +seconds: elapsed since logger initialization; t=Unix timestamp.",
                "Native stdout/stderr has timestamps but no Swift call site.",
                "History: latest \(AppLog.maximumEntries) entries, up to \(AppLog.maximumEntryBytes) bytes each."
            ]
            Task { @MainActor in
                defer { isPreparing = false }
                do {
                    let url = try await DiagnosticLogExport.prepare(entries: entries, header: header, scanURL: ScanDiagnostics.logURL)
                    ActivitySharePresenter.present(items: [url])
                } catch {
                    log("diagnostics.export: \(error.localizedDescription)")
                    AppNoticeCenter.shared.show(kind: .error, title: language.text("devlogs.export"), message: language.errorText(error))
                }
            }
        } label: {
            if isPreparing {
                ProgressView()
            } else if iconOnly {
                Image(systemName: "square.and.arrow.up")
            } else {
                Label(language.text("devlogs.export"), systemImage: "square.and.arrow.up")
            }
        }
        .disabled(isPreparing)
        .accessibilityLabel(language.text("devlogs.export"))
    }
}
