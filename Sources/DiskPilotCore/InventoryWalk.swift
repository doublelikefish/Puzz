import Darwin
import Foundation

/// Work limits apply to the observed tree, including duplicate entries and directories.
public struct InventoryLimits: Sendable, Equatable {
    public let entriesPerSource: Int
    public let totalEntries: Int
    public let depth: Int
    public let seconds: TimeInterval

    public init(entriesPerSource: Int = 250_000, totalEntries: Int = 1_000_000,
                depth: Int = 48, seconds: TimeInterval = 45) {
        self.entriesPerSource = min(max(0, entriesPerSource), 500_000)
        self.totalEntries = min(max(0, totalEntries), 2_000_000)
        self.depth = min(max(0, depth), 64)
        self.seconds = min(max(0, seconds), 120)
    }
}

final class InventoryBudget {
    let limits: InventoryLimits
    private let deadline: TimeInterval
    private var remaining: Int

    init(_ limits: InventoryLimits) {
        self.limits = limits
        remaining = limits.totalEntries
        deadline = ProcessInfo.processInfo.systemUptime + limits.seconds
    }

    var expired: Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }

    func consume() -> Bool {
        guard remaining > 0, remaining % 128 != 0 || !expired else { return false }
        remaining -= 1
        return true
    }
}

/// Stream inventory separately from the cleaner's full manifest. Most occupied,
/// shared and protected trees need no manifest or retained filenames.
struct InventoryWalk {
    let budget: InventoryBudget
    let device: dev_t
    private(set) var files = 0
    private(set) var bytes: Int64 = 0
    private(set) var duplicates = 0
    private(set) var duplicateBytes: Int64 = 0
    private(set) var directories = 1
    private(set) var hasSymlink = false
    private(set) var hasHardlink = false
    private(set) var hasSpecial = false
    private(set) var newest: Date
    private(set) var newestLock: Date?
    private(set) var error: String?
    private var entries = 0
    var checkProtectedNames = false
    private(set) var containsProtectedName = false

    init(root: stat, budget: InventoryBudget) {
        self.budget = budget
        device = root.st_dev
        newest = Self.modified(root)
    }

    private static func modified(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) +
            Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// The optional folder observer belongs only to the explicit home survey.
    /// Normal inventory never builds child paths or stores individual names.
    mutating func measure(fd: Int32, claimed: inout Set<FileIdentityKey>, depth: Int = 0,
                          path: String = "", observe: ((String, Int64, Int, Bool) -> Void)? = nil) {
        guard !budget.expired, depth <= budget.limits.depth else {
            error = "扫描已取消或达到时间、深度上限"
            return
        }
        // openat(".") gives the stream its own offset for later manifest validation.
        let reader = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard reader >= 0 else { error = "无法打开目录"; return }
        guard let dir = fdopendir(reader) else {
            Darwin.close(reader)
            error = "无法列出目录"
            return
        }
        defer { closedir(dir) }
        while error == nil {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { error = "目录读取中断" }
                return
            }
            guard let name = InventoryMetadata.name(entry) else { error = "无法识别目录条目"; return }
            if name == "." || name == ".." { continue }
            guard entries < budget.limits.entriesPerSource, budget.consume() else {
                error = "扫描已取消或达到条目、时间上限"
                return
            }
            entries += 1
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                error = "无法读取条目元数据（errno \(errno)）"
                return
            }
            guard info.st_dev == device else { error = "跳过其他卷上的目录"; return }
            guard info.st_ino == entry.pointee.d_ino else { error = "扫描期间条目已变更"; return }
            if checkProtectedNames && !containsProtectedName && ProtectedContent.matches(name) {
                containsProtectedName = true
            }
            let modified = Self.modified(info)
            newest = max(newest, modified)
            let lower = name.lowercased()
            if lower == "lock" || lower.hasSuffix(".lock") {
                newestLock = max(newestLock ?? modified, modified)
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                guard info.st_blocks >= 0, info.st_blocks <= Int64.max / 512 else {
                    error = "无法确认已分配空间"
                    return
                }
                let size = Int64(info.st_blocks) * 512
                let key = FileIdentityKey(device: UInt64(bitPattern: Int64(device)), inode: UInt64(info.st_ino))
                if info.st_nlink != 1 { hasHardlink = true }
                if claimed.insert(key).inserted {
                    files += 1
                    bytes += size
                } else {
                    hasHardlink = true
                    duplicates += 1
                    duplicateBytes += size
                }
            case S_IFDIR:
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { error = "无法读取子目录（errno \(errno)）"; return }
                defer { Darwin.close(child) }
                var check = stat()
                guard fstat(child, &check) == 0, check.st_dev == device, check.st_ino == info.st_ino else {
                    error = "扫描期间目录已变更"
                    return
                }
                directories += 1
                let before = (bytes, files)
                let childPath = observe == nil ? "" : path + "/" + name
                measure(fd: child, claimed: &claimed, depth: depth + 1, path: childPath, observe: observe)
                observe?(childPath, bytes - before.0, files - before.1, error != nil)
            case S_IFLNK: hasSymlink = true
            default: hasSpecial = true
            }
        }
    }
}
