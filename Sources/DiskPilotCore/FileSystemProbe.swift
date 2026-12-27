import Foundation
import Darwin
import CryptoKit

// MARK: - Path validation

public enum PathRules {
    /// Returns path components for a safe relative cache root; nil when absolute, empty,
    /// or containing `.`/`..`/empty components/NUL.
    public static func components(of relativePath: String) -> [String]? {
        // POSIX separators are bytes, even when followed by a combining character.
        let bytes = relativePath.utf8
        guard !bytes.isEmpty, bytes.count < Int(PATH_MAX), !bytes.contains(0) else { return nil }
        let parts = bytes.split(separator: 47, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= Int(NAME_MAX) }) else {
            return nil
        }
        return parts
    }

    /// True when `child` is strictly inside `parent` at a path-component boundary.
    public static func isStrictlyInside(relativePath child: String, of parent: String) -> Bool {
        let p = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
        return child.hasPrefix(p + "/")
    }

    /// True when `child` equals `parent` or is inside `parent`.
    public static func isInsideOrEqual(relativePath child: String, of parent: String) -> Bool {
        let p = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
        return child == p || child.hasPrefix(p + "/")
    }
}

// MARK: - Chain errors and opened chain

public enum ChainError: Error, Equatable, Sendable {
    case invalidRelativePath(String)
    case missing
    case symlinkComponent(String)
    case notDirectory(String)
    case io(String)

    public var reasonText: String {
        switch self {
        case .invalidRelativePath(let path): return "来源路径无效（\(path)）"
        case .missing: return "目录不存在"
        case .symlinkComponent(let prefix): return "路径包含符号链接（\(prefix)），已拒绝访问"
        case .notDirectory(let prefix): return "路径不是普通目录（\(prefix)）"
        case .io(let message): return message
        }
    }
}

/// Holds the parent directory fd and root directory fd of a validated, symlink-free chain.
public final class OpenedDirectoryChain {
    public let parentFD: Int32
    public let rootFD: Int32
    public let rootName: String
    public let relativePath: String
    public let components: [String]
    private var closed = false
    private var rootClosed = false

    init(parentFD: Int32, rootFD: Int32, rootName: String, relativePath: String, components: [String]) {
        self.parentFD = parentFD
        self.rootFD = rootFD
        self.rootName = rootName
        self.relativePath = relativePath
        self.components = components
    }

    /// Closes only the root fd (e.g. after the root entry was renamed away and only the
    /// parent fd is still needed for quarantine deletion).
    public func closeRootOnly() {
        guard !rootClosed else { return }
        rootClosed = true
        if rootFD >= 0 { Darwin.close(rootFD) }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        closeRootOnly()
        if parentFD >= 0 { Darwin.close(parentFD) }
    }

    deinit { close() }
}

// MARK: - Tree scan models

public struct FileIdentity: Equatable, Hashable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    public var allocatedBytes: Int64
    public var linkCount: UInt32
    public var relativePath: String
}

public struct LockFileMarker: Equatable, Sendable {
    public var relativePath: String
    public var modified: Date
}

public struct TreeScanResult: Equatable, Sendable {
    public var rootDevice: UInt64
    public var rootInode: UInt64
    public var rootIsDirectory: Bool
    public var rootMtime: Date
    public var files: [FileIdentity]
    public var uniqueFileCount: Int
    public var uniqueAllocatedBytes: Int64
    public var regularFileEntries: Int
    public var duplicateFiles: Int
    public var duplicateBytes: Int64
    public var directoryCount: Int
    public var containsSymlink: Bool
    public var containsHardlink: Bool
    public var containsSpecialFile: Bool
    public var newestModification: Date
    public var lockFiles: [LockFileMarker]
    public var fingerprint: String
    public var complete: Bool
    public var errors: [String]
    var manifest: [ManifestEntry] = []
    var blockedReason: String?
}

struct ManifestEntry: Equatable, Sendable {
    var relativePath: String
    var typeCode: UInt8
    var device: UInt64
    var inode: UInt64
    var mode: UInt16
    var logicalSize: Int64
    var allocatedBytes: Int64
    var linkCount: UInt32
    var mtimeSec: Int64
    var mtimeNsec: Int64
    var uid: uid_t
    var flags: UInt32
    var changeSec: Int
    var changeNsec: Int

