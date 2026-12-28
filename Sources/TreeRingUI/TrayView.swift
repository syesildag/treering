import AppKit
import ScanCore

/// The tray below the ring: collects items, then deletes them after a countdown.
final class TrayView: NSView {
    enum Phase: Equatable { case collecting, countdown(Int), deleting }

    var phase = Phase.collecting { didSet { refresh() } }
    var count = 0
    var size: Int64 = 0
    var toTrash = false
    var names: [String] = []
    var holdsSnapshots = false
    var isSynced = false
    var onDrop: (NodeID) -> Void = { _ in }
    var onReview: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCancel: () -> Void = {}

    let title = Style.label("", size: 13, weight: .medium)
    let detail = Style.label("", size: 11, color: .secondaryLabelColor)
    private let review = NSButton(title: "Review", target: nil, action: nil)
    let action = NSButton(title: "Delete…", target: nil, action: nil)
    private let icon = NSImageView()
    private var isTarget = false { didSet { needsDisplay = true } }
    private var notice: (text: String, done: Bool, until: Date)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.treeRingItem])
        for b in [review, action] { b.bezelStyle = .rounded; b.target = self }
        review.action = #selector(pressReview); action.action = #selector(pressAction)
        title.lineBreakMode = .byTruncatingTail; detail.lineBreakMode = .byTruncatingTail
        add(icon, title, detail, review, action)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 60),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), icon.centerYAnchor.constraint(equalTo: centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 26),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), title.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            title.trailingAnchor.constraint(lessThanOrEqualTo: review.leadingAnchor, constant: -8),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor), detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: review.leadingAnchor, constant: -8),
            action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14), action.centerYAnchor.constraint(equalTo: centerYAnchor),
            review.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -8), review.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows a short message. `done` is for good news, otherwise it is a refusal or a problem.
    func say(_ text: String, done: Bool = false) {
        notice = (text, done, Date().addingTimeInterval(3.5))
        refresh()
        announce(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { [weak self] in self?.refresh() }
    }

    func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text])
    }

    /// What will happen to the items, in plain words.
    private var fate: String {
        isSynced ? "will be deleted, also from the cloud and your other devices" : !toTrash ? "will be deleted for good" : holdsSnapshots ? "files go to the Trash, snapshots are deleted for good" : "will move to the Trash"
    }

    func refresh() {
        if let n = notice, n.until < Date() { notice = nil }
        icon.image = Style.symbol(notice != nil ? (notice!.done ? "checkmark.circle.fill" : "hand.raised.fill") : phase == .collecting ? "tray.and.arrow.down" : "trash", "", size: 18)
        icon.contentTintColor = notice != nil ? (notice!.done ? .systemGreen : .systemOrange) : phase == .collecting ? .secondaryLabelColor : Style.danger
        let empty = count == 0
        review.isHidden = empty || phase != .collecting
        action.isHidden = phase == .collecting && empty
        switch phase {
        case .collecting:
            title.stringValue = empty ? "Drag things here to remove them" : "\(plural(count, "item", "items")) · \(SizeText.string(size))"
            detail.stringValue = empty ? "Nothing is deleted until you say so" : (names.count == count ? names.map { "“\($0)”" }.joined(separator: ", ") + " · " : "") + fate
            action.title = "Delete…"
        case .countdown(let n):
            title.stringValue = "Starting in \(n)…"
            detail.stringValue = (count == 1 && names.count == 1 ? "“\(names[0])”" : plural(count, "item", "items")) + " · \(SizeText.string(size)) · " + fate
            action.title = "Cancel"
        case .deleting:
            title.stringValue = "Deleting…"; detail.stringValue = SizeText.string(size); action.title = "Stop"
        }
        if let n = notice, phase == .collecting { title.stringValue = n.text; detail.stringValue = empty ? "The tray is empty" : "\(plural(count, "item", "items")) in the tray" }
        title.toolTip = title.stringValue; detail.toolTip = detail.stringValue
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 16, yRadius: 16)
        (phase == .collecting ? NSColor.labelColor.withAlphaComponent(isTarget ? 0.10 : 0.05) : Style.danger.withAlphaComponent(0.12)).setFill()
        p.fill()
        (isTarget ? Style.accent : phase == .collecting ? NSColor.separatorColor : Style.danger.withAlphaComponent(0.6)).setStroke()
        p.lineWidth = isTarget ? 2 : 1
        if count == 0, phase == .collecting { p.setLineDash([5, 4], count: 2, phase: 0) }
        p.stroke()
    }

    @objc private func pressReview() { onReview() }
    @objc private func pressAction() { if phase == .collecting { onDelete() } else { onCancel() } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { guard phase == .collecting else { return [] }; isTarget = true; return .move }
    override func draggingExited(_ sender: NSDraggingInfo?) { isTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isTarget = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard phase == .collecting, (sender.draggingSource as? NSView)?.window === window, let items = sender.draggingPasteboard.pasteboardItems else { return false }
        let nodes = items.compactMap { $0.string(forType: .treeRingItem).flatMap { NodeID($0) } }
        nodes.forEach(onDrop)
        return !nodes.isEmpty
    }
}

/// List of what is in the tray, shown in a popover.
final class TrayListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let model: BrowserModel
    let table = NSTableView()
    init(_ model: BrowserModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let height = min(320, CGFloat(model.tray.count) * 44 + 16)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: height))
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.documentView = table
        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil; table.rowHeight = 42; table.backgroundColor = .clear; table.selectionHighlightStyle = .none; table.style = .inset
        table.dataSource = self; table.delegate = self
        view = scroll
        preferredContentSize = scroll.frame.size
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.tray.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard model.tray.indices.contains(row) else { return nil }
        let n = model.tray[row], cell = NSView()
        let name = Style.label(model.tree.name(n), weight: .medium)
        let path = Style.label(model.tree.isVirtual(n) ? "Space held by macOS" : (model.tree.path(n) as NSString).abbreviatingWithTildeInPath, size: 10, color: .secondaryLabelColor)
        path.toolTip = model.tree.path(n)
        let size = Style.label(SizeText.string(model.tree.size(n)), color: .secondaryLabelColor)
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        let remove = Style.iconButton("xmark.circle.fill", "Take \(model.tree.name(n)) out of the tray", self, #selector(takeOut(_:)))
        remove.tag = Int(n)
        cell.add(name, path, size, remove)
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), name.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
            name.trailingAnchor.constraint(lessThanOrEqualTo: size.leadingAnchor, constant: -8),
            path.leadingAnchor.constraint(equalTo: name.leadingAnchor), path.topAnchor.constraint(equalTo: name.bottomAnchor),
            path.trailingAnchor.constraint(lessThanOrEqualTo: size.leadingAnchor, constant: -8),
            remove.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4), remove.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            size.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -8), size.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    @objc private func takeOut(_ b: NSButton) {
        model.removeFromTray(NodeID(b.tag))
        table.reloadData()
        if model.tray.isEmpty { view.window?.performClose(nil) }
    }
}
