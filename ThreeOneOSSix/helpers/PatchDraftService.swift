import Darwin
import Foundation

struct PatchProjectDraft: Equatable {
    let name: String
    let bundleIdentifiers: [String]
    let directories: [PatchDirectory]
    let rules: [PatchRule]
}

struct PatchDraftCandidate: Identifiable, Hashable {
    let url: URL
    let relativePath: String
    let byteCount: Int64

    var id: String { relativePath }
}

enum PatchDraftService {
    static func candidate(
        for fileURL: URL,
        containerRoot: URL,
        fileManager: FileManager = .default
    ) throws -> PatchDraftCandidate {
        let root = PatchPathValidator.canonicalFileURL(containerRoot)
        let file = PatchPathValidator.canonicalFileURL(fileURL)
        let relativePath = try containedRelativePath(for: file, containerRoot: root)
        try rejectSymbolicLinks(
            relativePath: relativePath,
            containerRoot: root,
            fileManager: fileManager
        )

        guard fileManager.fileExists(atPath: file.path) else {
            throw PatchPackageError.invalidProject
        }
        let values = try file.resourceValues(
            forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        )
        guard values.isSymbolicLink != true else {
            throw PatchPackageError.symbolicLinkUnsupported
        }
        guard values.isDirectory != true, values.isRegularFile == true else {
            throw PatchPackageError.invalidProject
        }
        let byteCount = Int64(values.fileSize ?? 0)
        return PatchDraftCandidate(
            url: file,
            relativePath: relativePath,
            byteCount: byteCount
        )
    }

    static func candidates(
        in folderURL: URL,
        containerRoot: URL,
        fileManager: FileManager = .default
    ) throws -> [PatchDraftCandidate] {
        try scanFolder(
            in: folderURL,
            containerRoot: containerRoot,
            throwsOnSymlink: false,
            fileManager: fileManager
        ).candidates
    }

    static func makeDraft(
        bundleID: String,
        containerRoot: URL,
        candidates: [PatchDraftCandidate],
        suggestedName: String,
        directories: [String] = [],
        fileManager: FileManager = .default
    ) throws -> PatchProjectDraft {
        let canonicalBundleID = try PatchPathValidator.canonicalBundleIdentifier(bundleID)
        guard !candidates.isEmpty || !directories.isEmpty else {
            throw PatchPackageError.invalidProject
        }

        let root = PatchPathValidator.canonicalFileURL(containerRoot)
        var verifiedAncestors = Set<String>()
        var verifiedCandidates: [PatchDraftCandidate] = []
        verifiedCandidates.reserveCapacity(candidates.count)
        var seenPaths = Set<String>()
        seenPaths.reserveCapacity(candidates.count)

        for suppliedCandidate in candidates {
            let file = PatchPathValidator.canonicalFileURL(suppliedCandidate.url)
            let relativePath = try containedRelativePath(for: file, containerRoot: root)
            let verifiedCandidate = try verifiedCandidateWithCache(
                file: file,
                relativePath: relativePath,
                containerRoot: root,
                verifiedAncestors: &verifiedAncestors
            )
            guard seenPaths.insert(verifiedCandidate.relativePath).inserted else {
                throw PatchPackageError.duplicateTarget
            }
            verifiedCandidates.append(verifiedCandidate)
        }

        return try buildValidatedDraft(
            bundleID: canonicalBundleID,
            candidates: verifiedCandidates,
            directories: directories,
            suggestedName: suggestedName
        )
    }

