import Foundation

// MARK: - Basic enums

public enum Bucket: String, Codable, Sendable {
    case agent
    case shared
    case unattributed
}

public enum SourceKind: String, Codable, Sendable {
    case cache
    case temp

    public var label: String { self == .cache ? tr("缓存") : tr("临时") }
}

public enum MaintenanceKind: String, Codable, Sendable {
    /// Only the general clean may run the official, non-forced `uv cache prune`.
    case uvPrune
}

public enum SourceAvailability: String, Codable, Sendable {
    case reclaimable
    case maintenanceOnly
    case busy
    case protected
    case nested
}

public struct SourceStatus: Codable, Equatable, Sendable {
    public var availability: SourceAvailability
    public internal(set) var hold: CacheHold?
    public internal(set) var reviewAfter: Date?
    public var reasons: [String]
    public var notes: [String]

    public init(availability: SourceAvailability, reasons: [String] = [], notes: [String] = []) {
        self.availability = availability
        self.reasons = reasons
        self.notes = notes
    }

    public var eligibleForAgentClean: Bool { availability == .reclaimable }
    public var eligibleForGeneralClean: Bool {
        availability == .reclaimable || availability == .maintenanceOnly
    }

    public var badgeLabel: String {
        if let hold { return hold.title }
        switch availability {
        case .reclaimable: return tr("可回收")
        case .maintenanceOnly: return tr("可由一键清理维护")
        case .busy: return tr("占用中")
        case .protected: return tr("受保护")
        case .nested: return tr("嵌套合并")
        }
    }
}

public enum CleanOutcome: String, Codable, Sendable {
    case completed
    case completedWithErrors
    case noSafeCandidates
    case rejectedStaleScan
    case rejectedInvalidScope
    case rejectedBusy
    case failed

    public var label: String {
        switch self {
        case .completed: return tr("已完成")
        case .completedWithErrors: return tr("部分完成（有错误）")
        case .noSafeCandidates: return tr("无可安全清理项")
        case .rejectedStaleScan: return tr("已拒绝：扫描过期")
        case .rejectedInvalidScope: return tr("已拒绝：范围无效")
        case .rejectedBusy: return tr("已忽略：正在清理")
        case .failed: return tr("失败")
        }
    }
}

public enum CleanSourceOutcomeKind: String, Codable, Sendable {
    case cleaned
    case skipped
    case error

    public var label: String {
        switch self {
        case .cleaned: return tr("已清理")
        case .skipped: return tr("已跳过")
        case .error: return tr("错误")
        }
    }
}

// MARK: - Catalog definitions

public struct SourceDefinition: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var ownerID: String
    public var bucket: Bucket
    public var name: String
    public var kind: SourceKind
    /// Path relative to the canonical home directory. Never absolute, never contains `..`.
    public var relativePath: String
    public var attributionBasis: String
    public var maintenance: MaintenanceKind?

    public init(
        id: String,
        ownerID: String,
        bucket: Bucket,
        name: String,
        kind: SourceKind,
        relativePath: String,
        attributionBasis: String,
        maintenance: MaintenanceKind? = nil
    ) {
        self.id = id
        self.ownerID = ownerID
        self.bucket = bucket
        self.name = name
        self.kind = kind
        self.relativePath = relativePath
        self.attributionBasis = attributionBasis
        self.maintenance = maintenance
    }

    public var displayPath: String { "~/" + relativePath }
}

