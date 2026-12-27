import Foundation

/// One source, one disposition. Display groups never make retention decisions.
enum CacheDecision: Equatable {
    case nested, incomplete, clean, maintenance
    case keep(CacheHold)

    static func assess(_ source: SourceScan, preferences: PilotPreferences, scope: CleanScope) -> Self {
        guard source.status.availability != .nested, source.nestedParentID == nil else { return .nested }
        guard source.measurementComplete else { return .incomplete }
        if source.bucket == .unattributed || (source.bucket == .shared && source.maintenance != .uvPrune) {
            return .keep(.readOnly)
        }
        guard preferences.includes(source, for: scope) else { return .keep(.excluded) }
        if source.containsSymlink || source.containsHardlink || source.containsSpecialFile || source.duplicateFiles > 0 {
            return .keep(.protectedData)
        }
        if let reason = source.status.hold { return .keep(reason) }
        guard source.status.eligibleForGeneralClean else {
            return .keep(source.status.availability == .busy ? .openFile : .protectedData)
        }
        guard let fingerprint = source.fingerprint, !fingerprint.isEmpty else { return .incomplete }
        if source.bucket == .shared, source.maintenance == .uvPrune,
           source.status.availability == .maintenanceOnly { return .maintenance }
        guard source.bucket == .agent, source.maintenance == nil, source.status.eligibleForAgentClean,
              source.fileCount > 0, source.byteCount > 0 else { return .keep(.protectedData) }
        return .clean
    }
}

public struct CategoryUsage: Identifiable, Equatable, Sendable {
    public let id: CacheGroup
    public private(set) var observed: Int64 = 0
    public private(set) var cleanable: Int64 = 0
    public private(set) var partial = false
    public private(set) var incompleteSelection = false
    public private(set) var maintenance = false
    public private(set) var retained: [CacheHold: Int64] = [:]

    public init(group: CacheGroup, sources: [SourceScan], preferences: PilotPreferences) {
        id = group
        for source in sources where source.bucket != .unattributed && CacheGroup.group(of: source) == group {
            let decision = CacheDecision.assess(source, preferences: preferences, scope: .general)
            guard decision != .nested else { continue }
            if source.isCounted { observed += source.byteCount }
            if !source.measurementComplete { partial = true }
            switch decision {
            case .clean: cleanable += source.byteCount
            case .maintenance: maintenance = true
            case .incomplete:
                if preferences.includes(source, for: .general) { incompleteSelection = true }
            case .keep(let reason):
                if source.byteCount > 0 { retained[reason, default: 0] += source.byteCount }
            case .nested: break
            }
        }
    }
}

extension PilotPreferences {
    /// A new report may narrow a click. Changed trees and newly idle owners
    /// must appear in the next estimate before a new click can authorize them.
    func intersecting(_ fresh: ScanReport, with displayed: ScanReport, for scope: CleanScope) -> ScanReport? {
        guard let home = displayed.homeIdentity, fresh.homeIdentity == home else { return nil }
        let entries = displayed.allSources
        guard Set(entries.map(\.id)).count == entries.count else { return nil }
        let prior = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        func matches(_ source: SourceScan) -> Bool {
            guard let before = prior[source.id], before.id.utf8.elementsEqual(source.id.utf8),
                  source.ownerID == before.ownerID, source.bucket == before.bucket,
                  source.path.utf8.elementsEqual(before.path.utf8), source.kind == before.kind,
                  source.maintenance == before.maintenance,
                  source.fileCount == before.fileCount, source.byteCount == before.byteCount,
                  source.directoryCount == before.directoryCount, source.fingerprint == before.fingerprint else {
                return false
            }
            let decision = CacheDecision.assess(source, preferences: self, scope: scope)
            guard decision == .clean || decision == .maintenance,
                  decision == CacheDecision.assess(before, preferences: self, scope: scope) else { return false }
            if source.bucket == .shared { return decision == .maintenance }
            guard let a = displayed.agent(source.ownerID), let b = fresh.agent(source.ownerID) else { return false }
            return !a.isActive && !b.isActive && a.isBot == b.isBot && a.discoveryEvidence == b.discoveryEvidence
        }

        var plan = fresh
        for i in plan.agents.indices { plan.agents[i].sources.removeAll { !matches($0) } }
        plan.shared.removeAll { !matches($0) }
        plan.unattributed.removeAll()
        return plan
    }
}
