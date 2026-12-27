import DiskPilotCore
import SwiftUI

struct ResultMeasures: View {
    let result: CleanResult

    static func diskChange(_ result: CleanResult) -> String {
        missingReading(result) ?? ByteText.signed(result.diskFreeDelta)
    }

    static func missingReading(_ result: CleanResult) -> String? {
        guard result.diskTotalBytes > 0 else { return tr("未知") }
        switch result.outcome {
        case .rejectedStaleScan, .rejectedInvalidScope, .rejectedBusy:
            return tr("未测量")
        case .failed, .completedWithErrors:
            // The engine may substitute the before value if the final read failed.
            if result.outcomes.isEmpty || result.diskFreeDelta == 0 { return tr("未知") }
        case .completed, .noSafeCandidates:
            break
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tr("已移除")).foregroundStyle(.secondary)
                Text(ByteText.format(result.bytesRemoved))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Spacer()
                Text(result.filesRemoved == 1 ? tr("一个文件") : tr("共 %@ 个文件", result.filesRemoved))
                    .fontWeight(.medium)
            }
            .accessibilityElement(children: .combine)
            if result.diskTotalBytes > 0 {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 5) {
                        let after = Self.missingReading(result) ?? ByteText.format(result.diskFreeAfter)
                        Text(tr("清理前可用 %@ · 清理后可用 %@", ByteText.format(result.diskFreeBefore), after))
                        Text(tr("这是整个磁盘的变化，包含其他应用的读写和系统回收。"))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout).padding(.top, 6)
                } label: {
                    HStack {
                        Text(tr("全盘可用空间变化"))
                        Spacer()
                        Text(Self.diskChange(result)).monospacedDigit()
                    }.foregroundStyle(.secondary)
                }
                if result.diskFreeDelta < 0 && Self.missingReading(result) == nil {
                    Text(tr("同期磁盘可用空间减少，其他应用写入也会影响读数。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .monospacedDigit()
    }
}

struct History: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let latest = model.lastResult {
            if model.historySaveFailed {
                Label(tr("本次记录未保存"), systemImage: "exclamationmark.triangle")
            } else if !model.history.contains(where: { $0.id == latest.id }) {
                Text(tr("本次未执行，未写入记录")).foregroundStyle(.secondary)
            }
            GroupBox {
                RunDetail(result: latest).id(latest.id).padding(10)
            }
            let earlier = model.history.filter { $0.id != latest.id }
            if !earlier.isEmpty {
                Text(tr("更早的记录")).font(.headline).foregroundStyle(.secondary)
                GroupBox {
                    VStack(spacing: 10) {
                        ForEach(earlier) { run in
                            if earlier.first?.id != run.id { Divider() }
                            DisclosureGroup {
                                RunDetail(result: run, showHeader: false).padding(.top, 8)
                            } label: {
                                HStack {
                                    Text(run.finishedAt.compactTimestamp).foregroundStyle(.secondary)
                                    Text(ResultBreakdown.scope(run.scope)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    if run.outcome != .completed { Text(run.statusLabel) }
                                    Text(ByteText.format(run.bytesRemoved)).monospacedDigit()
                                }
                            }
                        }
                    }.padding(8)
                }
            }
        } else {
            EmptyMessage(symbol: "clock", title: tr("还没有清理记录"),
                         detail: tr("清理完成后，可在这里查看移除量、实际空间变化与跳过原因。"))
        }
    }
}

private struct RunDetail: View {
    let result: CleanResult
    var showHeader = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showHeader {
                HStack {
                    if result.scope.kind == "general" {
                        Text(result.outcome == .completed ? tr("清理完成") : result.statusLabel).font(.headline)
                    } else {
                        Text(ResultBreakdown.scope(result.scope)).font(.headline)
                        Text(result.statusLabel).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(result.finishedAt.compactTimestamp).font(.callout).foregroundStyle(.secondary)
                }
            }
            ResultMeasures(result: result)
            if result.outcome != .completed && result.outcome != .completedWithErrors {
                Text(localizedDetail(result.message)).textSelection(.enabled)
            }
            if !result.outcomes.isEmpty {
                Divider()
                outcomeSection(.error, result.errors, symbol: "exclamationmark.triangle")
                outcomeSection(.cleaned, result.cleaned, symbol: "checkmark.circle")
                outcomeSection(.skipped, result.skipped, symbol: "arrow.right.circle")
            }
        }
    }

    @ViewBuilder private func outcomeSection(_ kind: CleanSourceOutcomeKind, _ items: [SourceCleanOutcome],
                                             symbol: String) -> some View {
        if !items.isEmpty {
            OwnerOutcomeSection(kind: kind, items: items, symbol: symbol,
                                expanded: kind != .skipped)
        }
    }
}