public struct AgentDefinition: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var symbolName: String
    public var isBot: Bool
    public var roleLabel: String
    public var parentToolID: String?
    public var underlyingTool: String?
    public var providerID: String?
    public var discoveryEvidence: String
    public var ownershipRoots: [String]
    public var processExecutables: [String]
    /// Absolute path markers searched in process arguments (used for individual bots).
    public var processArgumentMarkers: [String]
    public var exclusionNotes: [String]
    public var sources: [SourceDefinition]

    public init(
        id: String,
        displayName: String,
        symbolName: String,
        isBot: Bool = false,
        roleLabel: String = "独立工具",
        parentToolID: String? = nil,
        underlyingTool: String? = nil,
        providerID: String? = nil,
        discoveryEvidence: String,
        ownershipRoots: [String],
        processExecutables: [String] = [],
        processArgumentMarkers: [String] = [],
        exclusionNotes: [String] = [],
        sources: [SourceDefinition]
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.isBot = isBot
        self.roleLabel = roleLabel
        self.parentToolID = parentToolID
        self.underlyingTool = underlyingTool
        self.providerID = providerID
        self.discoveryEvidence = discoveryEvidence
        self.ownershipRoots = ownershipRoots
        self.processExecutables = processExecutables
        self.processArgumentMarkers = processArgumentMarkers
        self.exclusionNotes = exclusionNotes
        self.sources = sources
    }
}

public struct SourceCatalog: Equatable, Sendable {
    public var agents: [AgentDefinition]
    public var sharedSources: [SourceDefinition]
    public var unattributedSources: [SourceDefinition]
    public var unattributedNotes: [String]
    public var discoveryNotes: [String]
    public var discoveredAt: Date
    public var discoveryWarnings: [String]

    public init(
        agents: [AgentDefinition],
        sharedSources: [SourceDefinition],
        unattributedSources: [SourceDefinition],
        unattributedNotes: [String],
        discoveryNotes: [String],
        discoveredAt: Date,
        discoveryWarnings: [String] = []
    ) {
        self.agents = agents
        self.sharedSources = sharedSources
        self.unattributedSources = unattributedSources
        self.unattributedNotes = unattributedNotes
        self.discoveryNotes = discoveryNotes
        self.discoveredAt = discoveredAt
        self.discoveryWarnings = discoveryWarnings
    }

    public func agent(_ id: String) -> AgentDefinition? {
        agents.first { $0.id == id }
    }
}

// MARK: - Scan models

public struct SourceScan: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var ownerID: String
    public var bucket: Bucket
    public var name: String
    public var kind: SourceKind
    public var path: String
    public var displayPath: String
    public var attributionBasis: String
    /// Unique files counted for this source (after in-tree and cross-source hard-link dedupe).
    public var fileCount: Int
    /// Allocated bytes counted for this source (after dedupe).
    public var byteCount: Int64
    public var directoryCount: Int
    /// Hard-link entries whose inode was already counted elsewhere (or duplicated in-tree).
    public var duplicateFiles: Int
    public var duplicateBytes: Int64
    public var containsSymlink: Bool
    public var containsHardlink: Bool
    public var containsSpecialFile: Bool
    public var newestModification: Date?
    public var status: SourceStatus
    public var fingerprint: String?
    public var growthBytes: Int64?
    public var growthBaseline: Date?
    public var maintenance: MaintenanceKind?
    public var scanError: String?
    public var nestedParentID: String?
    public var exists: Bool
    public var warnings: [String]

    public init(
        id: String,
        ownerID: String,
        bucket: Bucket,
        name: String,
        kind: SourceKind,
        path: String,
        displayPath: String,
        attributionBasis: String,
        fileCount: Int = 0,
        byteCount: Int64 = 0,
        directoryCount: Int = 0,
        duplicateFiles: Int = 0,
        duplicateBytes: Int64 = 0,
        containsSymlink: Bool = false,
        containsHardlink: Bool = false,
        containsSpecialFile: Bool = false,
        newestModification: Date? = nil,
        status: SourceStatus,
        fingerprint: String? = nil,
        growthBytes: Int64? = nil,
        growthBaseline: Date? = nil,
        maintenance: MaintenanceKind? = nil,
        scanError: String? = nil,
        nestedParentID: String? = nil,
        exists: Bool = true,
        warnings: [String] = []
    ) {
        self.id = id
        self.ownerID = ownerID
        self.bucket = bucket
        self.name = name
        self.kind = kind
        self.path = path
        self.displayPath = displayPath
        self.attributionBasis = attributionBasis
        self.fileCount = fileCount
        self.byteCount = byteCount
        self.directoryCount = directoryCount
        self.duplicateFiles = duplicateFiles
        self.duplicateBytes = duplicateBytes
        self.containsSymlink = containsSymlink
        self.containsHardlink = containsHardlink
        self.containsSpecialFile = containsSpecialFile
        self.newestModification = newestModification
        self.status = status
        self.fingerprint = fingerprint
        self.growthBytes = growthBytes
        self.growthBaseline = growthBaseline
        self.maintenance = maintenance
        self.scanError = scanError
        self.nestedParentID = nestedParentID
        self.exists = exists
        self.warnings = warnings
    }

    /// Integer counters are observed lower bounds when a source is incomplete.
    public var measurementComplete: Bool { exists && scanError == nil && status.availability != .nested }
    public var measuredBytes: Int64? { measurementComplete ? byteCount : nil }
    public var measuredFiles: Int? { measurementComplete ? fileCount : nil }
    public var isCounted: Bool { status.availability != .nested && exists }
}

