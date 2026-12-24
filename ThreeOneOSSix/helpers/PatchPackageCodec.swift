import CommonCrypto
import CryptoKit
import Foundation
import Security

enum PatchPackageCodec {
    // Preserve v1-v3 wire bytes and the verified application/replace subset of v9.
    // New .5013 packages use a separate v4 domain and authenticated metadata.
    private static let magic = Data("3105PATCH\0".utf8)
    private static let secureMagic = Data("5013PATCH\0".utf8)
    static let latestSchemaVersion = 4
    private static let minimumSchemaVersion = 1
    static let legacyV9SchemaVersion = 9

    private struct Envelope: Codable {
        let schemaVersion: Int
        let keyAADVersion: Int?
        let packageID: UUID
        let isPasswordProtected: Bool
        let kdfSalt: Data?
        let kdfIterations: Int?
        let wrappedContentKey: Data?
        let publicContentKey: Data?
        let keyFingerprint: Data
        var encryptedPayload: Data
    }

    private struct Payload: Codable {
        let project: PatchProject
        let replacementDigests: [String: Data]
    }

    static func encodeNew(
        project: PatchProject,
        password: String?,
        kdfIterations: Int = PatchPackageLimits.defaultKDFIterations
    ) throws -> EncodedPatchPackage {
        try encode(
            project: project,
            password: password,
            schemaVersion: latestSchemaVersion,
            kdfIterations: kdfIterations
        )
    }

    static func encodeLegacyV1(
        project: PatchProject,
        password: String?,
        kdfIterations: Int = PatchPackageLimits.defaultKDFIterations
    ) throws -> EncodedPatchPackage {
        try encode(
            project: project,
            password: password,
            schemaVersion: 1,
            kdfIterations: kdfIterations
        )
    }

    static func encodeLegacyV2(
        project: PatchProject,
        password: String?,
        kdfIterations: Int = PatchPackageLimits.defaultKDFIterations
    ) throws -> EncodedPatchPackage {
        try encode(
            project: project,
            password: password,
            schemaVersion: 2,
            kdfIterations: kdfIterations
        )
    }

    private static func encode(
        project: PatchProject,
        password: String?,
        schemaVersion: Int,
        kdfIterations: Int
    ) throws -> EncodedPatchPackage {
        try validate(project)
        guard (minimumSchemaVersion...latestSchemaVersion).contains(schemaVersion) else {
            throw PatchPackageError.unsupportedVersion
        }
        let contentKey = try randomData(count: 32)
        let protected = !(password ?? "").isEmpty
        guard !project.isPrivate || protected else {
            throw PatchPackageError.privatePatchRequiresPassword
        }
        guard !project.isPrivate || schemaVersion >= 3 else {
            throw PatchPackageError.unsupportedVersion
        }
        let salt: Data?
        let iterations: Int?
        let wrappedKey: Data?
        let publicKey: Data?

        if protected {
            guard let password, password.utf8.count <= PatchPackageLimits.maximumPasswordBytes,
                  kdfIterations >= PatchPackageLimits.minimumKDFIterations,
                  kdfIterations <= PatchPackageLimits.maximumKDFIterations
            else {
                throw PatchPackageError.invalidProject
            }
            salt = try randomData(count: 16)
            iterations = kdfIterations
            let wrappingKey = try deriveKey(password: password, salt: salt!, iterations: kdfIterations)
            wrappedKey = try seal(
                contentKey,
                key: wrappingKey,
                aad: keyAAD(for: project.id, version: schemaVersion)
            )
            publicKey = nil
        } else {
            salt = nil
            iterations = nil
            wrappedKey = nil
            publicKey = contentKey
        }

        let envelope = try makeEnvelope(
            project: project,
            schemaVersion: schemaVersion,
            keyAADVersion: protected ? schemaVersion : nil,
            contentKey: contentKey,
            isPasswordProtected: protected,
            kdfSalt: salt,
            kdfIterations: iterations,
            wrappedContentKey: wrappedKey,
            publicContentKey: publicKey
        )
        return EncodedPatchPackage(data: try serialize(envelope), contentKey: contentKey)
    }

    static func inspect(_ data: Data) throws -> PatchPackageSummary {
        let envelope = try parseEnvelope(data)
        return PatchPackageSummary(
            packageID: envelope.packageID,
            schemaVersion: envelope.schemaVersion,
            isPasswordProtected: envelope.isPasswordProtected,
            keyFingerprint: envelope.keyFingerprint
        )
    }

