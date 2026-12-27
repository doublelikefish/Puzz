import DiskPilotCore
import SwiftUI

struct Inventory: View {
    @ObservedObject var model: AppModel
    let report: ScanReport
    let destination: Destination
    var providers: OrcaProviders?
    var loadingProviders = false

    var body: some View {
        if !report.warnings.isEmpty || !report.unknownSources.isEmpty {
            DisclosureGroup {
                Notes(lines: report.warnings + report.unknownSources.map { tr("%@ · 用量未知或不完整", $0.displayPath) })
            } label: {
                Label(tr("扫描提示 %@ 条 · %@ 项用量未知或不完整", report.warnings.count, report.unknownSources.count),
                      systemImage: "exclamationmark.triangle")
            }
        }
        if destination == .agents {
            let bots = report.agents.filter(\.isBot)
            if !bots.isEmpty || providers != nil || loadingProviders || report.agent("orca") != nil {
                ProviderList(providers: providers, loading: loadingProviders, bots: bots)
            }
            if report.agents.isEmpty {
                EmptyMessage(symbol: "magnifyingglass", title: tr("未发现已知 Agent"),
                             detail: tr("仍可查看应用缓存和开发工具的共享占用。"))
            } else {
                agentSection(tr("Orca 助手"), agents: bots)
                agentSection(tr("Provider 缓存"), agents: OwnerSection.provider.owners(in: report.agents))
                agentSection(tr("其他应用"), agents: OwnerSection.application.owners(in: report.agents))
            }
        } else if destination == .apps {
            let apps = report.agents.filter { agent in
                agent.sources.contains { CacheGroup.group(of: $0) == .apps }
            }
            let shared = report.shared.filter { CacheGroup.group(of: $0) == .apps }
            if apps.isEmpty && shared.isEmpty { Text(tr("未发现已支持的应用缓存")).foregroundStyle(.secondary) }
            groupedTools(apps, group: .apps)
            if !shared.isEmpty {
                otherSection(tr("共享"), symbol: "person.2", sources: shared,
                             bytes: shared.filter(\.isCounted).reduce(0) { $0 + $1.byteCount })
            }
        } else {
            let tools = report.agents.filter { agent in
                agent.sources.contains { CacheGroup.group(of: $0) == .development }
            }
            groupedTools(tools, group: .development)
            Text(tr("共享仓库只统计一次。uv 仅在符合条件时维护，实际释放量取决于维护结果。"))
                .font(.callout).foregroundStyle(.secondary)
            let stores = report.shared.filter { CacheGroup.group(of: $0) == .development }
            otherSection(tr("共享"), symbol: "person.2", sources: stores,
                         bytes: stores.filter(\.isCounted).reduce(0) { $0 + $1.byteCount })
            Divider()
            otherSection(tr("未归属"), symbol: "questionmark.folder", sources: report.unattributed,
                         bytes: report.totals.unattributedBytes)
            Notes(lines: report.unattributedNotes)
        }
        DisclosureGroup(tr("发现详情")) {
            let overlap = destination == .apps ? [tr("已支持应用的专属缓存也会显示在对应的 Agent 中，总量只计一次。")] : []
            Notes(lines: overlap + (report.discoveryNotes ?? []) + [tr("归属表示当前专属目录/注册元数据，不推断历史创建者。")])
        }
    }

    @ViewBuilder
    private func groupedTools(_ agents: [AgentScan], group: CacheGroup) -> some View {
        if !agents.isEmpty {
            let owners = agents.map { agent in
                ToolUsage(agent: agent, sources: agent.sources.filter { CacheGroup.group(of: $0) == group })
            }.sorted { $0.bytes > $1.bytes }
            SourceGroup(items: owners) { owner in
                DisclosureGroup {
                    VStack(spacing: 10) {
                        ForEach(owner.sources.sorted { $0.byteCount > $1.byteCount }) { source in
                            SourceDetail(source: source)
                        }
                    }.padding(.leading, 22).padding(.vertical, 10)
                } label: {
                    HStack(spacing: 10) {
                        Label(owner.agent.displayName, systemImage: owner.agent.symbolName).fontWeight(.medium)
                        Spacer(minLength: 4)
                        let usage = CategoryUsage(group: group, sources: owner.sources, preferences: model.preferences)
                        ownerValues(usage, active: owner.agent.isActive)
                    }
                }
            }
        }
    }