public struct AgentScan: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var symbolName: String
    public var isBot: Bool
    public var roleLabel: String
    public var parentToolID: String?
    public var underlyingTool: String?
    public var providerID: String?
    public var discoveryEvidence: String
    public var exclusionNotes: [String]
    public var isActive: Bool
    public var activeProcesses: [String]
    public var sources: [SourceScan]
    public var priorSourcesMissing: Bool?

    public init(
        id: String,
        displayName: String,
        symbolName: String,
        isBot: Bool,
        roleLabel: String,
        parentToolID: String?,
        underlyingTool: String?,
        providerID: String? = nil,
        discoveryEvidence: String,
        exclusionNotes: [String],
        isActive: Bool,
        activeProcesses: [String],
        sources: [SourceScan],
        priorSourcesMissing: Bool? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.isBot = isBot
        self.roleLabel = roleLabel
        self.parentToolID = parentToolID
        self.underlyingTool = underlyingTool
        self.providerID = providerID
        self.discoveryEvidence = discoveryEvidence
        self.exclusionNotes = exclusionNotes
        self.isActive = isActive
        self.activeProcesses = activeProcesses
        self.sources = sources
        self.priorSourcesMissing = priorSourcesMissing
    }

    public var countedSources: [SourceScan] {
        sources.filter(\.isCounted)
    }

    public var hasUnknownMeasurements: Bool {
        sources.contains { $0.status.availability != .nested && !$0.measurementComplete }
    }

    public var cacheFiles: Int {
        countedSources.filter { $0.kind == .cache }.reduce(0) { $0 + $1.fileCount }
    }

    public var cacheBytes: Int64 {
        countedSources.filter { $0.kind == .cache }.reduce(0) { $0 + $1.byteCount }
    }

    public var tempFiles: Int {
        countedSources.filter { $0.kind == .temp }.reduce(0) { $0 + $1.fileCount }
    }

    public var tempBytes: Int64 {
        countedSources.filter { $0.kind == .temp }.reduce(0) { $0 + $1.byteCount }
    }

    public var totalFiles: Int { cacheFiles + tempFiles }
    public var totalBytes: Int64 { cacheBytes + tempBytes }

    public var reclaimableBytes: Int64 {
        sources.filter { $0.status.availability == .reclaimable }.reduce(0) { $0 + $1.byteCount }
    }

    public var reclaimableFiles: Int {
        sources.filter { $0.status.availability == .reclaimable }.reduce(0) { $0 + $1.fileCount }
    }

    public var busyBytes: Int64 {
        sources.filter { $0.status.availability == .busy }.reduce(0) { $0 + $1.byteCount }
    }

    public var busyFiles: Int {
        sources.filter { $0.status.availability == .busy }.reduce(0) { $0 + $1.fileCount }
    }

    public var protectedBytes: Int64 {
        max(0, totalBytes - reclaimableBytes - busyBytes)
    }

    public var protectedFiles: Int {
        max(0, totalFiles - reclaimableFiles - busyFiles)
    }

    public var cleanableSourceCount: Int {
        sources.filter { $0.status.availability == .reclaimable }.count
    }

    public var canClean: Bool { !isActive && cleanableSourceCount > 0 }

    public var growthBytes: Int64? {
        let values = sources.compactMap { source -> Int64? in
            guard source.status.availability != .nested, source.exists else { return nil }
            return source.growthBytes
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +)
    }

    public var growthPartial: Bool {
        growthBytes != nil && (hasUnknownMeasurements || priorSourcesMissing == true || countedSources.contains { $0.growthBytes == nil })
    }

    public var actionDisabledReason: String? {
        if canClean { return nil }
        if isActive { return tr("Agent 正在运行，已跳过清理") }
        if sources.isEmpty { return tr("未发现专属安全缓存路径") }
        let activeSources = sources.filter { $0.status.availability != .nested }
        if activeSources.isEmpty { return tr("缓存路径均嵌套于其他来源，不单独清理") }
        let reasons = activeSources.flatMap { $0.status.reasons }.uniqued()
        if reasons.isEmpty { return tr("暂无可安全清理的候选") }
        return "暂无可安全清理的候选：" + reasons.prefix(2).joined(separator: "；")
    }
}

