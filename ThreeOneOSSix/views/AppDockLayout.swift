import SwiftUI

/// A shared viewport for the phone tabs. The dock is a sibling of the
/// navigation content, so it consumes real layout height even when a nested
/// NavigationStack/List resets its safe-area insets.
struct AppDockLayout<Content: View, Dock: View>: View {
    private let content: Content
    private let dock: Dock

    init(@ViewBuilder content: () -> Content, @ViewBuilder dock: () -> Dock) {
        self.content = content()
        self.dock = dock()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            dock
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Native Liquid Glass on iOS 26; a material capsule on older systems.
private struct AppDockGlassModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    let tint: Color
    let surface: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(surface, in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(0.3), lineWidth: 1))
        } else {
#if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.tint(tint.opacity(0.08)).interactive(), in: Capsule())
            } else {
                fallback(content)
            }
#else
            fallback(content)
#endif
        }
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .background {
                Capsule().fill(tint.opacity(colorScheme == .dark ? 0.12 : 0.05))
            }
            .overlay {
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.65), tint.opacity(0.22), .white.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.1), radius: 12, y: 4)
    }
}

extension View {
    func appDockGlass(tint: Color, surface: Color) -> some View {
        modifier(AppDockGlassModifier(tint: tint, surface: surface))
    }
}
