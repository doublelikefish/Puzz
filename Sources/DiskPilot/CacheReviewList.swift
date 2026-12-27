import SwiftUI
import DiskPilotCore

/// The amounts below are retained bytes, independent of the removal estimate.
struct CacheReviewList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let review = model.cacheReview
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("为什么保留这些文件？")).font(.headline)
                Spacer()
                Text(ByteText.format(review.total)).monospacedDigit().foregroundStyle(.secondary)
            }
            ForEach(review.groups) { group in
                ReviewGroup(group: group, model: model)
            }
        }
        .accessibilityIdentifier("storage.review")
    }
}

private struct ReviewGroup: View {
    let group: CacheReview.Group
    @ObservedObject var model: AppModel
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if let explanation {
                    Text(explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(group.sources) { source in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name(source)).fontWeight(.medium)
                            if let date = source.status.reviewAfter {
                                Text(tr("%@ 后复查", date.shortTimestamp)).font(.callout).foregroundStyle(.secondary)
                            } else if group.id == .protectedData || group.id == .unavailable {
                                ForEach(source.status.reasons.filter { $0 != "Agent 正在运行" && $0 != "uv 正在运行" },
                                        id: \.self) { reason in
                                    Text(localizedDetail(reason)).foregroundStyle(.secondary).font(.callout)
                                }
                            }
                        }
                        Spacer()
                        Text(ByteText.format(source.byteCount)).monospacedDigit().fixedSize()
                    }
                    .help(source.displayPath)
                    .accessibilityElement(children: .combine)
                }
            }.padding(.leading, 20).padding(.vertical, 8)
        } label: {
            HStack {
                Text(group.id.title)
                if !expanded && group.id == .ownerRunning, let first = group.sources.first {
                    Text(ownerSummary(first)).lineLimit(1).truncationMode(.tail)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(ByteText.format(group.bytes)).monospacedDigit().fixedSize()
            }
        }
    }

    private func ownerSummary(_ first: SourceScan) -> String {
        let names = group.sources.compactMap { model.agent($0.ownerID)?.displayName }.uniqued()
        return names.isEmpty ? name(first) : names.joined(separator: " · ")
    }

    private func name(_ source: SourceScan) -> String {
        let title = SourcePresentation.title(id: source.id, original: source.name)
        guard let owner = model.agent(source.ownerID) else { return title }
        return owner.displayName + " · " + title
    }

    private var explanation: String? {
        switch group.id {
        case .ownerRunning: return tr("关闭窗口后应用可能仍在运行。应用及后台助手退出后会自动复查，不会自动清理。")
        case .recent: return tr("按最后一次修改时间等待 24 小时。退出或重启不会缩短等待时间。")
        case .openFile: return tr("文件或锁正在使用，任务完成后请重新检查。")
        case .readOnly: return tr("只统计占用，不会加入清理清单。")
        case .excluded: return tr("已排除")
        case .protectedData: return tr("缓存中识别到源码、个人文件、凭据或其他受保护内容时，将保留整个来源。")
        default: return nil
        }
    }
}
