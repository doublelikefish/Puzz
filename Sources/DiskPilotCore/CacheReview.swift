import Darwin
import Foundation

/// One primary explanation for each held source. Eligibility always comes from
/// the scanner and engine. These labels can never grant cleanup authority.
public enum CacheHold: String, Codable, CaseIterable, Sendable {
    case ownerRunning, openFile, recent, protectedData, unavailable, readOnly, excluded

    public var title: String {
        switch self {
        case .ownerRunning: return tr("退出应用后复查")
        case .openFile: return tr("文件或锁正在使用")
        case .recent: return tr("最近有改动")
        case .protectedData: return tr("受保护")
        case .unavailable: return tr("无法核实")
        case .readOnly: return tr("仅统计")
        case .excluded: return tr("已排除")
        }
    }
}

public struct CacheReview: Sendable {
    public struct Group: Identifiable, Sendable {
        public let id: CacheHold
        public let sources: [SourceScan]
        public var bytes: Int64 { sources.reduce(0) { $0 + $1.byteCount } }
    }

    public let groups: [Group]
    public var total: Int64 { groups.reduce(0) { $0 + $1.bytes } }

    public init(report: ScanReport?, preferences: PilotPreferences) {
        var buckets: [CacheHold: [SourceScan]] = [:]
        for source in report?.allSources ?? [] {
            guard source.measurementComplete, source.byteCount > 0 else { continue }
            let reason: CacheHold
            if source.bucket == .unattributed || (source.bucket == .shared && source.maintenance == nil) {
                reason = .readOnly
            } else if !preferences.includes(source, for: .general) {
                reason = .excluded
            } else if let hold = source.status.hold {
                reason = hold
            } else {
                continue
            }
            buckets[reason, default: []].append(source)
        }
        groups = CacheHold.allCases.compactMap { key in
            guard let sources = buckets[key] else { return nil }
            return Group(id: key, sources: sources.sorted { $0.byteCount > $1.byteCount })
        }
    }

    public func primaryHold(for group: CacheGroup) -> CacheHold? {
        groups.first { item in
            item.sources.contains { CacheGroup.group(of: $0) == group }
        }?.id
    }
}

/// Only process identifiers from the current snapshot survive in memory.
/// Never retain process arguments, poll the whole process table, or turn
/// a process exit into permission to delete files.
struct ReviewSchedule: Sendable {
    var owners = [Set<Int32>]()
    var nextCheck: Date?
    var launchNames = Set<String>()

    init() {}

    init(processes: ProcessState, catalog: SourceCatalog, sources: [SourceScan]) {
        let activeIDs = Set(sources.filter { $0.byteCount > 0 && $0.bucket == .agent }.map(\.ownerID))
        for agent in catalog.agents where activeIDs.contains(agent.id) {
            launchNames.formUnion(agent.processExecutables)
            if let ids = processes.ownerPIDs[agent.id], !ids.isEmpty { owners.append(ids) }
        }
        if sources.contains(where: { $0.maintenance == .uvPrune && $0.byteCount > 0 }) {
            if !processes.uvPIDs.isEmpty { owners.append(processes.uvPIDs) }
        }
        nextCheck = sources.compactMap { $0.status.reviewAfter }.min()
    }

    func isDue(at now: Date, exited: (Int32) -> Bool) -> Bool {
        if let nextCheck, now > nextCheck { return true }
        return owners.contains { $0.allSatisfy(exited) }
    }

    static func exited(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return getpgid(pid) < 0 && errno == ESRCH
    }
}
