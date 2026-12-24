import SwiftUI
import UIKit

// ATH ELITE activation screen theme
enum ATHTheme {
    static let green = Color(red: 0.18, green: 0.96, blue: 0.46)
    static let lightGreen = Color(red: 0.66, green: 1.00, blue: 0.76)
    static let mint = Color(red: 0.34, green: 0.98, blue: 0.70)
    static let deepGreen = Color(red: 0.02, green: 0.16, blue: 0.08)
    static let midnight = Color(red: 0.008, green: 0.016, blue: 0.012)
    static let card = Color(red: 0.025, green: 0.060, blue: 0.040)
    static let muted = Color(red: 0.68, green: 0.82, blue: 0.72)
}

// MARK: - Liquid Glass Theme Engine (5013)

enum AppThemePreset: String, CaseIterable, Identifiable {
    case cobalt
    case indigo
    case emerald
    case crimson
    case monochrome

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .cobalt: return "theme.cobalt"
        case .indigo: return "theme.indigo"
        case .emerald: return "theme.emerald"
        case .crimson: return "theme.crimson"
        case .monochrome: return "theme.monochrome"
        }
    }

    var shortCode: String {
        switch self {
        case .cobalt: return "CB"
        case .indigo: return "IN"
        case .emerald: return "EM"
        case .crimson: return "CR"
        case .monochrome: return "MO"
        }
    }

    var lightAccentUI: UIColor {
        switch self {
        case .cobalt: return UIColor(red: 0.00, green: 0.48, blue: 1.00, alpha: 1.00)     // #007AFF Luminous Blue
        case .indigo: return UIColor(red: 0.34, green: 0.30, blue: 0.96, alpha: 1.00)     // #574DF5 Electric Indigo
        case .emerald: return UIColor(red: 0.02, green: 0.62, blue: 0.45, alpha: 1.00)    // #059E73 Crystal Emerald
        case .crimson: return UIColor(red: 0.90, green: 0.18, blue: 0.25, alpha: 1.00)    // #E62E40 Ruby Glass
        case .monochrome: return UIColor(red: 0.10, green: 0.11, blue: 0.14, alpha: 1.00) // #1A1C24 Graphite
        }
    }

    var darkAccentUI: UIColor {
        switch self {
        case .cobalt: return UIColor(red: 0.25, green: 0.78, blue: 1.00, alpha: 1.00)     // #40C7FF Arctic Cyan
        case .indigo: return UIColor(red: 0.56, green: 0.60, blue: 1.00, alpha: 1.00)     // #8F99FF Periwinkle Glow
        case .emerald: return UIColor(red: 0.22, green: 0.87, blue: 0.66, alpha: 1.00)    // #38DEA8 Mint Glass
        case .crimson: return UIColor(red: 1.00, green: 0.45, blue: 0.50, alpha: 1.00)    // #FF7380 Coral Ruby
        case .monochrome: return UIColor(red: 0.92, green: 0.93, blue: 0.96, alpha: 1.00) // #EBEDF5 Frosted Silver
        }
    }

    var lightSecondaryUI: UIColor {
        switch self {
        case .cobalt: return UIColor(red: 0.04, green: 0.60, blue: 0.92, alpha: 1.00)     // #0A99EB
        case .indigo: return UIColor(red: 0.50, green: 0.38, blue: 0.98, alpha: 1.00)
        case .emerald: return UIColor(red: 0.04, green: 0.70, blue: 0.62, alpha: 1.00)
        case .crimson: return UIColor(red: 0.95, green: 0.36, blue: 0.24, alpha: 1.00)
        case .monochrome: return UIColor(red: 0.30, green: 0.32, blue: 0.38, alpha: 1.00)
        }
    }

    var darkSecondaryUI: UIColor {
        switch self {
        case .cobalt: return UIColor(red: 0.36, green: 0.90, blue: 0.96, alpha: 1.00)     // #5CE6F5
        case .indigo: return UIColor(red: 0.72, green: 0.66, blue: 1.00, alpha: 1.00)
        case .emerald: return UIColor(red: 0.40, green: 0.94, blue: 0.82, alpha: 1.00)
        case .crimson: return UIColor(red: 1.00, green: 0.64, blue: 0.54, alpha: 1.00)
        case .monochrome: return UIColor(red: 0.68, green: 0.70, blue: 0.76, alpha: 1.00)
        }
    }

    var onDarkAccentUI: UIColor {
        UIColor(red: 0.03, green: 0.05, blue: 0.09, alpha: 1.00) // Deep obsidian ink for crisp contrast
    }

    func accentUIColor(for traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark ? darkAccentUI : lightAccentUI
    }

    var dynamicAccentUIColor: UIColor {
        UIColor { traits in accentUIColor(for: traits) }
    }

    var swatchLight: Color { Color(uiColor: lightAccentUI) }
    var swatchDark: Color { Color(uiColor: darkAccentUI) }
    var swatchSecondaryLight: Color { Color(uiColor: lightSecondaryUI) }
    var swatchSecondaryDark: Color { Color(uiColor: darkSecondaryUI) }

    var palette: AppThemePalette {
        AppThemePalette(preset: self)
    }
}

