import Foundation
import Darwin
import DiskPilotCore

private struct AgentSummary: Encodable {
    let id: String
    let cacheFiles: Int
    let cacheBytes: Int64
    let tempFiles: Int
    let tempBytes: Int64
    let reclaimableBytes: Int64
    let busyBytes: Int64
    let protectedBytes: Int64
    let incomplete: Bool

    init(_ agent: AgentScan) {
        id = agent.id
        cacheFiles = agent.cacheFiles
        cacheBytes = agent.cacheBytes
        tempFiles = agent.tempFiles
        tempBytes = agent.tempBytes
        reclaimableBytes = agent.reclaimableBytes
        busyBytes = agent.busyBytes
        protectedBytes = agent.protectedBytes
        incomplete = agent.hasUnknownMeasurements
    }
}

private struct Summary: Encodable {
    let agents: [AgentSummary]
    let totals: ScanTotals
    let unknownSources: Int
    let warnings: Int
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments == ["scan"] || arguments == ["scan", "--json"] else {
    FileHandle.standardError.write(Data("Usage: diskpilot-probe scan [--json]\n".utf8))
    exit(EX_USAGE)
}

// This executable deliberately has no cleanup, history-write or scan-persistence path.
private let report = DiskPilotEngine(environment: .live()).scan(persist: false)
private let summary = Summary(agents: report.agents.map(AgentSummary.init), totals: report.totals,
                              unknownSources: report.unknownSources.count, warnings: report.warnings.count)
if arguments.last == "--json" {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(summary), as: UTF8.self))
} else {
    for agent in summary.agents {
        let label = String(reflecting: agent.id)
        print("\(label) 缓存 \(agent.cacheFiles) 个 / \(agent.cacheBytes) B，临时 \(agent.tempFiles) 个 / \(agent.tempBytes) B，可回收 \(agent.reclaimableBytes) B" +
              (agent.incomplete ? "（测量不完整）" : ""))
    }
    print("共享 \(summary.totals.sharedBytes) B，未归属 \(summary.totals.unattributedBytes) B，未知来源 \(summary.unknownSources) 项，警告 \(summary.warnings) 条")
}
