import AppKit
import ScanCore

extension NSPasteboard.PasteboardType { static let treeRingItem = NSPasteboard.PasteboardType("app.treering.item") }

/// The map: an open ring of folders inside folders.
final class RingView: NSView, NSDraggingSource {
    var model: BrowserModel? { didSet { shownFolder = nil; reload(animated: false) } }
    var hovered: NodeID? { didSet { if hovered != oldValue { needsDisplay = true } } }
    /// The item under the pointer while the pointer is over the ring.
    private(set) var pointed: NodeID?
    var onHover: (NodeID?) -> Void = { _ in }
    var onOpen: (NodeID) -> Void = { _ in }
    var onUp: () -> Void = {}
    var onReveal: (NodeID) -> Void = { _ in }
    var onToggleSmall: () -> Void = {}
    var menuFor: (NodeID) -> NSMenu? = { _ in nil }
    var dragImage: (NodeID) -> NSImage = { _ in NSImage() }

    private(set) var index = SegmentIndex([])
    private var shownFolder: NodeID?
    /// While zooming: how the new picture maps onto the old one.
    private var zoom: (from: (start: Double, width: Double, ring: Double), began: Date)?
    private var ticker: Timer?
    private var pressed: (point: NSPoint, segment: Segment)?
    private static let duration = 0.32

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    /// Shallow folders get fewer, thicker rings.
    private var depth = 6
    var geometry: RingGeometry { RingGeometry(bounds: bounds, rings: depth) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Map of the current folder. The list shows the same items.")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func reload(animated: Bool) {
        guard let model else { return }
        let old = index, oldFolder = shownFolder
        if oldFolder != model.folder { hovered = nil; pointed = nil }
        if let h = hovered, model.tree.isRemoved(h) { hovered = nil; pointed = nil }
        index = SegmentIndex(RingLayout.segments(of: model.tree, from: model.folder, isLeaf: model.isClosedPackage))
        depth = min(6, max(3, (index.all.map(\.ring).max() ?? 0) + 1))
        shownFolder = model.folder
        zoom = nil
        if animated, let oldFolder, oldFolder != model.folder, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if let s = old.all.first(where: { $0.node == model.folder }) {
                zoom = ((s.start, s.width, Double(s.ring) + 1), Date())                    // going in
            } else if let s = index.all.first(where: { $0.node == oldFolder }), s.width > 0 {
                zoom = ((-s.start / s.width, 1 / s.width, -Double(s.ring) - 1), Date())     // coming out
            }
        }
        ticker?.invalidate(); ticker = nil
        if zoom != nil {
            let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, let z = self.zoom else { t.invalidate(); return }
                    if Date().timeIntervalSince(z.began) >= Self.duration { self.zoom = nil; t.invalidate() }
                    self.needsDisplay = true
                }
            }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
        needsDisplay = true
    }

    // MARK: Drawing

    func color(_ s: Segment) -> NSColor {
        guard let model else { return .gray }
        guard let n = s.node else { return Style.file(ring: s.ring, dark: isDark).withAlphaComponent(0.35) }
        if model.tree.isVirtual(n) { return Style.virtual(dark: isDark) }
        if !model.tree.isDirectory(n) || model.isClosedPackage(n) { return Style.file(ring: s.ring, dark: isDark) }
        return Style.ring(hue: s.hue, ring: s.ring, dark: isDark)
    }

    override func draw(_ dirty: NSRect) {
        guard let model, let context = NSGraphicsContext.current?.cgContext else { return }
        let g = geometry
        var map: (Segment) -> (ring: Double, start: Double, end: Double) = { (Double($0.ring), $0.start, $0.end) }
        var alpha: CGFloat = 1
        if let zoom {
            let t = min(1, Date().timeIntervalSince(zoom.began) / Self.duration)
            let e = 1 - pow(1 - t, 3)
            let f = zoom.from
            map = { s in
                (Double(s.ring) + f.ring * (1 - e),
                 min(1, max(0, (f.start + s.start * f.width) * (1 - e) + s.start * e)),
                 min(1, max(0, (f.start + s.end * f.width) * (1 - e) + s.end * e)))
            }
            alpha = CGFloat(0.35 + 0.65 * e)
        }
        context.setAlpha(alpha)
        for s in index.all {
            let m = map(s)
            guard m.ring > -0.999, m.ring < Double(g.rings), m.end - m.start > 0.0004 else { continue }
            var c = color(s)
            let inTray = s.node.map(model.isInTray) ?? false
            if inTray { c = c.withAlphaComponent(0.22) }
            if let h = hovered, let n = s.node, n == h { c = c.blended(withFraction: 0.35, of: isDark ? .white : .black) ?? c }
            context.setFillColor(c.cgColor)
            context.addPath(g.path(ring: m.ring, start: m.start, end: m.end))
            context.fillPath()
        }
        context.setAlpha(1)
        drawMiddle(g, model)
    }

    private func drawMiddle(_ g: RingGeometry, _ model: BrowserModel) {
        let n = hovered ?? model.folder
        let size = SizeText.string(model.tree.size(n))
        let name = n == FileTree.root ? (model.volume?.name ?? model.tree.name(n)) : model.tree.name(n)
        let style = NSMutableParagraphStyle()
        style.alignment = .center; style.lineBreakMode = .byTruncatingMiddle
        let w = g.inner * 1.62
        func put(_ text: String, _ font: NSFont, _ color: NSColor, _ y: CGFloat) {
            let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            a.draw(with: NSRect(x: g.center.x - w / 2, y: g.center.y + y, width: w, height: font.pointSize * 1.5),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        let big = min(24, max(13, g.inner * 0.34))
        put(size, .systemFont(ofSize: big, weight: .semibold), .labelColor, -big * 0.35)
        put(name, .systemFont(ofSize: 11), .secondaryLabelColor, -big * 0.35 - 19)
        if hovered == nil, model.canGoUp { put("↑", .systemFont(ofSize: 13, weight: .medium), .tertiaryLabelColor, big * 0.95) }
        if index.all.isEmpty {
            let a = NSAttributedString(string: model.tree.flags(model.folder).contains(.restricted) ? "macOS did not allow TreeRing to read this folder" : "Nothing here takes up space",
                                       attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
            a.draw(in: NSRect(x: bounds.minX + 20, y: g.center.y - g.inner - 40, width: bounds.width - 40, height: 20))
        }
    }

    // MARK: Mouse

    func segment(at p: NSPoint) -> (segment: Segment?, middle: Bool) {
        guard let hit = geometry.locate(p) else { return (nil, false) }
        return hit.ring < 0 ? (nil, true) : (index.segment(ring: hit.ring, x: hit.x), false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let n = segment(at: convert(event.locationInWindow, from: nil)).segment?.node
        if n != hovered || n != pointed { pointed = n; hovered = n; onHover(n) }
    }
    override func mouseExited(with event: NSEvent) { pointed = nil; hovered = nil; onHover(nil) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hit = segment(at: p)
        pressed = hit.segment.map { (p, $0) }
        if hit.middle { onUp() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let n = pressed.segment.node else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - pressed.point.x, p.y - pressed.point.y) > 4 else { return }
        self.pressed = nil
        let item = NSPasteboardItem()
        item.setString(String(n), forType: .treeRingItem)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let image = dragImage(n)
        drag.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - 16, width: image.size.width, height: image.size.height), contents: image)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let s = pressed?.segment else { return }
        guard let n = s.node else {
            if s.parent == model?.folder { onToggleSmall() } else { onOpen(s.parent) }
            return
        }
        if event.modifierFlags.contains(.command) { onReveal(n); return }
        // A file opens the folder it is in.
        if model?.canOpen(n) == true { onOpen(n) } else if s.parent != model?.folder { onOpen(s.parent) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        segment(at: convert(event.locationInWindow, from: nil)).segment?.node.flatMap(menuFor)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
