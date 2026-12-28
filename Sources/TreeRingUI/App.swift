import AppKit
import ScanCore

public enum TreeRingApp {
    @MainActor public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// The window: start page or one open scan.
final class MainController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let center: ScanCenter
    private let settings: Settings
    let home: HomeController
    private(set) var browser: BrowserController?
    private var openWhenDone: Source?

    init(settings: Settings = .shared) {
        self.settings = settings
        center = ScanCenter(settings: settings)
        home = HomeController(center)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "TreeRing"
        w.minSize = NSSize(width: 860, height: 600)
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        super.init(window: w)
        w.delegate = self
        let drop = DropView()
        drop.onDrop = { [weak self] paths in paths.forEach { self?.scan(path: $0) } }
        w.contentView = drop
        w.center()
        if settings === Settings.shared { w.setFrameAutosaveName("main") }
        NotificationCenter.default.addObserver(forName: Settings.changed, object: settings, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.browser?.refresh() }
        }
        home.onOpen = { [weak self] s in self?.open(s) }
        home.onChooseFolder = { [weak self] in self?.scanFolder(nil) }
        center.onChange = { [weak self] in self?.home.reload() }
        center.onFinished = { [weak self] s in
            guard let self, openWhenDone === s, browser == nil else { return }
            open(s)
        }
        center.onLost = { [weak self] s in
            guard let self, let b = browser, b.source === s else { return }
            b.stopDeleting()
            leaveBrowser()
        }
        show(home)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func show(_ c: NSViewController) {
        guard let content = window?.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        c.view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(c.view)
        NSLayoutConstraint.activate([
            c.view.leadingAnchor.constraint(equalTo: content.leadingAnchor), c.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            c.view.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor), c.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    func open(_ s: Source) {
        guard let model = s.model else { return }
        let b = BrowserController(source: s, model: model, center: center, settings: settings)
        b.onHome = { [weak self] in self?.goHome(nil) }
        browser = b
        openWhenDone = nil
        show(b)
        window?.title = s.name
        window?.makeFirstResponder(b.table)
    }

    @objc func goHome(_ sender: Any?) {
        guard browser?.isDeleting != true else { return }
        leaveBrowser()
    }

    private func leaveBrowser() {
        browser?.stopCountdown()
        browser?.closePreview()
        browser = nil
        window?.title = "TreeRing"
        show(home)
        home.reload()
    }

    func scan(path: String) {
        guard browser?.isDeleting != true else { return }
        let real = DiskScanner.realPath(path)
        let s = center.sources.first { $0.path == real } ?? center.addFolder(real)
        if browser != nil { goHome(nil) }
        openWhenDone = s
        center.scan(s)
    }

    @objc func scanFolder(_ sender: Any?) {
        guard let window else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true; p.prompt = "Scan"
        p.beginSheetModal(for: window) { [weak self] r in if r == .OK { p.urls.forEach { self?.scan(path: $0.path) } } }
    }

    // The countdown must never run where its Cancel button cannot be seen or used.
    func windowWillClose(_ n: Notification) { browser?.stopCountdown() }
    func windowWillBeginSheet(_ n: Notification) { browser?.stopCountdown() }
    func windowWillMiniaturize(_ n: Notification) { browser?.stopCountdown() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(goHome(_:)) ? browser != nil && browser?.isDeleting != true : true }

    /// Why quitting now would lose something, if it would.
    var unfinished: (title: String, text: String)? {
        if browser?.isDeleting == true { return ("Files are being deleted", "If you quit now, some items will stay on the disk.") }
        if center.sources.contains(where: \.isScanning) { return ("A scan is running", "If you quit now, it will not be completed.") }
        if center.sources.contains(where: { $0.model?.tray.isEmpty == false }) { return ("There are items in the tray", "Nothing has been deleted yet. Quitting empties the tray, and the items stay on the disk.") }
        return nil
    }
}

final class DropView: NSView {
    var onDrop: ([String]) -> Void = { _ in }
    private var isTarget = false { didSet { layer?.borderWidth = isTarget ? 3 : 0 } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderColor = Style.accent.cgColor
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private func folders(_ i: NSDraggingInfo) -> [String] {
        let urls = i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.map(\.path).filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { isTarget = !folders(s).isEmpty; return isTarget ? .generic : [] }
    override func draggingExited(_ s: NSDraggingInfo?) { isTarget = false }
    override func draggingEnded(_ s: NSDraggingInfo) { isTarget = false }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { let f = folders(s); onDrop(f); return !f.isEmpty }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainController!
    private lazy var settingsWindow = SettingsController()

    func applicationWillFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = MainMenu.make(self)
        main = MainController()
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        _ = AdminScan.helperHash
        main.center.startWatchingDisks()
        main.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func application(_ app: NSApplication, open urls: [URL]) { urls.filter(\.isFileURL).forEach { main.scan(path: $0.path) }; main.showWindow(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { main.showWindow(nil); return true }
    func applicationDidHide(_ n: Notification) { main.browser?.stopCountdown() }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        main.browser?.stopCountdown()
        guard let u = main.unfinished else { return .terminateNow }
        let a = NSAlert()
        a.messageText = u.title; a.informativeText = u.text
        a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Quit Anyway")
        if a.runModal() == .alertSecondButtonReturn { return .terminateNow }
        main.showWindow(nil)
        return .terminateCancel
    }
    @objc func showSettings(_ s: Any?) { settingsWindow.showWindow(nil); settingsWindow.window?.makeKeyAndOrderFront(nil) }
    @objc func showMain(_ s: Any?) { main.showWindow(nil) }
    @objc func showGuide(_ s: Any?) { GuideController.shared.showWindow(nil) }
    @objc func openDiskUtility(_ s: Any?) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app"), configuration: .init())
    }
}

enum MainMenu {
    @MainActor static func make(_ delegate: AppDelegate?) -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let top = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem); top.submenu = m; bar.addItem(top)
            return m
        }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, to: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods; i.target = to
            return i
        }
        func arrow(_ code: Int) -> String { String(UnicodeScalar(UInt32(code))!) }
        typealias B = BrowserController
        let line = NSMenuItem.separator
        _ = menu("TreeRing", [
            item("About TreeRing", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ",", to: delegate), line(),
            item("Hide TreeRing", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(), item("Quit TreeRing", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = menu("File", [
            item("Scan Folder…", #selector(MainController.scanFolder(_:)), "o"), line(),
            item("Scan This Folder Again", #selector(B.rescanFolder(_:)), "r"), item("Scan Everything Again", #selector(B.rescanAll(_:)), "r", [.command, .shift]),
            item("Scan as Administrator…", #selector(B.scanAsAdministrator(_:))), line(),
            item("Quick Look", #selector(B.togglePreview(_:)), "y"), item("Show in Finder", #selector(B.showInFinder(_:)), "f", [.command, .shift]),
            item("Export to CSV…", #selector(B.exportCSV(_:)), "e"), line(),
            item("Open Disk Utility", #selector(AppDelegate.openDiskUtility(_:)), to: delegate), line(), item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = menu("Edit", [item("Copy Path", #selector(B.copy(_:)), "c")])
        _ = menu("Go", [
            item("Back", #selector(B.goBack(_:)), "["), item("Forward", #selector(B.goForward(_:)), "]"),
            item("Up One Folder", #selector(B.goUp(_:)), arrow(NSUpArrowFunctionKey)), item("Open", #selector(B.openSelected(_:)), arrow(NSDownArrowFunctionKey)),
            item("Disks and Folders", #selector(MainController.goHome(_:)), "d", [.command, .shift]), line(),
            item("Show Small Items", #selector(B.toggleSmallItems(_:)), "s", [.command, .option]), item("Always Show Small Items", #selector(B.alwaysShowSmall(_:))),
        ])
        _ = menu("Tray", [
            item("Put in Tray", #selector(B.toggleTray(_:)), "\u{8}"), item("Put Everything Here in Tray", #selector(B.collectAll(_:))), line(),
            item("Review Tray", #selector(B.reviewTray(_:)), "t"), item("Empty Tray, Keep Files", #selector(B.emptyTray(_:))), line(),
            item("Delete Items in Tray…", #selector(B.deleteTray(_:)), "\u{8}", [.command, .shift]),
        ])
        NSApp?.windowsMenu = menu("Window", [item("TreeRing", #selector(AppDelegate.showMain(_:)), "0", to: delegate), item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))),
                                            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])])
        NSApp?.helpMenu = menu("Help", [item("TreeRing Guide", #selector(AppDelegate.showGuide(_:)), "?", to: delegate)])
        return bar
    }
}
