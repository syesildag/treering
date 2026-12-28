import AppKit
import Foundation
import Testing
@testable import ScanCore
@testable import TreeRingUI

/// Saves a picture of a view when TREERING_SHOTS names a folder.
@MainActor func shoot(_ view: NSView, _ name: String, dark: Bool = false) {
    guard let dir = ProcessInfo.processInfo.environment["TREERING_SHOTS"] else { return }
    let window = view.window
    window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.layoutSubtreeIfNeeded()
    // Always as sharp as a Retina screen, whatever screen is attached.
    func bitmap() -> NSBitmapImageRep {
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        r.size = view.bounds.size
        return r
    }
    let rep = bitmap(), flat = bitmap()
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
        let c = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = c
        NSColor.windowBackgroundColor.setFill(); view.bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: rep)
    }
    // The snapshot has no window background, so put one behind it.
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: flat)
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); view.bounds.fill() }
    rep.draw(in: view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    try! flat.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
}

@MainActor func waitUntil(_ seconds: Double = 15, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if done() { return true }; try? await Task.sleep(nanoseconds: 20_000_000) }
    return done()
}

@MainActor @Suite struct WindowTests {
    init() { _ = NSApplication.shared }

    func open(_ f: Fixture) async -> (MainController, BrowserController) {
        let main = MainController(settings: f.settings)
        main.scan(path: f.path)
        #expect(await waitUntil { main.browser != nil })
        let b = main.browser!
        main.window!.contentView!.layoutSubtreeIfNeeded()
        return (main, b)
    }

