import AppKit
import SwiftUI

/// A small, open terminal frame leaves room for the four points at menu scale.
enum PuzzMark {
    static func menuImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let frame = NSBezierPath()
            frame.move(to: NSPoint(x: 11, y: 3))
            frame.line(to: NSPoint(x: 4, y: 3))
            frame.curve(to: NSPoint(x: 1.5, y: 5.5), controlPoint1: NSPoint(x: 2.5, y: 3),
                        controlPoint2: NSPoint(x: 1.5, y: 4))
            frame.line(to: NSPoint(x: 1.5, y: 14))
            frame.curve(to: NSPoint(x: 4, y: 16.5), controlPoint1: NSPoint(x: 1.5, y: 15.5),
                        controlPoint2: NSPoint(x: 2.5, y: 16.5))
            frame.line(to: NSPoint(x: 14.5, y: 16.5))
            frame.curve(to: NSPoint(x: 17, y: 14), controlPoint1: NSPoint(x: 16, y: 16.5),
                        controlPoint2: NSPoint(x: 17, y: 15.5))
            frame.line(to: NSPoint(x: 17, y: 8.5))
            frame.move(to: NSPoint(x: 5, y: 7.5))
            frame.line(to: NSPoint(x: 7.75, y: 10))
            frame.line(to: NSPoint(x: 5, y: 12.5))
            frame.move(to: NSPoint(x: 10, y: 12.5))
            frame.line(to: NSPoint(x: 12.25, y: 12.5))
            frame.lineWidth = 1.6
            frame.lineCapStyle = .round
            frame.lineJoinStyle = .round
            frame.stroke()
            let star = FourPointStar().path(in: CGRect(x: 11.5, y: 0, width: 8.5, height: 8.5))
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(star.cgPath)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Puzz"
        return image
    }
}

struct CleanMark: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            Capsule().frame(width: 5, height: 3)
            RoundedRectangle(cornerRadius: 0.8).frame(width: 3, height: 3)
                .rotationEffect(.degrees(-20)).offset(y: -2)
            FourPointStar().frame(width: 13, height: 13).offset(x: -3, y: -4)
        }
        .frame(width: 21, height: 18, alignment: .bottomLeading)
        .accessibilityHidden(true)
    }
}