    func matches(_ st: stat, afterRename: Bool = false, modifiedDirectory: Bool = false) -> Bool {
        guard device == UInt64(bitPattern: Int64(st.st_dev)), inode == st.st_ino,
              mode == st.st_mode, uid == st.st_uid, uid == geteuid(), flags == st.st_flags else { return false }
        if modifiedDirectory { return typeCode == 2 }
        return logicalSize == st.st_size && allocatedBytes == st.st_blocks * 512 &&
            linkCount == st.st_nlink && mtimeSec == st.st_mtimespec.tv_sec &&
            mtimeNsec == st.st_mtimespec.tv_nsec &&
            (afterRename || (changeSec == st.st_ctimespec.tv_sec && changeNsec == st.st_ctimespec.tv_nsec))
    }
}

private struct RegularEntry {
    var relativePath: String
    var device: UInt64
    var inode: UInt64
    var allocatedBytes: Int64
    var linkCount: UInt32
}

// MARK: - File tree scanner (no-follow, fd-based)

public enum FileTreeScanner {
    public static func openChain(home: URL, relativePath: String) -> Result<OpenedDirectoryChain, ChainError> {
        guard home.isFileURL, let components = PathRules.components(of: relativePath), components.count <= 64 else {
            return .failure(.invalidRelativePath(relativePath))
        }
        let homeFD = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard homeFD >= 0 else {
            return .failure(.io("无法打开主目录（errno \(errno)）"))
        }
        var anchor = stat()
        guard fstat(homeFD, &anchor) == 0, anchor.st_uid == geteuid() else {
            Darwin.close(homeFD)
            return .failure(.io("无法验证主目录所有者"))
        }
        var opened: [Int32] = [homeFD]
        var current = homeFD

        func closeOpened() {
            for fd in opened.reversed() { Darwin.close(fd) }
            opened.removeAll()
        }

        for (index, component) in components.enumerated() {
            let prefix = components.prefix(index + 1).joined(separator: "/")
            var st = stat()
            if fstatat(current, component, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                let code = errno
                closeOpened()
                if code == ENOENT { return .failure(.missing) }
                return .failure(.io("无法读取 \(prefix)（errno \(code)）"))
            }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK {
                closeOpened()
                return .failure(.symlinkComponent(prefix))
            }
            if type != S_IFDIR {
                closeOpened()
                return .failure(.notDirectory(prefix))
            }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let code = errno
                closeOpened()
                if code == ELOOP { return .failure(.symlinkComponent(prefix)) }
                if code == ENOENT { return .failure(.missing) }
                return .failure(.io("无法打开 \(prefix)（errno \(code)）"))
            }
            var actual = stat()
            guard fstat(next, &actual) == 0, actual.st_dev == anchor.st_dev,
                  actual.st_dev == st.st_dev, actual.st_ino == st.st_ino, actual.st_uid == anchor.st_uid,
                  actual.st_mode & 0o022 == 0 else {
                Darwin.close(next)
                closeOpened()
                return .failure(.io("目录身份、设备、所有者或写入权限异常"))
            }
            opened.append(next)
            current = next
        }

