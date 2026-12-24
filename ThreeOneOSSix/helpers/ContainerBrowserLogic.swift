import Foundation

/// Lazy ordered resolution: an accepted direct lookup must not evaluate a
/// later whole-device discovery step. Validation can reject stale candidates.
enum ContainerPathLookup {
    struct Step {
        let source: String
        let lookup: () -> String?
    }
    struct Match {
        let source: String
        let path: String
    }
    static func resolve(_ steps: [Step], validate: (String) -> String?) -> Match? {
        for step in steps {
            guard let candidate = step.lookup(), let path = validate(candidate) else { continue }
            return Match(source: step.source, path: path)
        }
        return nil
    }
}

enum ContainerDiscoveryMerger {
    static func canonicalPath(_ rawPath: String) -> String {
        var path = (rawPath as NSString).standardizingPath
        if path == "/var" || path.hasPrefix("/var/") {
            path = "/private" + path
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func merge<Element>(
        enumerated: [Element],
        identified: [Element],
        path: (Element) -> String
    ) -> [Element] {
        var result: [Element] = []
        var indexByPath: [String: Int] = [:]

        for element in enumerated {
            let key = canonicalPath(path(element))
            guard !key.isEmpty, indexByPath[key] == nil else { continue }
            indexByPath[key] = result.count
            result.append(element)
        }

        for element in identified {
            let key = canonicalPath(path(element))
            guard !key.isEmpty else { continue }
            if let index = indexByPath[key] {
                result[index] = element
            } else {
                indexByPath[key] = result.count
                result.append(element)
            }
        }
        return result
    }
}

enum ContainerAccessPolicy {
    /// A tab can start directly at a favorited subdirectory, so `isRoot` is
    /// not a reliable signal that the process already holds a sandbox grant.
    /// Always ensure the container grant on first load.
    static func shouldRequestGrant(isRoot: Bool) -> Bool {
        _ = isRoot
        return true
    }

    static func shouldAttemptMCM(bundleID: String?) -> Bool {
        guard let bundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty else {
            return false
        }
        return UUID(uuidString: bundleID) == nil
    }
}

enum ContainerBundleCandidateResolver {
    static func candidates(
        savedStateNames: [String],
        preferenceFileNames: [String],
        artifactNames: [String] = []
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        func append(_ rawIdentifier: String, allowAppleIdentifier: Bool) {
            let identifier = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidBundleIdentifier(identifier),
                  !identifier.hasPrefix("group."),
                  !identifier.hasPrefix("systemgroup."),
                  (allowAppleIdentifier || !identifier.hasPrefix("com.apple.")),
                  seen.insert(identifier).inserted else {
                return
            }
            result.append(identifier)
        }

        for name in savedStateNames where name.hasSuffix(".savedState") {
            append(String(name.dropLast(".savedState".count)), allowAppleIdentifier: true)
        }

        for name in preferenceFileNames where name.hasSuffix(".plist") {
            append(String(name.dropLast(".plist".count)), allowAppleIdentifier: false)
        }

        for name in artifactNames {
            if name.hasSuffix(".binarycookies") {
                append(String(name.dropLast(".binarycookies".count)), allowAppleIdentifier: true)
            } else if let separator = name.range(of: " - ") {
                append(String(name[..<separator.lowerBound]), allowAppleIdentifier: true)
            } else {
                append(name, allowAppleIdentifier: true)
            }
        }

        return result
    }

    static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.count <= 255,
              UUID(uuidString: value) == nil else {
            return false
        }
        func isAlphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        // Some installed legacy apps have a single-label identifier. Keep
        // the same ASCII/path boundaries for every label, without requiring
        // a dot or mistaking a container UUID for an installed app identity.
        return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { component in
            guard let first = component.utf8.first, let last = component.utf8.last,
                  isAlphanumeric(first), isAlphanumeric(last) else { return false }
            return component.utf8.allSatisfy { isAlphanumeric($0) || $0 == 45 || $0 == 95 }
        }
    }

    static func confirmedCandidate(
        candidates: [String],
        launchServicesIdentifiers: Set<String>
    ) -> String? {
        candidates.first { launchServicesIdentifiers.contains($0) }
    }
}

enum LaunchServicesCandidateExtractor {
    private static func isIdentifierByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 45, 46, 48...57, 65...90, 95, 97...122:
            return true
        default:
            return false
        }
    }

    static func identifiers(from data: Data, limit: Int = 65_536) -> [String] {
        guard limit > 0, !data.isEmpty else { return [] }

        return data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var result: [String] = []
            var seen = Set<String>()
            var index = 0

            while index < bytes.count, result.count < limit {
                guard isIdentifierByte(bytes[index]) else {
                    index += 1
                    continue
                }

                let start = index
                while index < bytes.count, isIdentifierByte(bytes[index]) {
                    index += 1
                }
                let length = index - start
                guard (3...255).contains(length),
                      let identifier = String(bytes: bytes[start..<index], encoding: .utf8),
                      // This is an unstructured byte sweep, not an installed
                      // app record. Bare words cannot establish an identity;
                      // single-label apps come from structured metadata.
                      identifier.contains("."),
                      ContainerBundleCandidateResolver.isValidBundleIdentifier(identifier),
                      !identifier.hasPrefix("group."),
                      !identifier.hasPrefix("systemgroup."),
                      seen.insert(identifier).inserted else {
                    continue
                }
                result.append(identifier)
            }

            return result
        }
    }
}

