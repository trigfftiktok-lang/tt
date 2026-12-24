import SwiftUI

struct AcknowledgementsView: View {
    @Environment(\.appLanguage) private var language

    var body: some View {
        List {
            Section {
                Text("ATH ELITE includes open-source components distributed under their respective licenses.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(language.text("ack.license")) {
                Text("GPL-3.0-or-later")
                    .font(.footnote.monospaced())
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("ack.title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
