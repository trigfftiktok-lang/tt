import SwiftUI

struct FolderPatchSelectionView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let containerRoot: URL
    let folder: URL
    let onCreate: ([PatchDraftCandidate]) -> Void

    @State private var candidates: [PatchDraftCandidate] = []
    @State private var selectedIDs = Set<String>()
    @State private var isLoading = true
    @State private var validationMessageKey: String?

    private var selectedCandidates: [PatchDraftCandidate] {
        candidates.filter { selectedIDs.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedCandidates.reduce(0) { $0 + $1.byteCount }
    }

    var body: some View {
        AppNavigationView {
            Group {
                if isLoading {
                    GlassProgressHUD(
                        title: language.text("patch.folder_scanning"),
                        showBackdrop: false
                    )
                } else if candidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                            .foregroundStyle(.secondary)
                        Text(language.text("patch.folder_empty"))
                            .font(.headline)
                        Text(language.text("patch.folder_empty_message"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    fileList
                }
            }
            .navigationTitle(language.text("patch.select_files"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("patch.add_selected")) {
                        let selection = selectedCandidates
                        dismiss()
                        onCreate(selection)
                    }
                    .disabled(selectedIDs.isEmpty)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(selectionActionTitle, action: toggleAll)
                }
            }
            .task { loadCandidates() }
        }
    }

    private var fileList: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 34, height: 34)
                        .background(AppTheme.accent.opacity(0.14), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(selectedIDs.count) / \(candidates.count)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(ByteCountFormatter.string(fromByteCount: selectedTotalBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassSurface(cornerRadius: 16, tint: AppTheme.accent)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
            }
            if let validationMessageKey {
                Section {
                    GlassInlineNoticeCard(
                        kind: .error,
                        title: language.text("common.failed"),
                        message: language.text(validationMessageKey)
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                ForEach(candidates) { candidate in
                    Button {
                        toggle(candidate)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.fill")
                                .foregroundStyle(AppTheme.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.url.lastPathComponent)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(candidate.relativePath)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 5) {
                                Image(systemName: selectedIDs.contains(candidate.id)
                                      ? "checkmark.circle.fill"
                                      : "circle")
                                    .foregroundStyle(selectedIDs.contains(candidate.id)
                                                     ? AppTheme.accent
                                                     : Color.secondary)
                                Text(ByteCountFormatter.string(
                                    fromByteCount: candidate.byteCount,
                                    countStyle: .file
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(language.text("patch.selected_count", Int64(selectedIDs.count)))
                    .textCase(nil)
            } footer: {
                Text(language.text("patch.folder_selection_footer"))
            }
        }
        .listStyle(.plain)
    }

    private var selectionActionTitle: String {
        selectedIDs.count == candidates.count
            ? language.text("patch.deselect_all")
            : language.text("patch.select_all")
    }

    private func loadCandidates() {
        guard isLoading else { return }
        let root = containerRoot
        let selectedFolder = folder
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try PatchDraftService.candidates(
                    in: selectedFolder,
                    containerRoot: root
                )
            }
            DispatchQueue.main.async {
                isLoading = false
                switch result {
                case .success(let loaded):
                    candidates = loaded
                    selectedIDs = Set(loaded.map(\.id))
                case .failure(let error as PatchPackageError):
                    validationMessageKey = error.localizationKey
                case .failure:
                    validationMessageKey = "patch.error.invalid_project"
                }
            }
        }
    }

    private func toggle(_ candidate: PatchDraftCandidate) {
        validationMessageKey = nil
        if selectedIDs.remove(candidate.id) != nil { return }
        selectedIDs.insert(candidate.id)
    }

    private func toggleAll() {
        validationMessageKey = nil
        if selectedIDs.count == candidates.count {
            selectedIDs.removeAll()
            return
        }
        selectedIDs = Set(candidates.map(\.id))
    }
}
