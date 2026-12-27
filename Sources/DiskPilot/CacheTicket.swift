import DiskPilotCore
import SwiftUI

/// The rail and layout remain fixed while paper advances through the slot.
struct CacheTicket<Content: View>: View {
    let content: Content
    let thermal: Bool
    let light: PrinterLight
    let event: PrintEvent
    let motion: Bool
    let tearing: Bool
    let compact: Bool
    let appearance: PilotPreferences.PrinterAppearance
    @State private var stops: [Double] = []
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var start: Date?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    init(thermal: Bool = false, light: PrinterLight = .ready, event: PrintEvent = .idle,
         motion: Bool = true, tearing: Bool = false, compact: Bool = false,
         appearance: PilotPreferences.PrinterAppearance = .system,
         @ViewBuilder content: () -> Content) {
        self.thermal = thermal
        self.appearance = appearance
        self.light = light
        self.event = event
        self.motion = motion
        self.tearing = tearing
        self.compact = compact
        self.content = content()
    }

    private var moving: Bool { thermal && motion && !reduce }

    private var feeding: Bool { start != nil && moving && !tearing }

    var body: some View {
        let mouth: CGFloat = thermal ? 25 : 15
        ZStack(alignment: .top) {
            if thermal {
                PrinterHead(light: feeding && light == .ready ? .working : light, motion: moving)
                    .environment(\.colorScheme, appearance.resolved(for: scheme))
            } else { rail }
            TimelineView(.animation(minimumInterval: 1.0 / 45, paused: !feeding)) { clock in
                let feed = feeding ? start.map {
                    event.feed(at: clock.date.timeIntervalSince($0), stops: stops)
                } ?? 1 : 1
                content
                    .foregroundStyle(Color(red: 0.10, green: 0.12, blue: 0.16))
                    .environment(\.colorScheme, .light)
                    .padding(.horizontal, compact ? 9 : 16)
                    .padding(.top, compact ? 9 : 15)
                    .padding(.bottom, compact ? 8 : 12)
                    .environment(\.impression, thermal && contrast != .increased && !opaque ? event.impression : nil)
                    .background {
                        paper
                        GeometryReader { proxy in
                            Color.clear.preference(key: PrintMeasurements.self, value: [-proxy.size.height])
                        }
                    }
                    .coordinateSpace(name: "receiptPaper")
                    .onPreferenceChange(PrintMeasurements.self) { measurements in
                        let positions = PrintEvent.stops(measurements)
                        if positions != stops { stops = positions }
                    }
                    .modifier(PaperTravel(fraction: feed))
                    .modifier(TearOff(amount: tearing && moving ? 1 : 0))
                    .animation(.easeIn(duration: TearOff.duration), value: tearing)
                    .padding(.horizontal, compact ? 9 : 16)
                    .mask { Rectangle().padding(.bottom, -12) }
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.black.opacity(0.30), .black.opacity(0.055), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: thermal ? 6 : 11).padding(.horizontal, compact ? 9 : 16).allowsHitTesting(false)
                            .opacity(tearing && moving ? 0 : 1)
                    }
            }.padding(.top, mouth)
        }
        .onAppear {
            if moving && event == .started { start = Date() }
        }
        .onChange(of: event) { next in
            start = moving && next != .idle ? Date() : nil
        }
        .onChange(of: moving) { if !$0 { start = nil } }
        .onDisappear { start = nil }
        .task(id: start) {
            guard start != nil else { return }
            try? await Task.sleep(nanoseconds: UInt64(event.duration * 1_000_000_000))
            if !Task.isCancelled { start = nil }
        }
    }

    private var rail: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LinearGradient(stops: [
                    .init(color: Color(white: 0.99), location: 0),
                    .init(color: Color(white: 0.89), location: 0.18),
                    .init(color: Color(white: 0.80), location: 0.49),
                    .init(color: Color(white: 0.95), location: 0.73),
                    .init(color: Color(white: 0.61), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LinearGradient(stops: [
                            .init(color: .black.opacity(0.26), location: 0),
                            .init(color: .white.opacity(0.55), location: 0.026),
                            .init(color: .clear, location: 0.19),
                            .init(color: .white.opacity(0.22), location: 0.79),
                            .init(color: .clear, location: 0.94),
                            .init(color: .white.opacity(0.54), location: 0.98),
                            .init(color: .black.opacity(0.27), location: 1)
                        ], startPoint: .leading, endPoint: .trailing))
                }
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.black.opacity(0.13), lineWidth: 0.7) }
            Capsule().fill(Color(white: 0.12))
                .overlay { Capsule().strokeBorder(.black.opacity(0.6), lineWidth: 1) }
                .frame(height: 8)
                .shadow(color: .white.opacity(0.88), radius: 0.6, y: 1)
                .padding(.horizontal, 10)
                .padding(.top, 11)
        }
        .frame(height: 27)
        .brightness(scheme == .dark ? -0.19 : 0)
        .shadow(color: .black.opacity(0.16), radius: 2, y: 2)
        .accessibilityHidden(true)
    }

    private var paper: some View {
        let plain = opaque || contrast == .increased
        let top = thermal ? Color(red: 0.985, green: 0.972, blue: 0.942) : scheme == .dark ? Color(red: 0.92, green: 0.91, blue: 0.88) : Color.white
        let bottom = thermal ? Color(red: 0.967, green: 0.948, blue: 0.903) : scheme == .dark ? Color(red: 0.89, green: 0.88, blue: 0.85) :
            Color(red: 0.998, green: 0.986, blue: 0.959)
        return TicketEdge()
            .fill(LinearGradient(colors: plain ? [.white, .white] : [top, bottom],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                if thermal && !plain {
                    PaperStock().clipShape(TicketEdge())
                }
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.26 : 0.15), radius: 4, y: 3)
            .shadow(color: .black.opacity(0.12), radius: 0.8, y: 1)
            .accessibilityHidden(true)
    }
}