    @Test func scanOpensAndKeyboardWorks() async {
        let f = Fixture(); let (main, b) = await open(f)
        #expect(b.rows.count == 5); #expect(b.selectedNode == b.model.node(f, "big"))
        shoot(main.window!.contentView!, "browser-light"); shoot(main.window!.contentView!, "browser-dark", dark: true)
        func key(_ code: UInt16, _ chars: String = "") {
            b.table.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!)
        }
        key(36); #expect(b.model.folder == b.model.node(f, "big"))
        key(119); #expect(b.table.selectedRow == b.rows.count - 1)
        key(115); #expect(b.table.selectedRow == 0)
        key(121); key(116); #expect(b.table.selectedRow == 0)
        b.goUp(nil); #expect(b.model.folder == 0); #expect(b.selectedNode == b.model.node(f, "big"))   // where we came from
        b.goUp(nil); #expect(main.browser == nil)                                                       // back on the start page
    }

    @Test func ringMatchesTheList() async {
        let f = Fixture(); let (_, b) = await open(f)
        let g = b.ring.geometry
        for s in b.ring.index.all where s.ring == 0 {
            let a = g.degrees((s.start + s.end) / 2) * .pi / 180, r = g.inner + g.thickness / 2
            let hit = b.ring.segment(at: NSPoint(x: g.center.x + cos(a) * r, y: g.center.y + sin(a) * r))
            #expect(hit.segment == s)
            #expect(b.rows.contains(.item(s.node!)))
        }
        #expect(b.ring.segment(at: g.center).middle)
        #expect(b.ring.bounds.contains(CGPoint(x: g.center.x, y: g.center.y + g.inner + CGFloat(g.rings) * g.thickness)))
    }

    @Test func countdownCanBeCancelled() async {
        let f = Fixture(); let (main, b) = await open(f)
        b.collect(b.model.node(f, "big")); #expect(b.tray.count == 1)
        shoot(main.window!.contentView!, "tray")
        b.deleteTray(nil); #expect(b.tray.phase == .countdown(5))
        shoot(main.window!.contentView!, "countdown", dark: true)
        b.collect(b.model.node(f, "mid")); #expect(b.model.tray.count == 1)      // locked during the countdown
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        #expect(b.tray.phase == .countdown(4))
        b.cancelDelete(); #expect(b.tray.phase == .collecting)
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        #expect(f.exists("big/video.mov")); #expect(b.model.tray.count == 1)
        #expect(main.unfinished != nil)
    }

    @Test func leavingDuringTheCountdownDeletesNothing() async {
        let f = Fixture(); let (main, b) = await open(f)
        b.collect(b.model.node(f, "big")); b.deleteTray(nil); main.goHome(nil)
        try? await Task.sleep(nanoseconds: 5_600_000_000)
        #expect(f.exists("big/video.mov"))
    }

    @Test func deletesAfterTheCountdown() async {
        let f = Fixture(); let (main, b) = await open(f)
        b.collect(b.model.node(f, "mid")); b.collect(b.model.node(f, "readme.txt"))
        b.deleteTray(nil)
        #expect(await waitUntil(12) { !f.exists("mid") && !b.isDeleting && b.tray.phase == .collecting })
        #expect(!f.exists("readme.txt")); #expect(f.exists("big/video.mov")); #expect(f.exists("Thing.app/Contents/x"))
        #expect(b.model.tray.isEmpty); #expect(b.rows.count == 3)
        #expect(b.model.tree.size(0) == (try! DiskScanner(path: f.path).run()).size(0))
        shoot(main.window!.contentView!, "after-delete")
    }

    @Test func protectedItemsAreExplained() async {
        let f = Fixture(); let (_, b) = await open(f)
        b.protection = Protection(home: f.path)
        b.collect(FileTree.root)
        #expect(b.model.tray.isEmpty); #expect(b.tray.title.stringValue == "Choose items inside this folder.")
    }

    @Test func rescanSeesNewFiles() async {
        let f = Fixture(); let (_, b) = await open(f)
        f.file("mid/new", 2_000_000)
        var finished = false
        b.rescan(b.model.node(f, "mid")) { finished = true }
        #expect(await waitUntil { finished })
        #expect(b.model.tree.find(path: f.path + "/mid/new") != nil)
        #expect(b.model.tree.size(0) == (try! DiskScanner(path: f.path).run()).size(0))
    }

    @Test func startPage() async {
        let f = Fixture(); let center = ScanCenter(settings: f.settings), home = HomeController(center)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentViewController = home; w.setContentSize(NSSize(width: 980, height: 640))
        let gb: Int64 = 1_000_000_000
        center.merge([
            VolumeInfo(path: "/", name: "Macintosh HD", capacity: 245 * gb, free: 47 * gb, purgeable: 20 * gb),
            VolumeInfo(path: "/Volumes/Films", name: "Films", capacity: 2000 * gb, free: 90 * gb, fileSystem: "exfat", isSpinning: true, connection: "USB", hardwareID: "a"),
            VolumeInfo(path: "/Volumes/Server", name: "Server", capacity: 0, free: 0, fileSystem: "smbfs", isNetwork: true),
        ])
        let s = center.addFolder(f.path)
        center.scan(s); #expect(await waitUntil { s.model != nil })
        let broken = center.addFolder(f.path + "/readme.txt"); center.scan(broken)
        #expect(await waitUntil { if case .failed = broken.state { return true }; return false })
        home.reload()
        #expect(center.sources.count == 5)
        shoot(home.view, "home-light"); shoot(home.view, "home-dark", dark: true)
        center.toggleStar(s); #expect(f.settings.starred == [s.path]); center.forgetFolder(s); #expect(f.settings.starred.isEmpty)
        center.merge([]); #expect(center.sources.map(\.path) == [broken.path])
        #expect(home.menu(for: broken).items.contains { $0.title == "Scan Again" || $0.title == "Scan" })
    }

    @Test func spinningDisksTakeTurns() async {
        let f = Fixture(); let center = ScanCenter(settings: f.settings)
        center.merge([VolumeInfo(path: f.path, name: "HDD", capacity: 100_000_000, free: 1, fileSystem: "hfs", isSpinning: true, hardwareID: "disk")])
        let a = center.addFolder(f.path + "/big"), b = center.addFolder(f.path + "/many")
        center.scan(a); center.scan(b)
        #expect(a.isScanning && !b.isScanning && b.isBusy)
        #expect(await waitUntil { a.model != nil && b.model != nil })
    }

    @Test func otherWindows() {
        let f = Fixture(), s = SettingsController(settings: f.settings)
        shoot(s.window!.contentView!, "settings"); shoot(GuideController.shared.window!.contentView!, "guide")
        let menu = MainMenu.make(nil)
        #expect(menu.items.count == 7)
        // No shortcut may be used twice.
        let keys = menu.items.flatMap { $0.submenu!.items }.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.keyEquivalentModifierMask.rawValue)-\($0.keyEquivalent)" }
        #expect(Set(keys).count == keys.count)
    }

    @Test func administratorCommands() {
        #expect(Administrator.quote("it's; rm") == "'it'\\''s; rm'")
        let v = VolumeInfo(path: "/", name: "x", capacity: 10, free: 1)
        #expect(Administrator.commands(for: [.snapshot(name: "com.apple.TimeMachine.2026-12-28-101500.local"), .snapshot(name: "evil; rm")], volume: v)
                == [["/usr/bin/tmutil", "deletelocalsnapshots", "2026-12-28-101500"]])
        #expect(Administrator.commands(for: [.purgeable], volume: v).first?[1] == "thinlocalsnapshots")
        #expect(Administrator.commands(for: [.hidden, .stillHidden, .otherVolumes], volume: v).isEmpty)
    }
}