struct AppThemePalette: Equatable {
    let preset: AppThemePreset

    static func == (lhs: AppThemePalette, rhs: AppThemePalette) -> Bool {
        lhs.preset == rhs.preset
    }

    var accent: Color {
        Color(uiColor: preset.dynamicAccentUIColor)
    }

    var accentSecondary: Color {
        let light = preset.lightSecondaryUI
        let dark = preset.darkSecondaryUI
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    var onAccent: Color {
        let onDark = preset.onDarkAccentUI
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? onDark : .white })
    }

    var accentSoft: Color {
        let light = preset.lightAccentUI.withAlphaComponent(0.11)
        let dark = preset.darkAccentUI.withAlphaComponent(0.16)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    /// Airy frosted daylight / deep liquid-sapphire obsidian canvas.
    var canvasBackground: Color {
        Color(uiColor: UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            switch preset {
            case .cobalt: return UIColor(red: dark ? 0.027 : 0.945, green: dark ? 0.043 : 0.961, blue: dark ? 0.078 : 0.988, alpha: 1)
            case .indigo: return UIColor(red: dark ? 0.043 : 0.953, green: dark ? 0.039 : 0.949, blue: dark ? 0.094 : 0.992, alpha: 1)
            case .emerald: return UIColor(red: dark ? 0.024 : 0.937, green: dark ? 0.063 : 0.973, blue: dark ? 0.055 : 0.961, alpha: 1)
            case .crimson: return UIColor(red: dark ? 0.078 : 0.984, green: dark ? 0.035 : 0.949, blue: dark ? 0.047 : 0.957, alpha: 1)
            case .monochrome: return UIColor(white: dark ? 0.035 : 0.953, alpha: 1)
            }
        })
    }

    /// Translucent frosted surface base tied to the selected preset.
    var surfaceBackground: Color {
        Color(uiColor: UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            switch preset {
            case .cobalt: return UIColor(red: dark ? 0.075 : 1.0, green: dark ? 0.098 : 1.0, blue: dark ? 0.145 : 1.0, alpha: dark ? 0.78 : 0.88)
            case .indigo: return UIColor(red: dark ? 0.090 : 0.995, green: dark ? 0.082 : 0.992, blue: dark ? 0.160 : 1.0, alpha: dark ? 0.78 : 0.88)
            case .emerald: return UIColor(red: dark ? 0.063 : 0.988, green: dark ? 0.118 : 0.996, blue: dark ? 0.102 : 0.992, alpha: dark ? 0.78 : 0.88)
            case .crimson: return UIColor(red: dark ? 0.135 : 1.0, green: dark ? 0.068 : 0.988, blue: dark ? 0.082 : 0.990, alpha: dark ? 0.78 : 0.88)
            case .monochrome: return UIColor(white: dark ? 0.105 : 0.992, alpha: dark ? 0.78 : 0.88)
            }
        })
    }

    /// Crisp elevated control fill for inner pills and chips.
    var elevatedSurface: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(white: 1.0, alpha: 0.09)
                : UIColor(white: 0.0, alpha: 0.045)
        })
    }

    /// Specular glass hairline rim.
    var hairlineBorder: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(white: 1.0, alpha: 0.14)
                : UIColor(white: 0.0, alpha: 0.08)
        })
    }

    var subtleDivider: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(white: 1.0, alpha: 0.08)
                : UIColor(white: 0.0, alpha: 0.06)
        })
    }

    var telemetryGreen: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 0.22, green: 0.87, blue: 0.64, alpha: 1.00)
                : UIColor(red: 0.02, green: 0.60, blue: 0.42, alpha: 1.00)
        })
    }

    var telemetryAmber: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 1.00, green: 0.78, blue: 0.20, alpha: 1.00)
                : UIColor(red: 0.86, green: 0.49, blue: 0.02, alpha: 1.00)
        })
    }

    var telemetryRed: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 1.00, green: 0.44, blue: 0.46, alpha: 1.00)
                : UIColor(red: 0.86, green: 0.16, blue: 0.20, alpha: 1.00)
        })
    }
}

private struct AppThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppThemePalette = AppThemePreset.cobalt.palette
}

extension EnvironmentValues {
    var appTheme: AppThemePalette {
        get { self[AppThemeEnvironmentKey.self] }
        set { self[AppThemeEnvironmentKey.self] = newValue }
    }
}

@MainActor
final class AppThemeManager: ObservableObject {
    @Published var selectedPreset: AppThemePreset {
        didSet {
            UserDefaults.standard.set(selectedPreset.rawValue, forKey: AppTheme.storageKey)
            applyWindowTint()
        }
    }

    var palette: AppThemePalette { selectedPreset.palette }

    init() {
        self.selectedPreset = AppTheme.currentPreset
        applyWindowTint()
    }

    func select(_ preset: AppThemePreset) {
        guard selectedPreset != preset else { return }
        selectedPreset = preset
    }

    func applyWindowTint() {
        let tint = selectedPreset.dynamicAccentUIColor
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.tintColor = tint
            }
        }
        UINavigationBar.appearance().tintColor = tint
        UITableView.appearance().backgroundColor = .clear
    }
}

