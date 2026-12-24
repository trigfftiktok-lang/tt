import Foundation
import Darwin

/// Cooperative cancellation shared by long container/file scans.
final class ScanToken {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Fast arbitrary-path directory enumeration by brute-forcing inodes and
/// resolving them with `fsgetpath`. Ported from forcequitOS/worse_query's
/// `pathleak.m` (GPL-3.0-or-later); see NOTICE.md.
enum Pathleak {
    static func list(
        directory: String,
        maxInode: UInt64 = 2_000_000,
        startInode: UInt64 = 1,
        token: ScanToken? = nil,
        progress: ((Int64, Int64) -> Void)? = nil
    ) -> [String] {
        var dir = directory
        while dir.count > 1 && dir.hasSuffix("/") {
            dir.removeLast()
        }
        guard !dir.isEmpty else { return [] }

        var filesystem = statfs()
        if statfs(dir, &filesystem) != 0 {
            if statfs("/private/var", &filesystem) != 0,
               statfs("/var", &filesystem) != 0 {
                return []
            }
        }
        let fsid = filesystem.f_fsid

        let started = ProcessInfo.processInfo.systemUptime
        let paths = scanInodes(directory: dir, maxInode: maxInode, startInode: startInode,
                          token: token, progress: progress) {
            // Each worker owns its fsid and reuses one PATH_MAX buffer.
            var workerFSID = fsid
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            return { inode in
                let length = buffer.withUnsafeMutableBufferPointer { pointer in
                    fsgetpath(pointer.baseAddress, pointer.count, &workerFSID, inode)
                }
                guard length > 0 else { return nil }
                return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        log("pathleak: range=\(startInode)...\(maxInode) paths=\(paths.count) cancelled=\(token?.isCancelled == true) elapsed=\(String(format: "%.3f", elapsed))s")
        return paths
    }

    /// Full configured range, including sparse allocations above large holes.
    /// The old sampled watermark was not an upper bound and could omit data.
    /// Resolver injection exercises coverage/cancellation without private APIs.
    static func scanInodes(
        directory: String,
        maxInode: UInt64,
        startInode: UInt64 = 1,
        workers: Int = 4,
        token: ScanToken? = nil,
        progress: ((Int64, Int64) -> Void)? = nil,
        makeResolver: @escaping () -> (UInt64) -> String?
    ) -> [String] {
        guard startInode >= 1, maxInode >= startInode,
              maxInode < UInt64(Int64.max), token?.isCancelled != true else { return [] }
        let total = maxInode - startInode + 1
        let workerCount = min(max(1, workers), 4, Int(min(total, 4)))
        let width = total / UInt64(workerCount)
        let remainder = total % UInt64(workerCount)
        var prefix = directory
        while prefix.count > 1 && prefix.hasSuffix("/") { prefix.removeLast() }
        if prefix.hasPrefix("/private/") { prefix.removeFirst("/private".count) }
        guard prefix.hasPrefix("/") else { return [] }
        let childPrefix = prefix == "/" ? "/" : prefix + "/"

        final class Results {
            let lock = NSLock()
            var paths: [[String]]
            var completed: Int64 = 0
            init(count: Int) { paths = Array(repeating: [], count: count) }
            func report(_ count: UInt64, total: UInt64, progress: ((Int64, Int64) -> Void)?) {
                lock.lock()
                defer { lock.unlock() }
                completed += Int64(count)
                // Serialize emissions so UI updates cannot regress across workers.
                progress?(completed, Int64(total))
            }
            func store(_ value: [String], at index: Int) {
                lock.lock()
                paths[index] = value
                lock.unlock()
            }
        }
        let results = Results(count: workerCount)
        DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
            let offset = UInt64(worker)
            let lower = startInode + offset * width + min(offset, remainder)
            let count = width + (offset < remainder ? 1 : 0)
            let upper = lower + count - 1
            let resolve = makeResolver()
            var found: [String] = []
            var pending: UInt64 = 0
            var inode = lower
            while inode <= upper {
                // Check cancellation in bounded batches instead of locking once
                // per inode (millions of lock/unlock pairs on a full sweep).
                if pending % 128 == 0, token?.isCancelled == true { break }
                if var path = resolve(inode) {
                    if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
                    if path.hasPrefix(childPrefix) {
                        let name = path.dropFirst(childPrefix.count)
                        if !name.isEmpty && !name.contains("/") { found.append(path) }
                    }
                }
                pending += 1
                if pending == 4_096 {
                    results.report(pending, total: total, progress: progress)
                    pending = 0
                }
                inode += 1
            }
            if pending > 0 { results.report(pending, total: total, progress: progress) }
            results.store(found, at: worker)
        }
        var seen = Set<String>()
        // Stable inode order despite workers finishing in different orders.
        return results.paths.flatMap { $0 }.filter { seen.insert($0).inserted }
    }
}
