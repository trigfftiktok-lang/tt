import SwiftUI

struct FilesTabSwitcherView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appTheme) private var theme
    @Binding var session: FilesTabSession
    @ObservedObject private var favoritesStore = FileFavoritesStore.shared
    @State private var renameTargetID: UUID?
    @State private var renameText = ""

    var body: some View {
        AppNavigationView {
            List {
                // Official 3105 2.0 order: the Favorites section is part of
                // the file tab page itself and comes first; the open tabs
                // follow in their own section. There is no separate favorites
                // screen.
                if !favoritesStore.favorites.isEmpty {
                    Section {
                        ForEach(favoritesStore.favorites) { favorite in
                            Button {
                                session.openTab(navigationPath: [favorite.destination])
                                dismiss()
                            } label: {
                                FileFavoriteRow(favorite: favorite)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    favoritesStore.remove(path: favorite.path)
                                } label: {
                                    Label(language.text("browser.favorite_remove"), systemImage: "star.slash")
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    favoritesStore.remove(path: favorite.path)
                                } label: {
                                    Label(
                                        language.text("browser.favorite_remove"),
                                        systemImage: "star.slash"
                                    )
                                }
                            }
                        }
                    } header: {
                        Text(language.text("browser.favorites"))
                    }
                }
                Section {
                    ForEach(session.tabs) { tab in
                        HStack(spacing: 8) {
                            Button {
                                session.selectTab(tab.id)
                                dismiss()
                            } label: {
                                tabRow(tab)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(tab.id == session.selectedTabID ? [.isSelected] : [])

                            Menu {
                                tabActions(tab)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tab.displayTitle(defaultTitle: language.text("browser.tabs_root")))
                        }
                        .contextMenu { tabActions(tab) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                session.closeTab(tab.id)
                            } label: {
                                Label(language.text("browser.close_tab"), systemImage: "xmark")
                            }
                            Button {
                                beginRename(tab)
                            } label: {
                                Label(language.text("browser.rename_tab"), systemImage: "pencil")
                            }
                            .tint(AppTheme.accent)
                        }
                    }
                } header: {
                    Text(language.text("browser.tabs"))
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 60)
            .appScrollContentBackgroundHidden()
            .background(theme.canvasBackground)
            .navigationTitle(language.text("browser.tabs"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.done")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        session.openTab()
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(language.text("browser.new_tab"))
                }
            }
            .alert(
                language.text("browser.rename_tab"),
                isPresented: renamePresentation
            ) {
                TextField(language.text("browser.tab_name"), text: $renameText)
                Button(language.text("common.cancel"), role: .cancel) {
                    renameTargetID = nil
                }
                Button(language.text("common.done")) {
                    if let renameTargetID {
                        session.renameTab(renameTargetID, to: renameText)
                    }
                    renameTargetID = nil
                }
            } message: {
                Text(language.text("browser.tab_name_message"))
            }
        }
    }

    private func tabRow(_ tab: FilesTabState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: tab.id == session.selectedTabID ? "folder.fill" : "folder")
                .foregroundStyle(tab.id == session.selectedTabID ? AppTheme.accent : Color.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(tab.displayTitle(defaultTitle: language.text("browser.tabs_root")))
                    .font(.body.weight(tab.id == session.selectedTabID ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(tab.currentPath ?? language.text("browser.tabs_root_detail"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
            if tab.id == session.selectedTabID {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
            }
        }
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func tabActions(_ tab: FilesTabState) -> some View {
        Button {
            beginRename(tab)
        } label: {
            Label(language.text("browser.rename_tab"), systemImage: "pencil")
        }
        Button {
            session.closeOtherTabs(keeping: tab.id)
        } label: {
            Label(language.text("browser.close_other_tabs"), systemImage: "square.on.square.dashed")
        }
        Button(role: .destructive) {
            session.closeTab(tab.id)
        } label: {
            Label(language.text("browser.close_tab"), systemImage: "xmark")
        }
    }

    private var renamePresentation: Binding<Bool> {
        Binding(
            get: { renameTargetID != nil },
            set: { if !$0 { renameTargetID = nil } }
        )
    }

    private func beginRename(_ tab: FilesTabState) {
        renameText = tab.displayTitle(defaultTitle: language.text("browser.tabs_root"))
        renameTargetID = tab.id
    }
}

struct FileFavoriteRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let favorite: FileFavorite

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "star.fill")
                .foregroundStyle(AppTheme.accent)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(favorite.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(favorite.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .frame(minHeight: 48)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

extension FileFavorite {
    var destination: FileBrowserDestination {
        let container = FileFavoriteContainerRoot.containerPath(for: path) ?? path
        return FileBrowserDestination(
            containerPath: container,
            startPath: path,
            title: name,
            bundleID: nil
        )
    }
}
