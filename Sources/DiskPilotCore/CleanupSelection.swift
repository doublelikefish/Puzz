import Foundation

public enum CacheGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case apps, development, agents
    public var id: Self { self }
    public var title: String {
        switch self {
        case .apps: return tr("应用缓存")
        case .development: return tr("开发缓存")
        case .agents: return "AI Agent"
        }
    }

    public static func group(of source: SourceScan) -> Self {
        classify(id: source.id, bucket: source.bucket, displayPath: source.displayPath)
    }

    static func classify(id: String, bucket: Bucket, displayPath: String) -> Self {
        if bucket == .shared || id.hasSuffix(".app.cached-extension-vsixs") {
            return .development
        }
        if displayPath.hasPrefix("~/Library/") { return .apps }
        return .agents
    }
}

public struct PilotPreferences: Codable, Equatable, Sendable {
    public enum Reading: String, Codable, Sendable {
        case available, estimate, icon
    }
    public enum Theme: String, Codable, Sendable, CaseIterable {
        case scatter, thermal, classic

        public var title: String {
            switch self {
            case .scatter: return tr("散开")
            case .thermal: return tr("热敏打印")
            case .classic: return tr("经典")
            }
        }
    }

    public enum PrinterAppearance: String, Codable, Sendable, CaseIterable {
        case system, light, dark

        public var title: String {
            switch self {
            case .system: return tr("跟随系统")
            case .light: return tr("浅色")
            case .dark: return tr("深色")
            }
        }
    }

    private var selectedPrinterAppearance: PrinterAppearance?
    public var printerAppearance: PrinterAppearance {
        get { selectedPrinterAppearance ?? .system }
        set { selectedPrinterAppearance = newValue }
    }
    // Optional storage keeps pre-theme defaults decodable, including all exclusions.
    private var selectedTheme: Theme?
    public var theme: Theme {
        get { selectedTheme ?? .thermal }
        set { selectedTheme = newValue }
    }

    public var reading: Reading = .available
    public var showParticles = true
    public var excludedGroups = Set<CacheGroup>()
    public var excludedAgents = Set<String>()
    public var includeTemporary = true

    public init() {}

    /// Explicit agent actions are separate from exclusions for one-click cleanup.
    public func includes(_ source: SourceScan, for scope: CleanScope) -> Bool {
        if source.kind == .temp && !includeTemporary { return false }
        switch scope {
        case .agent(let id):
            return source.bucket == .agent && source.ownerID == id
        case .general:
            if excludedGroups.contains(CacheGroup.group(of: source)) { return false }
            switch source.bucket {
            case .agent: return !excludedAgents.contains(source.ownerID)
            case .shared: return source.maintenance == .uvPrune
            case .unattributed: return false
            }
        }
    }

    /// The engine intersects these entries with its own independently discovered
    /// catalog. Never construct an eligible entry or change its evidence.
    func restricting(_ report: ScanReport, for scope: CleanScope) -> ScanReport {
        var copy = report
        for index in copy.agents.indices {
            copy.agents[index].sources.removeAll { !includes($0, for: scope) }
        }
        copy.shared.removeAll { !includes($0, for: scope) }
        return copy
    }
}

public struct CacheSegment: Identifiable, Equatable, Sendable {
    public let group: CacheGroup
    public let bytes: Int64
    public let removed: Int64
    public var id: CacheGroup { group }
}

public struct CleanupEstimate: Equatable, Sendable {
    public let segments: [CacheSegment]
    public let maintenanceAvailable: Bool
    public var total: Int64 { segments.reduce(0) { $0 + $1.bytes } }
    public var removed: Int64 { segments.reduce(0) { $0 + $1.removed } }
    public var canRun: Bool { total > 0 || maintenanceAvailable }

    public init(_ report: ScanReport?, preferences: PilotPreferences, scope: CleanScope = .general,
                result: CleanResult? = nil) {
        let entries = (report?.allSources ?? []).filter {
            preferences.includes($0, for: scope) && $0.measurementComplete && $0.fingerprint != nil
        }
        // An official prune may reclaim none of the measured store.
        maintenanceAvailable = entries.contains {
            $0.status.availability == .maintenanceOnly && $0.maintenance == .uvPrune
        }
        let observed = Dictionary((result?.outcomes ?? []).map { ($0.id, $0.bytesRemoved) },
                                  uniquingKeysWith: min)
        let counted = entries.filter {
            $0.bucket == .agent && $0.status.eligibleForAgentClean && $0.byteCount > 0
        }
        segments = CacheGroup.allCases.compactMap { group in
            let sources = counted.filter { CacheGroup.group(of: $0) == group }
            guard !sources.isEmpty else { return nil }
            let amount = sources.reduce(Int64(0)) { $0 + $1.byteCount }
            let removed = sources.reduce(Int64(0)) {
                $0 + min($1.byteCount, max(0, observed[$1.id] ?? 0))
            }
            return CacheSegment(group: group, bytes: amount, removed: removed)
        }
    }
}

public struct CleanupReceipt: Identifiable, Sendable {
    public let result: CleanResult
    public let strip: CleanupEstimate
    public let presentedAt: Date
    public var id: UUID { result.id }
}
