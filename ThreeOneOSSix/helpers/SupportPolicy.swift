import Foundation

enum PosterBoardSupport {
    /// PosterBoard / WallpaperKit (Lock Screen wallpaper collections) only exists
    /// on iOS 16+; on iOS 15 the feature is gated off cleanly.
    static var isAvailable: Bool {
        !ExploitSupportPolicy.isLegacyContainerMode(
            major: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        )
    }
}

enum ExploitSupportPolicy {
    static let verifiedIOS15Range = "15.0–15.7.x (MHA container mode)"
    static let verifiedIOS16Range = "16.0–16.7.x (MHA / TrollStore)"
    static let verifiedIOS17Range = "17.0–17.7.x"
    static let verifiedIOS18Range = "18.0–18.7.1 · 18.7.2–18.7.10 (AirLift)"
    static let verifiedIOS26BadQueryRange = "26.0–26.6.1"
    static let verifiedIOS26WorseQueryRange = "26.6.2–26.7.2"
    static let verifiedIOS26AirLiftFallbackRange = "26.7.3+ (AirLift)"
    static let verifiedIOS27Range = "27.0–27.2.1"
    static let verifiedIOS27BuildGatedRange = "27.3.0 beta 1 · 24C5037i"
    /// Upstream 3106 v3.2.7 verified this beta build. Keep the build gate
    /// separate from version ranges: later 27.3 betas are not covered.
    static let verifiedIOS27Builds = ["24C5037i"]

    static func supportsKernelExploit(major: Int, minor: Int, patch: Int) -> Bool {
        guard minor >= 0, patch >= 0 else { return false }

        if major == 17 {
            return minor <= 7
        }

        if major == 18 {
            return minor < 7 || (minor == 7 && patch <= 1)
        }

        return false
    }

    /// bad_query still works on the builds it was verified for; it is kept as
    /// the primary backend there because it also reaches System Data.
    static func supportsBadQuery(major: Int, minor: Int, patch: Int) -> Bool {
        guard major == 26, minor >= 0, patch >= 0 else { return false }
        return minor < 6 || (minor == 6 && patch <= 1)
    }

    /// Direct access does not require AirLift/pairing. Only the verified
    /// 27.3.0 beta build is eligible; an omitted or unknown build fails closed.
    static func supportsWorseQuery(
        major: Int,
        minor: Int,
        patch: Int,
        build: String? = nil
    ) -> Bool {
        guard minor >= 0, patch >= 0 else { return false }
        if major == 26 {
            return (minor == 6 && patch >= 2) || (minor == 7 && patch <= 2)
        }
        if major == 27 {
            if minor == 3 {
                guard patch == 0, let build else { return false }
                return verifiedIOS27Builds.contains(build)
            }
            return minor < 2 || (minor == 2 && patch <= 1)
        }
        return false
    }

    /// AirLift is a service-backed file transfer mode, not a kernel exploit
    /// or a persistent local sandbox grant. Capabilities remain separate.
    static func supportsAirLift(major: Int, minor: Int, patch: Int) -> Bool {
        major == 18 && minor == 7 && (2...10).contains(patch)
    }

    /// Fallback pairing mode for iOS versions where direct kernel/worse_query
    /// access was patched, while the AirTraffic sync transport (AirCard-iOS)
    /// remains viable (iOS 18.7.11+/18.8+ and iOS 26.7.3+/26.8+).
    static func supportsAirLiftFallback(major: Int, minor: Int, patch: Int) -> Bool {
        guard minor >= 0, patch >= 0 else { return false }
        if major == 18 {
            return minor > 7 || (minor == 7 && patch > 10)
        }
        if major == 26 {
            return minor > 7 || (minor == 7 && patch >= 3)
        }
        return false
    }

    /// Full OS range where the AirLift AirTraffic transport can connect when
    /// a pairing file + LocalDevVPN/StosVPN are present (iOS 18.0–27.2;
    /// Apple patched the underlying transport in iOS 27.2 beta 3+).
    static func supportsAirLiftTransport(major: Int, minor: Int, patch: Int) -> Bool {
        guard minor >= 0, patch >= 0 else { return false }
        if major == 18 || major == 26 { return true }
        if major == 27 { return minor <= 2 }
        return false
    }

    /// True for pre-iOS 16 systems where PosterBoard / WallpaperKit does not
    /// exist. iOS 16 uses MHA/TrollStore container mode too, with PosterBoard.
    static func isLegacyContainerMode(major: Int) -> Bool {
        major > 0 && major < 16
    }

    static func supportsLegacyContainer(major: Int, minor: Int, patch: Int) -> Bool {
        guard (major == 15 || major == 16), minor >= 0, patch >= 0 else { return false }
        return minor <= 7
    }

    /// Kept for the experimental-features gate; no release currently maps
    /// to an experimental tier.
    static func isExperimental(major: Int, minor: Int) -> Bool {
        false
    }

    static func isSupported(major: Int, minor: Int, patch: Int, build: String) -> Bool {
        if supportsLegacyContainer(major: major, minor: minor, patch: patch) { return true }
        if supportsKernelExploit(major: major, minor: minor, patch: patch) { return true }
        if supportsAirLift(major: major, minor: minor, patch: patch) { return true }
        if supportsBadQuery(major: major, minor: minor, patch: patch) { return true }
        if supportsWorseQuery(major: major, minor: minor, patch: patch, build: build) { return true }
        return isExperimental(major: major, minor: minor)
    }
}
