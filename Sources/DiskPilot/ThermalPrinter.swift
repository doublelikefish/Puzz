import DiskPilotCore
import SwiftUI

extension AppModel {
    var printEvent: PrintEvent {
        if let receipt = receipt { return .receipt(receipt.id) }
        guard isCleaning else { return .idle }
        guard let count = cleanProgress?.completed, count > 0 else { return .started }
        return .line(count)
    }

    var printerLight: PrinterLight {
        if let receipt = receipt { return .status(for: receipt.result) }
        if isScanning || surveying { return .checking }
        if isCleaning { return .working }
        return verificationIssue == nil || verifiedSelection != nil ? .ready : .warning
    }
}

enum PrinterLight {
    case checking, working, ready, warning

    func intensity(at elapsed: Double, moving: Bool) -> Double {
        guard moving else { return self == .ready ? 0.54 : 0.96 }
        switch self {
        case .checking: return 0.59 + 0.33 * sin(elapsed * .pi)
        case .working: return 0.33 + 0.65 * pow(0.5 + 0.5 * cos(elapsed * .pi * 3.1), 1.7)
        case .ready: return 0.54 + 0.45 * max(0, 1 - elapsed / 0.8)
        case .warning:
            guard elapsed < 1 else { return 0.8 }
            return 0.5 + 0.46 * cos(elapsed * .pi * 4)
        }
    }

    var color: Color {
        switch self {
        case .working, .checking: return Color(red: 0.05, green: 0.53, blue: 1)
        case .ready: return Color(red: 0.04, green: 0.80, blue: 0.43)
        case .warning: return Color(red: 1, green: 0.22, blue: 0.18)
        }
    }

    static func status(for result: CleanResult) -> Self {
        switch result.outcome {
        case .failed, .completedWithErrors, .rejectedInvalidScope, .rejectedStaleScan: return .warning
        case .completed, .noSafeCandidates, .rejectedBusy: return .ready
        }
    }
}

