import DiskPilotCore
import SwiftUI

/// Traverse the original width exactly once, including retained ranges.
enum Sweep {
    static let travel = 1.05
    static let duration = travel + 0.65

    static func fraction(at elapsed: Double) -> Double {
        (1 - cos(.pi * max(0, min(1, elapsed / travel)))) / 2
    }

    static func birth(at fraction: Double) -> Double {
        travel * acos(1 - 2 * min(1, max(0, fraction))) / .pi
    }

    static func removedWidth(start: Double, confirmed: Double, front: Double) -> Double {
        min(confirmed, max(0, front - start))
    }
}

struct CacheStrip: View {
    let estimate: Allocation
    var receiptDate: Date?
    var motion: Bool
    var theme: PilotPreferences.Theme = .classic
    var preview = false
    var open: ((Destination) -> Void)?

    @State private var hovered: CacheGroup?
    @State private var animating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var shouldMove: Bool {
        !reduceMotion && motion && (preview || estimate.removed > 0) && receiptDate != nil
    }

    private var delay: Double { ScatterSweep.delay(theme: theme, preview: preview) }
    private var duration: Double {
        delay + (theme == .classic ? Sweep.duration : ScatterSweep.duration)
    }

    static func showsTrack(total: Int64, removed: Int64, sweeping: Bool) -> Bool {
        total > 0 && (removed < total || sweeping)
    }

    var body: some View {
        let elapsed = receiptDate.map { Date().timeIntervalSince($0) } ?? duration
        let sweeping = shouldMove && (animating || elapsed < duration)
        if Self.showsTrack(total: estimate.total, removed: estimate.removed, sweeping: sweeping || preview) {
            track
        }
    }

    private var track: some View {
        GeometryReader { proxy in
            let total = max(1, Double(estimate.total))
            let width = max(0, proxy.size.width - (theme == .classic ? 0 : ScatterStrip.tail))
            ZStack(alignment: .leading) {
                if theme != .classic {
                    TimelineView(.animation(minimumInterval: 1.0 / 45, paused: !animating)) { clock in
                        let age = receiptDate.map { clock.date.timeIntervalSince($0) } ?? 0
                        ScatterStrip(values: estimate, thermal: theme == .thermal, hover: hovered,
                                     elapsed: age - delay, preview: preview, moving: animating && shouldMove)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.secondary.opacity(contrast == .increased ? 0.3 : 0.14))
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animating)) { clock in
                        let now = animating ? clock.date : Date()
                        let elapsed = receiptDate.map { now.timeIntervalSince($0) } ?? 0
                        let t = shouldMove ? max(0, elapsed) : 2
                        Canvas { context, size in
                            render(&context, width: size.width, duration: t)
                        }
                        .frame(height: 170)
                        .frame(height: 24)
                        .allowsHitTesting(false)
                    }
                }
                if let open, receiptDate == nil {
                    HStack(spacing: 0) {
                        ForEach(estimate.segments) { segment in
                            let label = "\(segment.group.title) \(ByteText.format(segment.bytes))"
                            Button { open(segment.group.destination) } label: {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(width: width * Double(segment.bytes) / total, height: 24)
                            .onHover { over in
                                if over { hovered = segment.group }
                                else if hovered == segment.group { hovered = nil }
                            }
                            .help(label)
                            .accessibilityLabel(label)
                            .accessibilityHint(tr("查看来源"))
                        }
                    }
                }
            }
        }
        // Canvas coordinates and the corresponding source hit areas share the same axis.
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: theme == .classic ? 24 : 34)
        .task(id: shouldMove ? receiptDate : nil) {
            guard shouldMove, let receiptDate else { animating = false; return }
            let remaining = min(duration, duration - Date().timeIntervalSince(receiptDate))
            guard remaining > 0 else { animating = false; return }
            animating = true
            defer { animating = false }
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        }
    }

    private func render(_ ctx: inout GraphicsContext, width: CGFloat, duration: Double) {
        guard estimate.total > 0 else { return }
        let total = Double(estimate.total)
        let front = width * Sweep.fraction(at: duration)
        let track = Path(roundedRect: CGRect(x: 0, y: 73, width: width, height: 24), cornerRadius: 7)
        var offset = 0.0
        for segment in estimate.segments {
            let start = width * offset / total
            offset += Double(segment.bytes)
            let end = width * offset / total
            let removed = width * Double(preview && animating ? segment.bytes : segment.removed) / total
            let left = start + Sweep.removedWidth(start: start, confirmed: removed, front: front)
            let gap = offset < total ? min(1.5, (end - start) / 5) : 0
            let color = segment.group.tint
            ctx.drawLayer { layer in
                layer.clip(to: track)
                let frame = CGRect(x: left, y: 73, width: max(0, end - left - gap), height: 24)
                layer.fill(Path(frame), with: .color(color.opacity(hovered == nil || hovered == segment.group ? 1 : 0.7)))
                if start < front && front < start + removed {
                    layer.addFilter(.blur(radius: 3))
                    layer.fill(Path(CGRect(x: left - 4, y: 73, width: 8, height: 24)), with: .color(.white))
                }
            }
            if removed > 0 && duration < Sweep.duration && width > 0 {
                particles(&ctx, width: width, from: start, distance: removed, time: duration, color: color)
            }
        }
    }

    private func particles(_ ctx: inout GraphicsContext, width: Double, from start: Double, distance: Double,
                           time: Double, color: Color) {
        let count = max(3, Int(distance * 0.8))
        for index in 0..<count {
            let f = Double(index) / Double(count)
            let age = time - Sweep.birth(at: (start + distance * f) / width)
            let seed = Double(index) * 2.39996
            let life = 0.48 + 0.14 * sin(seed)
            guard age > 0, age < life else { continue }
            let x = start + distance * f + (48 * cos(seed) - 12) * age
            let y = 85 - (117 + 51 * sin(seed * 5)) * age + 104 * age * age
            let alpha = 1 - age / life
            let diameter = (4.1 + 2.2 * sin(seed * 3)) * alpha
            let rect = CGRect(x: x, y: y, width: diameter, height: diameter)
            ctx.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
            if index.isMultiple(of: 13) {
                let center = CGPoint(x: rect.midX, y: rect.midY)
                var flare = Path()
                for corner in 0..<8 {
                    let radius = diameter * (corner.isMultiple(of: 2) ? 1.35 : 0.34)
                    let angle = Double(corner) * .pi / 4 + age * 1.2
                    let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                    if corner == 0 { flare.move(to: point) } else { flare.addLine(to: point) }
                }
                flare.closeSubpath()
                ctx.fill(flare, with: .color(color.opacity(alpha)))
            }
        }
    }
}