    static func normalizeImportedPackage(
        _ data: Data,
        summary: PatchPackageSummary,
        decoded: DecodedPatchPackage
    ) throws -> (data: Data, summary: PatchPackageSummary, decoded: DecodedPatchPackage) {
        guard try inspect(data) == summary,
              decoded.project.id == summary.packageID,
              Data(SHA256.hash(data: decoded.contentKey)) == summary.keyFingerprint else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        guard (minimumSchemaVersion..<latestSchemaVersion).contains(summary.schemaVersion) else {
            return (data, summary, decoded)
        }

        let upgradedData = try update(
            data,
            project: decoded.project,
            contentKey: decoded.contentKey,
            schemaVersion: latestSchemaVersion
        )
        let upgradedSummary = try inspect(upgradedData)
        let upgradedDecoded = try decode(upgradedData, contentKey: decoded.contentKey)
        return (upgradedData, upgradedSummary, upgradedDecoded)
    }

    static func decode(_ data: Data, password: String?) throws -> DecodedPatchPackage {
        do {
            let envelope = try parseEnvelope(data)
            let contentKey: Data
            if envelope.isPasswordProtected {
                guard let password,
                      !password.isEmpty,
                      password.utf8.count <= PatchPackageLimits.maximumPasswordBytes,
                      let salt = envelope.kdfSalt,
                      let iterations = envelope.kdfIterations,
                      let wrappedKey = envelope.wrappedContentKey
                else {
                    throw PatchPackageError.invalidPasswordOrCorruptedPackage
                }
                let wrappingKey = try deriveKey(password: password, salt: salt, iterations: iterations)
                contentKey = try open(
                    wrappedKey,
                    key: wrappingKey,
                    aad: keyAAD(
                        for: envelope.packageID,
                        version: envelope.keyAADVersion ?? envelope.schemaVersion
                    )
                )
            } else {
                guard let storedKey = envelope.publicContentKey else {
                    throw PatchPackageError.invalidPasswordOrCorruptedPackage
                }
                contentKey = storedKey
            }
            return try decode(envelope: envelope, contentKey: contentKey)
        } catch let error as PatchPackageError {
            switch error {
            case .unsupportedFormat, .unsupportedVersion, .unsupportedFeatures, .sizeLimitExceeded:
                throw error
            default:
                throw PatchPackageError.invalidPasswordOrCorruptedPackage
            }
        } catch {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
    }

    static func decode(_ data: Data, contentKey: Data) throws -> DecodedPatchPackage {
        do {
            let envelope = try parseEnvelope(data)
            return try decode(envelope: envelope, contentKey: contentKey)
        } catch let error as PatchPackageError {
            switch error {
            case .unsupportedFormat, .unsupportedVersion, .unsupportedFeatures, .sizeLimitExceeded:
                throw error
            default:
                throw PatchPackageError.invalidPasswordOrCorruptedPackage
            }
        } catch {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
    }

    static func update(
        _ originalData: Data,
        project: PatchProject,
        contentKey: Data,
        schemaVersion requestedSchemaVersion: Int? = nil
    ) throws -> Data {
        let oldEnvelope = try parseEnvelope(originalData)
        guard project.id == oldEnvelope.packageID,
              fingerprint(contentKey) == oldEnvelope.keyFingerprint
        else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        try validate(project)
        let schemaVersion = requestedSchemaVersion ?? oldEnvelope.schemaVersion
        if oldEnvelope.schemaVersion == legacyV9SchemaVersion {
            // v9 is a separate legacy format, not a successor to 5013 v4.
            // Retain its key domain and reject unsupported semantics before editing.
            guard schemaVersion == legacyV9SchemaVersion else {
                throw PatchPackageError.unsupportedVersion
            }
            _ = try decode(envelope: oldEnvelope, contentKey: contentKey)
        } else {
            guard schemaVersion >= oldEnvelope.schemaVersion,
                  schemaVersion <= latestSchemaVersion else {
                throw PatchPackageError.unsupportedVersion
            }
        }
        guard !project.isPrivate || oldEnvelope.isPasswordProtected else {
            throw PatchPackageError.privatePatchRequiresPassword
        }
        guard !project.isPrivate || schemaVersion >= 3 else {
            throw PatchPackageError.unsupportedVersion
        }
        let envelope = try makeEnvelope(
            project: project,
            schemaVersion: schemaVersion,
            keyAADVersion: oldEnvelope.isPasswordProtected
                ? (oldEnvelope.keyAADVersion ?? oldEnvelope.schemaVersion)
                : nil,
            contentKey: contentKey,
            isPasswordProtected: oldEnvelope.isPasswordProtected,
            kdfSalt: oldEnvelope.kdfSalt,
            kdfIterations: oldEnvelope.kdfIterations,
            wrappedContentKey: oldEnvelope.wrappedContentKey,
            publicContentKey: oldEnvelope.publicContentKey
        )
        return try serialize(envelope)
    }

    private static func makeEnvelope(
        project: PatchProject,
        schemaVersion: Int,
        keyAADVersion: Int?,
        contentKey: Data,
        isPasswordProtected: Bool,
        kdfSalt: Data?,
        kdfIterations: Int?,
        wrappedContentKey: Data?,
        publicContentKey: Data?
    ) throws -> Envelope {
        let digests = Dictionary(uniqueKeysWithValues: project.rules.map {
            ($0.id.uuidString, Data(SHA256.hash(data: $0.replacementData)))
        })
        let payload = Payload(project: project, replacementDigests: digests)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let encodedPayload = try encoder.encode(payload)
        let payloadData = schemaVersion == legacyV9SchemaVersion
            ? try legacyV9PayloadData(from: encodedPayload)
            : encodedPayload
        var envelope = Envelope(
            schemaVersion: schemaVersion,
            keyAADVersion: keyAADVersion,
            packageID: project.id,
            isPasswordProtected: isPasswordProtected,
            kdfSalt: kdfSalt,
            kdfIterations: kdfIterations,
            wrappedContentKey: wrappedContentKey,
            publicContentKey: publicContentKey,
            keyFingerprint: fingerprint(contentKey),
            encryptedPayload: Data()
        )
        envelope.encryptedPayload = try seal(
            payloadData,
            key: contentKey,
            aad: payloadAAD(for: envelope)
        )
        return envelope
    }

    private static func decode(envelope: Envelope, contentKey: Data) throws -> DecodedPatchPackage {
        guard contentKey.count == 32,
              fingerprint(contentKey) == envelope.keyFingerprint
        else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        let payloadData = try open(
            envelope.encryptedPayload,
            key: contentKey,
            aad: payloadAAD(for: envelope)
        )
        if envelope.schemaVersion == legacyV9SchemaVersion {
            try validateLegacyV9Payload(payloadData)
        }
        let decoder = PropertyListDecoder()
        let payload = try decoder.decode(Payload.self, from: payloadData)
        guard payload.project.id == envelope.packageID else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        guard !payload.project.isPrivate
                || (envelope.schemaVersion >= 3 && envelope.isPasswordProtected) else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        try validate(payload.project)
        guard payload.replacementDigests.count == payload.project.rules.count else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        for rule in payload.project.rules {
            let actual = Data(SHA256.hash(data: rule.replacementData))
            guard payload.replacementDigests[rule.id.uuidString] == actual else {
                throw PatchPackageError.invalidPasswordOrCorruptedPackage
            }
        }
        return DecodedPatchPackage(project: payload.project, contentKey: contentKey)
    }

    // Unknown v9 actions must never be silently decoded as replacements by
    // PatchProject, whose legacy model deliberately ignores additional fields.
    private static func validateLegacyV9Payload(_ data: Data) throws {
        guard let payload = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any],
              Set(payload.keys).isSubset(of: ["project", "replacementDigests"]),
              let project = payload["project"] as? [String: Any],
              Set(project.keys).isSubset(of: [
                "id", "name", "author", "isPrivate", "isShareLocked", "createdAt", "updatedAt",
                "bundleIdentifiers", "directories", "rules", "appGroupIdentifiers",
                "systemAppGroupIdentifiers", "settings"
              ]),
              project["isShareLocked"].map({ $0 is Bool }) ?? true,
              let groups = project["appGroupIdentifiers"] as? [Any], groups.isEmpty,
              let systemGroups = project["systemAppGroupIdentifiers"] as? [Any], systemGroups.isEmpty,
              let settings = project["settings"] as? [Any], settings.isEmpty,
              let rules = project["rules"] as? [[String: Any]],
              let directories = project["directories"] as? [[String: Any]] else {
            throw PatchPackageError.unsupportedFeatures
        }
        for rule in rules {
            guard Set(rule.keys).isSubset(of: [
                "id", "bundleID", "relativePath", "replacementFilename", "replacementData",
                "operation", "containerKind"
            ]), rule["operation"] as? String == "replace",
               rule["containerKind"] as? String == "application" else {
                throw PatchPackageError.unsupportedFeatures
            }
        }
        for directory in directories {
            guard Set(directory.keys).isSubset(of: ["id", "bundleID", "relativePath", "containerKind"]),
                  directory["containerKind"] as? String == "application" else {
                throw PatchPackageError.unsupportedFeatures
            }
        }
    }

    private static func legacyV9PayloadData(from data: Data) throws -> Data {
        guard var payload = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any],
              var project = payload["project"] as? [String: Any],
              let rules = project["rules"] as? [[String: Any]],
              let directories = project["directories"] as? [[String: Any]] else {
            throw PatchPackageError.invalidProject
        }
        project["isShareLocked"] = (project["isShareLocked"] as? Bool) ?? false
        project["appGroupIdentifiers"] = [String]()
        project["systemAppGroupIdentifiers"] = [String]()
        project["settings"] = [String]()
        project["rules"] = rules.map { value -> [String: Any] in
            var rule = value
            rule["operation"] = "replace"
            rule["containerKind"] = "application"
            return rule
        }
        project["directories"] = directories.map { value -> [String: Any] in
            var directory = value
            directory["containerKind"] = "application"
            return directory
        }
        payload["project"] = project
        return try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
    }