enum AppTheme {
    static let storageKey = "app.theme.preset"

    static var currentPreset: AppThemePreset {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let preset = AppThemePreset(rawValue: raw) else {
            return .cobalt
        }
        return preset
    }

    static var currentPalette: AppThemePalette {
        currentPreset.palette
    }

    static var accent: Color {
        Color(uiColor: UIColor { traits in
            currentPreset.accentUIColor(for: traits)
        })
    }

    static let pageBackground = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.035, green: 0.043, blue: 0.055, alpha: 1.00) // #090B0E
                : UIColor(red: 0.957, green: 0.961, blue: 0.969, alpha: 1.00) // #F4F5F7
        }
    )

    static let surfaceBackground = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.071, green: 0.082, blue: 0.106, alpha: 1.00) // #12151B
                : UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1.00) // #FFFFFF
        }
    )

    static let elevatedSurface = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.102, green: 0.118, blue: 0.149, alpha: 1.00) // #1A1E26
                : UIColor(red: 0.925, green: 0.937, blue: 0.957, alpha: 1.00) // #ECEFF4
        }
    )

    static let hairlineBorder = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 1.0, alpha: 0.09)
                : UIColor(white: 0.0, alpha: 0.08)
        }
    )

    static let consoleBackground = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.045, green: 0.055, blue: 0.072, alpha: 1.00)
                : UIColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1.00)
        }
    )

    static let pageInset: CGFloat = 16
    static let rowIconSize: CGFloat = 17
    static let rowIconFrame: CGFloat = 36
    static let fileRowIconSize: CGFloat = 17
    static let fileRowIconFrame: CGFloat = 36
    static let fileRowHeight: CGFloat = 64
    static let appIconSize: CGFloat = 40
    static let emptyIconSize: CGFloat = 30
    static let selectionIconSize: CGFloat = 18
    static let contentCardCornerRadius: CGFloat = 22
    static let contentCardInset: CGFloat = 16
    static let contentCardPadding: CGFloat = 16
}

/// Subtle luminous atmospheric canvas backdrop for Liquid Glass surfaces.
struct LiquidGlassBackdrop: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let isDark = colorScheme == .dark
        ZStack {
            theme.canvasBackground
            if !reduceTransparency {
                RadialGradient(
                    colors: [
                        theme.accent.opacity(isDark ? 0.16 : 0.10),
                        Color.clear
                    ],
                    center: .topLeading,
                    startRadius: 20,
                    endRadius: 420
                )
                RadialGradient(
                    colors: [
                        theme.accentSecondary.opacity(isDark ? 0.12 : 0.08),
                        Color.clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 20,
                    endRadius: 460
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct AppCardBorder: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = AppTheme.contentCardCornerRadius
    var highlighted: Bool = false

    var body: some View {
        let isDark = colorScheme == .dark
        RoundedRectangle(
            cornerRadius: cornerRadius,
            style: .continuous
        )
        .strokeBorder(
            LinearGradient(
                colors: highlighted
                    ? [theme.accent.opacity(isDark ? 0.72 : 0.58), theme.accentSecondary.opacity(0.32)]
                    : [
                        Color.white.opacity(isDark ? 0.24 : 0.92),
                        theme.accent.opacity(isDark ? 0.12 : 0.08),
                        Color.white.opacity(isDark ? 0.06 : 0.35)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            lineWidth: highlighted ? 1.1 : 0.85
        )
        .accessibilityHidden(true)
    }
}

struct TitaniumCardModifier: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var cornerRadius: CGFloat = AppTheme.contentCardCornerRadius
    var highlighted: Bool = false

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                ZStack {
                    if reduceTransparency {
                        shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                    } else {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    theme.surfaceBackground.opacity(isDark ? 0.62 : 0.74),
                                    theme.surfaceBackground.opacity(isDark ? 0.42 : 0.58)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        if highlighted {
                            shape.fill(theme.accent.opacity(isDark ? 0.08 : 0.05))
                        }
                    }
                }
            )
            .overlay(
                AppCardBorder(cornerRadius: cornerRadius, highlighted: highlighted)
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.28 : 0.06),
                radius: isDark ? 14 : 10,
                x: 0,
                y: isDark ? 6 : 4
            )
    }
}

extension View {
    func titaniumCard(
        cornerRadius: CGFloat = AppTheme.contentCardCornerRadius,
        highlighted: Bool = false
    ) -> some View {
        modifier(TitaniumCardModifier(cornerRadius: cornerRadius, highlighted: highlighted))
    }

    @ViewBuilder
    func appTracking(_ value: CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            tracking(value)
        } else {
            self
        }
    }
}