public struct ScanTotals: Codable, Equatable, Sendable {
    public var agentBytes: Int64 = 0
    public var agentReclaimableBytes: Int64 = 0
    public var agentBusyBytes: Int64 = 0
    public var agentProtectedBytes: Int64 = 0
    public var agentReclaimableFiles: Int = 0
    public var sharedBytes: Int64 = 0
    public var sharedMaintenanceBytes: Int64 = 0
    public var unattributedBytes: Int64 = 0
    public var totalCountedBytes: Int64 = 0
    public var agentGrowthBytes: Int64? = nil
    public var reclaimableSourceCount: Int = 0
    public var maintenanceSourceCount: Int = 0
    public var generalCleanableBytes: Int64 = 0

    public init() {}
}

public struct ScanReport: Codable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var duration: TimeInterval
    public var agents: [AgentScan]
    public var shared: [SourceScan]
    public var unattributed: [SourceScan]
    public var unattributedNotes: [String]
    public var warnings: [String]
    public var totals: ScanTotals
    public var recordSaved: Bool
    /// Time of the immediately preceding saved scan, even with no comparable sources.
    public var previousScanAt: Date?
    public var discoveryNotes: [String]?
    /// No cleanup scope may use a report without a verified home directory.
    public var homeIdentity: FileIdentityKey?

    public init(
        id: UUID,
        createdAt: Date,
        duration: TimeInterval,
        agents: [AgentScan],
        shared: [SourceScan],
        unattributed: [SourceScan],
        unattributedNotes: [String],
        warnings: [String],
        totals: ScanTotals,
        recordSaved: Bool,
        previousScanAt: Date? = nil,
        discoveryNotes: [String]? = nil,
        homeIdentity: FileIdentityKey? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.duration = duration
        self.agents = agents
        self.shared = shared
        self.unattributed = unattributed
        self.unattributedNotes = unattributedNotes
        self.warnings = warnings
        self.totals = totals
        self.recordSaved = recordSaved
        self.previousScanAt = previousScanAt
        self.discoveryNotes = discoveryNotes
        self.homeIdentity = homeIdentity
    }

    public var allSources: [SourceScan] {
        agents.flatMap { $0.sources } + shared + unattributed
    }

    public var unknownSources: [SourceScan] {
        allSources.filter { $0.status.availability != .nested && !$0.measurementComplete }
    }

    public var totalCountedFiles: Int {
        allSources.filter(\.isCounted).reduce(0) { $0 + $1.fileCount }
    }

    public var agentGrowthPartial: Bool {
        totals.agentGrowthBytes != nil &&
            agents.contains { $0.growthPartial || $0.hasUnknownMeasurements || $0.priorSourcesMissing == true ||
                $0.countedSources.contains { $0.growthBytes == nil } }
    }

    public func agent(_ id: String) -> AgentScan? {
        agents.first { $0.id == id }
    }
}

