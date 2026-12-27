import DiskPilotCore
import SwiftUI

/// A readout of confirmed work. Empty space is a dot screen, never a
/// time-based prediction. The paper feed drives only the test-print sample.
struct ThermalBar: View {
    let fraction: Double?
    let motion: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static func fraction(completed: Int, total: Int) -> Double? {
        guard total > 0 else { return nil }
        return Double(min(total, max(0, completed))) / Double(total)
    }

    var body: some View {
        Group {
            if let fraction {
                PrintedTrack(fill: fraction, highContrast: contrast == .increased)
                    .animation(motion && !reduceMotion && fraction > 0 ? .linear(duration: 0.24) : nil,
                               value: fraction)
            } else {
                PrintedTrack(fill: 0, highContrast: contrast == .increased, unknown: true)
            }
        }
        .frame(height: 16)
        .thermalInk(6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PrintedTrack: View, Animatable {
    var fill: Double
    let highContrast: Bool
    var unknown = false

    var animatableData: Double {
        get { fill }
        set { fill = newValue }
    }

    var body: some View {
        Canvas { context, size in
            guard size.width > 18 else { return }
            var brackets = Path()
            for edge in [CGFloat(0), size.width - 1.5] {
                let lip = edge == 0 ? 4.5 : -3
                brackets.addRect(CGRect(x: edge, y: 0, width: 1.5, height: 16))
                for y in [0.0, 14.5] {
                    brackets.addRect(CGRect(x: edge + min(0, lip), y: y, width: 4.5, height: 1.5))
                }
            }
            context.fill(brackets, with: .foreground)
            let length = size.width - 16
            let cells = max(1, Int(length / 8))
            let pitch = length / CGFloat(cells)
            let dots = highContrast ? 0.64 : 0.42
            var guide = Path()
            var ink = Path()
            for index in 0..<cells {
                let x = 8 + CGFloat(index) * pitch
                let width = pitch - 1.5
                if unknown {
                    guide.addRect(CGRect(x: x, y: 7.0, width: width * 0.68, height: 2))
                    continue
                }
                let part = max(0, min(1, fill * Double(cells) - Double(index)))
                let marked = floor(part * width * 2) / 2
                if marked > 0 {
                    ink.addRect(CGRect(x: x, y: 1.5, width: marked, height: 13))
                }
                for dx in stride(from: 0.5, to: width - 0.5, by: 2.5) where dx >= marked {
                    for dy in stride(from: 2.5, through: 12.5, by: 2.5) {
                        guide.addRect(CGRect(x: x + dx, y: dy, width: 1, height: 1))
                    }
                }
            }
            var background = context
            background.opacity = dots
            background.fill(guide, with: .foreground)
            context.fill(ink, with: .foreground)
        }
    }
}

struct PrintedWorkBar: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let scan = model.scanProgress
        let completed = scan?.completed ?? model.cleanProgress?.completed ?? 0
        let total = scan?.total ?? model.cleanProgress?.total ?? 0
        ThermalBar(fraction: ThermalBar.fraction(completed: completed, total: total),
                   motion: model.preferences.showParticles)
            .id(scan == nil)
    }
}

enum PrintedPattern {
    static func fill(_ context: inout GraphicsContext, group: CacheGroup, rect: CGRect,
                     color: Color, highContrast: Bool) {
        context.clip(to: Path(rect))
        var pattern = Path()
        switch group {
        case .apps:
            pattern.addRect(rect)
        case .development:
            for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: 4.0) {
                pattern.move(to: CGPoint(x: x, y: rect.maxY))
                pattern.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            }
            pattern = pattern.strokedPath(StrokeStyle(lineWidth: highContrast ? 2 : 1.65))
        case .agents:
            let dot: CGFloat = highContrast ? 2.2 : 1.8
            for row in 0..<5 {
                let offset: CGFloat = row.isMultiple(of: 2) ? 0 : 1.5
                for x in stride(from: rect.minX + offset, to: rect.maxX, by: 3.0) {
                    pattern.addRect(CGRect(x: x, y: rect.minY + CGFloat(row) * 2.5, width: dot, height: dot))
                }
            }
        }
        context.fill(pattern, with: .color(color))
    }
}