struct TitaniumSectionHeader: View {
    @Environment(\.appTheme) private var theme
    let title: String
    var countText: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [theme.accent, theme.accentSecondary],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 3, height: 14)
                .accessibilityHidden(true)

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)

            Spacer(minLength: 8)

            if let countText, !countText.isEmpty {
                Text(countText)
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.accentSoft, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(theme.accent.opacity(0.22), lineWidth: 0.6)
                    )
            }
        }
        .padding(.horizontal, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

struct TitaniumThemeSwatchStrip: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selectedPreset: AppThemePreset
    let onSelect: (AppThemePreset) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(AppThemePreset.allCases) { preset in
                    let isSelected = preset == selectedPreset
                    let primary = colorScheme == .dark ? preset.swatchDark : preset.swatchLight
                    let secondary = colorScheme == .dark ? preset.swatchSecondaryDark : preset.swatchSecondaryLight
                    Button {
                        onSelect(preset)
                    } label: {
                        HStack(spacing: 8) {
                            ZStack {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [primary, secondary],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 20, height: 20)
                                    .shadow(color: primary.opacity(isSelected ? 0.45 : 0.18), radius: 4, y: 1)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(theme.onAccent)
                                }
                            }
                            Text(language.text(preset.titleKey))
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(
                            Capsule()
                                .fill(isSelected ? theme.accentSoft : theme.elevatedSurface)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? theme.accent.opacity(0.75) : theme.hairlineBorder,
                                    lineWidth: isSelected ? 1.2 : 0.7
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.text(preset.titleKey))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8), value: selectedPreset)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

struct AppRowIcon: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let systemName: String
    var tint: Color? = nil
    var symbolSize: CGFloat = AppTheme.rowIconSize
    var frameSize: CGFloat = AppTheme.rowIconFrame

    var body: some View {
        let resolvedTint = tint ?? theme.accent
        let isDark = colorScheme == .dark
        let radius = max(10, frameSize * 0.28)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [
                            resolvedTint.opacity(isDark ? 0.24 : 0.16),
                            resolvedTint.opacity(isDark ? 0.10 : 0.06)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.28 : 0.75),
                            resolvedTint.opacity(isDark ? 0.34 : 0.24)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            Image(systemName: systemName)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(resolvedTint)
        }
        .frame(width: frameSize, height: frameSize)
        .accessibilityHidden(true)
    }
}

struct AppSearchField: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Binding var text: String
    let prompt: String
    let clearLabel: String

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(text.isEmpty ? Color.secondary : theme.accent)
                .accessibilityHidden(true)

            TextField(prompt, text: $text)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel(prompt)
                .frame(minHeight: 44)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearLabel)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(
            ZStack {
                if reduceTransparency {
                    Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground))
                } else {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(theme.surfaceBackground.opacity(isDark ? 0.55 : 0.72))
                }
            }
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    text.isEmpty
                        ? Color.white.opacity(isDark ? 0.18 : 0.82)
                        : theme.accent.opacity(0.65),
                    lineWidth: text.isEmpty ? 0.8 : 1.0
                )
        )
        .shadow(color: Color.black.opacity(isDark ? 0.22 : 0.05), radius: 8, y: 2)
        .padding(.horizontal, AppTheme.pageInset)
        .padding(.vertical, 8)
    }
}

struct AppLogo: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    var size: CGFloat = 44

    var body: some View {
        let isDark = colorScheme == .dark
        let radius = size * 0.24
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let icon = UIImage(named: "AppIcon60x60")
                ?? Bundle.main.path(forResource: "AppIcon60x60@2x", ofType: "png").flatMap(UIImage.init(contentsOfFile:))
                ?? UIImage(named: "AppIcon") {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [theme.accent, theme.accentSecondary],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "square.3.layers.3d.top.filled")
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(theme.onAccent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.42 : 0.85),
                            theme.accent.opacity(0.28),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
        )
        .shadow(
            color: theme.accent.opacity(isDark ? 0.28 : 0.18),
            radius: max(6, size * 0.16),
            y: max(3, size * 0.08)
        )
        .accessibilityHidden(true)
    }
}

// MARK: - iOS 15 Compatibility Shims