        let parentFD = opened[opened.count - 2]
        let rootFD = opened[opened.count - 1]
        if opened.count > 2 {
            for fd in opened.dropLast(2) { Darwin.close(fd) }
        }
        return .success(OpenedDirectoryChain(
            parentFD: parentFD,
            rootFD: rootFD,
            rootName: components.last ?? "",
            relativePath: relativePath,
            components: components
        ))
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        let length = Int(entry.pointee.d_namlen)
        var nameField = entry.pointee.d_name
        return withUnsafePointer(to: &nameField) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: length + 1) { cString in
                String(validatingUTF8: cString)
            }
        }
    }

    private static func mtimeSeconds(_ st: stat) -> (sec: Int64, nsec: Int64) {
        (Int64(st.st_mtimespec.tv_sec), Int64(st.st_mtimespec.tv_nsec))
    }

    private static func timeInterval(_ st: stat) -> Double {
        Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
    }

    private static func manifestEntry(relativePath: String, typeCode: UInt8, st: stat) -> ManifestEntry {
        let mt = mtimeSeconds(st)
        return ManifestEntry(
            relativePath: relativePath,
            typeCode: typeCode,
            device: UInt64(bitPattern: Int64(st.st_dev)),
            inode: UInt64(st.st_ino),
            mode: UInt16(st.st_mode),
            logicalSize: Int64(st.st_size),
            allocatedBytes: Int64(st.st_blocks) * 512,
            linkCount: UInt32(st.st_nlink),
            mtimeSec: mt.sec,
            mtimeNsec: mt.nsec,
            uid: st.st_uid, flags: st.st_flags,
            changeSec: st.st_ctimespec.tv_sec, changeNsec: st.st_ctimespec.tv_nsec
        )
    }

    public static func scan(opened: OpenedDirectoryChain) -> TreeScanResult {
        var rootStat = stat()
        let rootStatOK = fstat(opened.rootFD, &rootStat) == 0 && (rootStat.st_mode & S_IFMT) == S_IFDIR
        let rootMT = rootStatOK ? mtimeSeconds(rootStat) : (sec: Int64(0), nsec: Int64(0))
        let rootMtimeDate = Date(timeIntervalSince1970: Double(rootMT.sec) + Double(rootMT.nsec) / 1_000_000_000.0)

        guard rootStatOK else {
            return TreeScanResult(
                rootDevice: 0, rootInode: 0, rootIsDirectory: false, rootMtime: Date(timeIntervalSince1970: 0),
                files: [], uniqueFileCount: 0, uniqueAllocatedBytes: 0, regularFileEntries: 0,
                duplicateFiles: 0, duplicateBytes: 0, directoryCount: 0,
                containsSymlink: false, containsHardlink: false, containsSpecialFile: false,
                newestModification: Date(timeIntervalSince1970: 0), lockFiles: [],
                fingerprint: "", complete: false, errors: ["无法读取根目录状态"]
            )
        }

        var entries: [ManifestEntry] = [manifestEntry(relativePath: ".", typeCode: 2, st: rootStat)]
        var regulars: [RegularEntry] = []
        var directoryCount = 1
        var containsSymlink = false
        var containsHardlink = false
        var containsSpecial = false
        var lockFiles: [LockFileMarker] = []
        var errors: [String] = []
        var newest = timeInterval(rootStat)
        var complete = true
        var blockedReason: String?
        let started = DispatchTime.now().uptimeNanoseconds
        let protectedFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
        if rootStat.st_uid != geteuid() || rootStat.st_flags & protectedFlags != 0 || rootStat.st_mode & 0o700 != 0o700 {
            blockedReason = "缓存根目录的所有者、权限或保护标记异常"
        }

        func fail(_ message: String) {
            complete = false
            errors.append(message)
        }

        func walk(fd: Int32, prefix: String, depth: Int) {
            guard depth <= 64 else { return fail("目录层级超出安全范围") }
            // dup shares the enumeration offset. Reopen "." so every revalidation starts at entry zero.
            let reader = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard reader >= 0 else { return fail("无法打开目录条目") }
            guard let dir = fdopendir(reader) else {
                Darwin.close(reader)
                return fail("无法读取目录条目")
            }
            defer { if closedir(dir) != 0 { fail("目录读取未完成") } }
            var names = Set<String>()
            while complete {
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { fail("枚举目录失败") }
                    return
                }
                guard let name = entryName(entry) else { return fail("文件名无法安全表示") }
                if name == "." || name == ".." { continue }
                guard names.insert(name).inserted, entries.count < 250_000,
                      DispatchTime.now().uptimeNanoseconds - started < 20_000_000_000,
                      !Task.isCancelled else { return fail("扫描中断、名称冲突或超出安全限制") }
                let relativePath = prefix.isEmpty ? name : prefix + "/" + name
                guard relativePath.utf8.count < Int(PATH_MAX) else { return fail("目录路径过长") }
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == rootStat.st_dev,
                      st.st_ino == entry.pointee.d_ino else { return fail("条目已变化、跨设备或无法读取") }
                if st.st_uid != geteuid() || st.st_flags & protectedFlags != 0 ||
                    st.st_mode & 0o022 != 0 || st.st_mode & 0o400 == 0 {
                    blockedReason = "包含所有者、权限或保护标记异常的条目"
                }
                if SafetyPolicy.protected(name) { blockedReason = "缓存内包含受保护的数据类型" }
                newest = max(newest, timeInterval(st))
                if name.lowercased() == "lock" || name.lowercased().hasSuffix(".lock") {
                    lockFiles.append(LockFileMarker(
                        relativePath: relativePath,
                        modified: Date(timeIntervalSince1970: timeInterval(st))
                    ))
                }
                let type = st.st_mode & S_IFMT
                switch type {
                case S_IFDIR:
                    directoryCount += 1
                    entries.append(manifestEntry(relativePath: relativePath, typeCode: 2, st: st))
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { return fail("无法打开子目录") }
                    var actual = stat()
                    guard fstat(child, &actual) == 0, actual.st_ino == st.st_ino,
                          actual.st_dev == st.st_dev, st.st_mode & 0o500 == 0o500 else {
                        Darwin.close(child)
                        return fail("子目录已变化或权限不足")
                    }
                    if st.st_mode & 0o200 == 0 { blockedReason = "子目录不可写" }
                    walk(fd: child, prefix: relativePath, depth: depth + 1)
                    Darwin.close(child)
                case S_IFREG:
                    entries.append(manifestEntry(relativePath: relativePath, typeCode: 1, st: st))
                    let linkCount = UInt32(st.st_nlink)
                    if linkCount > 1 { containsHardlink = true }
                    regulars.append(RegularEntry(
                        relativePath: relativePath,
                        device: UInt64(bitPattern: Int64(st.st_dev)),
                        inode: UInt64(st.st_ino),
                        allocatedBytes: Int64(st.st_blocks) * 512,
                        linkCount: linkCount
                    ))
                case S_IFLNK:
                    containsSymlink = true
                    entries.append(manifestEntry(relativePath: relativePath, typeCode: 3, st: st))
                default:
                    containsSpecial = true
                    entries.append(manifestEntry(relativePath: relativePath, typeCode: 4, st: st))
                }
            }
        }

        walk(fd: opened.rootFD, prefix: "", depth: 0)

        // Unique inodes within this tree (hard links counted once).
        var seen = Set<FileIdentityKey>()
        var uniqueFiles: [FileIdentity] = []
        var uniqueBytes: Int64 = 0
        var duplicateFiles = 0
        var duplicateBytes: Int64 = 0
        for regular in regulars.sorted(by: { $0.relativePath < $1.relativePath }) {
            let key = FileIdentityKey(device: regular.device, inode: regular.inode)
            if seen.insert(key).inserted {
                uniqueBytes += regular.allocatedBytes
                uniqueFiles.append(FileIdentity(
                    device: regular.device,
                    inode: regular.inode,
                    allocatedBytes: regular.allocatedBytes,
                    linkCount: regular.linkCount,
                    relativePath: regular.relativePath
                ))
            } else {
                duplicateFiles += 1
                duplicateBytes += regular.allocatedBytes
            }
        }

        var hasher = SHA256()
        for entry in entries.sorted(by: { $0.relativePath < $1.relativePath }) {
            // An exclusive rename changes ctime on the root. For descendants, ctime
            // also detects a same-length rewrite whose old mtime was restored.
            let change = entry.relativePath == "." ? "" : "\(entry.changeSec).\(entry.changeNsec)"
            let line = "\(entry.relativePath)\u{0}\(entry.typeCode)\u{0}\(entry.device)\u{0}\(entry.inode)" +
                "\u{0}\(entry.mode)\u{0}\(entry.logicalSize)\u{0}\(entry.allocatedBytes)\u{0}\(entry.linkCount)" +
                "\u{0}\(entry.mtimeSec).\(entry.mtimeNsec)\u{0}\(entry.uid)\u{0}\(entry.flags)\u{0}\(change)\n"
            hasher.update(data: Data(line.utf8))
        }
        let fingerprint = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        return TreeScanResult(
            rootDevice: UInt64(bitPattern: Int64(rootStat.st_dev)),
            rootInode: UInt64(rootStat.st_ino),
            rootIsDirectory: true,
            rootMtime: rootMtimeDate,
            files: uniqueFiles,
            uniqueFileCount: uniqueFiles.count,
            uniqueAllocatedBytes: uniqueBytes,
            regularFileEntries: regulars.count,
            duplicateFiles: duplicateFiles,
            duplicateBytes: duplicateBytes,
            directoryCount: directoryCount,
            containsSymlink: containsSymlink,
            containsHardlink: containsHardlink,
            containsSpecialFile: containsSpecial,
            newestModification: Date(timeIntervalSince1970: newest),
            lockFiles: lockFiles.sorted { $0.relativePath < $1.relativePath },
            fingerprint: fingerprint,
            complete: complete,
            errors: errors, manifest: entries, blockedReason: blockedReason
        )
    }
}

