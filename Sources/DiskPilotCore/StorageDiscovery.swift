import Darwin
import Foundation

/// Observations only. These cannot become a SourceScan or a cleanup plan.
public struct StorageDiscovery: Sendable {
    public struct Finding: Identifiable, Sendable {
        public enum Origin: Equatable, Sendable {
            case cacheFolder
            case toolFolder
            case configured(String)
        }

        public let id: String
        public let bytes: Int64
        public let files: Int
        public let partial: Bool
        public let origin: Origin
        public var title: String {
            let parts = id.split(separator: "/")
            let count = origin == .toolFolder ? 2 : 1
            return parts.suffix(count).joined(separator: " / ")
        }
    }

    public let findings: [Finding]
    public let incomplete: Bool
    public let observedBytes: Int64

    private init(findings: [Finding], incomplete: Bool) {
        self.findings = Array(findings.prefix(30))
        self.incomplete = incomplete
        self.observedBytes = findings.reduce(0) { $0 + $1.bytes }
    }

    // Read only known cache locations passed to this process. Finder launches
    // do not inherit arbitrary shell settings. Do not source a shell profile.
    private static let locationKeys = [
        "XDG_CACHE_HOME", "npm_config_cache", "NPM_CONFIG_CACHE", "PIP_CACHE_DIR",
        "UV_CACHE_DIR", "BUN_INSTALL_CACHE_DIR", "HOMEBREW_CACHE", "CODEX_HOME", "CLAUDE_CONFIG_DIR"
    ]

    static func locations(in variables: [String: String]) -> [String: String] {
        variables.filter { locationKeys.contains($0.key) }
    }

    private static func relative(_ path: String, under home: URL) -> String? {
        let prefix = home.path + "/"
        guard path.utf8.starts(with: prefix.utf8) else { return nil }
        var suffix = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        if suffix.last == "/" { suffix.removeLast() }
        guard let parts = PathRules.components(of: suffix) else { return nil }
        let lower = parts.map { $0.lowercased() }
        guard !lower.contains(where: { [".trash", "cloudstorage", "mobile documents"].contains($0) }) else { return nil }
        return suffix
    }

