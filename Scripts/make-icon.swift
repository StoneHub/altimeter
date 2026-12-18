// Draws the app icon: an altimeter on a dark card, its needle on the way down to zero, where the check mark is.
import AppKit
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func color(_ hex: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a) }
let middle = NSPoint(x: 512, y: 512)
/// A point on the dial. Zero is at the top and it goes clockwise to 1.
func at(_ turn: CGFloat, _ r: CGFloat) -> NSPoint { NSPoint(x: middle.x + r * sin(turn * 2 * .pi), y: middle.y + r * cos(turn * 2 * .pi)) }
func line(_ points: [NSPoint], _ width: CGFloat, _ c: NSColor) {
    let p = NSBezierPath(); p.move(to: points[0]); points.dropFirst().forEach { p.line(to: $0) }
    p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round; c.setStroke(); p.stroke()
}
func disc(_ c: NSPoint, _ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }

let card = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(starting: color(0x3A3F4B), ending: color(0x191B21))!.draw(in: card, angle: -90)
color(0x0F1014).setFill(); disc(middle, 330).fill()
let ring = disc(middle, 290); ring.lineWidth = 44; color(0x2C303A).setStroke(); ring.stroke()
let needle: CGFloat = 0.38
let arc = NSBezierPath(); arc.appendArc(withCenter: middle, radius: 290, startAngle: 90, endAngle: 90 - needle * 360, clockwise: true)
arc.lineWidth = 44; arc.lineCapStyle = .round; color(0xFF8A24).setStroke(); arc.stroke()
for n in 1..<10 { line([at(CGFloat(n) / 10, 205), at(CGFloat(n) / 10, 232)], 16, color(0x8B92A0, n % 5 == 0 ? 1 : 0.6)) }
line([at(needle + 0.5, 60), at(needle, 222)], 34, .white)
color(0xFF8A24).setFill(); disc(middle, 46).fill()
let zero = at(0, 290)
color(0x3DDC6A).setFill(); disc(zero, 62).fill()
line([NSPoint(x: zero.x - 28, y: zero.y), NSPoint(x: zero.x - 7, y: zero.y - 22), NSPoint(x: zero.x + 29, y: zero.y + 23)], 18, color(0x10351C))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
