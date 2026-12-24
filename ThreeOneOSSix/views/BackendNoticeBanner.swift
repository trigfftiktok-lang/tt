import SwiftUI

/// Red inline banner shown on top of features that require the worse_query
/// backend's SystemGroup reach (MobileGestalt cache, ConfigurationProfiles,
/// …). On iOS 26.0–26.6.1 the bad_query backend covers app/daemon/group
/// containers only, so these pages would otherwise present enabled buttons
/// that all fail at write time — the banner names the reason up front,
/// per the operator's requirement (red text inside the feature menu).
struct BackendNoticeBanner: View {
    @Environment(\.appLanguage) private var language
    /// Feature-specific unavailability copy key; the generic default explains
    /// the backend split. Shown only when the backend cannot serve the page.
    var unavailableKey: String = "backend.notice.system_group"

    var body: some View {
        if SandboxAccess.systemGroupFeaturesUnavailable {
            GlassInlineNoticeCard(
                kind: .error,
                title: language.text("backend.notice.title"),
                message: language.text(resolvedMessageKey)
            )
        }
    }

    private var resolvedMessageKey: String {
        SandboxAccess.backend == .legacyContainer
            ? "backend.notice.legacy_ios15"
            : unavailableKey
    }
}
