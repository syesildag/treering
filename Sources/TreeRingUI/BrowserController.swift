import AppKit
import Quartz
import ScanCore

/// One line of the list.
final class RowCell: NSTableCellView {
    let dot = NSView()
    let name = Style.label("")
    let size = Style.label("", size: 12, color: .secondaryLabelColor)
    override init(frame: NSRect) {
        super.init(frame: frame)
        dot.wantsLayer = true; dot.layer?.cornerRadius = 4
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        size.alignment = .right
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        add(dot, name, size)
        textField = name
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 18),
            name.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 9), name.centerYAnchor.constraint(equalTo: centerYAnchor),
            size.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            size.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), size.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// Table that leaves special keys to the controller and reports the row under the pointer.
final class ItemTable: NSTableView {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onHoverRow: (Int) -> Void = { _ in }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { onHoverRow(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { onHoverRow(-1) }
}

/// Shows one scan: list on the left, ring on the right, tray below the ring.
final class BrowserController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSMenuItemValidation,
                               QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let source: Source
    let model: BrowserModel
    private let center: ScanCenter
    private let settings: Settings
    var onHome: () -> Void = {}
    /// Tests replace this, so that nothing outside their own folder can be touched.
    var protection = Protection()

    let ring = RingView()
    let tray = TrayView()
    let table = ItemTable()
    private let crumbs = NSStackView()
    private let backButton = Style.iconButton("chevron.left", "Back", nil, #selector(BrowserController.goBack(_:)))
    private let forwardButton = Style.iconButton("chevron.right", "Forward", nil, #selector(BrowserController.goForward(_:)))
    private let rescanButton = Style.iconButton("arrow.clockwise", "Scan this folder again", nil, #selector(BrowserController.rescanFolder(_:)))
    private let info = Style.label("", size: 11, color: .secondaryLabelColor)
    private let banner = NSStackView()
    private let bannerText = Style.label("", size: 12)
    private let bannerButton = NSButton(title: "", target: nil, action: nil)
    private var bannerAction: () -> Void = {}
    private var bannerDismissed = false
    private(set) var rows: [BrowserModel.Row] = []
    private var shownFolder: NodeID = -1
    private var countdown: Timer?
    private var cancelDeleting: (() -> Void)?
    private(set) var isDeleting = false

    init(source: Source, model: BrowserModel, center: ScanCenter, settings: Settings = .shared) {
        self.source = source; self.model = model; self.center = center; self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    override func loadView() {
        view = NSView()
        for b in [backButton, forwardButton, rescanButton] { b.target = self }
        crumbs.orientation = .horizontal; crumbs.spacing = 2
        crumbs.setClippingResistancePriority(.defaultLow, for: .horizontal)
        crumbs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil; table.rowHeight = 28; table.style = .inset; table.backgroundColor = .clear
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(doubleClick)
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        table.onHoverRow = { [weak self] r in self?.ring.hovered = self?.node(atRow: r) }
        table.setAccessibilityLabel("Items in this folder, largest first")
        let menu = NSMenu(); menu.delegate = self; table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false

        banner.orientation = .horizontal; banner.spacing = 8
        banner.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 10)
        banner.wantsLayer = true; banner.layer?.cornerRadius = 10
        banner.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        bannerButton.bezelStyle = .rounded; bannerButton.controlSize = .small; bannerButton.target = self; bannerButton.action = #selector(pressBanner)
        let close = Style.iconButton("xmark", "Hide this message", self, #selector(closeBanner))
        banner.setViews([bannerText, bannerButton, close], in: .leading)

        let line = NSBox(); line.boxType = .separator
        let split = NSBox(); split.boxType = .separator
        view.add(backButton, forwardButton, crumbs, rescanButton, line, scroll, split, info, ring, tray, banner)
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), backButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            backButton.widthAnchor.constraint(equalToConstant: 24), backButton.heightAnchor.constraint(equalToConstant: 24),
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4), forwardButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 24), forwardButton.heightAnchor.constraint(equalToConstant: 24),
            crumbs.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 10), crumbs.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            crumbs.trailingAnchor.constraint(lessThanOrEqualTo: rescanButton.leadingAnchor, constant: -10),
            rescanButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16), rescanButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor), line.trailingAnchor.constraint(equalTo: view.trailingAnchor), line.topAnchor.constraint(equalTo: backButton.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 320), scroll.bottomAnchor.constraint(equalTo: info.topAnchor, constant: -8),
            info.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), info.trailingAnchor.constraint(equalTo: split.leadingAnchor, constant: -10),
            info.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            split.leadingAnchor.constraint(equalTo: scroll.trailingAnchor), split.widthAnchor.constraint(equalToConstant: 1),
            split.topAnchor.constraint(equalTo: line.bottomAnchor), split.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ring.leadingAnchor.constraint(equalTo: split.trailingAnchor), ring.trailingAnchor.constraint(equalTo: view.trailingAnchor), ring.topAnchor.constraint(equalTo: line.bottomAnchor),
            ring.bottomAnchor.constraint(equalTo: tray.topAnchor, constant: 10),
            tray.centerXAnchor.constraint(equalTo: ring.centerXAnchor), tray.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            tray.widthAnchor.constraint(equalToConstant: 440),
            banner.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 10), banner.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualTo: ring.widthAnchor, constant: -24),
        ])

        ring.onHover = { [weak self] n in self?.follow(n) }
        ring.onOpen = { [weak self] n in self?.model.open(n) }
        ring.onUp = { [weak self] in self?.goUp(nil) }
        ring.onReveal = { [weak self] n in self?.reveal(n) }
        ring.onToggleSmall = { [weak self] in self?.model.toggleSmall() }
        ring.menuFor = { [weak self] n in self?.menu(for: n) }
        ring.dragImage = { [weak self] n in self?.icon(n) ?? NSImage() }
        tray.onDrop = { [weak self] n in self?.collect(n) }
        tray.onReview = { [weak self] in self?.reviewTray(nil) }
        tray.onDelete = { [weak self] in self?.deleteTray(nil) }
        tray.onCancel = { [weak self] in self?.cancelDelete() }
        view.addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(pinch(_:))))
        model.onChange = { [weak self] in self?.refresh() }
        ring.model = model
        updateBanner()
        refresh()
    }

    override func viewDidAppear() { super.viewDidAppear(); view.window?.makeFirstResponder(table) }

    // MARK: Showing the model

    func refresh() {
        let keep = selectedNode
        let moved = shownFolder != model.folder
        let previous = shownFolder
        rows = model.rows
        table.reloadData()
        ring.reload(animated: moved && previous >= 0)
        shownFolder = model.folder
        // After going up, the folder we came from stays selected.
        if let n = moved ? previous : keep, let r = rows.firstIndex(of: .item(n)) { select(r) } else if !rows.isEmpty { select(0) }
        backButton.isEnabled = model.canGoBack; forwardButton.isEnabled = model.canGoForward
        rescanButton.isEnabled = !model.tree.isVirtual(model.folder) && model.canChange
        fillCrumbs()
        tray.count = model.tray.count; tray.size = model.traySize
        if tray.phase == .collecting { tray.toTrash = settings.moveToTrash }
        tray.names = model.tray.prefix(2).map(model.tree.name)
        tray.isSynced = model.traySynced
        tray.holdsSnapshots = !model.trayVirtual.isEmpty
        tray.refresh()
        showInfo(selectedNode)
        if let panel = previewPanel, panel.isVisible { panel.reloadData() }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func displayName(_ n: NodeID) -> String { n == FileTree.root ? source.name : model.tree.name(n) }

    private func fillCrumbs() {
        crumbs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func crumb(_ title: String, _ help: String, _ tag: Int, bold: Bool = false) {
            let b = NSButton(title: title, target: self, action: #selector(pressCrumb(_:)))
            b.isBordered = false; b.tag = tag; b.toolTip = help
            b.font = .systemFont(ofSize: 13, weight: bold ? .semibold : .regular)
            b.contentTintColor = bold ? .labelColor : .secondaryLabelColor
            (b.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingMiddle
            b.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
            if !crumbs.arrangedSubviews.isEmpty { crumbs.addArrangedSubview(Style.label("›", color: .tertiaryLabelColor)) }
            crumbs.addArrangedSubview(b)
        }
        crumb("Disks", "Back to disks and folders", -1)
        var chain = model.tree.ancestry(model.folder)
        if chain.count > 5 {
            let first = chain[0]
            crumb(displayName(first), model.tree.path(first), Int(first))
            chain = Array(chain.suffix(3))
            crumb("…", model.tree.path(model.tree.parent(chain[0]) ?? 0), Int(model.tree.parent(chain[0]) ?? 0))
        }
        for n in chain { crumb(displayName(n), model.tree.path(n), Int(n), bold: n == model.folder) }
    }

    /// The pointer moved over the ring: show the same item in the list and below it.
    private func follow(_ n: NodeID?) {
        showInfo(n ?? selectedNode)
        guard let n else { return }
        // Highlight the visible row that contains the item.
        for a in model.tree.ancestry(n).reversed() { if let r = rows.firstIndex(of: .item(a)) { select(r); ring.hovered = n; return } }
    }

    private func showInfo(_ n: NodeID?) {
        guard let n else { info.stringValue = ""; return }
        let f = model.tree.flags(n)
        var parts: [String] = []
        switch model.tree.virtualKind(n) {
        case .purgeable: parts = ["Caches and snapshots. macOS frees them when space is needed."]
        case .otherVolumes: parts = ["Used by other volumes of the same disk, some of them hidden."]
        case .stillHidden: parts = ["Used, but not found in any file TreeRing could read."]
        case .snapshots: parts = ["Local backups by date. macOS does not report their size."]
        case .snapshot(let name): parts = [name]
        case .hidden: parts = ["Used space that does not belong to a readable file."]
        case nil:
            parts = [(model.tree.path(n) as NSString).abbreviatingWithTildeInPath]
            if f.contains(.directory) { parts.append(plural(model.tree.fileCount(n), "file", "files")) }
            if f.contains(.restricted) { parts.append("not readable") }
            if f.contains(.mountPoint) { parts.append("another disk") }
            if f.contains(.dataless) { parts.append("stored in the cloud") }
            if f.contains(.sharedPrimary) { parts.append("shares its space with a copy") }
            if f.contains(.sharedSecondary) { parts.append("shares the space of another copy, counted there") }
        }
        info.stringValue = parts.joined(separator: " · ")
        info.toolTip = info.stringValue
    }

    private func updateBanner() {
        let root = model.tree
        let someRestricted = source.volume != nil && source.path == "/"
        if bannerDismissed || !someRestricted { banner.isHidden = true; return }
        if !DiskAccess.isFull {
            banner.isHidden = false
            bannerText.stringValue = "macOS hides some private folders from TreeRing."
            bannerButton.title = "Allow Full Access…"
            bannerAction = { NSWorkspace.shared.open(DiskAccess.settingsURL) }
        } else if !source.asAdministrator, root.children(FileTree.root).contains(where: { root.virtualKind($0) == .hidden && root.size($0) > root.size(FileTree.root) / 10 }) {
            banner.isHidden = false
            bannerText.stringValue = "Some space belongs to macOS or other users."
            bannerButton.title = "Scan as Administrator…"
            bannerAction = { [weak self] in self?.scanAsAdministrator(nil) }
        } else { banner.isHidden = true }
    }
    @objc private func pressBanner() { bannerAction() }
    @objc private func closeBanner() { bannerDismissed = true; banner.isHidden = true }

    // MARK: List

    func node(atRow r: Int) -> NodeID? { rows.indices.contains(r) ? { if case .item(let n) = $0 { return n }; return nil }(rows[r]) : nil }
    var selectedNode: NodeID? { node(atRow: table.selectedRow) }
    /// What a command applies to: the clicked row, then the piece of the ring under the pointer, then the selected row.
    var target: NodeID? {
        if table.clickedRow >= 0, let n = node(atRow: table.clickedRow) { return n }
        if let n = ring.pointed, n != model.folder, !model.tree.isRemoved(n), model.tree.isInside(n, model.folder) { return n }
        return selectedNode
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? RowCell ?? { let c = RowCell(); c.identifier = id; return c }()
        cell.alphaValue = 1
        cell.name.textColor = .labelColor
        cell.name.font = .systemFont(ofSize: 13)
        switch rows[row] {
        case .item(let n):
            let flags = model.tree.flags(n)
            let segment = ring.index.all.first { $0.node == n && $0.ring == 0 }
            let color = segment.map(ring.color) ?? (flags.contains(.directory) && !model.isClosedPackage(n) ? Style.ring(hue: 1, ring: 1, dark: view.isDark) : Style.file(ring: 0, dark: view.isDark))
            cell.dot.layer?.backgroundColor = (flags.contains(.restricted) ? NSColor.systemPurple : color).cgColor
            cell.name.stringValue = model.tree.name(n) + (flags.contains(.sharedPrimary) || flags.contains(.sharedSecondary) ? "  ⧉" : "")
            if flags.contains(.restricted) { cell.name.textColor = .systemPurple }
            if case .snapshot = model.tree.virtualKind(n) { cell.size.stringValue = "" }
            else if model.tree.virtualKind(n) == .snapshots { cell.size.stringValue = "\(model.tree.children(n).count)" }
            else { cell.size.stringValue = SizeText.string(model.tree.size(n)) }
            let chosen = model.isInTray(n)
            if chosen { cell.alphaValue = 0.4 }
            cell.setAccessibilityLabel("\(cell.name.stringValue), \(cell.size.stringValue)\(chosen ? ", in the tray" : "")")
        case .small(let count, let size):
            cell.dot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
            cell.name.stringValue = "\(plural(count, "small item", "small items"))…"
            cell.name.textColor = .secondaryLabelColor
            cell.size.stringValue = SizeText.string(size)
        case .free(let bytes):
            cell.dot.layer?.backgroundColor = NSColor.clear.cgColor
            cell.name.stringValue = "Free space"
            cell.name.textColor = .secondaryLabelColor
            cell.size.stringValue = SizeText.string(bytes)
        }
        cell.name.toolTip = cell.name.stringValue
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        showInfo(selectedNode)
        previewNode = nil
        if NSApp.currentEvent?.type == .keyDown { ring.hovered = selectedNode }
        if let panel = previewPanel, panel.isVisible { panel.reloadData() }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let n = node(atRow: row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(n), forType: .treeRingItem)
        return item
    }

    @objc private func doubleClick() { if table.clickedRow >= 0 { activate(row: table.clickedRow) } }

    func activate(row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .item(let n): model.open(n)
        case .small: model.toggleSmall()
        case .free: break
        }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch e.keyCode {
        case 36, 76: activate(row: table.selectedRow)                       // Return, Enter
        case 49: togglePreview(nil)                                         // Space
        case 53: if tray.phase != .collecting { cancelDelete() } else { return false }   // Escape
        case 115: if !rows.isEmpty { select(0) }                            // Home
        case 119: if !rows.isEmpty { select(rows.count - 1) }               // End
        case 116, 121:                                                      // Page Up, Page Down
            let page = max(1, Int(table.visibleRect.height / table.rowHeight) - 1)
            if !rows.isEmpty { select(min(rows.count - 1, max(0, table.selectedRow + (e.keyCode == 121 ? page : -page)))) }
        default: return false
        }
        return true
    }

    private func icon(_ n: NodeID) -> NSImage {
        let i = model.tree.isVirtual(n) ? Style.symbol("internaldrive", "", size: 24) : NSWorkspace.shared.icon(forFile: model.tree.path(n))
        i.size = NSSize(width: 32, height: 32)
        return i
    }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let n = node(atRow: table.clickedRow) else { return }
        fill(menu, n)
    }
    private func menu(for n: NodeID) -> NSMenu { let m = NSMenu(); fill(m, n); return m }

    private func fill(_ m: NSMenu, _ n: NodeID) {
        m.autoenablesItems = false
        let real = !model.tree.isVirtual(n)
        if model.canOpen(n) { m.addItem(BlockItem("Open") { [weak self] in self?.model.open(n) }) }
        if model.isClosedPackage(n) { m.addItem(BlockItem("Show Package Contents") { [weak self] in self?.model.openPackage(n) }) }
        if real {
            m.addItem(BlockItem("Quick Look") { [weak self] in self?.preview(n) })
            m.addItem(BlockItem("Show in Finder") { [weak self] in self?.reveal(n) })
            m.addItem(BlockItem("Copy Path") { [weak self] in self?.copyPath(of: n) })
            if model.tree.isDirectory(n) { m.addItem(BlockItem("Open in Terminal") { [weak self] in self?.openTerminal(n) }) }
        }
        m.addItem(.separator())
        if model.tray.contains(n) { m.addItem(BlockItem("Take out of Tray", enabled: !model.isLocked) { [weak self] in self?.model.removeFromTray(n) }) }
        else {
            let no = model.objection(to: n)
            let item = BlockItem("Put in Tray", enabled: no == nil && !model.isInTray(n) && !model.isLocked) { [weak self] in self?.collect(n) }
            item.toolTip = no
            m.addItem(item)
        }
        if real, model.tree.isDirectory(n) {
            m.addItem(.separator())
            m.addItem(BlockItem("Scan This Folder Again", enabled: model.canChange) { [weak self] in self?.rescan(n) })
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let real = target.map { !model.tree.isVirtual($0) } ?? false
        switch item.action {
        case #selector(goBack(_:)): return model.canGoBack
        case #selector(goForward(_:)): return model.canGoForward
        case #selector(goUp(_:)): return true
        case #selector(openSelected(_:)): return target.map(model.canOpen) ?? false
        case #selector(togglePreview(_:)), #selector(showInFinder(_:)), #selector(copy(_:)): return real
        case #selector(toggleTray(_:)):
            let inside = target.map(model.tray.contains) ?? false
            item.title = inside ? "Take out of Tray" : "Put in Tray"
            return target != nil && !model.isLocked
        case #selector(collectAll(_:)): return !model.isLocked && !model.tree.isVirtual(model.folder)
        case #selector(reviewTray(_:)), #selector(emptyTray(_:)), #selector(deleteTray(_:)): return !model.tray.isEmpty && !model.isLocked
        case #selector(rescanFolder(_:)): return model.canChange && !model.tree.isVirtual(model.folder)
        case #selector(rescanAll(_:)): return model.canChange
        case #selector(scanAsAdministrator(_:)): return model.canChange && source.volume?.isNetwork != true
        case #selector(exportCSV(_:)): return !model.tree.isVirtual(model.folder)
        case #selector(toggleSmallItems(_:)):
            item.title = model.showsSmall ? "Group Small Items" : "Show Small Items"
            return model.hasSmall && !settings.alwaysShowSmall
        case #selector(alwaysShowSmall(_:)): item.state = settings.alwaysShowSmall ? .on : .off; return true
        default: return true
        }
    }

    // MARK: Commands

    @objc func goBack(_ sender: Any?) { model.goBack() }
    @objc func goForward(_ sender: Any?) { model.goForward() }
    @objc func goUp(_ sender: Any?) { if model.canGoUp { model.goUp() } else { onHome() } }
    @objc func openSelected(_ sender: Any?) { if let n = target { model.open(n) } }
    @objc func showInFinder(_ sender: Any?) { if let n = target { reveal(n) } }
    @objc func copy(_ sender: Any?) { if let n = target { copyPath(of: n) } }
    @objc func toggleSmallItems(_ sender: Any?) { model.toggleSmall() }
    @objc func alwaysShowSmall(_ sender: Any?) { settings.alwaysShowSmall.toggle(); refresh() }
    @objc func emptyTray(_ sender: Any?) { model.emptyTray() }
    @objc func toggleTray(_ sender: Any?) {
        guard let n = target else { return }
        if model.tray.contains(n) { model.removeFromTray(n) } else { collect(n) }
    }
    @objc func collectAll(_ sender: Any?) {
        let refused = model.addToTray(model.tree.sortedChildren(model.folder).filter { !model.tree.isVirtual($0) }).count
        if refused > 0 { tray.say("\(plural(refused, "item", "items")) must stay") }
    }
    @objc private func pressCrumb(_ b: NSButton) { if b.tag < 0 { onHome() } else { model.open(NodeID(b.tag)) } }

    @objc private func pinch(_ g: NSMagnificationGestureRecognizer) {
        guard g.state == .ended else { return }
        if g.magnification > 0.15 { openSelected(nil) } else if g.magnification < -0.15 { goUp(nil) }
    }

    private func reveal(_ n: NodeID) {
        guard !model.tree.isVirtual(n) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.tree.path(n))])
    }
    private func copyPath(of n: NodeID) {
        guard !model.tree.isVirtual(n) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.tree.path(n), forType: .string)
    }
    private func openTerminal(_ n: NodeID) {
        NSWorkspace.shared.open([URL(fileURLWithPath: model.tree.path(n), isDirectory: true)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    func collect(_ n: NodeID) {
        guard !model.isLocked else { return }
        if let no = model.addToTray(n) { tray.say(no) }
    }

    @objc func reviewTray(_ sender: Any?) {
        guard !model.tray.isEmpty, !model.isLocked else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = TrayListController(model)
        reviewing = p
        p.show(relativeTo: tray.bounds, of: tray, preferredEdge: .maxY)
    }

    private var reviewing: NSPopover?

    @objc func rescanAll(_ sender: Any?) { guard model.canChange else { return }; center.scan(source, asAdministrator: false); onHome() }
    @objc func scanAsAdministrator(_ sender: Any?) { guard model.canChange else { return }; center.scan(source, asAdministrator: true); onHome() }
    @objc func rescanFolder(_ sender: Any?) {
        if model.folder == FileTree.root { rescanAll(sender) } else { rescan(model.folder) }
    }

    /// Scans one folder again and puts the new result in its place.
    func rescan(_ n: NodeID, then done: @escaping () -> Void = {}) {
        guard !model.isLocked, !model.tree.isVirtual(n), !model.tree.isRemoved(n) else { return }
        let path = model.tree.path(n)
        model.rescans += 1
        rescanButton.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DiskScanner(path: path).run() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.model.rescans -= 1
                    switch result {
                    case .success(let t): self.model.graft(t, at: n)
                    case .failure(ScanError.cannotOpen(_, ENOENT)): self.model.markMissing(n)
                    case .failure(let e): self.tray.say(ScanCenter.explain(e))
                    }
                    self.refresh()
                    done()
                    self.updateDiskNumbers()
                }
            }
        }
    }

    @objc func exportCSV(_ sender: Any?) {
        guard let window = view.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(displayName(model.folder)).csv"
        panel.message = "Saves every item of 1 MB or more in the current folder."
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let url = panel.url, let self else { return }
            do { try CSVExport.write(model.tree, from: model.folder, minimum: 1_000_000, to: url) }
            catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    // MARK: Deleting

    @objc func deleteTray(_ sender: Any?) {
        guard tray.phase == .collecting, view.window?.attachedSheet == nil, model.lock() else { return }
        reviewing?.close()
        // Decided now: changing the setting later must not change what was announced.
        let toTrash = settings.moveToTrash
        tray.toTrash = toTrash
        var left = 5
        tray.phase = .countdown(left)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, case .countdown = self.tray.phase else { t.invalidate(); return }
                left -= 1
                if left > 0 { self.tray.phase = .countdown(left) } else { t.invalidate(); self.deleteNow(toTrash: toTrash) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        countdown = t
        refresh()
        tray.announce("Deleting starts in five seconds. Press Escape to cancel.")
    }

    func cancelDelete() {
        if case .countdown = tray.phase { stopCountdown() } else { cancelDeleting?() }
    }

    func stopDeleting() { stopCountdown(); cancelDeleting?() }

    /// Also called when the window closes, a sheet opens or the app is about to quit.
    func stopCountdown() {
        guard case .countdown = tray.phase else { return }
        countdown?.invalidate(); countdown = nil
        model.unlock()
        tray.phase = .collecting
        refresh()
    }

    private func deleteNow(toTrash: Bool) {
        countdown = nil
        isDeleting = true
        tray.phase = .deleting
        let files = model.trayFiles, virtual = model.trayVirtual, volume = model.volume, protection = protection
        let stop = StopFlag()
        cancelDeleting = { stop.set() }
        DispatchQueue.global(qos: .userInitiated).async {
            var outcome = Deleter.delete(files, toTrash: toTrash, protection: protection, isCancelled: { stop.isSet })
            if !virtual.isEmpty, !stop.isSet, let volume {
                let commands = Administrator.commands(for: virtual, volume: volume)
                if !commands.isEmpty {
                    let p = Administrator.process(script: Administrator.script(commands), prompt: "TreeRing wants to free space held by local snapshots.")
                    do { try Administrator.run(p) } catch {
                        outcome.failures.append(.init(path: "Local snapshots", message: ScanCenter.explainInBackground(error)))
                    }
                }
            }
            let result = outcome
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finishDeleting(result, toTrash: toTrash) } }
        }
    }

    private func finishDeleting(_ outcome: Deleter.Outcome, toTrash: Bool) {
        cancelDeleting = nil
        isDeleting = false
        let before = model.tree.size(FileTree.root)
        let partly = model.apply(outcome)
        tray.phase = .collecting
        refresh()
        for n in partly { rescan(n) }
        if outcome.failures.isEmpty, before > model.tree.size(FileTree.root) { tray.say((toTrash ? "Moved to the Trash: " : "Removed ") + SizeText.string(before - model.tree.size(FileTree.root)), done: true) }
        else if !outcome.failures.isEmpty { report(outcome.failures) }
        // macOS updates its own numbers a little later.
        for delay in [0.5, 6, 45] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.updateDiskNumbers() } }
    }

    private func report(_ failures: [Deleter.Failure]) {
        guard let window = view.window else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "\(plural(failures.count, "item", "items")) could not be deleted"
        a.informativeText = failures.prefix(8).map { "\(($0.path as NSString).abbreviatingWithTildeInPath)\n\($0.message)" }.joined(separator: "\n\n")
            + (failures.count > 8 ? "\n\nand \(failures.count - 8) more" : "")
        a.beginSheetModal(for: window)
    }

    private func updateDiskNumbers() {
        guard source.volume != nil, !isDeleting, tray.phase == .collecting else { return }
        let path = source.path
        DispatchQueue.global(qos: .utility).async {
            let names = Snapshots.list(volume: path), volume = Volumes.info(path: path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let volume, !self.isDeleting, self.tray.phase == .collecting else { return }
                    self.model.update(volume: volume, snapshots: names)
                }
            }
        }
    }

    // MARK: Quick Look

    private var previewNode: NodeID?
    private var previewPanel: QLPreviewPanel? { QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil }

    @objc func togglePreview(_ sender: Any?) {
        if let panel = previewPanel, panel.isVisible { panel.orderOut(nil); return }
        if let n = target { preview(n) }
    }

    private func preview(_ n: NodeID) {
        guard !model.tree.isVirtual(n), let panel = QLPreviewPanel.shared() else { return }
        previewNode = n
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }
    /// What the preview shows; also used by the tests.
    var previewedNode: NodeID? { previewNode ?? selectedNode }

    /// The panel does not keep its data source alive, so it must go before this page does.
    func closePreview() {
        guard let panel = previewPanel, panel.dataSource === self else { return }
        panel.orderOut(nil); panel.dataSource = nil; panel.delegate = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.delegate = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil; previewNode = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewedNode.map { model.tree.isVirtual($0) ? 0 : 1 } ?? 0
    }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewedNode.map { URL(fileURLWithPath: model.tree.path($0)) as NSURL }
    }
    /// Arrow keys keep working in the list while the preview is open.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 49 { panel.orderOut(nil); return true }
        if event.keyCode == 125 || event.keyCode == 126 { previewNode = nil; table.keyDown(with: event); panel.reloadData(); return true }
        return false
    }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

extension ScanCenter {
    nonisolated static func explainInBackground(_ e: Error) -> String {
        if case Administrator.Failure.failed(let text) = e { return text }
        if case Administrator.Failure.refused = e { return "Administrator access was not given." }
        return e.localizedDescription
    }
}