enum MHAIdentifierCatalog {
    static func untried(_ identifiers: [String], attempted: Set<String>) -> [String] {
        var seen = attempted
        return identifiers.filter { seen.insert($0).inserted }
    }
    static func identifiers(
        dynamic: [String],
        installed: [String],
        research: [String],
        custom: [String],
        launchServices: [String],
        limit: Int = 65_536
    ) -> [String] {
        guard limit > 0 else { return [] }

        var result: [String] = []
        var seen = Set<String>()
        for source in [dynamic, installed, research, custom, launchServices] {
            for rawIdentifier in source where result.count < limit {
                let identifier = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard ContainerBundleCandidateResolver.isValidBundleIdentifier(identifier),
                      !identifier.hasPrefix("group."),
                      !identifier.hasPrefix("systemgroup."),
                      seen.insert(identifier).inserted else {
                    continue
                }
                result.append(identifier)
            }
            if result.count == limit { break }
        }
        return result
    }
}

enum AppDataCatalogMerger {
    /// Merge progressive catalog publications without dropping installed-app
    /// metadata. Prefer usable paths before retaining unresolved rows, so a
    /// pathless update cannot hide an already resolved container.
    static func combining<Element>(
        primary: [Element],
        fallback: [Element],
        identifier: (Element) -> String,
        path: (Element) -> String
    ) -> [Element] {
        let resolved = merge(
            identified: primary,
            fallback: fallback,
            identifier: identifier,
            path: path
        )
        return includingUnresolved(
            resolved,
            candidates: primary + fallback,
            identifier: identifier,
            path: path
        )
    }

    /// Keep known installed apps whose data containers are not accessible yet.
    /// A pathless row is metadata, not proof that the device has no app data.
    static func includingUnresolved<Element>(
        _ resolved: [Element], candidates: [Element],
        identifier: (Element) -> String, path: (Element) -> String
    ) -> [Element] {
        var seen = Set(resolved.map(identifier))
        return resolved + candidates.filter {
            !identifier($0).isEmpty && path($0).isEmpty && seen.insert(identifier($0)).inserted
        }
    }
    static func merge<Element>(
        identified: [Element],
        fallback: [Element],
        identifier: (Element) -> String,
        path: (Element) -> String
    ) -> [Element] {
        var result: [Element] = []
        var seenIdentifiers = Set<String>()
        var seenPaths = Set<String>()
        let candidates = identified + fallback

        // A UUID row is only an unidentified alias for a container. Prefer a
        // named app at that path even when its metadata arrives from fallback.
        // Within each class, retain the caller's source order (fresh before old).
        for named in [true, false] {
            for element in candidates {
                let bundleID = identifier(element)
                let canonicalPath = ContainerDiscoveryMerger.canonicalPath(path(element))
                guard !bundleID.isEmpty,
                      !canonicalPath.isEmpty,
                      (UUID(uuidString: bundleID) == nil) == named,
                      !seenIdentifiers.contains(bundleID),
                      !seenPaths.contains(canonicalPath) else {
                    continue
                }
                seenIdentifiers.insert(bundleID)
                seenPaths.insert(canonicalPath)
                result.append(element)
            }
        }
        return result
    }
}

enum ContainerIdentityClass: Equatable {
    case identified
    case unidentified
}

enum ContainerPresentationPolicy {
    /// A UUID bundle id is a filesystem container whose app identity could
    /// not be resolved. It is still real app data and must stay visible; the
    /// UI puts it in the "unidentified" section and disables write actions.
    static func classification(bundleID: String) -> ContainerIdentityClass {
        UUID(uuidString: bundleID) == nil ? .identified : .unidentified
    }

    static func isIdentified(bundleID: String) -> Bool {
        classification(bundleID: bundleID) == .identified
    }
}

enum AppDisplayNamePolicy {
    static func resolve(bundleID: String, candidates: [String?]) -> String {
        let fallback = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        for rawCandidate in candidates {
            guard let rawCandidate else { continue }
            let candidate = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty,
                  candidate.utf8.count <= 256,
                  candidate.rangeOfCharacter(from: .controlCharacters) == nil,
                  candidate.caseInsensitiveCompare(fallback) != .orderedSame,
                  UUID(uuidString: candidate) == nil else {
                continue
            }
            return candidate
        }
        return fallback
    }
}

struct ApplicationBundleMetadata: Equatable {
    let bundleID: String
    let displayName: String
    let version: String
}

enum ApplicationBundleMetadataReader {
    static func metadata(
        from plistData: Data,
        localizedInfo: [String: Any]? = nil
    ) -> ApplicationBundleMetadata? {
        guard let info = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any],
              let rawBundleID = info["CFBundleIdentifier"] as? String else {
            return nil
        }

        let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID) else {
            return nil
        }

        let displayName = AppDisplayNamePolicy.resolve(
            bundleID: bundleID,
            candidates: [
                localizedInfo?["CFBundleDisplayName"] as? String,
                localizedInfo?["CFBundleName"] as? String,
                info["CFBundleDisplayName"] as? String,
                info["CFBundleName"] as? String
            ]
        )
        let version = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ApplicationBundleMetadata(
            bundleID: bundleID,
            displayName: displayName,
            version: version
        )
    }
}
