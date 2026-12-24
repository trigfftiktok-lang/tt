import Foundation

enum AppUpdateChecker {
    static let dismissedVersionKey = "update.dismissedVersion"
    static let lastForegroundCheckKey = "update.lastForegroundCheck"
    static let foregroundThrottleInterval: TimeInterval = 30 * 60

    struct Offer: Identifiable {
        let id = UUID()
        let version: String
        let url: URL
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "AppReleaseDisplayVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0"
    }

    static func dismiss(version: String) {
        UserDefaults.standard.set(version, forKey: dismissedVersionKey)
    }

    static func checkIgnoringDismissal() async -> Offer? { nil }
    static func throttledForegroundCheck() async -> Offer? { nil }
    static func check() async -> Offer? { nil }

    enum CheckOutcome {
        case upToDate
        case updateAvailable(Offer)
        case failure(FailureReason)
    }

    enum FailureReason: Equatable {
        case offline
        case httpStatus(Int)
        case badResponse
        case other(String)

        var localizationKey: String {
            switch self {
            case .offline: return "update.failure.offline"
            case .httpStatus: return "update.failure.http"
            case .badResponse: return "update.failure.bad_response"
            case .other: return "update.failure.other"
            }
        }
    }

    static func checkWithOutcome() async -> CheckOutcome { .upToDate }

    static func normalize(_ version: String) -> String {
        var value = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("v") { value.removeFirst() }
        return value
    }

    static func isNewer(_ remote: String, than local: String) -> Bool {
        let r = normalize(remote).split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
        let l = normalize(local).split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