    static func validate(_ project: PatchProject) throws {
        let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = project.author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name.utf8.count <= 120,
              author == project.author,
              author.utf8.count <= PatchPackageLimits.maximumAuthorBytes,
              !author.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !project.allBundleIdentifiers.isEmpty else {
            throw PatchPackageError.invalidProject
        }
        var bundles = Set<String>()
        for suppliedBundleID in project.bundleIdentifiers {
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(suppliedBundleID)
            guard bundleID == suppliedBundleID,
                  bundles.insert(bundleID).inserted else {
                throw PatchPackageError.invalidProject
            }
        }
        var targets = Set<String>()
        var ruleIDs = Set<UUID>()
        var directoryIDs = Set<UUID>()
        var directoryTargets = Set<String>()
        for directory in project.directories {
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(directory.bundleID)
            let relativePath = try PatchPathValidator.canonicalRelativePath(directory.relativePath)
            guard bundleID == directory.bundleID,
                  relativePath == directory.relativePath,
                  directoryIDs.insert(directory.id).inserted else {
                throw PatchPackageError.invalidProject
            }
            if !bundles.isEmpty, !bundles.contains(bundleID) {
                throw PatchPackageError.invalidProject
            }
            guard directoryTargets.insert(bundleID + "\0" + relativePath).inserted else {
                throw PatchPackageError.duplicateTarget
            }
        }
        for rule in project.rules {
            let bundleID = try PatchPathValidator.canonicalBundleIdentifier(rule.bundleID)
            let relativePath = try PatchPathValidator.canonicalRelativePath(rule.relativePath)
            guard bundleID == rule.bundleID,
                  relativePath == rule.relativePath,
                  ruleIDs.insert(rule.id).inserted,
                  !rule.replacementFilename.isEmpty,
                  rule.replacementFilename.utf8.count <= 255,
                  !rule.replacementFilename.contains("/"),
                  !rule.replacementFilename.contains("\\"),
                  !rule.replacementFilename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else {
                throw PatchPackageError.invalidProject
            }
            if !bundles.isEmpty, !bundles.contains(bundleID) {
                throw PatchPackageError.invalidProject
            }
            let targetKey = bundleID + "\0" + relativePath
            guard targets.insert(targetKey).inserted,
                  !directoryTargets.contains(targetKey) else {
                throw PatchPackageError.duplicateTarget
            }
        }
    }

