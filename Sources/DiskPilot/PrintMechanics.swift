import SwiftUI

enum PrintEvent: Equatable {
    case idle, started, line(Int), receipt(UUID), test(UUID)

    var duration: Double {
        switch self {
        case .idle: return 0
        case .line: return 0.48
        case .started: return 1.36
        case .receipt: return 2.95
        case .test: return 3.60
        }
    }

    var impression: Int {
        switch self {
        case .test(let id), .receipt(let id): return Int(id.uuid.0) * 256 + Int(id.uuid.1)
        default: return 7
        }
    }

    /// The free edge comes through the slot first. Each stop lies in the
    /// whitespace above a real row, measured from the bottom of the sheet.
    static func stops(_ measurements: [CGFloat]) -> [Double] {
        guard let minimum = measurements.min(), minimum < 0 else { return [] }
        let height = -minimum
        let positions = measurements.filter { $0 >= 0 }.map { 1 - max(0, $0 - 3) / height }.sorted()
        var steps = [0.0]
        for position in positions where position > (steps.last ?? 0) + 0.035 && position < 0.96 {
            steps.append(position)
        }
        steps.append(1)
        return steps.count > 2 ? steps : []
    }

    func feed(at elapsed: Double, stops: [Double] = []) -> CGFloat {
        guard duration > 0 else { return 1 }
        // During a run, advance the lines within the roll, never retract the paper.
        if case .line = self { return 1 }
        let t = min(1, max(0, elapsed / duration))
        let positions = stops.count > 2 ? stops : [0, 0.22, 0.43, 0.64, 0.90, 1]
        let count = positions.count - 1
        let phase = min(1, max(0, (t - 0.05) / 0.94)) * Double(count)
        let index = min(count - 1, Int(phase))
        let distance = positions[index + 1] - positions[index]
        let run = min(1, (phase - Double(index)) / (index.isMultiple(of: 2) ? 0.72 : 0.81))
        let ticks = max(4, (distance * 96).rounded())
        let tick = run * ticks
        let push = min(1, (tick - floor(tick)) / 0.6)
        let advance = (floor(tick) + push * push * (3 - 2 * push)) / ticks
        return positions[index] + distance * advance
    }
}

struct PrintMeasurements: PreferenceKey {
    static var defaultValue: [CGFloat] { [] }
    static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) {
        value.append(contentsOf: nextValue())
    }
}

private struct ImpressionKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    var impression: Int? {
        get { self[ImpressionKey.self] }
        set { self[ImpressionKey.self] = newValue }
    }
}

extension View {
    func printRow() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: PrintMeasurements.self,
                                       value: [proxy.frame(in: .named("receiptPaper")).minY])
            }
        }
    }

    func thermalInk(_ line: Int) -> some View {
        modifier(InkMask(line: line))
    }
}

/// One stationary 2x alpha texture. Each receipt samples a different part;
/// motion never regenerates noise or changes the text given to VoiceOver.
enum ThermalInk {
    static let width = 960
    static let height = 448
    static let texture: CGImage? = {
        var pixels = [UInt8](repeating: 255, count: width * height)
        var state: UInt32 = 78251
        func roll(_ range: Int) -> Int {
            state = state &* 1664525 &+ 1013904223
            return Int(state >> 8) % range
        }
        // Weak heaters form narrow vertical tracks. Uneven contact leaves
        // occasional interrupted horizontal streaks and isolated light dots.
        let columns = (0..<width).map { x in
            Int(12 + 10 * sin(Double(x) / 56)) + (roll(67) == 0 ? 96 : 0)
        }
        for y in 0..<height {
            let streak = roll(5) == 0 ? roll(width) : -240
            let length = 30 + roll(175)
            for x in 0..<width {
                let gap = (streak..<(streak + length)).contains(x) ? 105 + roll(105) : 0
                let speck = roll(30) == 0 ? 90 + roll(110) : roll(21)
                pixels[y * width + x] = UInt8(max(27, 255 - columns[x] - gap - speck))
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}

private struct InkMask: ViewModifier {
    let line: Int
    @Environment(\.impression) private var seed

    func body(content: Content) -> some View {
        if let seed, let image = ThermalInk.texture {
            content.mask {
                GeometryReader { _ in
                    Image(decorative: image, scale: 2)
                        .interpolation(.none)
                        .offset(x: -CGFloat(seed % 96), y: -CGFloat((seed + line * 31) % 130))
                        .luminanceToAlpha()
                }
            }
        } else { content }
    }
}