    private struct ToolUsage: Identifiable {
        let agent: AgentScan
        let sources: [SourceScan]
        var id: String { agent.id }
        var bytes: Int64 { sources.filter(\.isCounted).reduce(0) { $0 + $1.byteCount } }
    }

    private func ownerValues(_ usage: CategoryUsage, active: Bool) -> some View {
        let used = CategoryUsageTable.observed(usage)
        let eligible = CategoryUsageTable.eligible(usage, excluded: model.preferences.excludedGroups.contains(usage.id))
        return HStack(spacing: 10) {
            if active {
                Label(tr("应用运行中"), systemImage: "clock")
                    .foregroundStyle(.secondary).font(.callout)
            } else if usage.cleanable > 0 {
                Text(tr("可清理 ") + eligible).foregroundStyle(.secondary).font(.callout).monospacedDigit()
            } else if usage.partial {
                Text(tr("统计不完整")).foregroundStyle(.secondary).font(.callout)
            } else if usage.retained.count == 1, let reason = usage.retained.keys.first {
                Text(reason.title).foregroundStyle(.secondary).font(.callout)
            }
            Text(used).monospacedDigit().fontWeight(.semibold).frame(minWidth: 76, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func agentSection(_ name: String, agents: [AgentScan]) -> some View {
        if !agents.isEmpty {
            HStack {
                Text("\(name) · \(agents.count)").font(.headline).foregroundStyle(.secondary)
                Spacer()
                Text(report.previousScanAt.map { tr("对比 %@", $0.shortTimestamp) } ?? tr("首次扫描，暂无增长对比"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            let ranked = agents.map { ToolUsage(agent: $0, sources: $0.sources.filter { CacheGroup.group(of: $0) == .agents }) }
                .sorted { $0.bytes > $1.bytes }
            SourceGroup(items: ranked) { owner in
                let agent = owner.agent
                DisclosureGroup {
                    AgentDetail(model: model, agent: agent).padding(.vertical, 12)
                } label: {
                    HStack {
                        Label(agent.displayName, systemImage: agent.symbolName).fontWeight(.medium)
                        if agent.isBot {
                            let registered = providers?.provider(for: agent)
                            Text(registered?.name ?? agent.underlyingTool ?? tr("未知"))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            if providers != nil && registered == nil {
                                Text(tr("未列出")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if agent.sources.isEmpty {
                            Text(tr("无专属缓存")).font(.callout).foregroundStyle(.secondary)
                        } else {
                            let usage = CategoryUsage(group: .agents, sources: owner.sources, preferences: model.preferences)
                            ownerValues(usage, active: agent.isActive)
                        }
                    }.padding(.vertical, 3)
                }
            }
        }
    }

    @ViewBuilder
    private func otherSection(_ title: String, symbol: String, sources: [SourceScan], bytes: Int64) -> some View {
        HStack {
            Label(title, systemImage: symbol).font(.headline)
            Spacer()
            Text(Storage.usage(sources, files: sources.filter(\.isCounted).reduce(0) { $0 + $1.fileCount },
                               bytes: bytes))
        }
        if sources.isEmpty {
            Text(tr("未发现此类来源")).foregroundStyle(.secondary)
        } else {
            SourceGroup(items: sources) { source in
                SourceDetail(source: source)
            }
        }
    }
}

struct SourceGroup<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider() }
                    row(item).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum Storage {
    static func size(_ bytes: Int64, partial: Bool) -> String {
        guard partial else { return ByteText.format(bytes) }
        return bytes == 0 ? tr("未知") : tr("至少 %@", ByteText.format(bytes))
    }

    static func usage(_ sources: [SourceScan], files: Int, bytes: Int64) -> String {
        let partial = sources.contains { $0.status.availability != .nested && !$0.measurementComplete }
        if partial && files == 0 && bytes == 0 { return tr("用量未知") }
        let count = files == 1 ? tr("一个文件") : tr("%@ 个文件", files.formatted())
        return (partial ? tr("至少 ") : "") + count + " · " + size(bytes, partial: partial)
    }

    static func growth(_ bytes: Int64?, partial: Bool = false) -> String {
        guard let bytes else { return "—" }
        return ByteText.signed(bytes) + (partial ? tr("（部分）") : "")
    }
}

private struct AgentDetail: View {
    @ObservedObject var model: AppModel
    let agent: AgentScan

    var body: some View {
        let reason = model.agentCleanDisabledReason(agent.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if agent.sources.contains(where: { CacheGroup.group(of: $0) != .agents }) {
                        Text(tr("此 Agent 的所有专属类别")).font(.callout).foregroundStyle(.secondary)
                    }
                    Text(Storage.usage(agent.sources, files: agent.totalFiles, bytes: agent.totalBytes))
                        .fontWeight(.medium)
                    if let tool = agent.underlyingTool {
                        Text(tr("底层工具 %@", tool)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                let displayed = model.displayedSelection
                Button {
                    if let displayed { Task { await model.cleanAgent(agent.id, ifShowing: displayed) } }
                } label: {
                    Text(tr("仅清理此 Agent")).utilityLabel()
                }
                .disabled(reason != nil)
                .help(reason ?? tr("仅处理 %@ 的专属缓存", agent.displayName))
                .accessibilityLabel(tr("仅清理此 Agent，%@", agent.displayName))
                .accessibilityHint(reason ?? tr("立即校验并清理专属缓存，无需再次确认"))
                .accessibilityIdentifier("clean.agent.\(agent.id)")
            }
            if !agent.sources.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        metric(tr("缓存"), usage(.cache))
                        metric(tr("临时文件"), usage(.temp))
                        metric(tr("占用增长"), Storage.growth(agent.growthBytes,
                                                       partial: agent.growthPartial || agent.hasUnknownMeasurements))
                    }
                    GridRow {
                        metric(tr("可清理"), ByteText.format(CleanupEstimate(model.report, preferences: model.preferences, scope: .agent(agent.id)).total))
                        metric(tr("运行或占用中"), ByteText.format(agent.busyBytes))
                        metric(tr("受保护"), Storage.size(agent.protectedBytes, partial: agent.hasUnknownMeasurements))
                    }
                }
                .monospacedDigit()
            }
            if let reason, !model.isWorking {
                Label(reason, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup(tr("来源与归属（%@）", agent.sources.count)) {
                VStack(alignment: .leading, spacing: 12) {
                    Notes(lines: [agent.discoveryEvidence] + agent.exclusionNotes)
                    if let latest = model.history.first(where: { $0.scope.agentID == agent.id }) {
                        Text(tr("上次单独清理 %@ · %@ · 移除 %@", latest.finishedAt.compactTimestamp, latest.statusLabel, ByteText.format(latest.bytesRemoved)))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(agent.sources) { source in SourceDetail(source: source) }
                }
                .padding(.top, 8)
            }
        }
    }

    private func usage(_ kind: SourceKind) -> String {
        Storage.usage(agent.sources.filter { $0.kind == kind },
                      files: kind == .cache ? agent.cacheFiles : agent.tempFiles,
                      bytes: kind == .cache ? agent.cacheBytes : agent.tempBytes)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct SourceDetail: View {
    let source: SourceScan

    private var statusIcon: String {
        switch source.status.availability {
        case .busy: return "clock"
        case .reclaimable: return "checkmark.circle"
        case .protected: return "lock"
        case .maintenanceOnly: return "wrench"
        case .nested: return "square.stack"
        }
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 7) {
                Text(source.displayPath).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if source.measurementComplete && source.isCounted {
                    Text(SourcePresentation.files(source.fileCount) + " · " +
                         tr("增长 %@", Storage.growth(source.growthBytes)) +
                         (source.growthBaseline.map { tr(" · 对比 %@", $0.shortTimestamp) } ?? ""))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if source.duplicateFiles > 0 {
                    Text(tr("已去重 %@ 个文件 · %@", source.duplicateFiles, ByteText.format(source.duplicateBytes)))
                }
                Notes(lines: source.status.reasons + source.status.notes + source.warnings +
                      [source.scanError].compactMap { $0 } + [source.attributionBasis])
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
        } label: {
            HStack(spacing: 8) {
                Text(SourcePresentation.title(id: source.id, original: source.name))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Label(source.status.badgeLabel, systemImage: statusIcon)
                    .font(.callout).foregroundStyle(.secondary)
                if source.status.availability != .nested {
                    Text(Storage.size(source.byteCount, partial: !source.measurementComplete))
                        .monospacedDigit().frame(minWidth: 76, alignment: .trailing)
                }
            }
        }.accessibilityIdentifier("inventory.source." + source.id)
    }
}

private struct Notes: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lines.filter { !$0.isEmpty }.uniqued(), id: \.self) { line in
                Text(localizedDetail(line)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
    }
}
