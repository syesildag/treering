import AppKit
import ScanCore

/// The open ring: it starts at the lower left, runs clockwise and leaves a gap at the bottom for the tray.
struct RingGeometry {
    static let sweep = 300.0
    static let startAngle = 240.0
    var center: CGPoint
    var inner: CGFloat
    var thickness: CGFloat
    var rings: Int

    init(bounds: CGRect, rings: Int = 6) {
        // The gap makes the shape shorter below the centre, so the centre sits a little lower.
        let radius = max(40, min(bounds.width / 2, bounds.height / 1.90) - 14)
        self.rings = rings
        inner = radius * 0.30
        thickness = (radius - inner) / CGFloat(rings)
        center = CGPoint(x: bounds.midX, y: bounds.maxY - 14 - radius)
    }

    func degrees(_ x: Double) -> CGFloat { CGFloat(Self.startAngle - Self.sweep * x) }

    /// Ring number and position under a point; ring -1 is the middle. nil outside the shape.
    func locate(_ p: CGPoint) -> (ring: Int, x: Double)? {
        let dx = p.x - center.x, dy = p.y - center.y
        let r = hypot(dx, dy)
        if r < inner { return (-1, 0) }
        let ring = Int((r - inner) / thickness)
        guard ring < rings else { return nil }
        var turned = Self.startAngle - Double(atan2(dy, dx)) * 180 / .pi
        while turned < 0 { turned += 360 }
        while turned >= 360 { turned -= 360 }
        guard turned <= Self.sweep else { return nil }
        return (ring, turned / Self.sweep)
    }

    /// Outline of a piece. `ring` may be fractional while zooming.
    func path(ring: Double, start: Double, end: Double) -> CGPath {
        let r0 = inner + thickness * CGFloat(max(0, ring)), r1 = inner + thickness * CGFloat(max(0, ring + 1)) - 1.5
        let p = CGMutablePath()
        guard r1 > r0, end > start else { return p }
        // Same gap in points at every radius, but never more than a third of the piece.
        func inset(_ r: CGFloat) -> Double { min((end - start) / 3, Double(0.75 / r) * 180 / .pi / Self.sweep) }
        func angle(_ x: Double) -> CGFloat { degrees(x) * .pi / 180 }
        p.addArc(center: center, radius: r1, startAngle: angle(start + inset(r1)), endAngle: angle(end - inset(r1)), clockwise: true)
        p.addArc(center: center, radius: r0, startAngle: angle(end - inset(r0)), endAngle: angle(start + inset(r0)), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Finds the piece at a position quickly.
struct SegmentIndex {
    private var byRing: [[Segment]] = []
    let all: [Segment]

    init(_ segments: [Segment], rings: Int = 6) {
        all = segments
        byRing = Array(repeating: [], count: rings)
        for s in segments where s.ring < rings { byRing[s.ring].append(s) }
        for i in byRing.indices { byRing[i].sort { $0.start < $1.start } }
    }

    func segment(ring: Int, x: Double) -> Segment? {
        guard byRing.indices.contains(ring) else { return nil }
        let row = byRing[ring]
        var lo = 0, hi = row.count
        while lo < hi { let m = (lo + hi) / 2; if row[m].start <= x { lo = m + 1 } else { hi = m } }
        guard lo > 0, row[lo - 1].end >= x else { return nil }
        return row[lo - 1]
    }
}
