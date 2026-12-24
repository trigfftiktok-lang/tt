import SwiftUI

struct FilesTabToolbarButton: View {
    @Environment(\.appLanguage) private var language
    @Binding var session: FilesTabSession
    @State private var isShowingSwitcher = false

    var body: some View {
        Button {
            isShowingSwitcher = true
        } label: {
            Image(systemName: "square.on.square")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(language.text("browser.tabs"))
        .accessibilityValue("\(session.tabs.count)")
        .sheet(isPresented: $isShowingSwitcher) {
            FilesTabSwitcherView(session: $session)
        }
    }
}

struct FilesTabStrip: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var session: FilesTabSession
    @State private var renameTargetID: UUID?
    @State private var renameText = ""
    @ScaledMetric(relativeTo: .subheadline) private var tabHeight: CGFloat = 44

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(session.tabs) { tab in
                            tabItem(tab)
                                .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .onAppear {
                    proxy.scrollTo(session.selectedTabID, anchor: .center)
                }
                .onChange(of: session.selectedTabID) { selectedID in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo(selectedID, anchor: .center)
                    }
                }
                .frame(height: max(44, tabHeight) + 16)
            }

            Divider()
                .frame(height: 24)
                .accessibilityHidden(true)
            Button {
                session.openTab()
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .frame(width: 48, height: max(44, tabHeight))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.accent)
            .accessibilityLabel(language.text("browser.new_tab"))
            .padding(.trailing, 4)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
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

    private func tabItem(_ tab: FilesTabState) -> some View {
        let isSelected = tab.id == session.selectedTabID
        return HStack(spacing: 0) {
            Button {
                session.selectTab(tab.id)
            } label: {
                Label(
                    tab.displayTitle(defaultTitle: language.text("browser.tabs_root")),
                    systemImage: isSelected ? "folder.fill" : "folder"
                )
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.leading, 12)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? 208 : 160, alignment: .leading)
                .frame(minHeight: max(44, tabHeight))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])

            Button {
                session.closeTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 44, height: max(44, tabHeight))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(language.text("browser.close_tab"))
            .accessibilityValue(tab.displayTitle(defaultTitle: language.text("browser.tabs_root")))
        }
        .foregroundStyle(isSelected ? AppTheme.accent : Color.secondary)
        .background(
            isSelected ? AppTheme.accent.opacity(0.12) : Color.secondary.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contextMenu {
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
