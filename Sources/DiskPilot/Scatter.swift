import DiskPilotCore
import SwiftUI

/// Display values only. The example has no source IDs, file paths or scan evidence.
struct Allocation {
    struct Part: Identifiable {
        let group: CacheGroup
        let bytes: Int64
        let removed: Int64
        var id: CacheGroup { group }
    }

    let segments: [Part]
    var total: Int64 { segments.reduce(0) { $0 + $1.bytes } }
    var removed: Int64 { segments.reduce(0) { $0 + $1.removed } }

    init(_ estimate: CleanupEstimate) {
        segments = estimate.segments.map { Part(group: $0.group, bytes: $0.bytes, removed: $0.removed) }
    }

    private init(sample: [Int64]) {
        segments = zip(CacheGroup.allCases, sample).map { Part(group: $0, bytes: $1, removed: 0) }
    }

    static let sample = Allocation(sample: [1_600_000_000, 1_000_000_000, 600_000_000])

    func bytes(_ group: CacheGroup) -> Int64 {
        segments.first { $0.group == group }?.bytes ?? 0
    }
}

struct FourPointStar: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        for (a, b) in [(CGFloat(0), CGFloat(-1)), (1, 0), (0, 1), (-1, 0)] {
            path.addCurve(to: CGPoint(x: c.x - b * r, y: c.y + a * r),
                          control1: CGPoint(x: c.x + (a * 0.25 - b * 0.13) * r,
                                            y: c.y + (b * 0.25 + a * 0.13) * r),
                          control2: CGPoint(x: c.x + (a * 0.13 - b * 0.25) * r,
                                            y: c.y + (b * 0.13 + a * 0.25) * r))
        }
        return path
    }
}

struct CategoryMark: View {
    let group: CacheGroup
    let printed: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(printed ? Color(white: 0.17) : group.tint)
            if group == .agents {
                FourPointStar().fill(.white).frame(width: 13, height: 13)
            } else {
                Image(systemName: group.symbol)
                    .resizable().scaledToFit().fontWeight(.bold)
                    .frame(width: group == .apps ? 10 : 14, height: 11)
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 17, height: 17)
        .accessibilityHidden(true)
    }
}

/// All layouts use the same source totals, category links and optical icon bounds.
struct CategorySummary: View {
    @Environment(\.layoutDirection) private var direction
    let values: Allocation
    let theme: PilotPreferences.Theme
    var compact = false
    var held: CacheReview?
    var unknown: Set<CacheGroup> = []
    var maintenance = false
    var excluded: Set<CacheGroup> = []
    var open: ((Destination) -> Void)?

    private func amount(_ group: CacheGroup) -> String {
        if excluded.contains(group) { return tr("已排除") }
        if let held, let hold = held.primaryHold(for: group) {
            switch hold {
            case .ownerRunning: return tr("应用运行中")
            case .openFile: return tr("占用中")
            default: return hold.title
            }
        }
        if unknown.contains(group) {
            return values.bytes(group) > 0 ? "≥ " + ByteText.format(values.bytes(group)) : "—"
        }
        if group == .development && maintenance && values.bytes(group) == 0 { return tr("可维护") }
        return ByteText.format(values.bytes(group))
    }

    @ViewBuilder private func entry(_ group: CacheGroup) -> some View {
        if let open {
            Button { open(group.destination) } label: { label(group).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(group.title)
                .accessibilityValue(amount(group))
                .accessibilityHint(tr("查看%@详情", group.title))
                .accessibilityIdentifier("category." + group.rawValue)
                .help(group.title + " · " + amount(group))
        } else { label(group).accessibilityElement(children: .combine) }
    }

    @ViewBuilder private func label(_ group: CacheGroup) -> some View {
        if theme == .thermal {
            HStack(spacing: compact ? 4 : 7) {
                CategoryMark(group: group, printed: true).thermalInk(7)
                Text(group.title).lineLimit(1).minimumScaleFactor(0.82).thermalInk(2)
                TicketDivider().stroke(style: StrokeStyle(lineWidth: 0.8, dash: [1, 3]))
                    .frame(minWidth: 6, maxHeight: 1).layoutPriority(-1)
                    .opacity(0.47).accessibilityHidden(true)
                Text(amount(group)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
            }
            .font(.system(.callout, design: direction == .rightToLeft ? .default : .monospaced))
            .frame(minHeight: 21)
        } else {
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    CategoryMark(group: group, printed: false)
                    ViewThatFits(in: .horizontal) {
                        if !compact { Text(group.title).fixedSize() }
                        Text(group.shortTitle).lineLimit(1).minimumScaleFactor(0.78)
                    }
                    .font(theme == .classic ? .caption : .callout)
                }
                if theme == .scatter || held != nil {
                    Text(amount(group)).monospacedDigit().fontWeight(.semibold)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
            }.frame(maxWidth: .infinity, minHeight: theme == .classic && held == nil ? 30 : 44)
        }
    }

    var body: some View {
        if theme == .thermal {
            VStack(spacing: 4) {
                ForEach(CacheGroup.allCases) { group in entry(group).printRow() }
            }.padding(.vertical, compact ? 4 : 9)
        } else {
            HStack(spacing: 0) {
                ForEach(CacheGroup.allCases) { group in
                    if theme == .scatter && group != .apps { Divider().frame(height: 30) }
                    entry(group)
                }
            }
        }
    }
}

enum ScatterSweep {
    static let travel = 1.55
    static let flight = 0.58
    static let duration = travel + flight

