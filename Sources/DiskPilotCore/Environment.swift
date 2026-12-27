import Foundation

// MARK: - Process inspection

public struct RunningProcess: Equatable, Sendable {
    public var pid: Int32
    public var executablePath: String?
    public var arguments: String

    public init(pid: Int32, executablePath: String?, arguments: String) {
        self.pid = pid
        self.executablePath = executablePath
        self.arguments = arguments
    }

    public var executableName: String? {
        guard let path = executablePath, !path.isEmpty else {
            // Best-effort fallback from the first argument token.
            guard let first = arguments.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) else { return nil }
            return (first as NSString).lastPathComponent
        }
        return (path as NSString).lastPathComponent
    }
}

public enum ProcessListResult: Equatable, Sendable {
    case ok([RunningProcess])
    case unavailable(String)
}

public protocol ProcessListProviding {
    func snapshot() -> ProcessListResult
}

public struct StaticProcessListProvider: ProcessListProviding {
    public var result: ProcessListResult

    public init(processes: [RunningProcess]) {
        self.result = .ok(processes)
    }

    public init(result: ProcessListResult) {
        self.result = result
    }

    public func snapshot() -> ProcessListResult { result }
}

// MARK: - Open files

public enum OpenFileCheckResult: Equatable, Sendable {
    case none
    case busy([String])
    case unavailable(String)
}

public protocol OpenFileInspecting {
    func openPaths(under root: URL) -> OpenFileCheckResult
}

// MARK: - uv maintenance

public struct UVPruneOutcome: Equatable, Sendable {
    public var exitCode: Int32
    public var output: String
    public var timedOut: Bool
    public var launchError: String?

    public init(exitCode: Int32, output: String, timedOut: Bool, launchError: String?) {
        self.exitCode = exitCode
        self.output = output
        self.timedOut = timedOut
        self.launchError = launchError
    }

    public var succeeded: Bool { exitCode == 0 && !timedOut && launchError == nil }
}

public protocol UVPruning {
    func prune(executable: URL, home: URL, cacheRoot: URL, timeout: TimeInterval) -> UVPruneOutcome
}

// MARK: - Environment

public struct DiskPilotEnvironment {
    /// Canonical (symlink-resolved) home directory.
    public var homeDirectory: URL
    public var stateDirectory: URL
    public var applicationDirectories: [URL]
    public var now: () -> Date
    public var processList: ProcessListProviding
    public var openFiles: OpenFileInspecting
    /// When set, used instead of PATH/common locations to find `uv`.
    public var uvExecutableOverride: URL?
    public var uvPruner: UVPruning
    /// Sources must be older than this (newest mtime) to be reclaimable.
    public var minimumAge: TimeInterval
    /// Lock files modified more recently than this are treated as active locks.
    public var lockFreshness: TimeInterval
    /// Agent-scope plans older than this are rejected by the engine.
    public var maxPlanAge: TimeInterval
    public var maxHistory: Int
    public var maxScanRecords: Int
    /// After cleanup, poll statfs up to this long for APFS to reflect freed blocks.
    public var diskFreeSettleTimeout: TimeInterval
    /// Test seam: called immediately before the atomic quarantine rename.
    public var beforeQuarantineRename: ((URL) -> Void)?
    /// Test/fixture override for the discovered catalog. Production leaves this nil.
    public var catalogOverride: SourceCatalog?
    public var inventoryLimits: InventoryLimits
    /// Only known location variables from a live launch, never the entire environment.
    var discoveryLocations = [String: String]()

    public init(
        homeDirectory: URL,
        stateDirectory: URL? = nil,
        applicationDirectories: [URL]? = nil,
        now: @escaping () -> Date = Date.init,
        processList: ProcessListProviding = RealProcessListProvider(),
        openFiles: OpenFileInspecting = LsofOpenFileInspector(),
        uvExecutableOverride: URL? = nil,
        uvPruner: UVPruning = ProcessUVPruner(),
        minimumAge: TimeInterval = 24 * 3600,
        lockFreshness: TimeInterval = 60,
        maxPlanAge: TimeInterval = 90,
        maxHistory: Int = 20,
        maxScanRecords: Int = 40,
        diskFreeSettleTimeout: TimeInterval = 0.8,
        beforeQuarantineRename: ((URL) -> Void)? = nil,
        catalogOverride: SourceCatalog? = nil,
        inventoryLimits: InventoryLimits = InventoryLimits()
    ) {
        let canonicalHome = DiskPilotEnvironment.canonicalDirectory(homeDirectory)
        self.homeDirectory = canonicalHome
        self.stateDirectory = stateDirectory
            ?? canonicalHome.appendingPathComponent("Library/Application Support/DiskPilot", isDirectory: true)
        self.applicationDirectories = applicationDirectories
            ?? [URL(fileURLWithPath: "/Applications", isDirectory: true), canonicalHome.appendingPathComponent("Applications", isDirectory: true)]
        self.now = now
        self.processList = processList
        self.openFiles = openFiles
        self.uvExecutableOverride = uvExecutableOverride
        self.uvPruner = uvPruner
        self.minimumAge = minimumAge
        self.lockFreshness = lockFreshness
        self.maxPlanAge = maxPlanAge
        self.maxHistory = maxHistory
        self.maxScanRecords = maxScanRecords
        self.diskFreeSettleTimeout = diskFreeSettleTimeout
        self.beforeQuarantineRename = beforeQuarantineRename
        self.catalogOverride = catalogOverride
        self.inventoryLimits = inventoryLimits
    }

    public static func canonicalDirectory(_ url: URL) -> URL {
        // Foundation may spell a resolved /private/var path as /var again.
        // Darwin's O_NOFOLLOW_ANY requires the physical spelling of system aliases.
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        return URL(fileURLWithPath: InventoryMetadata.physicalPath(resolved), isDirectory: true)
    }

    /// Live environment. Supports read-only fixture overrides for UI verification:
    /// `DISKPILOT_HOME`, `DISKPILOT_STATE_DIR`, `DISKPILOT_APPS_DIRS` (colon-separated).
    public static func live() -> DiskPilotEnvironment {
        let env = ProcessInfo.processInfo.environment
        let rawHome = env["DISKPILOT_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let home = canonicalDirectory(URL(fileURLWithPath: rawHome, isDirectory: true))
        let state: URL
        if let rawState = env["DISKPILOT_STATE_DIR"], !rawState.isEmpty {
            state = URL(fileURLWithPath: rawState, isDirectory: true).standardizedFileURL
        } else {
            state = home.appendingPathComponent("Library/Application Support/DiskPilot", isDirectory: true)
        }
        let apps: [URL]
        if let rawApps = env["DISKPILOT_APPS_DIRS"], !rawApps.isEmpty {
            apps = rawApps.split(separator: ":").map {
                URL(fileURLWithPath: String($0), isDirectory: true)
            }
        } else {
            apps = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                home.appendingPathComponent("Applications", isDirectory: true),
            ]
        }
        var environment = DiskPilotEnvironment(
            homeDirectory: home,
            stateDirectory: state,
            applicationDirectories: apps
        )
        environment.discoveryLocations = StorageDiscovery.locations(in: env)
        return environment
    }
}
