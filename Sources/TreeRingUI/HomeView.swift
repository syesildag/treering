import AppKit
import ScanCore

/// Small open ring that shows how full a disk is. Hold Option to count reclaimable space as used.
final class GaugeView: NSView {
    var volume: VolumeInfo? { didSet { if volume != oldValue { needsDisplay = true } } }
    var fraction: Double? { didSet { needsDisplay = true } }
    var isScanning = false { didSet { needsDisplay = true } }
    var countsPurgeable = false { didSet { if countsPurgeable != oldValue { needsDisplay = true } } }
    var spin = 0.0
    private(set) var text = ""

    static func color(used: Double) -> NSColor {
        used > 0.9 ? NSColor(red: 0.80, green: 0.30, blue: 0.25, alpha: 1) : used > 0.7 ? NSColor(red: 0.83, green: 0.58, blue: 0.22, alpha: 1) : Style.accent
    }

    override func draw(_ dirty: NSRect) {
        let r = min(bounds.width, bounds.height) / 2 - 5
        let c = NSPoint(x: bounds.midX, y: bounds.midY - 2)
        func arc(_ a: Double, _ b: Double, _ color: NSColor, _ width: CGFloat = 8) {
            let p = NSBezierPath()
            p.appendArc(withCenter: c, radius: r, startAngle: 240 - 300 * a, endAngle: 240 - 300 * b, clockwise: true)
            p.lineWidth = width; p.lineCapStyle = .round
            color.setStroke(); p.stroke()
        }
        arc(0, 1, .quaternaryLabelColor)
        text = ""
        if isScanning {
            if let fraction { arc(0, max(0.004, fraction), Style.accent); text = "\(Int(fraction * 100))%" }
            else { let a = spin.truncatingRemainder(dividingBy: 1) * 0.8; arc(a, a + 0.2, Style.accent); text = "…" }
        } else if let v = volume, v.capacity > 0, !v.isNetwork {
            let full = Double(v.capacity), hard = Double(v.capacity - v.available) / full, soft = Double(v.used) / full
            if soft > hard + 0.004 { arc(0, soft, Self.color(used: hard).withAlphaComponent(countsPurgeable ? 1 : 0.3)) }
            arc(0, max(0.004, hard), Self.color(used: countsPurgeable ? soft : hard))
            text = "\(Int(((countsPurgeable ? soft : hard) * 100).rounded()))%"
        } else {
            let image = Style.symbol(volume == nil ? "folder.fill" : "network", "", size: 20)
            let tinted = image.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor])) ?? image
            tinted.draw(in: NSRect(x: c.x - image.size.width / 2, y: c.y - image.size.height / 2, width: image.size.width, height: image.size.height))
        }
        let s = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        s.draw(at: NSPoint(x: c.x - s.size().width / 2, y: c.y - s.size().height / 2))
    }
}

final class CardView: NSView {
    let source: Source
    let gauge = GaugeView()
    private let title = Style.label("", size: 15, weight: .semibold)
    private let detail = Style.label("", size: 11, color: .secondaryLabelColor)
    private let status = Style.label("", size: 12)
    private let main = NSButton(title: "Scan", target: nil, action: nil)
    private let more: NSButton
    private let star: NSButton
    var onMain: () -> Void = {}
    var onStar: () -> Void = {}
    var makeMenu: () -> NSMenu = { NSMenu() }

