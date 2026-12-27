import DiskPilotCore
import SwiftUI

/// Each row shows two independent measurements. The status of an individual
/// owner belongs in the drill-down, never on a whole category.
struct CategoryUsageTable: View {
    let rows: [CategoryUsage]
    let excluded: Set<CacheGroup>
    var theme: PilotPreferences.Theme?
    let open: (Destination) -> Void
    @Environment(\.layoutDirection) private var direction

    private var printed: Bool { theme == .thermal }
    private var compact: Bool { theme != nil }
    private var column: CGFloat { compact ? 70 : 115 }

    var body: some View {
        VStack(spacing: compact ? 3 : 7) {
            HStack(spacing: 5) {
                Text(tr("类别")).frame(maxWidth: .infinity, alignment: .leading)
                Text(tr("占用")).frame(width: column, alignment: .trailing)
                Text(tr("可清理")).frame(width: column, alignment: .trailing)
                if !compact { Color.clear.frame(width: 14, height: 1) }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.76)
            .accessibilityHidden(true).printRow()

            ForEach(rows) { row in
                let group = row.id
                let usage = Self.observed(row)
                let eligible = Self.eligible(row, excluded: excluded.contains(group))
                Button { open(group.destination) } label: {
                    HStack(spacing: 5) {
                        HStack(spacing: 5) {
                            CategoryMark(group: group, printed: printed)
                            ViewThatFits(in: .horizontal) {
                                Text(group.title).fixedSize()
                                Text(group.shortTitle).lineLimit(1).minimumScaleFactor(0.76)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(usage).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: column, alignment: .trailing)
                        Text(eligible).monospacedDigit().fontWeight(.semibold)
                            .frame(width: column, alignment: .trailing)
                        if !compact {
                            Image(systemName: "chevron.forward").font(.caption)
                                .foregroundStyle(.secondary).frame(width: 14)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .font(.system(compact ? .callout : .body,
                                  design: printed && direction != .rightToLeft ? .monospaced : .default))
                    .frame(minHeight: compact ? 21 : 28)
                    .contentShape(Rectangle())
                    .thermalInk(2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(group.title)
                .accessibilityValue(tr("占用 %@", usage) + " · " + tr("可清理") + " " + eligible)
                .accessibilityHint(tr("查看%@详情", group.title))
                .accessibilityIdentifier("category." + group.rawValue)
                .help(tr("查看%@详情", group.title))
                .printRow()
            }
        }
        .padding(.vertical, compact ? 5 : 2)
    }

    static func observed(_ row: CategoryUsage) -> String {
        if !row.partial { return ByteText.format(row.observed) }
        return row.observed > 0 ? "≥ " + ByteText.format(row.observed) : "—"
    }

    static func eligible(_ row: CategoryUsage, excluded: Bool) -> String {
        if excluded { return tr("已排除") }
        if row.incompleteSelection && row.cleanable == 0 { return "—" }
        if row.maintenance && row.cleanable == 0 && !row.incompleteSelection { return tr("可维护") }
        return ByteText.format(row.cleanable)
    }
}
