import SwiftUI

/// Shared app-card row: icon, scalable title and monospaced metadata.
/// Used by the file browser, cleaner, search and patch lists so every app
/// list reads the same.
struct AppCardRow<Icon: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let subtitle: String?
    let statusText: String?
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            icon()
                .frame(width: AppTheme.appIconSize, height: AppTheme.appIconSize)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.appIconSize * 0.22, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)
                }
                if dynamicTypeSize.isAccessibilitySize {
                    status
                }
            }

            Spacer(minLength: 8)

            if !dynamicTypeSize.isAccessibilitySize {
                status
            }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        if let statusText, !statusText.isEmpty {
            Text(statusText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Convenience for the common case: an app icon image (or fallback symbol).
struct AppCardRowIcon: View {
    let image: UIImage?
    let fallbackSymbol: String

    init(image: UIImage?, fallbackSymbol: String = "app") {
        self.image = image
        self.fallbackSymbol = fallbackSymbol
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.appIconSize * 0.22, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemFill))
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: AppTheme.appIconSize * 0.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: AppTheme.appIconSize, height: AppTheme.appIconSize)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.appIconSize * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}