struct LabeledContent<Label: View, Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let label: Label
    private let content: Content

    init(@ViewBuilder label: () -> Label, @ViewBuilder content: () -> Content) {
        self.label = label()
        self.content = content()
    }

    init(_ title: String, @ViewBuilder content: () -> Content) where Label == Text {
        self.label = Text(title)
        self.content = content()
    }

    init(_ title: String, value: String) where Label == Text, Content == Text {
        self.label = Text(title)
        self.content = Text(value)
    }

    @ViewBuilder
    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedContent
        } else if #available(iOS 16.0, *) {
            SwiftUI.LabeledContent {
                content
            } label: {
                label
            }
        } else if dynamicTypeSize >= .xxxLarge {
            stackedContent
        } else {
            HStack(alignment: .firstTextBaseline) {
                label
                Spacer(minLength: 8)
                content
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var stackedContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            label
            content
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

enum ActivitySharePresenter {
    @MainActor
    static func present(items: [Any]) {
        guard let topController = topMostViewController() else { return }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = topController.view
            popover.sourceRect = CGRect(
                x: topController.view.bounds.midX,
                y: topController.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        topController.present(controller, animated: true)
    }

    @MainActor
    private static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let keyWindow = activeScene?.windows.first { $0.isKeyWindow } ?? activeScene?.windows.first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

struct ShareLink<Label: View>: View {
    private enum Payload {
        case url(URL)
        case text(String)

        var activityItem: Any {
            switch self {
            case .url(let url): return url
            case .text(let text): return text
            }
        }
    }

    private let payload: Payload
    private let label: Label

    init(item: URL, @ViewBuilder label: () -> Label) {
        self.payload = .url(item)
        self.label = label()
    }

    init(item: String, @ViewBuilder label: () -> Label) {
        self.payload = .text(item)
        self.label = label()
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *) {
            switch payload {
            case .url(let url):
                SwiftUI.ShareLink(item: url) { label }
            case .text(let text):
                SwiftUI.ShareLink(item: text) { label }
            }
        } else {
            Button {
                ActivitySharePresenter.present(items: [payload.activityItem])
            } label: {
                label
            }
        }
    }
}

struct AppNavigationView<Content: View>: View {
    private let enabled: Bool
    private let content: Content

    init(enabled: Bool = true, @ViewBuilder content: () -> Content) {
        self.enabled = enabled
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if enabled {
            if #available(iOS 16.0, *) {
                NavigationStack {
                    content
                }
            } else {
                NavigationView {
                    content
                }
                .navigationViewStyle(.stack)
            }
        } else {
            content
        }
    }
}

struct AppPathNavigation<Value: Hashable, Root: View, Destination: View>: View {
    @Binding private var path: [Value]
    private let root: Root
    private let destination: (Value) -> Destination

    init(
        path: Binding<[Value]>,
        @ViewBuilder root: () -> Root,
        @ViewBuilder destination: @escaping (Value) -> Destination
    ) {
        self._path = path
        self.root = root()
        self.destination = destination
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(path: $path) {
                root
                    .navigationDestination(for: Value.self, destination: destination)
            }
        } else {
            NavigationView {
                AppPathLevel(path: $path, depth: 0, root: root, destination: destination)
            }
            .navigationViewStyle(.stack)
        }
    }
}

private struct AppPathLevel<Value: Hashable, Root: View, Destination: View>: View {
    @Binding var path: [Value]
    let depth: Int
    let root: Root
    let destination: (Value) -> Destination

    var body: some View {
        content
            .background(pushLink.hidden())
    }

    @ViewBuilder
    private var content: some View {
        if depth == 0 {
            root
        } else if depth <= path.count {
            destination(path[depth - 1])
        } else {
            EmptyView()
        }
    }

    private var isActive: Binding<Bool> {
        Binding(
            get: { path.count > depth },
            set: { active in
                guard !active, path.count > depth else { return }
                path.removeSubrange(depth..<path.count)
            }
        )
    }

    private var pushLink: some View {
        NavigationLink(isActive: isActive) {
            AppPathLevel(
                path: $path,
                depth: depth + 1,
                root: root,
                destination: destination
            )
        } label: {
            EmptyView()
        }
    }
}

struct AppPathPush<Value: Hashable, Label: View, Destination: View>: View {
    private let value: Value?
    private let path: Binding<[Value]>?
    private let destination: () -> Destination
    private let label: Label

    init(
        value: Value?,
        path: Binding<[Value]>?,
        @ViewBuilder destination: @escaping () -> Destination,
        @ViewBuilder label: () -> Label
    ) {
        self.value = value
        self.path = path
        self.destination = destination
        self.label = label()
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *), let value = value, path != nil {
            NavigationLink(value: value) {
                label
            }
        } else if let value = value, let path = path {
            Button {
                path.wrappedValue.append(value)
            } label: {
                label
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(destination: destination()) {
                label
            }
        }
    }
}

struct AppPresentedDestination<Destination: View>: View {
    @Binding var isPresented: Bool
    private let destination: () -> Destination

    init(isPresented: Binding<Bool>, @ViewBuilder destination: @escaping () -> Destination) {
        self._isPresented = isPresented
        self.destination = destination
    }

    var body: some View {
        NavigationLink(isActive: $isPresented) {
            destination()
        } label: {
            EmptyView()
        }
        .hidden()
    }
}

extension View {
    @ViewBuilder
    func appNavigationDestination<V: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder destination: @escaping () -> V
    ) -> some View {
        if #available(iOS 16.0, *) {
            navigationDestination(isPresented: isPresented, destination: destination)
        } else {
            background(AppPresentedDestination(isPresented: isPresented, destination: destination))
        }
    }

    @ViewBuilder
    func appScrollDismissesKeyboardInteractively() -> some View {
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }

    @ViewBuilder
    func appScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func appScrollIndicatorsHidden() -> some View {
        if #available(iOS 16.0, *) {
            scrollIndicators(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func appPresentationMediumDetent() -> some View {
        if #available(iOS 16.0, *) {
            presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
    }

    @ViewBuilder
    func appGroupedFormStyle() -> some View {
        if #available(iOS 16.0, *) {
            formStyle(.grouped)
        } else {
            self
        }
    }
}