public struct FileIdentityKey: Hashable, Codable, Sendable {
    public var device: UInt64
    public var inode: UInt64
}

// MARK: - Safe deletion (no-follow)

public struct EntryIdentity: Equatable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var allocatedBytes: Int64
    public var linkCount: UInt32
}

public struct TreeDeleteResult: Equatable, Sendable {
    public var filesDeleted: Int = 0
    public var bytesFreed: Int64 = 0
    public var directoriesDeleted: Int = 0
    public var errors: [String] = []
    public var complete: Bool = true
}

public enum SafeDeleter {
    public static func entryIdentity(parentFD: Int32, name: String) -> EntryIdentity? {
        var st = stat()
        guard PathRules.components(of: name)?.count == 1, fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        let type = st.st_mode & S_IFMT
        return EntryIdentity(
            device: UInt64(bitPattern: Int64(st.st_dev)),
            inode: UInt64(st.st_ino),
            isDirectory: type == S_IFDIR,
            isSymlink: type == S_IFLNK,
            allocatedBytes: Int64(st.st_blocks) * 512,
            linkCount: UInt32(st.st_nlink)
        )
    }

    public static func entryExists(parentFD: Int32, name: String) -> Bool {
        entryIdentity(parentFD: parentFD, name: name) != nil
    }

