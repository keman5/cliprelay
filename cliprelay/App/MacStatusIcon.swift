#if os(macOS)
import AppKit

@MainActor enum MacStatusIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let devices = NSBezierPath()
            devices.lineWidth = 1.3
            devices.lineCapStyle = .round
            devices.lineJoinStyle = .round
            devices.move(to: NSPoint(x: 11, y: 15.5))
            devices.line(to: NSPoint(x: 3.2, y: 15.5))
            devices.curve(to: NSPoint(x: 2, y: 14.3), controlPoint1: NSPoint(x: 2.5, y: 15.5),
                          controlPoint2: NSPoint(x: 2, y: 15))
            devices.line(to: NSPoint(x: 2, y: 4.5))
            devices.line(to: NSPoint(x: 10.5, y: 4.5))
            devices.move(to: NSPoint(x: 2, y: 4.5))
            devices.line(to: NSPoint(x: 0.9, y: 2.5))
            devices.line(to: NSPoint(x: 11, y: 2.5))
            devices.appendRoundedRect(NSRect(x: 10.5, y: 2.5, width: 8.5, height: 13), xRadius: 1.7, yRadius: 1.7)
            devices.move(to: NSPoint(x: 14, y: 14.1))
            devices.line(to: NSPoint(x: 15.5, y: 14.1))
            devices.stroke()

            NSBezierPath(roundedRect: NSRect(x: 5.3, y: 9.5, width: 1.4, height: 2.4), xRadius: 0.7, yRadius: 0.7).fill()
            NSBezierPath(roundedRect: NSRect(x: 13.1, y: 9.5, width: 1.4, height: 2.4), xRadius: 0.7, yRadius: 0.7).fill()

            let smile = NSBezierPath()
            smile.lineWidth = 1.25
            smile.lineCapStyle = .round
            smile.lineJoinStyle = .round
            // Clear a gap in the device seam where the curved arrow crosses it.
            NSGraphicsContext.saveGraphicsState()
            if let context = NSGraphicsContext.current?.cgContext {
                context.setBlendMode(.clear)
                context.fill(CGRect(x: 9.7, y: 4.7, width: 1.6, height: 2.8))
            }
            NSGraphicsContext.restoreGraphicsState()
            smile.move(to: NSPoint(x: 4.8, y: 7.9))
            smile.curve(to: NSPoint(x: 15.9, y: 7.9), controlPoint1: NSPoint(x: 7.9, y: 4.4),
                        controlPoint2: NSPoint(x: 12.8, y: 4.4))
            smile.move(to: NSPoint(x: 5, y: 6.1))
            smile.line(to: NSPoint(x: 4.8, y: 7.9))
            smile.line(to: NSPoint(x: 6.6, y: 7.9))
            smile.move(to: NSPoint(x: 14.1, y: 7.9))
            smile.line(to: NSPoint(x: 15.9, y: 7.9))
            smile.line(to: NSPoint(x: 15.7, y: 6.1))
            smile.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ClipRelay"
        return image
    }()
}
#endif