    init(_ source: Source) {
        self.source = source
        more = Style.iconButton("ellipsis.circle", "More actions", nil, nil)
        star = Style.iconButton("star", "Keep this folder in the list", nil, nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        main.bezelStyle = .rounded
        main.target = self; main.action = #selector(pressMain)
        more.target = self; more.action = #selector(pressMore)
        star.target = self; star.action = #selector(pressStar)
        star.isHidden = !source.isFolder
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail
        add(gauge, title, detail, status, main, more, star)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 108),
            gauge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), gauge.centerYAnchor.constraint(equalTo: centerYAnchor),
            gauge.widthAnchor.constraint(equalToConstant: 76), gauge.heightAnchor.constraint(equalToConstant: 76),
            title.leadingAnchor.constraint(equalTo: gauge.trailingAnchor, constant: 16), title.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            title.trailingAnchor.constraint(lessThanOrEqualTo: star.leadingAnchor, constant: -6),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor), detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: main.leadingAnchor, constant: -10),
            status.leadingAnchor.constraint(equalTo: title.leadingAnchor), status.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 7),
            status.trailingAnchor.constraint(lessThanOrEqualTo: main.leadingAnchor, constant: -10),
            main.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), main.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            main.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), more.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            star.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -8), star.centerYAnchor.constraint(equalTo: more.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateLayer() {
        layer?.backgroundColor = (isDark ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 1, alpha: 0.85)).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
    override var wantsUpdateLayer: Bool { true }

    func update(starred: Bool) {
        title.stringValue = source.name
        title.toolTip = source.path
        detail.stringValue = source.volume?.summary ?? (source.path as NSString).abbreviatingWithTildeInPath
        star.image = Style.symbol(starred ? "star.fill" : "star", starred ? "Kept in the list" : "Keep in the list")
        gauge.volume = source.volume
        gauge.isScanning = source.isScanning
        main.keyEquivalent = ""
        status.textColor = .labelColor
        switch source.state {
        case .idle:
            main.title = "Scan"
            if let v = source.volume {
                status.stringValue = v.isNetwork ? "Shared by a server" : "\(SizeText.string(v.available)) available of \(SizeText.string(v.capacity))"
            } else { status.stringValue = "Not scanned yet" }
        case .waiting: main.title = "Cancel"; status.stringValue = "Waiting for this disk to be free"
        case .scanning(let since):
            main.title = "Cancel"
            gauge.fraction = source.fraction
            gauge.spin += 0.03
            if source.asAdministrator { status.stringValue = "Scanning as administrator…" } else if let p = source.progress {
                var text = "\(SizeText.string(p.bytes)) in \(plural(p.files, "file", "files"))"
                let spent = Date().timeIntervalSince(since)
                if let f = source.fraction, f > 0.05, spent > 3 {
                    let left = max(1, Int(spent / f - spent))
                    text += left < 90 ? " · \(left) s left" : " · \(left / 60 + 1) min left"
                }
                status.stringValue = text
            }
        case .done(let m, _):
            main.title = "Open"
            if let w = source.warning { status.stringValue = "Last scan failed: \(w)"; status.textColor = Style.danger }
            else { status.stringValue = "\(SizeText.string(m.tree.scannedSize)) found" + (source.volume.map { " · \(SizeText.string($0.available)) available" } ?? "")
                + (m.tray.isEmpty ? "" : " · \(plural(m.tray.count, "item", "items")) in the tray") }
        case .failed(let why): main.title = "Try Again"; status.stringValue = why; status.textColor = Style.danger
        }
        status.toolTip = status.stringValue
        gauge.setAccessibilityElement(true); gauge.setAccessibilityRole(.levelIndicator)
        gauge.setAccessibilityLabel(source.isScanning ? "Scan progress" : "Used space of \(source.name)")
        gauge.setAccessibilityValue(gauge.text)
        main.setAccessibilityLabel("\(main.title) \(source.name)")
    }

    @objc private func pressMain() { onMain() }
    @objc private func pressStar() { onStar() }
    @objc private func pressMore() { makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: more) }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2, !source.isBusy { onMain() } }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Start page: disks and folders as cards.
final class HomeController: NSViewController {
    let center: ScanCenter
    var onOpen: (Source) -> Void = { _ in }
    var onChooseFolder: () -> Void = {}
    private let stack = NSStackView()
    private var cards: [CardView] = []
    private var ticker: Timer?
    private var monitor: Any?