    static func makeDraft(
        bundleID: String,
        containerRoot: URL,
        itemURL: URL,
        suggestedName: String,
        fileManager: FileManager = .default
    ) throws -> PatchProjectDraft {
        let canonicalBundleID = try PatchPathValidator.canonicalBundleIdentifier(bundleID)
        let values = try itemURL.resourceValues(
            forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        )
        guard values.isSymbolicLink != true else {
            throw PatchPackageError.symbolicLinkUnsupported
        }
        if values.isDirectory == true {
            let scanned = try scanFolder(
                in: itemURL,
                containerRoot: containerRoot,
                throwsOnSymlink: true,
                fileManager: fileManager
            )
            guard !scanned.candidates.isEmpty || !scanned.directories.isEmpty else {
                throw PatchPackageError.invalidProject
            }
            return try buildValidatedDraft(
                bundleID: canonicalBundleID,
                candidates: scanned.candidates,
                directories: scanned.directories,
                suggestedName: suggestedName
            )
        }
        guard values.isRegularFile == true else {
            throw PatchPackageError.invalidProject
        }
        return try buildValidatedDraft(
            bundleID: canonicalBundleID,
            candidates: [try candidate(
                for: itemURL,
                containerRoot: containerRoot,
                fileManager: fileManager
            )],
            directories: [],
            suggestedName: suggestedName
        )
    }

    private struct ScannedFolderResult {
        let candidates: [PatchDraftCandidate]
        let directories: [String]
    }

