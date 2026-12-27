import Foundation
import Darwin

struct SafetyStop: Error {
    let reason: String
    let error: Bool

    init(_ reason: String, error: Bool = false) {
        self.reason = reason
        self.error = error
    }
}

extension FileTreeScanner {
    static func checkedChain(home: URL, path: String) throws -> OpenedDirectoryChain {
        switch openChain(home: home, relativePath: path) {
        case .success(let chain): return chain
        case .failure(let error): throw SafetyStop(error.reasonText)
        }
    }

    static func checkedTree(_ chain: OpenedDirectoryChain, environment: DiskPilotEnvironment) throws -> TreeScanResult {
        let tree = scan(opened: chain)
        guard tree.complete, tree.rootIsDirectory, !tree.manifest.isEmpty else {
            throw SafetyStop("无法完整验证目录")
        }
        if let reason = tree.blockedReason { throw SafetyStop(reason) }
        // Recheck the actual manifest, even if a supplied snapshot claimed
        // that a newly protected file was disposable.
        if tree.manifest.dropFirst().contains(where: {
            ProtectedContent.matches(($0.relativePath as NSString).lastPathComponent)
        }) { throw SafetyStop("缓存内包含受保护的数据类型") }
        if tree.containsSymlink { throw SafetyStop("目录含符号链接") }
        if tree.containsHardlink { throw SafetyStop("目录含硬链接") }
        if tree.containsSpecialFile { throw SafetyStop("目录含非常规文件") }
        let now = environment.now()
        if tree.lockFiles.contains(where: { now.timeIntervalSince($0.modified) <= max(60, environment.lockFreshness) }) {
            throw SafetyStop("检测到活动锁文件")
        }
        guard now.timeIntervalSince(tree.newestModification) > max(86_400, environment.minimumAge) else {
            throw SafetyStop("近期仍在使用，已跳过")
        }
        guard tree.uniqueFileCount > 0 else { throw SafetyStop("目录中没有可移除的文件") }
        return tree
    }
}

/// The source stays pinned by its parent while lsof runs without an open root descriptor.
/// A second walk after isolation grants authority over individual entries, never new names.
struct SafetyTransaction {
    let environment: DiskPilotEnvironment
    let path: String
    let expected: TreeScanResult
    let parent: Int32
    let rootName: String
    let quarantine = ".diskpilot-quarantine-\(UUID().uuidString)"
    var result = TreeDeleteResult()
    var notes: [String] = []

    private var isolatedPath: String {
        (path as NSString).deletingLastPathComponent + "/" + quarantine
    }