struct WallpaperUnavailableContent: View {
    @Environment(\.appLanguage) private var language

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("wallpaper.unavailable_title"))
                .font(.headline)
            Text(language.text("wallpaper.unavailable_message"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(language.text("wallpaper.title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WallpaperUnavailableView: View {
    var wrapsInNavigation: Bool = true

    var body: some View {
        AppNavigationView(enabled: wrapsInNavigation) {
            WallpaperUnavailableContent()
        }
    }
}

// MARK: - Liquid Glass + Titanium HUD & Notice Engine (5013)

struct GlassSurfaceModifier: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var cornerRadius: CGFloat = 20
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let effectiveTint = tint ?? theme.accent
        let isDark = colorScheme == .dark
        content
            .background(
                ZStack {
                    if reduceTransparency {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemBackground))
                    } else {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(.ultraThinMaterial)
                    }
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    effectiveTint.opacity(isDark ? 0.14 : 0.09),
                                    Color.clear,
                                    effectiveTint.opacity(isDark ? 0.05 : 0.03)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.34 : 0.78),
                                effectiveTint.opacity(isDark ? 0.30 : 0.22),
                                Color.white.opacity(isDark ? 0.07 : 0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.38 : 0.14),
                radius: 18,
                x: 0,
                y: 8
            )
    }
}

extension View {
    func glassSurface(
        cornerRadius: CGFloat = 20,
        tint: Color? = nil
    ) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

enum AppNoticeKind: Equatable {
    case success
    case info
    case warning
    case error

    var symbolName: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .info: return "sparkles"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    func tintColor(_ theme: AppThemePalette) -> Color {
        switch self {
        case .success: return theme.telemetryGreen
        case .info: return theme.accent
        case .warning: return theme.telemetryAmber
        case .error: return theme.telemetryRed
        }
    }
}

struct AppNoticeItem: Identifiable, Equatable {
    let id: UUID
    let kind: AppNoticeKind
    let title: String
    let message: String
    let actionTitle: String?
    let onAction: (() -> Void)?
    let duration: TimeInterval

    init(
        id: UUID = UUID(),
        kind: AppNoticeKind,
        title: String,
        message: String = "",
        actionTitle: String? = nil,
        duration: TimeInterval? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.onAction = onAction
        if let duration {
            self.duration = duration
        } else {
            switch kind {
            case .success, .info:
                self.duration = 2.8
            case .warning, .error:
                self.duration = 4.4
            }
        }
    }

    static func == (lhs: AppNoticeItem, rhs: AppNoticeItem) -> Bool {
        lhs.id == rhs.id
    }
}

@MainActor
final class AppNoticeCenter: ObservableObject {
    static let shared = AppNoticeCenter()

    @Published private(set) var currentNotice: AppNoticeItem?
    @Published var isExpanded = false

    private var dismissTask: Task<Void, Never>?
    private weak var boundThemeManager: AppThemeManager?

    private init() {}

    func bind(themeManager: AppThemeManager) {
        boundThemeManager = themeManager
        GlassToastWindowManager.shared.install(center: self, themeManager: themeManager)
    }

    func show(
        kind: AppNoticeKind,
        title: String,
        message: String = "",
        actionTitle: String? = nil,
        duration: TimeInterval? = nil,
        onAction: (() -> Void)? = nil
    ) {
        GlassToastWindowManager.shared.install(center: self, themeManager: boundThemeManager)

        let item = AppNoticeItem(
            kind: kind,
            title: title,
            message: message,
            actionTitle: actionTitle,
            duration: duration,
            onAction: onAction
        )
        dismissTask?.cancel()
        isExpanded = false
        GlassToastWindowManager.shared.hasActiveNotice = true
        triggerHaptic(for: kind)
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .spring(response: 0.38, dampingFraction: 0.80)) {
            currentNotice = item
        }