    private static func scanFolder(
        in folderURL: URL,
        containerRoot: URL,
        throwsOnSymlink: Bool,
        fileManager: FileManager
    ) throws -> ScannedFolderResult {
        let root = PatchPathValidator.canonicalFileURL(containerRoot)
        let folder = PatchPathValidator.canonicalFileURL(folderURL)
        let folderRelativePath = try containedRelativePath(for: folder, containerRoot: root)
        try rejectSymbolicLinks(
            relativePath: folderRelativePath,
            containerRoot: root,
            fileManager: fileManager
        )

        var rootStat = stat()
        guard lstat(folder.path, &rootStat) == 0 else {
            throw PatchPackageError.invalidProject
        }
        let rootMode = rootStat.st_mode & S_IFMT
        guard rootMode != S_IFLNK else {
            throw PatchPackageError.symbolicLinkUnsupported
        }
        guard rootMode == S_IFDIR else {
            throw PatchPackageError.invalidProject
        }

        let rootPrefix = root.path + "/"
        var candidates: [PatchDraftCandidate] = []
        var directories: [String] = [folderRelativePath]
        var stack: [String] = [folder.path]

        while let currentPath = stack.popLast() {
            guard let dir = opendir(currentPath) else {
                throw PatchPackageError.invalidProject
            }
            defer { closedir(dir) }

            let basePath = currentPath.hasSuffix("/") ? currentPath : currentPath + "/"
            while let entryPtr = readdir(dir) {
                let nameLen = Int(entryPtr.pointee.d_namlen)
                guard nameLen > 0 else { continue }
                let isDotNavigation: Bool = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) { p in
                        p[0] == 46 && (nameLen == 1 || (nameLen == 2 && p[1] == 46))
                    }
                }
                if isDotNavigation { continue }

                let name: String = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) {
                        String(cString: $0)
                    }
                }
                let childPath = basePath + name
                var st = stat()
                guard lstat(childPath, &st) == 0 else {
                    throw PatchPackageError.invalidProject
                }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK {
                    if throwsOnSymlink {
                        throw PatchPackageError.symbolicLinkUnsupported
                    }
                    continue
                }

                guard childPath.hasPrefix(rootPrefix) else {
                    throw PatchPackageError.unsafeTargetPath
                }
                let rel = try PatchPathValidator.canonicalRelativePath(
                    String(childPath.dropFirst(rootPrefix.count))
                )

                if mode == S_IFDIR {
                    directories.append(rel)
                    stack.append(childPath)
                } else if mode == S_IFREG {
                    candidates.append(PatchDraftCandidate(
                        url: URL(fileURLWithPath: childPath, isDirectory: false),
                        relativePath: rel,
                        byteCount: max(0, Int64(st.st_size))
                    ))
                } else if throwsOnSymlink {
                    throw PatchPackageError.invalidProject
                }
            }
        }

        candidates.sort { $0.relativePath < $1.relativePath }
        directories.sort()
        return ScannedFolderResult(candidates: candidates, directories: directories)
    }

    private static func verifiedCandidateWithCache(
        file: URL,
        relativePath: String,
        containerRoot: URL,
        verifiedAncestors: inout Set<String>
    ) throws -> PatchDraftCandidate {
        let components = relativePath.split(separator: "/")
        var cursorPath = containerRoot.path
        for (idx, component) in components.enumerated() {
            cursorPath += "/" + String(component)
            let isLeaf = idx == components.count - 1
            if !isLeaf && verifiedAncestors.contains(cursorPath) {
                continue
            }
            var st = stat()
            guard lstat(cursorPath, &st) == 0 else {
                throw PatchPackageError.invalidProject
            }
            let mode = st.st_mode & S_IFMT
            guard mode != S_IFLNK else {
                throw PatchPackageError.symbolicLinkUnsupported
            }
            if isLeaf {
                guard mode == S_IFREG else {
                    throw PatchPackageError.invalidProject
                }
                return PatchDraftCandidate(
                    url: file,
                    relativePath: relativePath,
                    byteCount: max(0, Int64(st.st_size))
                )
            } else {
                guard mode == S_IFDIR else {
                    throw PatchPackageError.invalidProject
                }
                verifiedAncestors.insert(cursorPath)
            }
        }
        throw PatchPackageError.invalidProject
    }

    private static func buildValidatedDraft(
        bundleID canonicalBundleID: String,
        candidates: [PatchDraftCandidate],
        directories: [String],
        suggestedName: String
    ) throws -> PatchProjectDraft {
        let loadedData = try readCandidatePayloads(candidates)
        var rules: [PatchRule] = []
        rules.reserveCapacity(candidates.count)
        for (index, item) in candidates.enumerated() {
            rules.append(PatchRule(
                bundleID: canonicalBundleID,
                relativePath: item.relativePath,
                replacementFilename: item.url.lastPathComponent,
                replacementData: loadedData[index]
            ))
        }

        var seenDirectories = Set<String>()
        seenDirectories.reserveCapacity(directories.count)
        let patchDirectories = try directories.map { suppliedPath -> PatchDirectory in
            let relativePath = try PatchPathValidator.canonicalRelativePath(suppliedPath)
            guard seenDirectories.insert(relativePath).inserted else {
                throw PatchPackageError.duplicateTarget
            }
            return PatchDirectory(bundleID: canonicalBundleID, relativePath: relativePath)
        }

        return PatchProjectDraft(
            name: suggestedName.trimmingCharacters(in: .whitespacesAndNewlines),
            bundleIdentifiers: [canonicalBundleID],
            directories: patchDirectories,
            rules: rules
        )
    }

    private static func readCandidatePayloads(_ candidates: [PatchDraftCandidate]) throws -> [Data] {
        guard candidates.count >= 4 else {
            return try candidates.map { try Data(contentsOf: $0.url, options: .mappedIfSafe) }
        }
        let lock = NSLock()
        var results = [Data?](repeating: nil, count: candidates.count)
        var firstError: Error?
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            lock.lock()
            let aborted = firstError != nil
            lock.unlock()
            if aborted { return }
            do {
                let data = try Data(contentsOf: candidates[index].url, options: .mappedIfSafe)
                lock.lock()
                results[index] = data
                lock.unlock()
            } catch {
                lock.lock()
                if firstError == nil { firstError = error }
                lock.unlock()
            }
        }
        if let firstError { throw firstError }
        return results.compactMap { $0 }
    }

    private static func containedRelativePath(for item: URL, containerRoot: URL) throws -> String {
        let rootPath = containerRoot.path
        let itemPath = item.path
        guard itemPath.hasPrefix(rootPath + "/") else {
            throw PatchPackageError.unsafeTargetPath
        }
        let relativePath = String(itemPath.dropFirst(rootPath.count + 1))
        return try PatchPathValidator.canonicalRelativePath(relativePath)
    }

    private static func rejectSymbolicLinks(
        relativePath: String,
        containerRoot: URL,
        fileManager: FileManager
    ) throws {
        var cursor = containerRoot
        for component in relativePath.split(separator: "/") {
            cursor.appendPathComponent(String(component))
            guard fileManager.fileExists(atPath: cursor.path) else {
                throw PatchPackageError.invalidProject
            }
            let values = try cursor.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else {
                throw PatchPackageError.symbolicLinkUnsupported
            }
        }
    }
}