    private static func identity(_ home: URL) -> FileIdentityKey? {
        var info = stat(), local = stat()
        guard home.isFileURL, home.path != "/",
              fstatat(AT_FDCWD, home.path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              lstat("/Users", &local) == 0, local.st_dev == info.st_dev else { return nil }
        return FileIdentityKey(device: UInt64(bitPattern: Int64(info.st_dev)), inode: info.st_ino)
    }

    /// A folder chosen in Storage has no effect on future scans or preferences.
    static func measureFolder(_ url: URL, home: URL, limits: InventoryLimits) -> SpaceSurvey.Entry? {
        guard url.isFileURL, let anchor = identity(home),
              let path = relative(InventoryMetadata.physicalPath(url), under: home),
              case .success(let chain) = FileTreeScanner.openChain(home: home, relativePath: path) else { return nil }
        defer { chain.close() }
        var info = stat()
        guard fstat(chain.rootFD, &info) == 0 else { return nil }
        var walk = InventoryWalk(root: info, budget: InventoryBudget(limits))
        var claimed = Set<FileIdentityKey>()
        walk.measure(fd: chain.rootFD, claimed: &claimed)
        guard !Task.isCancelled, identity(home) == anchor else { return nil }
        return SpaceSurvey.Entry(id: "~/" + path, bytes: walk.bytes, files: walk.files, partial: walk.error != nil)
    }

    static func inspect(home: URL, report: ScanReport, locations: [String: String],
                        limits: InventoryLimits) -> Self {
        let unavailable = Self(findings: [], incomplete: true)
        guard let anchor = report.homeIdentity, identity(home) == anchor else { return unavailable }
        let budget = InventoryBudget(InventoryLimits(entriesPerSource: min(limits.entriesPerSource, 40_000),
            totalEntries: min(limits.totalEntries, 180_000), depth: min(limits.depth, 24),
            seconds: min(limits.seconds, 6)))
        let known = Set(report.allSources.compactMap { relative($0.path, under: home)?.lowercased() })
        func prefixes(_ path: String) -> [String] {
            var prefix = ""
            return path.split(separator: "/").map { part in
                prefix += (prefix.isEmpty ? "" : "/") + String(part)
                return prefix
            }
        }
        let knownAncestors = Set(known.flatMap(prefixes))
        let privateNames: Set<String> = [
            ".git", ".ssh", ".gnupg", ".aws", ".docker", ".trash", "cloudstorage", "mobile documents",
            "credentials", "sessions", "memory", "models", "workspaces", "profiles", "user data",
            "tmp", ".tmp", "temp", "google", "chromium", "firefox", "microsoft edge", "bravesoftware",
            "com.apple.safari", "org.mozilla.firefox", "com.google.chrome"
        ]
        let containerNames: Set<String> = ["library", "library/application support", "library/caches", ".cache"]
        var incomplete = false
        var candidates: [(String, Finding.Origin)] = []
        var seen = Set<String>()
        func permitted(_ path: String) -> Bool {
            guard let parts = PathRules.components(of: path) else { return false }
            return !parts.contains { privateNames.contains($0.lowercased()) }
        }
        func add(_ path: String, _ origin: Finding.Origin) {
            let lower = path.lowercased()
            guard permitted(path), !containerNames.contains(lower), !known.contains(lower),
                  !seen.contains(lower) else { return }
            guard candidates.count < 2048 else { incomplete = true; return }
            guard !knownAncestors.contains(lower), known.isDisjoint(with: prefixes(lower)) else { return }
            seen.insert(lower)
            candidates.append((path, origin))
        }

        // List directories one level deep. Skip non-directories and links
        // before opening any candidate. All enumeration consumes the same budget.
        func children(_ path: String, limit: Int) -> [String] {
            guard !budget.expired, path.isEmpty || permitted(path) else { return [] }
            let fd: Int32
            if path.isEmpty {
                fd = open(home.path, InventoryMetadata.directoryFlags)
            } else {
                switch FileTreeScanner.openChain(home: home, relativePath: path) {
                case .failure(.missing): return []
                case .failure: incomplete = true; return []
                case .success(let chain):
                    fd = openat(chain.rootFD, ".", InventoryMetadata.directoryFlags)
                    chain.close()
                }
            }
            guard fd >= 0 else { incomplete = true; return [] }
            guard let dir = fdopendir(fd) else { Darwin.close(fd); incomplete = true; return [] }
            defer { closedir(dir) }
            var names = [String]()
            var count = 0
            while true {
                errno = 0
                guard let item = readdir(dir) else {
                    if errno != 0 { incomplete = true }
                    break
                }
                guard let name = InventoryMetadata.name(item) else { incomplete = true; continue }
                if name == "." || name == ".." { continue }
                count += 1
                guard count <= limit, budget.consume() else { incomplete = true; break }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_ino == item.pointee.d_ino else { incomplete = true; continue }
                if info.st_mode & S_IFMT == S_IFDIR && UInt64(bitPattern: Int64(info.st_dev)) == anchor.device {
                    names.append(name)
                }
            }
            return names.sorted()
        }

        var containers = [".cache", "Library/Caches"]
        for key in locationKeys {
            guard let value = locations[key], value.hasPrefix("/") else { continue }
            // Match the physical spelling used by DiskPilotEnvironment on macOS.
            let physical = InventoryMetadata.physicalPath(URL(fileURLWithPath: value, isDirectory: true))
            guard let path = relative(physical, under: home), permitted(path) else { continue }
            if key == "XDG_CACHE_HOME" {
                if !containers.contains(path) && !containerNames.contains(path.lowercased()) { containers.append(path) }
            } else {
                let isToolHome = key == "CODEX_HOME" || key == "CLAUDE_CONFIG_DIR"
                add(isToolHome ? path + "/cache" : path, .configured(key))
            }
        }
        for container in containers {
            for name in children(container, limit: 2048) {
                let origin: Finding.Origin = containers.prefix(2).contains(container)
                    ? .cacheFolder : .configured("XDG_CACHE_HOME")
                add(container + "/" + name, origin)
            }
        }
        let dotTools = children("", limit: 2048).filter { $0.hasPrefix(".") && $0 != ".cache" }
        let support = "Library/Application Support"
        let appTools = children(support, limit: 1024).map { support + "/" + $0 }
        let cacheNames: Set<String> = ["cache", "caches", ".cache", "code cache", "gpucache", "cachedextensionvsixs"]
        for tool in dotTools + appTools {
            if budget.expired { incomplete = true; break }
            for child in children(tool, limit: 256) {
                let name = child.lowercased()
                if cacheNames.contains(name) || name.hasPrefix("cache-v") || name.hasSuffix("-cache") {
                    add(tool + "/" + child, .toolFolder)
                }
            }
        }

        var claimed = Set<FileIdentityKey>()
        var rows = [Finding]()
        var roots = Set<String>()
        for (path, origin) in candidates.sorted(by: { $0.0.utf8.count < $1.0.utf8.count }) {
            guard !budget.expired else { incomplete = true; break }
            let lower = path.lowercased()
            guard roots.isDisjoint(with: prefixes(lower)) else { continue }
            switch FileTreeScanner.openChain(home: home, relativePath: path) {
            case .failure(.missing): continue
            case .failure: incomplete = true
            case .success(let chain):
                defer { chain.close() }
                var info = stat()
                guard fstat(chain.rootFD, &info) == 0 else { incomplete = true; continue }
                roots.insert(lower)
                var walk = InventoryWalk(root: info, budget: budget)
                walk.measure(fd: chain.rootFD, claimed: &claimed)
                if walk.error != nil { incomplete = true }
                if walk.bytes > 0 || walk.error != nil {
                    rows.append(Finding(id: "~/" + path, bytes: walk.bytes, files: walk.files,
                                        partial: walk.error != nil, origin: origin))
                }
            }
        }
        guard !Task.isCancelled, identity(home) == anchor else { return unavailable }
        rows.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        return Self(findings: rows, incomplete: incomplete || budget.expired)
    }
}