    init(_ center: ScanCenter) { self.center = center; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = NSView()
        let title = Style.label("Disks and folders", size: 22, weight: .bold)
        let hint = Style.label("Drop a disk or folder anywhere in this window to scan it.", size: 12, color: .secondaryLabelColor)
        let choose = NSButton(title: "Scan Folder…", target: self, action: #selector(choose))
        choose.bezelStyle = .rounded
        choose.image = Style.symbol("folder.badge.plus", ""); choose.imagePosition = .imageLeading
        stack.orientation = .vertical; stack.spacing = 12; stack.alignment = .leading
        let scroll = NSScrollView(), content = FlippedView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        content.add(stack)
        view.add(title, hint, choose, scroll)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28), title.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            hint.leadingAnchor.constraint(equalTo: title.leadingAnchor), hint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            choose.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28), choose.centerYAnchor.constraint(equalTo: title.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 14), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 4), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.cards.forEach { $0.gauge.countsPurgeable = e.modifierFlags.contains(.option) }
            return e
        }
        reload()
    }
    override func viewDidDisappear() {
        super.viewDidDisappear()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; ticker?.invalidate(); ticker = nil
    }

    func reload() {
        guard isViewLoaded else { return }
        if cards.map({ ObjectIdentifier($0.source) }) != center.sources.map({ ObjectIdentifier($0) }) {
            cards.forEach { $0.removeFromSuperview() }
            cards = center.sources.map(makeCard)
            for c in cards {
                stack.addArrangedSubview(c)
                c.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        cards.forEach { $0.update(starred: center.isStarred($0.source)) }
        guard view.window != nil else { ticker?.invalidate(); ticker = nil; return }
        let busy = center.sources.contains(where: \.isScanning)
        if busy, ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for c in self.cards where c.source.isScanning { c.update(starred: self.center.isStarred(c.source)) }
                }
            }
        } else if !busy { ticker?.invalidate(); ticker = nil }
    }

    private func makeCard(_ s: Source) -> CardView {
        let c = CardView(s)
        c.onMain = { [weak self] in
            guard let self else { return }
            if s.isBusy { center.cancel(s) } else if s.model != nil { onOpen(s) } else { center.scan(s) }
        }
        c.onStar = { [weak self] in self?.center.toggleStar(s) }
        c.makeMenu = { [weak self] in self?.menu(for: s) ?? NSMenu() }
        return c
    }

    func menu(for s: Source) -> NSMenu {
        let m = NSMenu()
        func item(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
            m.addItem(BlockItem(title, enabled: enabled, run))
        }
        m.autoenablesItems = false
        if s.isBusy { item("Cancel Scan") { self.center.cancel(s) } } else {
            if s.model != nil { item("Open") { self.onOpen(s) } }
            item(s.model == nil ? "Scan" : "Scan Again", enabled: s.model?.canChange != false) { self.center.scan(s) }
            if s.volume?.isNetwork != true { item("Scan as Administrator…") { self.center.scan(s, asAdministrator: true) } }
            if s.model != nil { item("Forget Scan Result") { self.center.forgetResult(s) } }
        }
        m.addItem(.separator())
        item("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s.path) }
        if s.isFolder {
            item(center.isStarred(s) ? "Remove Star" : "Keep in List") { self.center.toggleStar(s) }
            item("Remove from List") { self.center.forgetFolder(s) }
        } else {
            item("Open Disk Utility") {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app"), configuration: .init())
            }
            if s.path != "/" { item("Eject", enabled: !s.isBusy) { self.eject(s) } }
        }
        return m
    }

    private func eject(_ s: Source) {
        let window = view.window
        FileManager.default.unmountVolume(at: URL(fileURLWithPath: s.path), options: [.withoutUI]) { error in
            guard let error else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { if let window { NSAlert(error: error).beginSheetModal(for: window) } } }
        }
    }

    @objc private func choose() { onChooseFolder() }
}

/// Menu item that runs a closure.
final class BlockItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, key: String = "", enabled: Bool = true, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self; isEnabled = enabled
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run() }
}