        guard item.duration > 0 else { return }
        let targetID = item.id
        let nanoseconds = UInt64(max(0.5, item.duration) * 1_000_000_000)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.dismissIfMatches(id: targetID)
        }
    }

    func toggleExpanded() {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
            isExpanded.toggle()
        }
        if isExpanded {
            dismissTask?.cancel()
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        GlassToastWindowManager.shared.hasActiveNotice = false
        GlassToastWindowManager.shared.interactiveFrame = .zero
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
            currentNotice = nil
            isExpanded = false
        }
    }

    private func dismissIfMatches(id: UUID) {
        guard currentNotice?.id == id else { return }
        dismiss()
    }

    private func triggerHaptic(for kind: AppNoticeKind) {
        switch kind {
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .info:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

private final class GlassToastPassthroughWindow: UIWindow {
    var hasActiveNotice: Bool = false
    var interactiveFrame: CGRect = .zero
    weak var toastContentView: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard hasActiveNotice else { return nil }
        let targetFrame: CGRect
        if let probe = toastContentView,
           probe.window === self,
           !probe.bounds.isEmpty {
            targetFrame = probe.convert(probe.bounds, to: self)
        } else {
            targetFrame = interactiveFrame
        }
        guard !targetFrame.isEmpty,
              targetFrame.insetBy(dx: -8, dy: -8).contains(point),
              let hitView = super.hitTest(point, with: event) else {
            return nil
        }
        // SwiftUI buttons and gestures in UIHostingController are handled
        // directly by rootViewController?.view (_UIHostingView), so only
        // reject hits that fall through to the window itself.
        if hitView === self {
            return nil
        }
        return hitView
    }
}

@MainActor
private final class GlassToastWindowManager {
    static let shared = GlassToastWindowManager()

    private var window: GlassToastPassthroughWindow?
    private var hostingController: UIHostingController<GlassToastRootHost>?

    var hasActiveNotice: Bool = false {
        didSet {
            window?.hasActiveNotice = hasActiveNotice
        }
    }

    var interactiveFrame: CGRect = .zero {
        didSet {
            window?.interactiveFrame = interactiveFrame
        }
    }

    private init() {}

    func registerProbeView(_ view: UIView?) {
        window?.toastContentView = view
    }

    func unregisterProbeView(_ view: UIView) {
        if window?.toastContentView === view {
            window?.toastContentView = nil
        }
    }

    func install(center: AppNoticeCenter, themeManager: AppThemeManager?) {
        let activeScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let scene = activeScene else { return }

        if let existing = window, existing.windowScene === scene {
            return
        }

        if let previous = window {
            previous.isHidden = true
            previous.rootViewController = nil
        }

        let resolvedThemeManager = themeManager ?? AppThemeManager()
        let host = UIHostingController(
            rootView: GlassToastRootHost(
                center: center,
                themeManager: resolvedThemeManager,
                onFrameChange: { [weak self] frame in
                    self?.interactiveFrame = frame
                },
                onProbeMount: { [weak self] view in
                    self?.registerProbeView(view)
                },
                onProbeUnmount: { [weak self] view in
                    self?.unregisterProbeView(view)
                }
            )
        )
        host.view.backgroundColor = .clear
        let passthrough = GlassToastPassthroughWindow(windowScene: scene)
        passthrough.windowLevel = .statusBar + 10
        passthrough.backgroundColor = .clear
        passthrough.isOpaque = false
        passthrough.hasActiveNotice = hasActiveNotice || center.currentNotice != nil
        passthrough.interactiveFrame = interactiveFrame
        passthrough.rootViewController = host
        passthrough.isHidden = false
        self.window = passthrough
        self.hostingController = host
    }
}

/// Reports the toast's bounds in its hosting UIWindow's coordinate space and
/// binds the live probe view for hit testing.
/// `UIWindow.hitTest` receives points in that same space, while SwiftUI's
/// `.global` coordinate space can differ when the window is moved or resized
/// on iPad (Stage Manager, external displays, or rotation).
private struct GlassToastFrameProbe: UIViewRepresentable {
    let onFrameChange: (CGRect) -> Void
    let onProbeMount: (UIView) -> Void
    let onProbeUnmount: (UIView) -> Void

    func makeUIView(context: Context) -> GlassToastFrameProbeView {
        let view = GlassToastFrameProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onFrameChange = onFrameChange
        view.onProbeMount = onProbeMount
        view.onProbeUnmount = onProbeUnmount
        return view
    }

    func updateUIView(_ uiView: GlassToastFrameProbeView, context: Context) {
        uiView.onFrameChange = onFrameChange
        uiView.onProbeMount = onProbeMount
        uiView.onProbeUnmount = onProbeUnmount
        uiView.syncWindowRegistration()
        uiView.reportFrame()
    }

    static func dismantleUIView(_ uiView: GlassToastFrameProbeView, coordinator: ()) {
        uiView.onProbeUnmount?(uiView)
    }
}

private final class GlassToastFrameProbeView: UIView {
    var onFrameChange: ((CGRect) -> Void)?
    var onProbeMount: ((UIView) -> Void)?
    var onProbeUnmount: ((UIView) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncWindowRegistration()
        reportFrame()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncWindowRegistration()
        reportFrame()
    }

    func syncWindowRegistration() {
        if window != nil {
            onProbeMount?(self)
        } else {
            onProbeUnmount?(self)
        }
    }

    func reportFrame() {
        let frame = window.map { convert(bounds, to: $0) } ?? .zero
        onFrameChange?(frame)
    }
}

private struct GlassToastRootHost: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var center: AppNoticeCenter
    @ObservedObject var themeManager: AppThemeManager
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    let onFrameChange: (CGRect) -> Void
    let onProbeMount: (UIView) -> Void
    let onProbeUnmount: (UIView) -> Void

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    var body: some View {
        VStack(spacing: 0) {
            if let notice = center.currentNotice {
                GlassToastBannerCard(
                    notice: notice,
                    isExpanded: center.isExpanded,
                    language: language,
                    onTap: {
                        if !notice.message.isEmpty {
                            center.toggleExpanded()
                        } else {
                            center.dismiss()
                        }
                    },
                    onAction: {
                        let callback = notice.onAction
                        center.dismiss()
                        callback?()
                    },
                    onDismiss: { center.dismiss() }
                )
                .background {
                    GlassToastFrameProbe(
                        onFrameChange: onFrameChange,
                        onProbeMount: onProbeMount,
                        onProbeUnmount: onProbeUnmount
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .transition(
                    reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.94)),
                        removal: .move(edge: .top).combined(with: .opacity)
                    )
                )
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: center.currentNotice?.id) { newID in
            if newID == nil { onFrameChange(.zero) }
        }
        .environment(\.appTheme, themeManager.palette)
        .environment(\.appLanguage, language)
    }
}

