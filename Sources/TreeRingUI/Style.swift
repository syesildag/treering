import AppKit
import ScanCore

enum Style {
    /// Bark, moss, lake, dusk, clay, amber: positions along the ring and their colours.
    private static let stops: [(Double, (CGFloat, CGFloat, CGFloat))] = [
        (0.00, (0.33, 0.55, 0.36)), (0.20, (0.20, 0.56, 0.55)), (0.40, (0.30, 0.46, 0.70)),
        (0.60, (0.55, 0.40, 0.63)), (0.80, (0.76, 0.40, 0.36)), (1.00, (0.83, 0.60, 0.26)),
    ]
    static let accent = NSColor(red: 0.25, green: 0.52, blue: 0.34, alpha: 1)
    static let danger = NSColor.systemRed

    static func ring(hue: Double, ring: Int, dark: Bool) -> NSColor {
        let x = min(max(hue, 0), 1)
        let i = stops.lastIndex { $0.0 <= x }.map { min($0, stops.count - 2) } ?? 0
        let (a, b) = (stops[i], stops[i + 1])
        let t = CGFloat((x - a.0) / (b.0 - a.0))
        let base = NSColor(red: a.1.0 + (b.1.0 - a.1.0) * t, green: a.1.1 + (b.1.1 - a.1.1) * t, blue: a.1.2 + (b.1.2 - a.1.2) * t, alpha: 1)
        return base.blended(withFraction: min(0.5, CGFloat(ring) * 0.09), of: dark ? .black : .white) ?? base
    }

    static func file(ring: Int, dark: Bool) -> NSColor {
        NSColor(white: dark ? 0.46 - CGFloat(ring) * 0.03 : 0.66 + CGFloat(ring) * 0.03, alpha: 1)
    }

    static func virtual(dark: Bool) -> NSColor { NSColor(white: dark ? 0.30 : 0.80, alpha: 1) }

    static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingMiddle
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    static func symbol(_ name: String, _ description: String, size: CGFloat = 14) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium)) ?? NSImage()
    }

    static func iconButton(_ symbolName: String, _ help: String, _ target: AnyObject?, _ action: Selector?) -> NSButton {
        let b = NSButton(image: symbol(symbolName, help), target: target, action: action)
        b.bezelStyle = .texturedRounded
        b.isBordered = false
        b.toolTip = help
        b.setAccessibilityLabel(help)
        return b
    }
}

extension NSView {
    var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    func add(_ views: NSView...) {
        for v in views { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
    }
}

func plural(_ n: Int, _ one: String, _ many: String) -> String {
    "\(n.formatted(.number.locale(Locale(identifier: "en_US")))) \(n == 1 ? one : many)"
}
