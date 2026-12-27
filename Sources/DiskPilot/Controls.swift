import DiskPilotCore
import SwiftUI

extension View {
    @ViewBuilder
    func primaryAction() -> some View {
        #if compiler(>=6.2) && canImport(SwiftUI, _version: 7.0)
        #if DISKPILOT_REQUIRE_LEGACY
        #error("Expected the legacy SDK branch")
        #endif
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.large)
        } else {
            buttonStyle(PilotActionStyle(primary: true))
        }
        #else
        #if DISKPILOT_REQUIRE_GLASS
        #error("The modern check requires Swift 6.2 and macOS SDK 26 or later")
        #endif
        buttonStyle(PilotActionStyle(primary: true))
        #endif
    }

    @ViewBuilder
    func secondaryAction() -> some View {
        #if compiler(>=6.2) && canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
        } else {
            buttonStyle(PilotActionStyle(primary: false))
        }
        #else
        buttonStyle(PilotActionStyle(primary: false))
        #endif
    }

    @ViewBuilder
    func iconAction() -> some View {
        #if compiler(>=6.2) && canImport(SwiftUI, _version: 7.0)
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            buttonStyle(PilotActionStyle(primary: false, compact: true))
        }
        #else
        buttonStyle(PilotActionStyle(primary: false, compact: true))
        #endif
    }
}

private struct PilotActionStyle: ButtonStyle {
    let primary: Bool
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled
        let depth: CGFloat = primary && enabled && !reduceMotion ? 1.5 : 0
        let color = primary ? Color(red: 0.02, green: 0.39, blue: 0.85) : Color.secondary.opacity(0.12)
        return configuration.label
            .font(.system(size: compact ? 15 : 14, weight: .medium))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .frame(width: compact ? 32 : nil, height: compact ? 32 : 40)
            .background(color.gradient, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.65 : 0.1), lineWidth: 1)
            }
            .contentShape(Capsule())
            .brightness(pressed ? -0.08 : 0)
            .offset(y: pressed ? depth : 0)
            .background {
                if primary {
                    Capsule().fill(color.opacity(0.95)).brightness(-0.24).offset(y: depth)
                }
            }
            .animation(depth > 0 ? .easeOut(duration: pressed ? 0.06 : 0.12) : nil, value: pressed)
            .opacity(enabled ? 1 : 0.5)
    }

}

extension CacheGroup {
    var shortTitle: String {
        switch self {
        case .apps: return tr("应用")
        case .development: return tr("开发")
        case .agents: return "AI"
        }
    }

    var symbol: String {
        switch self {
        case .apps: return "square.grid.2x2.fill"
        case .development: return "chevron.left.forwardslash.chevron.right"
        case .agents: return "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .apps: return .blue
        case .development: return .purple
        case .agents: return .orange
        }
    }

    var destination: Destination {
        switch self {
        case .apps: return .apps
        case .development: return .shared
        case .agents: return .agents
        }
    }
}

struct WorkStatus: View {
    @ObservedObject var model: AppModel
    var showBar = true

    var body: some View {
        if let scan = model.scanProgress {
            phase(model.isRefreshing ? tr("清理已结束，正在只读更新用量") : localizedDetail(scan.phase), completed: scan.completed, total: scan.total)
        } else if let clean = model.cleanProgress {
            let name = clean.currentStep.map { $0.owner + " · " + localizedDetail($0.name) }
            phase(name ?? localizedDetail(clean.phase), completed: clean.completed, total: clean.total)
        }
    }

    private func phase(_ title: String, completed: Int, total: Int) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer()
                if total > 0 { Text("\(completed) / \(total)").monospacedDigit().fixedSize() }
            }.font(.callout)
            if showBar {
                if model.preferences.theme == .thermal {
                    PrintedWorkBar(model: model)
                } else if total > 0 {
                    ProgressView(value: Double(completed), total: Double(total))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(total > 0 ? tr("共 %@ 项，已处理 %@ 项", total, completed) : tr("进行中"))
    }
}

struct LiveProgress: View {
    let progress: CleanProgress

    var body: some View {
        ForEach(progress.steps) { step in
            let active = step.id == progress.currentStep?.id
            let state = step.outcome.map { $0.label } ?? (active ? tr("处理中") : tr("等待中"))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol(step.outcome, active: active))
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(step.owner + " · " + localizedDetail(step.name))
                    if let reason = step.reason {
                        Text(localizedDetail(reason)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(state).fixedSize().fontWeight(active ? .semibold : .regular)
            }.accessibilityElement(children: .combine)
        }
    }

    private func symbol(_ outcome: CleanSourceOutcomeKind?, active: Bool) -> String {
        switch outcome {
        case .cleaned: return "checkmark.circle.fill"
        case .skipped: return "arrow.right.circle"
        case .error: return "exclamationmark.triangle"
        case nil: return active ? "arrow.triangle.2.circlepath" : "clock"
        }
    }
}