    // Compatibility only. A caller-supplied descriptor and name cannot prove a clean scope.
    @available(*, deprecated, message: "Use DiskPilotEngine.clean(scope:using:progress:)")
    public static func renameEntry(parentFD: Int32, from: String, to: String) -> Int32 { EPERM }

    @available(*, deprecated, message: "A verified manifest and scope are required")
    public static func deleteQuarantinedDirectory(parentFD: Int32, entryName: String) -> TreeDeleteResult {
        TreeDeleteResult(errors: ["缺少已验证的清理计划"], complete: false)
    }
}

// MARK: - Disk space (statfs)

public enum DiskSpaceReader {
    public static func read(at url: URL) -> DiskSpace {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return .zero }
        let total = Int64(info.f_blocks) * Int64(info.f_bsize)
        let free = Int64(info.f_bavail) * Int64(info.f_bsize)
        return DiskSpace(totalBytes: total, freeBytes: free)
    }

    public static func freeBytes(at url: URL) -> Int64 {
        read(at: url).freeBytes
    }

    /// Polls statfs briefly so APFS can reflect freed blocks; returns the last reading.
    public static func settledFreeBytes(at url: URL, initial: Int64, timeout: TimeInterval) -> Int64 {
        var current = freeBytes(at: url)
        guard timeout > 0 else { return current }
        let deadline = Date().addingTimeInterval(timeout)
        var stable = 0
        while Date() < deadline {
            let next = freeBytes(at: url)
            if next != initial && next == current {
                stable += 1
                if stable >= 2 { return next }
            } else {
                stable = 0
            }
            current = next
            usleep(100_000)
        }
        return current
    }
}
