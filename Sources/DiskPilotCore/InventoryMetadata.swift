import Darwin
import Foundation

/// All reads are restricted to registration metadata or DiskPilot's own state.
enum InventoryMetadata {
    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY

    // These are macOS system aliases, often present in temporary fixture paths.
    static func physicalPath(_ url: URL) -> String {
        let path = url.path
        for alias in ["/var", "/tmp", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            return "/private" + path
        }
        return path
    }

    static func read(_ url: URL, limit: Int) -> Data? {
        let path = physicalPath(url)
        var info = stat()
        guard fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= limit else { return nil }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var file = stat()
        guard fstat(fd, &file) == 0, file.st_dev == info.st_dev, file.st_ino == info.st_ino,
              file.st_nlink == 1, file.st_size == info.st_size, file.st_mode & S_IFMT == S_IFREG else { return nil }
        var data = Data(count: Int(file.st_size))
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let start = buffer.baseAddress else { return false }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.read(fd, start.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
        guard complete, fstat(fd, &file) == 0, file.st_size == info.st_size,
              file.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              file.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { return nil }
        return data
    }

    static func name(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        let length = Int(entry.pointee.d_namlen)
        return withUnsafeBytes(of: &entry.pointee.d_name) {
            String(bytes: $0.prefix(length), encoding: .utf8)
        }
    }

    static func children(_ url: URL, limit: Int, warn: () -> Void) -> [String] {
        let fd = open(physicalPath(url), directoryFlags)
        guard fd >= 0 else {
            if errno != ENOENT { warn() }
            return []
        }
        guard let dir = fdopendir(fd) else {
            Darwin.close(fd)
            warn()
            return []
        }
        defer { closedir(dir) }
        var names = [String]()
        var count = 0
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { warn() }
                break
            }
            count += 1
            if count > limit + 2 || Task.isCancelled { warn(); break }
            guard let name = name(entry) else { warn(); continue }
            if !name.hasPrefix(".") { names.append(name) }
        }
        return names.sorted()
    }
}