public struct SourceCount: Codable, Equatable, Sendable {
    public var files: Int
    public var bytes: Int64

    public init(files: Int, bytes: Int64) {
        self.files = files
        self.bytes = bytes
    }
}

public struct ScanRecord: Codable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var sources: [String: SourceCount]

    public init(id: UUID, createdAt: Date, sources: [String: SourceCount]) {
        self.id = id
        self.createdAt = createdAt
        self.sources = sources
    }
}

// MARK: - Clean models

public enum CleanScope: Equatable, Sendable {
    case general
    case agent(String)
}

public struct CleanScopeRecord: Codable, Equatable, Sendable {
    public var kind: String
    public var agentID: String?
    public var label: String

    public init(kind: String, agentID: String?, label: String) {
        self.kind = kind
        self.agentID = agentID
        self.label = label
    }
}

public struct SourceCleanOutcome: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var ownerID: String
    public var name: String
    public var displayPath: String
    public var kind: SourceKind
    public var outcome: CleanSourceOutcomeKind
    public var bytesRemoved: Int64
    public var filesRemoved: Int
    public var reason: String?
    public var notes: [String]
    public var command: String?
    public var toolOutput: String?
    public var attributionBasis: String

    public init(
        id: String,
        ownerID: String,
        name: String,
        displayPath: String,
        kind: SourceKind,
        outcome: CleanSourceOutcomeKind,
        bytesRemoved: Int64 = 0,
        filesRemoved: Int = 0,
        reason: String? = nil,
        notes: [String] = [],
        command: String? = nil,
        toolOutput: String? = nil,
        attributionBasis: String
    ) {
        self.id = id
        self.ownerID = ownerID
        self.name = name
        self.displayPath = displayPath
        self.kind = kind
        self.outcome = outcome
        self.bytesRemoved = bytesRemoved
        self.filesRemoved = filesRemoved
        self.reason = reason
        self.notes = notes
        self.command = command
        self.toolOutput = toolOutput
        self.attributionBasis = attributionBasis
    }
}

public struct CleanResult: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var scope: CleanScopeRecord
    public var startedAt: Date
    public var finishedAt: Date
    public var outcome: CleanOutcome
    public var message: String
    public var bytesRemoved: Int64
    public var filesRemoved: Int
    public var diskFreeBefore: Int64
    public var diskFreeAfter: Int64
    public var diskTotalBytes: Int64
    public var outcomes: [SourceCleanOutcome]
    public var duration: TimeInterval
    public var maintenanceInvoked: Bool

    public init(
        id: UUID = UUID(),
        scope: CleanScopeRecord,
        startedAt: Date,
        finishedAt: Date,
        outcome: CleanOutcome,
        message: String,
        bytesRemoved: Int64,
        filesRemoved: Int,
        diskFreeBefore: Int64,
        diskFreeAfter: Int64,
        diskTotalBytes: Int64,
        outcomes: [SourceCleanOutcome],
        duration: TimeInterval,
        maintenanceInvoked: Bool
    ) {
        self.id = id
        self.scope = scope
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.message = message
        self.bytesRemoved = bytesRemoved
        self.filesRemoved = filesRemoved
        self.diskFreeBefore = diskFreeBefore
        self.diskFreeAfter = diskFreeAfter
        self.diskTotalBytes = diskTotalBytes
        self.outcomes = outcomes
        self.duration = duration
        self.maintenanceInvoked = maintenanceInvoked
    }

    public var diskFreeDelta: Int64 { diskFreeAfter - diskFreeBefore }

    public var cleaned: [SourceCleanOutcome] { outcomes.filter { $0.outcome == .cleaned } }
    public var skipped: [SourceCleanOutcome] { outcomes.filter { $0.outcome == .skipped } }
    public var errors: [SourceCleanOutcome] { outcomes.filter { $0.outcome == .error } }

    public var statusLabel: String { outcome.label }
}

