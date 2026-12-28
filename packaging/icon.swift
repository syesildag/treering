// Draws the TreeRing icon: a slice of a tree trunk whose rings are an open map of folders.
import AppKit
let out = CommandLine.arguments[1]
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(colors: [NSColor(red: 0.98, green: 0.95, blue: 0.88, alpha: 1), NSColor(red: 0.90, green: 0.83, blue: 0.70, alpha: 1)])!.draw(in: tile, angle: -90)
    let mid = NSPoint(x: 512, y: 500)
    func arc(_ r: CGFloat, _ w: CGFloat, _ a: Double, _ b: Double, _ rgb: (CGFloat, CGFloat, CGFloat)) {
        let p = NSBezierPath()
        p.appendArc(withCenter: mid, radius: r, startAngle: 240 - 300 * a, endAngle: 240 - 300 * b, clockwise: true)
        p.lineWidth = w; p.lineCapStyle = .round
        NSColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).setStroke(); p.stroke()
    }
    let moss = (CGFloat(0.27), CGFloat(0.50), CGFloat(0.31)), lake = (CGFloat(0.20), CGFloat(0.52), CGFloat(0.53))
    let clay = (CGFloat(0.76), CGFloat(0.42), CGFloat(0.33)), amber = (CGFloat(0.86), CGFloat(0.62), CGFloat(0.27)), bark = (CGFloat(0.42), CGFloat(0.29), CGFloat(0.20))
    arc(298, 50, 0.00, 0.40, moss); arc(298, 50, 0.52, 0.72, lake); arc(298, 50, 0.84, 1.00, amber)
    arc(218, 50, 0.00, 0.62, bark); arc(218, 50, 0.78, 1.00, clay)
    arc(138, 50, 0.00, 1.00, moss)
    NSColor(red: 0.42, green: 0.29, blue: 0.20, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: mid.x - 44, y: mid.y - 44, width: 88, height: 88)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
