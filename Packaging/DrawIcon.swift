// Regenerate the Agent Hub artwork using scripts/build-icon.sh.
import AppKit

guard CommandLine.arguments.count == 3,
      let size = Int(CommandLine.arguments[1]),
      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
let context = graphics.cgContext
context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}
func dot(_ centre: NSPoint, _ radius: CGFloat, _ fill: NSColor) {
    fill.setFill()
    NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius,
                                width: 2 * radius, height: 2 * radius)).fill()
}
func link(_ from: NSPoint, _ to: NSPoint, _ width: CGFloat, _ stroke: NSColor) {
    let path = NSBezierPath()
    path.move(to: from)
    path.line(to: to)
    path.lineWidth = width
    path.lineCapStyle = .round
    stroke.setStroke()
    path.stroke()
}

let indigo = color(0.27, 0.30, 0.62)
let tile = NSBezierPath(roundedRect: NSRect(x: 84, y: 84, width: 856, height: 856),
                        xRadius: 198, yRadius: 198)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 19, color: color(0, 0, 0, 0.35).cgColor)
color(0.12, 0.13, 0.30).setFill()
tile.fill()
context.restoreGState()
NSGradient(starting: color(0.12, 0.13, 0.30), ending: indigo)!.draw(in: tile, angle: 90)

// Three agents, each its own colour, linked to one another and to a shared hub.
let hub = NSPoint(x: 512, y: 500)
let agents: [(NSPoint, NSColor)] = [
    (NSPoint(x: 512, y: 760), color(0.98, 0.74, 0.36)),
    (NSPoint(x: 287, y: 370), color(0.45, 0.86, 0.78)),
    (NSPoint(x: 737, y: 370), color(0.96, 0.52, 0.55)),
]
for (point, _) in agents { link(hub, point, 34, color(1, 1, 1, 0.55)) }
for index in agents.indices {
    link(agents[index].0, agents[(index + 1) % agents.count].0, 14, color(1, 1, 1, 0.18))
}
for (point, fill) in agents { dot(point, 92, fill) }
dot(hub, 70, color(1, 1, 1))
dot(hub, 30, indigo)
NSGraphicsContext.restoreGraphicsState()
let output = URL(fileURLWithPath: CommandLine.arguments[2])
try bitmap.representation(using: .png, properties: [:])!.write(to: output)