// MARK: - Disk & progress

public struct DiskSpace: Codable, Equatable, Sendable {
    public var totalBytes: Int64
    public var freeBytes: Int64

    public init(totalBytes: Int64, freeBytes: Int64) {
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }

    public static let zero = DiskSpace(totalBytes: 0, freeBytes: 0)

    public var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    public var usedFraction: Double {
        totalBytes > 0 ? min(1, max(0, Double(usedBytes) / Double(totalBytes))) : 0
    }
}

public struct ScanProgress: Equatable, Sendable {
    public var phase: String
    public var completed: Int
    public var total: Int
    public var fraction: Double
    public var currentPath: String?

    public init(phase: String, completed: Int, total: Int, fraction: Double, currentPath: String? = nil) {
        self.phase = phase
        self.completed = completed
        self.total = total
        self.fraction = fraction
        self.currentPath = currentPath
    }
}

public struct CleanupStep: Equatable, Sendable, Identifiable {
    public let id: String
    public let owner: String
    public let name: String
    public let group: CacheGroup
    public var outcome: CleanSourceOutcomeKind?
    public var reason: String?
}

public struct CleanProgress: Equatable, Sendable {
    public var steps: [CleanupStep] = []
    public var currentStep: CleanupStep? {
        steps.indices.contains(completed) ? steps[completed] : nil
    }

    /// Counts resolved sources, not elapsed time or bytes recovered.
    public var percentage: Int? {
        guard total > 0 else { return nil }
        return Int((Double(max(0, min(completed, total))) * 100 / Double(total)).rounded(.down))
    }

    public var phase: String
    public var completed: Int
    public var total: Int
    public var fraction: Double
    public var currentPath: String?

    public init(phase: String, completed: Int, total: Int, fraction: Double, currentPath: String? = nil) {
        self.phase = phase
        self.completed = completed
        self.total = total
        self.fraction = fraction
        self.currentPath = currentPath
    }
}

// MARK: - Formatting helpers

public enum ByteText {
    public static func format(_ bytes: Int64) -> String {
        let magnitude = abs(bytes)
        if magnitude < 1000 { return "\(bytes) B" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.includesUnit = true
        formatter.includesCount = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }

    public static func signed(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 B" }
        return (bytes > 0 ? "+" : "-") + format(abs(bytes))
    }

    /// Compact menu bar text: "118 GB", "1.2 TB", "512 MB".
    public static func compact(_ bytes: Int64) -> String {
        let gb = 1_000_000_000.0
        let tb = 1_000_000_000_000.0
        if Double(bytes) >= tb {
            return String(format: "%.1f TB", locale: .autoupdatingCurrent, Double(bytes) / tb)
        }
        if Double(bytes) >= 10 * gb {
            return String(format: "%.0f GB", locale: .autoupdatingCurrent, Double(bytes) / gb)
        }
        if Double(bytes) >= gb {
            return String(format: "%.1f GB", locale: .autoupdatingCurrent, Double(bytes) / gb)
        }
        return format(bytes)
    }
}

public extension Date {
    var compactTimestamp: String {
        let f = DateFormatter()
        f.locale = PilotLanguage.selected.locale
        f.setLocalizedDateFormatFromTemplate("MMMdjmmss")
        return f.string(from: self)
    }

    var shortTimestamp: String {
        let f = DateFormatter()
        f.locale = PilotLanguage.selected.locale
        f.setLocalizedDateFormatFromTemplate("MMMdjmm")
        return f.string(from: self)
    }
}

public extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        var result: [Element] = []
        for item in self where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}
