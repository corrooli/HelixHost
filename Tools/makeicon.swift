// Renders the HelixHost app icon (1024×1024 PNG). Usage: swift makeicon.swift out.png
import AppKit

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0, 0, 0, 0.55).cgColor)
rgb(0.08, 0.08, 0.09).setFill(); shape.fill()
ctx.restoreGState()

// body
ctx.saveGState()
shape.addClip()
NSGradient(colors: [rgb(0.17, 0.17, 0.19), rgb(0.05, 0.05, 0.06)])!.draw(in: tile, angle: -90)
NSGradient(colors: [rgb(1, 0.32, 0.12, 0.28), rgb(1, 0.32, 0.12, 0)])!
    .draw(fromCenter: NSPoint(x: 512, y: 470), radius: 0, toCenter: NSPoint(x: 512, y: 470), radius: 430, options: [])

// helix strands
func strand(phase: CGFloat, front: Bool) -> NSBezierPath {
    let p = NSBezierPath()
    for i in 0...400 {
        let t = CGFloat(i) / 400
        let x = 190 + t * 644
        let y = 512 + sin(t * .pi * 3 + phase) * 175 * (0.55 + 0.45 * sin(t * .pi))
        i == 0 ? p.move(to: NSPoint(x: x, y: y)) : p.line(to: NSPoint(x: x, y: y))
    }
    p.lineWidth = front ? 34 : 24
    p.lineCapStyle = .round
    return p
}
// rungs
for i in 0..<19 {
    let t = (CGFloat(i) + 0.5) / 19
    let x = 190 + t * 644
    let amp = 175 * (0.55 + 0.45 * sin(t * .pi))
    let y1 = 512 + sin(t * .pi * 3) * amp, y2 = 512 + sin(t * .pi * 3 + .pi) * amp
    let r = NSBezierPath(); r.move(to: NSPoint(x: x, y: y1)); r.line(to: NSPoint(x: x, y: y2))
    r.lineWidth = 7; r.lineCapStyle = .round
    rgb(1, 0.55, 0.3, 0.22).setStroke(); r.stroke()
}
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 30, color: rgb(1, 0.3, 0.1, 0.6).cgColor)
rgb(0.75, 0.2, 0.12, 0.85).setStroke(); strand(phase: .pi, front: false).stroke()
ctx.restoreGState()

ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 46, color: rgb(1, 0.45, 0.1, 0.95).cgColor)
let front = strand(phase: 0, front: true)
let outline = front.cgPathStroked(width: 34)
ctx.addPath(outline); ctx.clip()
NSGradient(colors: [rgb(1, 0.2, 0.14), rgb(1, 0.5, 0.12), rgb(1, 0.78, 0.3)])!.draw(in: tile, angle: 15)
ctx.restoreGState()
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: rgb(1, 0.4, 0.1, 0.7).cgColor)
ctx.addPath(outline); ctx.setStrokeColor(rgb(1, 0.85, 0.6, 0.35).cgColor); ctx.setLineWidth(2); ctx.strokePath()
ctx.restoreGState()

// top sheen
NSGradient(colors: [rgb(1, 1, 1, 0.10), rgb(1, 1, 1, 0)])!
    .draw(in: NSRect(x: 100, y: 560, width: 824, height: 364), angle: -90)
ctx.restoreGState()

// rim
rgb(1, 1, 1, 0.10).setStroke()
let rim = NSBezierPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), xRadius: 184, yRadius: 184)
rim.lineWidth = 3; rim.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

extension NSBezierPath {
    func cgPathStroked(width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        var pts = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &pts) {
            case .moveTo: path.move(to: pts[0])
            case .lineTo: path.addLine(to: pts[0])
            default: break
            }
        }
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }
}