    private static func parseEnvelope(_ data: Data) throws -> Envelope {
        let isSecure = data.prefix(secureMagic.count) == secureMagic
        guard data.count > magic.count,
              isSecure || data.prefix(magic.count) == magic
        else {
            throw PatchPackageError.unsupportedFormat
        }
        let encoded = data.dropFirst(magic.count)
        let envelope: Envelope
        do {
            envelope = try PropertyListDecoder().decode(Envelope.self, from: Data(encoded))
        } catch {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        guard (minimumSchemaVersion...latestSchemaVersion).contains(envelope.schemaVersion)
                || envelope.schemaVersion == legacyV9SchemaVersion else {
            throw PatchPackageError.unsupportedVersion
        }
        // Prevent header substitution and schema downgrade across formats.
        guard isSecure == (envelope.schemaVersion == latestSchemaVersion) else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        guard envelope.keyFingerprint.count == 32,
              envelope.encryptedPayload.count >= 28
        else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        if envelope.isPasswordProtected {
            let keyVersion = envelope.keyAADVersion ?? envelope.schemaVersion
            let supportedKeyVersion = envelope.schemaVersion == legacyV9SchemaVersion
                ? keyVersion == legacyV9SchemaVersion
                : (minimumSchemaVersion...latestSchemaVersion).contains(keyVersion)
            guard envelope.publicContentKey == nil,
                  supportedKeyVersion,
                  envelope.kdfSalt?.count == 16,
                  let iterations = envelope.kdfIterations,
                  iterations >= PatchPackageLimits.minimumKDFIterations,
                  iterations <= PatchPackageLimits.maximumKDFIterations,
                  envelope.wrappedContentKey?.count == 60
            else {
                throw PatchPackageError.invalidPasswordOrCorruptedPackage
            }
        } else {
            guard envelope.kdfSalt == nil,
                  envelope.kdfIterations == nil,
                  envelope.wrappedContentKey == nil,
                  envelope.publicContentKey?.count == 32
            else {
                throw PatchPackageError.invalidPasswordOrCorruptedPackage
            }
        }
        return envelope
    }

    private static func serialize(_ envelope: Envelope) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body = try encoder.encode(envelope)
        var result = envelope.schemaVersion == latestSchemaVersion ? secureMagic : magic
        result.append(body)
        return result
    }