private struct PaperTravel: GeometryEffect {
    var fraction: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: (fraction - 1) * size.height))
    }
}

struct TearOff: AnimatableModifier {
    static let duration = 0.54
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View {
        let fall = max(0, (amount - 0.22) / 0.78)
        content
            .mask {
                if amount > 0 {
                    TicketEdge().rotation(.degrees(180))
                } else {
                    Rectangle()
                }
            }
            .scaleEffect(x: 1 - 0.04 * fall, y: 1 - 0.32 * fall, anchor: .top)
            .rotation3DEffect(.degrees(15 * sin(Double(amount) * .pi)), axis: (x: 1, y: 0.12, z: 0),
                              anchor: .top, perspective: 0.55)
            .rotationEffect(.degrees(Double(4 * min(1, amount * 4) + 8 * fall)), anchor: .topLeading)
            .offset(x: -8 * amount, y: 5 * amount + 144 * fall * fall)
            .opacity(1 - min(1, Double(fall) * 1.2))
    }
}

private struct TicketEdge: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: rect.maxX, y: 0))
        let teeth = max(1, Int((rect.width / 9).rounded()))
        let pitch = rect.width / CGFloat(teeth)
        for i in (0..<teeth).reversed() {
            path.addLine(to: CGPoint(x: CGFloat(i + 1) * pitch, y: rect.height - 4))
            path.addLine(to: CGPoint(x: (CGFloat(i) + 0.5) * pitch, y: rect.height))
        }
        path.addLine(to: CGPoint(x: 0, y: rect.height - 4))
        path.closeSubpath()
        return path
    }
}

struct TicketDivider: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: rect.width, y: 0))
        return path
    }
}

extension PilotPreferences.PrinterAppearance {
    func resolved(for system: ColorScheme) -> ColorScheme {
        switch self {
        case .system: return system
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// The paper texture moves with the sheet, never with the print clock.
private struct PaperStock: View {
    var body: some View {
        ZStack {
            if let grain = ThermalInk.texture {
                Image(decorative: grain, scale: 2)
                    .resizable(resizingMode: .tile)
                    .interpolation(.none)
                    .blendMode(.multiply).opacity(0.075)
            }
            Canvas { ctx, size in
                var fibers = Path()
                var ridges = Path()
                for i in 0..<520 {
                    let x = (Double(i) * 0.61803399).truncatingRemainder(dividingBy: 1) * size.width
                    let y = (Double(i) * 0.41421356).truncatingRemainder(dividingBy: 1) * size.height
                    let angle = Double(i) * 1.739
                    fibers.move(to: CGPoint(x: x, y: y))
                    fibers.addLine(to: CGPoint(x: x + 2.8 + 2 * cos(angle), y: y + 1.8 * sin(angle)))
                }
                for y in stride(from: 1.0, to: size.height, by: 2.5) {
                    ridges.move(to: CGPoint(x: 0, y: y))
                    ridges.addLine(to: CGPoint(x: size.width, y: y))
                }
                ctx.stroke(fibers, with: .color(.brown.opacity(0.15)), lineWidth: 0.43)
                ctx.stroke(ridges, with: .color(.brown.opacity(0.075)), lineWidth: 0.45)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