struct PrinterHead: View {
    let light: PrinterLight
    let motion: Bool
    @State private var since: Date?
    @State private var lit = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let surface = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !lit || !motion)) { clock in
                    let elapsed = since.map { max(0, clock.date.timeIntervalSince($0)) } ?? 2
                    lens(power: light.intensity(at: elapsed, moving: motion && lit))
                }
                .task(id: motion ? light : nil) {
                    guard motion else { lit = false; return }
                    since = Date()
                    lit = true
                    if light == .ready || light == .warning {
                        try? await Task.sleep(nanoseconds: 1_050_000_000)
                        if !Task.isCancelled { lit = false }
                    }
                }
                .onDisappear { lit = false }
                Spacer()
                HStack(spacing: 2) {
                    ForEach(0..<11, id: \.self) { _ in
                        Capsule().fill(.black.opacity(dark ? 0.63 : 0.34)).frame(width: 1.5, height: 6)
                            .shadow(color: .white.opacity(dark ? 0.14 : 0.60), radius: 0.35, x: 0.5, y: 0.75)
                    }
                }
            }.padding(.horizontal, 16)
            Capsule()
                .fill(LinearGradient(colors: [.black, Color(white: 0.23), .black],
                                     startPoint: .top, endPoint: .bottom))
                .frame(height: 8).padding(.horizontal, 10)
                .shadow(color: .white.opacity(dark ? 0.16 : 0.78), radius: 0.5, y: 1)
        }
        .padding(.top, 8).padding(.bottom, 9)
        .background {
            surface.fill(LinearGradient(colors: dark
                ? [Color(white: 0.33), Color(white: 0.27), Color(white: 0.21)]
                : [Color(white: 0.96), Color(white: 0.89), Color(white: 0.81)],
                startPoint: .top, endPoint: .bottom))
                .overlay(surface.strokeBorder(.white.opacity(dark ? 0.13 : 0.5), lineWidth: 1).padding(1))
                .overlay(surface.strokeBorder(.black.opacity(0.24), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.20), radius: 2, y: 2)
        }
        .accessibilityHidden(true)
    }

    private func lens(power: Double) -> some View {
        let tint = light.color
        let glow = !opaque && contrast != .increased
        return Circle()
            .fill(LinearGradient(colors: [.black.opacity(0.90), .white.opacity(0.9)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: 9, height: 9)
            .overlay {
                Circle().fill(Color(white: 0.13)).padding(1)
                Circle().fill(RadialGradient(colors: [.white, tint, tint, tint.opacity(0.28)],
                                             center: .center, startRadius: 0, endRadius: 4.1))
                    .padding(1).opacity(power)
                    .shadow(color: glow ? tint.opacity(power) : .clear, radius: 4 * power)
                Ellipse().fill(.white.opacity(0.66)).frame(width: 3, height: 1.4).offset(x: -0.7, y: -1.8)
            }
    }
}

/// A local sample, intentionally without an AppModel, engine or action plan.
struct ThemePreview: View {
    let theme: PilotPreferences.Theme
    let appearance: PilotPreferences.PrinterAppearance
    let previewID: UUID?
    let motion: Bool
    var compact = false
    @State private var started: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var thermal: Bool { theme == .thermal }
    private var moving: Bool { motion && !reduceMotion }

    var body: some View {
        Group {
            if theme == .scatter {
                content.padding(.horizontal, 8)
            } else {
                CacheTicket(thermal: thermal, light: started == nil ? .ready : .working,
                            event: previewID.map { .test($0) } ?? .idle, motion: moving,
                            compact: compact, appearance: appearance) {
                    content
                }
            }
        }
        .accessibilityIdentifier("theme.preview")
        .accessibilityHint(tr("预览主题动画，不会扫描或清理文件"))
        .onChange(of: previewID) { id in started = id != nil ? Date() : nil }
        .onChange(of: moving) { if !$0 { started = nil } }
        .onDisappear { started = nil }
        .task(id: started) {
            guard started != nil, let previewID else { return }
            let sweep = ScatterSweep.delay(theme: theme, preview: true) + ScatterSweep.duration
            let duration = !moving ? 1.2 : theme == .classic ? Sweep.duration :
                (thermal ? max(sweep, PrintEvent.test(previewID).duration) : sweep)
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if !Task.isCancelled { started = nil }
        }
    }

    private var content: some View {
        VStack(spacing: 4) {
            HStack {
                Text(started != nil && !moving ? tr("预览完成") : tr("示例数据")).font(.callout)
                    .lineLimit(1).minimumScaleFactor(0.78).thermalInk(0)
                Spacer()
                Text(ByteText.format(Allocation.sample.total)).font(.headline).monospacedDigit().fixedSize()
            }.printRow()
            CacheStrip(estimate: .sample, receiptDate: started, motion: moving, theme: theme, preview: true)
                .printRow()
            if thermal {
                TicketDivider().stroke(style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                    .frame(height: 1).thermalInk(5)
            }
            CategorySummary(values: .sample, theme: theme, compact: compact)
        }
    }
}

struct PrintedProgress: View {
    @Environment(\.layoutDirection) private var direction
    let progress: CleanProgress
    let motion: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    static func visibleRows(_ progress: CleanProgress) -> [CleanupStep] {
        Array(progress.steps.prefix(progress.completed + 1).suffix(2).reversed())
    }

    var body: some View {
        VStack(spacing: 4) {
            VStack(spacing: 0) {
                ForEach(Self.visibleRows(progress)) { step in
                    HStack(spacing: 6) {
                        CategoryMark(group: step.group, printed: true)
                        Text(step.owner).thermalInk(4).lineLimit(1).truncationMode(.middle)
                            .help(localizedDetail(step.name))
                        Spacer(minLength: 2)
                        Text(step.outcome?.label ?? tr("处理中")).fixedSize()
                    }
                    .font(.system(.callout, design: direction == .rightToLeft ? .default : .monospaced))
                    .frame(height: 19).printRow()
                    .transition(.asymmetric(insertion: .move(edge: .top), removal: .move(edge: .bottom)))
                }
            }
            .frame(height: 38, alignment: .top).clipped()
            .animation(motion && !reduce ? .easeInOut(duration: PrintEvent.line(0).duration) : nil, value: progress.completed)
            HStack(alignment: .firstTextBaseline) {
                Text(progress.completed == progress.total ? tr("正在核对结果") : tr("清理进度"))
                    .font(.callout)
                Spacer()
                if let percent = progress.percentage {
                    Text((Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))))
                        .font(.system(size: 27, weight: .bold, design: .rounded)).monospacedDigit()
                }
            }
        }
    }
}