    private static func seal(_ plaintext: Data, key: Data, aad: Data) throws -> Data {
        guard key.count == 32 else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), authenticating: aad)
        guard let combined = sealed.combined else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        return combined
    }

    private static func open(_ ciphertext: Data, key: Data, aad: Data) throws -> Data {
        guard key.count == 32 else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) throws -> Data {
        guard iterations >= PatchPackageLimits.minimumKDFIterations,
              iterations <= PatchPackageLimits.maximumKDFIterations else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        let passwordData = Data(password.utf8)
        let derivedKeyLength = 32
        var output = Data(count: derivedKeyLength)
        let status = output.withUnsafeMutableBytes { outputBuffer in
            passwordData.withUnsafeBytes { passwordBuffer in
                salt.withUnsafeBytes { saltBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        outputBuffer.bindMemory(to: UInt8.self).baseAddress,
                        derivedKeyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw PatchPackageError.invalidPasswordOrCorruptedPackage
        }
        return output
    }

    private static func randomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw PatchPackageError.invalidProject
        }
        return data
    }

    private static func fingerprint(_ key: Data) -> Data {
        Data(SHA256.hash(data: key))
    }

    private static func keyAAD(for packageID: UUID, version: Int) -> Data {
        let domain = version == latestSchemaVersion ? "5013PATCH" : "3105PATCH"
        return Data("\(domain)/v\(version)/key/\(packageID.uuidString)".utf8)
    }

    private static func payloadAAD(for envelope: Envelope) -> Data {
        if envelope.schemaVersion != latestSchemaVersion {
            return Data("3105PATCH/v\(envelope.schemaVersion)/payload/\(envelope.packageID.uuidString)".utf8)
        }
        // Fixed-order, delimiter-safe fields bind the security settings to the
        // GCM tag. Base64 cannot contain '|'; '-' denotes an absent field.
        // This is deterministic across devices and does not depend on plist order.
        let fields: [String] = [
            "5013PATCH", String(envelope.schemaVersion), "payload",
            envelope.packageID.uuidString,
            envelope.isPasswordProtected ? "1" : "0",
            envelope.keyAADVersion.map { String($0) } ?? "-",
            envelope.kdfSalt?.base64EncodedString() ?? "-",
            envelope.kdfIterations.map { String($0) } ?? "-",
            envelope.wrappedContentKey?.base64EncodedString() ?? "-",
            envelope.publicContentKey?.base64EncodedString() ?? "-",
            envelope.keyFingerprint.base64EncodedString()
        ]
        return Data(fields.joined(separator: "|").utf8)
    }
}