    private func rename(_ fd: Int32, _ from: String, _ to: String) -> Bool {
        renameatx_np(fd, from, fd, to, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
    }

    private func attached(_ name: String, modified: Bool = false) -> Bool {
        var root = stat()
        return fstatat(parent, name, &root, AT_SYMLINK_NOFOLLOW) == 0 &&
            expected.manifest[0].matches(root, afterRename: name == quarantine, modifiedDirectory: modified)
    }

    private func originalVacant() -> Bool {
        var entry = stat()
        return fstatat(parent, rootName, &entry, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT
    }

    private func verifyAttachment(_ relativePath: String) throws -> OpenedDirectoryChain {
        guard case .success(let opened) = FileTreeScanner.openChain(home: environment.homeDirectory, relativePath: relativePath)
        else { throw SafetyStop("无法验证目录所在位置", error: true) }
        var original = stat(), current = stat()
        guard fstat(parent, &original) == 0, fstat(opened.parentFD, &current) == 0,
              original.st_ino == current.st_ino, original.st_dev == current.st_dev,
              attached(opened.rootName) else { throw SafetyStop("目录或上级路径已被替换", error: true) }
        return opened
    }

    private func validated(_ relativePath: String) throws -> OpenedDirectoryChain {
        let opened = try verifyAttachment(relativePath)
        let fresh = try FileTreeScanner.checkedTree(opened, environment: environment)
        guard fresh.fingerprint == expected.fingerprint else {
            throw SafetyStop("扫描后缓存内容发生变化")
        }
        return opened
    }

    mutating func run(checkUse: (URL) throws -> Void, checkIdle: () throws -> Void) throws {
        let home = environment.homeDirectory
        let originalURL = home.appendingPathComponent(path)
        try checkUse(originalURL)
        try validated(path).close()
        environment.beforeQuarantineRename?(originalURL)
        try verifyAttachment(path).close()
        guard rename(parent, rootName, quarantine) else {
            throw SafetyStop("无法隔离目录或目录已被替换", error: true)
        }
        var stopped: Error?
        do {
            guard attached(quarantine) else { throw SafetyStop("隔离项身份不符", error: true) }
            try validated(isolatedPath).close()
            try checkUse(home.appendingPathComponent(isolatedPath))
            let isolated = try validated(isolatedPath)
            defer { isolated.close() }
            let children = Dictionary(grouping: expected.manifest.dropFirst()) {
                ($0.relativePath as NSString).deletingLastPathComponent
            }
            try checkIdle()
            try verifyAttachment(isolatedPath).close()
            try removeChildren(fd: isolated.rootFD, prefix: "", children: children)
            guard result.filesDeleted == expected.uniqueFileCount, result.bytesFreed == expected.uniqueAllocatedBytes else {
                throw SafetyStop("移除结果与清理计划不一致", error: true)
            }
        } catch {
            stopped = error
        }
        // Restore the same directory, including its permissions. Never replace a newly
        // created cache or sweep a retained quarantine on a later run.
        guard attached(quarantine, modified: true), rename(parent, quarantine, rootName) else {
            notes.append("隔离项已保留：\(quarantine)")
            throw SafetyStop("原路径被占用或隔离目录发生变化，无法安全移回", error: true)
        }
        if let stopped { throw stopped }
    }

    private mutating func removeChildren(
        fd: Int32, prefix: String, children: [String: [ManifestEntry]]
    ) throws {
        for entry in children[prefix] ?? [] {
            let name = (entry.relativePath as NSString).lastPathComponent
            var current = stat()
            guard !Task.isCancelled, originalVacant(), attached(quarantine, modified: true),
                  fstatat(fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0, entry.matches(current) else {
                throw SafetyStop("隔离后条目已变化或操作已取消", error: true)
            }
            switch entry.typeCode {
            case 2:
                let child = openat(fd, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw SafetyStop("无法打开已核对子目录", error: true) }
                defer { Darwin.close(child) }
                guard fstat(child, &current) == 0, entry.matches(current) else {
                    throw SafetyStop("子目录身份已变化", error: true)
                }
                try removeChildren(fd: child, prefix: entry.relativePath, children: children)
                guard originalVacant(), attached(quarantine, modified: true),
                      fstatat(fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                      entry.matches(current, modifiedDirectory: true), unlinkat(fd, name, AT_REMOVEDIR) == 0 else {
                    throw SafetyStop("子目录发生变化或无法移除", error: true)
                }
                result.directoriesDeleted += 1
            case 1:
                try removeFile(entry, fd: fd, name: name)
            default:
                throw SafetyStop("条目类型发生变化", error: true)
            }
        }
    }

    private mutating func removeFile(_ entry: ManifestEntry, fd: Int32, name: String) throws {
        let file = openat(fd, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK)
        guard file >= 0 else { throw SafetyStop("文件已被锁定或无法打开", error: true) }
        defer { Darwin.close(file) }
        var current = stat()
        let staged = ".diskpilot-entry-\(UUID().uuidString)"
        guard fstat(file, &current) == 0, current.st_nlink == 1, entry.matches(current),
              rename(fd, name, staged) else { throw SafetyStop("文件已变化或无法隔离", error: true) }
        // An entry swapped in between the open and rename must never be unlinked.
        guard fstatat(fd, staged, &current, AT_SYMLINK_NOFOLLOW) == 0,
              entry.matches(current, afterRename: true), originalVacant(), attached(quarantine, modified: true),
              unlinkat(fd, staged, 0) == 0 else {
            if !rename(fd, staged, name) { notes.append("文件名冲突，隔离项已保留") }
            throw SafetyStop("文件身份不符或无法移除", error: true)
        }
        guard fstat(file, &current) == 0, current.st_nlink == 0 else {
            throw SafetyStop("无法核实文件移除结果", error: true)
        }
        result.bytesFreed += entry.allocatedBytes
        result.filesDeleted += 1
    }
}