    // The paper feeds from its free edge. Wait until the ink band has cleared
    // the slot before lifting its dots. This never delays the underlying work.
    static func delay(theme: PilotPreferences.Theme, preview: Bool) -> Double {
        theme == .thermal ? (preview ? 2.5 : 1.65) : 0
    }

    static func progress(_ time: Double) -> Double {
        let t = min(1, max(0, time / travel))
        return t * t * (3 - 2 * t)
    }

    static func erased(_ segment: Allocation.Part, progress: Double, preview: Bool) -> Double {
        let bytes = preview ? segment.bytes : segment.removed
        return min(1, max(0, progress)) * Double(bytes)
    }
}

/// Draw a short trail only from measured removals, or from the isolated demo.
/// Unremoved bytes stay in their original positions on the original scale.
struct ScatterStrip: View {
    let values: Allocation
    let thermal: Bool
    let hover: CacheGroup?
    let elapsed: Double
    let preview: Bool
    let moving: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    static let tail: CGFloat = 44

    var body: some View {
        Canvas { context, size in
            guard values.total > 0, size.width > Self.tail else { return }
            let barWidth = size.width - Self.tail
            let scale = barWidth / CGFloat(values.total)
            let y: CGFloat = 22
            let target = CGPoint(x: size.width - 9, y: 10)
            var left: CGFloat = 0
            let time = moving ? elapsed : (preview ? 0 : ScatterSweep.duration)
            let progress = ScatterSweep.progress(time)
            for part in values.segments {
                let width = CGFloat(part.bytes) * scale
                let color = thermal ? Color(white: 0.15) : part.group.tint
                let erased = ScatterSweep.erased(part, progress: progress, preview: preview) * scale
                let gap = min(width / 5, 1.6)
                let range = CGRect(x: left + erased + gap, y: y - 6,
                                   width: max(0, width - erased - 2 * gap), height: 12)
                if range.width > 0 {
                    context.drawLayer { layer in
                        layer.opacity = hover == nil || hover == part.group ? 1 : 0.6
                        if thermal {
                            PrintedPattern.fill(&layer, group: part.group, rect: range, color: color,
                                                highContrast: contrast == .increased)
                        } else {
                            layer.fill(Path(roundedRect: range, cornerRadius: min(4, range.width / 2)),
                                       with: .color(color))
                        }
                    }
                }
                if moving && time >= 0 {
                    let distance = ScatterSweep.erased(part, progress: 1, preview: preview) * scale
                    if distance > 0 {
                        fly(&context, from: left, distance: distance, y: y, to: target, time: time, color: color)
                    }
                }
                left += width
            }
            guard preview || moving || values.removed == 0 else { return }
            let trailGroup = values.segments.last { preview || !moving || $0.removed > 0 }?.group ?? .agents
            let ink = thermal ? Color(white: 0.15) : trailGroup.tint
            let pulse = moving && time >= 0 ? sin(.pi * min(1, time / ScatterSweep.duration)) : 0
            if !moving || time < 0 {
                for (i, r) in [8.0, 5.6, 3.6].enumerated() {
                    let center = CGPoint(x: barWidth + [5.0, 16.0, 24.5][i], y: [22.0, 20.0, 15.0][i])
                    pixel(&context, at: center, size: r, angle: Double(i) * 0.23 - 0.1, color: ink)
                }
            }
            let star = 15.0 + 3.0 * pulse
            context.fill(FourPointStar().path(in: CGRect(x: target.x - star / 2, y: target.y - star / 2,
                                                         width: star, height: star)), with: .color(ink))
        }.frame(height: 34).thermalInk(6).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func pixel(_ ctx: inout GraphicsContext, at point: CGPoint, size: Double,
                       angle: Double, color: Color) {
        var pen = ctx
        pen.translateBy(x: point.x, y: point.y)
        pen.rotate(by: .radians(angle))
        let box = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
        pen.fill(Path(roundedRect: box, cornerRadius: size * 0.23), with: .color(color))
    }

    private func fly(_ ctx: inout GraphicsContext, from start: CGFloat, distance: CGFloat,
                     y: CGFloat, to target: CGPoint, time: Double, color: Color) {
        let count = max(1, Int(distance / 8))
        for i in 0..<count {
            let birth = Double(i) / Double(count) * ScatterSweep.travel
            let age = (time - birth) / ScatterSweep.flight
            guard age > 0, age < 1 else { continue }
            let x0 = start + distance * ScatterSweep.progress(birth)
            let x = x0 + (target.x - x0) * age * age
            let dy = (7 + 4 * sin(Double(i) * 2.4)) * sin(.pi * age)
            let center = CGPoint(x: x, y: y + (target.y - y) * age - dy)
            pixel(&ctx, at: center, size: 7.5 * (1 - age) + 1.4, angle: age * 2.7, color: color)
        }
    }
}
