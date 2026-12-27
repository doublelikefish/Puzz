import Darwin
import Foundation

/// In-memory directory sizes. This type intentionally carries no fingerprint,
/// source definition or other authority accepted by the cleaner.
public struct SpaceSurvey: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: String
        public var displayName: String { id.hasSuffix("/") ? id + tr("（直接存放的文件）") : id }
        public let bytes: Int64
        public let files: Int
        public let partial: Bool
    }
    public let entries: [Entry]
    /// Included in their parent totals. Never sum these into the disk or cache estimate.
    public let buildOutputs: [Entry]
    public let incomplete: Bool
    public let measuredAt: Date

    static func measure(home: URL, limits: InventoryLimits) -> Self {
        let flags = InventoryMetadata.directoryFlags
        let fd = open(home.path, flags)
        guard fd >= 0 else { return Self(entries: [], buildOutputs: [], incomplete: true, measuredAt: Date()) }
        defer { Darwin.close(fd) }
        var anchor = stat(), local = stat()
        guard fstat(fd, &anchor) == 0, anchor.st_uid == geteuid(),
              lstat("/Users", &local) == 0, local.st_dev == anchor.st_dev else {
            return Self(entries: [], buildOutputs: [], incomplete: true, measuredAt: Date())
        }

        let budget = InventoryBudget(limits)
        var claimed = Set<FileIdentityKey>()
        var entries = [Entry]()
        var incomplete = false
        var outputs = [Entry]()
        let markers: Set<String> = ["coverage", ".nyc_output", ".pytest_cache", ".turbo", ".build",
                                    "test-results", "playwright-report", ".vitest", ".test_cache"]
        func recordOutput(_ path: String, _ bytes: Int64, _ files: Int, _ partial: Bool) {
            guard bytes > 0, let name = path.split(separator: "/").last,
                  markers.contains(name.lowercased()) || path.hasSuffix("/.next/cache") else { return }
            outputs.removeAll { $0.id.hasPrefix(path + "/") }
            outputs.append(Entry(id: path, bytes: bytes, files: files, partial: partial))
            outputs.sort { $0.bytes > $1.bytes }
            if outputs.count > 30 { outputs.removeLast() }
        }
        // Split containers for readability, never as an allowlist. All other
        // discovered directories are independent rows, including unknown tools.
        let split: Set<String> = ["Library", "Library/Caches", "Library/Application Support",
                                  "Library/Containers", ".cache", ".local", ".local/share"]
        let excluded: Set<String> = ["Library/CloudStorage", "Library/Mobile Documents", ".Trash"]
        func enumerate(_ parent: Int32, _ prefix: String) {
            let stream = openat(parent, ".", flags)
            guard stream >= 0 else { incomplete = true; return }
            guard let dir = fdopendir(stream) else {
                Darwin.close(stream)
                incomplete = true
                return
            }
            defer { closedir(dir) }
            var files = 0
            var bytes: Int64 = 0
            while true {
                errno = 0
                guard let next = readdir(dir) else {
                    if errno != 0 { incomplete = true }
                    break
                }
                guard let name = InventoryMetadata.name(next) else { incomplete = true; continue }
                if name == "." || name == ".." { continue }
                guard budget.consume(), entries.count < 4096 else { incomplete = true; break }
                let key = prefix + name
                if excluded.contains(key) { continue }
                var info = stat()
                guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_ino == next.pointee.d_ino else { incomplete = true; continue }
                guard info.st_dev == anchor.st_dev else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFREG:
                    let inode = FileIdentityKey(device: UInt64(bitPattern: Int64(info.st_dev)), inode: info.st_ino)
                    guard info.st_blocks >= 0, info.st_blocks <= (Int64.max - bytes) / 512 else {
                        incomplete = true
                        continue
                    }
                    if claimed.insert(inode).inserted {
                        bytes += info.st_blocks * 512
                        files += 1
                    }
                case S_IFDIR:
                    let child = openat(parent, name, flags)
                    guard child >= 0 else { incomplete = true; continue }
                    defer { Darwin.close(child) }
                    var opened = stat()
                    guard fstat(child, &opened) == 0, opened.st_dev == anchor.st_dev,
                          opened.st_ino == info.st_ino else { incomplete = true; continue }
                    if split.contains(key) {
                        enumerate(child, key + "/")
                    } else {
                        var walk = InventoryWalk(root: opened, budget: budget)
                        let path = "~/" + key
                        walk.measure(fd: child, claimed: &claimed, path: path, observe: recordOutput)
                        recordOutput(path, walk.bytes, walk.files, walk.error != nil)
                        if walk.error != nil { incomplete = true }
                        if walk.bytes > 0 || walk.error != nil {
                            entries.append(Entry(id: "~/" + key, bytes: walk.bytes,
                                                 files: walk.files, partial: walk.error != nil))
                        }
                    }
                default: break
                }
            }
            if files > 0 {
                entries.append(Entry(id: "~/" + prefix, bytes: bytes, files: files, partial: false))
            }
        }
        enumerate(fd, "")
        let ranked = entries.sorted { $0.bytes > $1.bytes }
        return Self(entries: Array(ranked.prefix(30)), buildOutputs: outputs, incomplete: incomplete, measuredAt: Date())
    }
}
