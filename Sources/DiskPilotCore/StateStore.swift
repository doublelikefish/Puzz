import Foundation
import Darwin

/// Persists DiskPilot's own history and compact scan records. Never stores cache file names
/// or content. Writes are atomic and serialized.
public final class StateStore {
    public let directory: URL
    public let maxHistory: Int
    public let maxScanRecords: Int
    private static let lock = NSLock()
    private let maxBytes = 16 * 1024 * 1024
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL, maxHistory: Int = 20, maxScanRecords: Int = 40) {
        self.directory = directory
        self.maxHistory = min(20, max(1, maxHistory))
        self.maxScanRecords = min(40, max(1, maxScanRecords))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = decoder
    }

    public var historyURL: URL { directory.appendingPathComponent("history.json", isDirectory: false) }
    public var scansURL: URL { directory.appendingPathComponent("scans.json", isDirectory: false) }

    public func loadHistory() -> [CleanResult] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return read([CleanResult].self, from: historyURL) ?? []
    }

    @discardableResult
    public func appendHistory(_ result: CleanResult) -> [CleanResult] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var items = read([CleanResult].self, from: historyURL) ?? []
        items.removeAll { $0.id == result.id }
        items.insert(result, at: 0)
        if items.count > maxHistory {
            items = Array(items.prefix(maxHistory))
        }
        guard write(items, to: historyURL) else { return read([CleanResult].self, from: historyURL) ?? [] }
        return items
    }

    /// Ascending by createdAt (oldest first).
    public func loadScanRecords() -> [ScanRecord] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let items = read([ScanRecord].self, from: scansURL) ?? []
        return Array(items.sorted { $0.createdAt < $1.createdAt }.suffix(maxScanRecords)).map { record in
            // Treat a corrupt snapshot as a gap. Never silently compare an older record.
            var total: Int64 = 0
            for count in record.sources.values {
                guard count.files >= 0, count.bytes >= 0, count.bytes <= Int64.max - total else {
                    return ScanRecord(id: record.id, createdAt: record.createdAt, sources: [:])
                }
                total += count.bytes
            }
            return record
        }
    }

    @discardableResult
    public func appendScanRecord(_ record: ScanRecord) -> Bool {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var items = read([ScanRecord].self, from: scansURL) ?? []
        items.removeAll { $0.id == record.id }
        items.append(record)
        items.sort { $0.createdAt < $1.createdAt }
        if items.count > maxScanRecords {
            items = Array(items.suffix(maxScanRecords))
        }
        return write(items, to: scansURL)
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = InventoryMetadata.read(url, limit: maxBytes) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    @discardableResult
    private func write<T: Encodable>(_ value: T, to url: URL) -> Bool {
        guard let data = try? encoder.encode(value), data.count <= maxBytes,
              let parent = openStateDirectory() else { return false }
        defer { Darwin.close(parent) }
        let target = url.lastPathComponent
        var existing = stat()
        if fstatat(parent, target, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard existing.st_mode & S_IFMT == S_IFREG, existing.st_nlink == 1,
                  existing.st_uid == geteuid() else { return false }
        } else if errno != ENOENT { return false }

        let temporary = ".diskpilot-state-\(UUID().uuidString)"
        let fd = openat(parent, temporary, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        let complete = data.withUnsafeBytes { buffer -> Bool in
            guard let start = buffer.baseAddress else { return false }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, start.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
        guard Darwin.close(fd) == 0, complete, renameat(parent, temporary, parent, target) == 0 else {
            unlinkat(parent, temporary, 0)
            return false
        }
        return true
    }

    /// Create only missing state components, without traversing a redirected ancestor.
    private func openStateDirectory() -> Int32? {
        let path = InventoryMetadata.physicalPath(directory)
        guard directory.isFileURL, path.hasPrefix("/"),
              let components = PathRules.components(of: String(path.dropFirst())) else { return nil }
        let flags = InventoryMetadata.directoryFlags
        var fd = open("/", flags)
        guard fd >= 0 else { return nil }
        for component in components {
            var child = openat(fd, component, flags)
            if child < 0 && errno == ENOENT {
                if mkdirat(fd, component, 0o700) == 0 || errno == EEXIST {
                    child = openat(fd, component, flags)
                }
            }
            Darwin.close(fd)
            guard child >= 0 else { return nil }
            fd = child
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}