private struct GlassToastBannerCard: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notice: AppNoticeItem
    let isExpanded: Bool
    let language: AppLanguage
    let onTap: () -> Void
    let onAction: () -> Void
    let onDismiss: () -> Void

    @State private var dragOffsetY: CGFloat = 0

    var body: some View {
        let tint = notice.kind.tintColor(theme)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: onTap) {
                    HStack(alignment: .center, spacing: 11) {
                        ZStack {
                            Circle()
                                .fill(tint.opacity(0.18))
                                .frame(width: 34, height: 34)
                            Circle()
                                .strokeBorder(tint.opacity(0.35), lineWidth: 0.8)
                                .frame(width: 34, height: 34)
                            Image(systemName: notice.kind.symbolName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(tint)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(isExpanded ? 4 : 2)
                                .fixedSize(horizontal: false, vertical: true)

                            if !notice.message.isEmpty {
                                Text(notice.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(isExpanded ? 12 : 2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let actionTitle = notice.actionTitle {
                    Button(action: onAction) {
                        Text(actionTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.onAccent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(tint, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(language.text("common.close"))
            }

            if isExpanded && !notice.message.isEmpty {
                HStack(spacing: 10) {
                    Spacer()
                    Button {
                        UIPasteboard.general.string = notice.message
                        onDismiss()
                    } label: {
                        Label(language.text("browser.copy"), systemImage: "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(tint.opacity(0.14), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 520)
        .glassSurface(cornerRadius: 22, tint: tint)
        .offset(y: min(0, dragOffsetY))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    if value.translation.height < 0 {
                        dragOffsetY = value.translation.height
                    }
                }
                .onEnded { value in
                    if value.translation.height < -24 {
                        onDismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8)) {
                            dragOffsetY = 0
                        }
                    }
                }
        )
    }
}

struct AppUpdateOfferSheet: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.appLanguage) private var language
    let currentVersion: String
    let remoteVersion: String
    let onDownload: () -> Void
    let onDismissForever: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            LiquidGlassBackdrop()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    HStack {
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .background(theme.elevatedSurface, in: Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(theme.hairlineBorder, lineWidth: 0.75)
                                )
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(language.text("common.close"))
                    }
                    .padding(.top, -6)
                    .padding(.trailing, -7)

                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(theme.accentSoft)
                                .frame(width: 80, height: 80)
                            Circle()
                                .strokeBorder(theme.accent.opacity(0.28), lineWidth: 1)
                                .frame(width: 80, height: 80)
                            AppLogo(size: 58)
                        }

                        HStack(spacing: 8) {
                            Text("v\(currentVersion)")
                                .font(.caption.monospaced().weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(theme.elevatedSurface, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(theme.hairlineBorder, lineWidth: 0.75)
                                )

                            Image(systemName: "arrow.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(theme.accent)

                            Text("v\(remoteVersion)")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(theme.onAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(theme.accent, in: Capsule())
                        }
                    }

                    VStack(spacing: 6) {
                        Text(language.text("update.title"))
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(language.text("update.message", remoteVersion))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(language.text("update.current", currentVersion))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 8)

                    VStack(spacing: 10) {
                        Button(action: onDownload) {
                            Label(
                                language.text("update.open_github"),
                                systemImage: "arrow.down.circle.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(
                                theme.accent,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button(action: onDismissForever) {
                            Text(language.text("update.dismiss"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(
                                    theme.elevatedSurface,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(theme.hairlineBorder, lineWidth: 0.75)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
        }
        .appPresentationMediumDetent()
    }
}

struct GlassProgressHUD: View {
    @Environment(\.appTheme) private var theme
    let title: String
    var subtitle: String? = nil
    var progress: Double? = nil
    var showBackdrop: Bool = true

    var body: some View {
        ZStack {
            if showBackdrop {
                Color.black.opacity(0.24)
                    .ignoresSafeArea()
            }

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(theme.accentSoft)
                        .frame(width: 52, height: 52)
                    Circle()
                        .strokeBorder(theme.accent.opacity(0.32), lineWidth: 0.9)
                        .frame(width: 52, height: 52)
                    ProgressView()
                        .controlSize(.regular)
                        .tint(theme.accent)
                }

                VStack(spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(5)
                    }
                    if let progress {
                        ProgressView(value: min(1, max(0, progress)))
                            .tint(theme.accent)
                            .padding(.top, 5)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .frame(minWidth: 190, maxWidth: 300)
            .glassSurface(cornerRadius: 24, tint: theme.accent)
        }
    }
}

struct GlassInlineNoticeCard: View {
    @Environment(\.appTheme) private var theme
    let kind: AppNoticeKind
    let title: String
    let message: String

    var body: some View {
        let tint = kind.tintColor(theme)
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.18))
                    .frame(width: 30, height: 30)
                Image(systemName: kind.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                if !message.isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .glassSurface(cornerRadius: 16, tint: tint)
        .accessibilityElement(children: .combine)
    }
}