private struct OwnerOutcomeSection: View {
    let kind: CleanSourceOutcomeKind
    let items: [SourceCleanOutcome]
    let symbol: String
    @State var expanded: Bool

    var body: some View {
        let owners = OwnerResult.summarize(items)
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(owners) { owner in
                    if owner.id != owners.first?.id { Divider() }
                    DisclosureGroup {
                        breakdown(owner).padding(.vertical, 8)
                    } label: {
                        let repeated = owners.contains { $0.name == owner.name && $0.id != owner.id }
                        ownerLabel(owner, repeated: repeated)
                    }
                    .accessibilityIdentifier("history.owner." + kind.rawValue + "." + owner.id)
                }
            }
            .padding(.leading, 16).padding(.top, 10)
        } label: {
            HStack {
                Label(ResultBreakdown.section(kind), systemImage: symbol).fontWeight(.semibold)
                Spacer()
                Text(tr("%@ 个对象 · %@ 处缓存", owners.count, items.count))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func ownerLabel(_ owner: OwnerResult, repeated: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: owner.section?.symbol ?? "folder").frame(width: 16)
                .foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(owner.name).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    if let category = owner.section {
                        Text(category.label).font(.callout).foregroundStyle(.secondary)
                    }
                }
                if repeated { Text(owner.id).font(.caption.monospaced()).foregroundStyle(.secondary) }
                if kind != .cleaned, let reason = owner.sources.first?.reason {
                    Text(localizedDetail(reason)).font(.callout).lineLimit(2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if owner.files > 0 || owner.bytes > 0 {
                Text(SourcePresentation.files(owner.files)).font(.callout).foregroundStyle(.secondary)
                Text(ByteText.format(owner.bytes)).fontWeight(.semibold)
                    .frame(minWidth: 76, alignment: .trailing)
            } else {
                Text(tr("缓存位置：%@", owner.sources.count)).font(.callout).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func breakdown(_ owner: OwnerResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ResultBreakdown.groups(owner.sources), id: \.reason) { group in
                if !group.reason.isEmpty {
                    Text(localizedDetail(group.reason)).fontWeight(.medium)
                }
                ForEach(group.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(SourcePresentation.title(id: item.id, original: item.name))
                            Spacer()
                            if item.filesRemoved > 0 || item.bytesRemoved > 0 {
                                Text(SourcePresentation.files(item.filesRemoved) + " · " + ByteText.format(item.bytesRemoved))
                            }
                        }
                        Text(item.displayPath).font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                        ForEach(item.notes.uniqued(), id: \.self) { note in
                            Text(localizedDetail(note)).font(.callout).foregroundStyle(.secondary)
                        }
                    }.textSelection(.enabled)
                }
            }
        }
    }
}

enum ResultBreakdown {
    static func scope(_ record: CleanScopeRecord) -> String {
        if record.kind == "general" { return tr("常规清理") }
        let prefix = "仅清理 "
        if record.label.hasPrefix(prefix) { return String(record.label.dropFirst(prefix.count)) }
        return localizedDetail(record.label)
    }

    static func section(_ kind: CleanSourceOutcomeKind) -> String {
        switch kind {
        case .cleaned: return tr("已清理")
        case .skipped: return tr("已跳过")
        case .error: return tr("清理未完成")
        }
    }

    struct Group {
        let reason: String
        let items: [SourceCleanOutcome]
    }

    static func groups(_ items: [SourceCleanOutcome]) -> [Group] {
        let grouped = Dictionary(grouping: items) { $0.reason ?? "" }
        return items.map { $0.reason ?? "" }.uniqued().map {
            Group(reason: $0, items: grouped[$0] ?? [])
        }
    }
}
