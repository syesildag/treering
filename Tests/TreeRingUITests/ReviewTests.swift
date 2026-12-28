import AppKit
import Foundation
import Testing
@testable import ScanCore
@testable import TreeRingUI

/// One test for each problem found in code review.
@MainActor @Suite struct InterfaceReviewTests {
    init() { _ = NSApplication.shared }

    func open(_ f: Fixture) async -> (MainController, BrowserController) {
        let main = MainController(settings: f.settings)
        main.scan(path: f.path)
        #expect(await waitUntil { main.browser != nil })
        main.window!.contentView!.layoutSubtreeIfNeeded()
        return (main, main.browser!)
    }

    @Test func closingOrCoveringTheWindowStopsTheCountdown() async {
        let f = Fixture(); let (main, b) = await open(f)
        let stops: [(String, () -> Void)] = [
            ("close", { main.window!.close() }),
            ("sheet", { main.windowWillBeginSheet(Notification(name: NSWindow.willBeginSheetNotification)) }),
            ("minimise", { main.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification)) }),
        ]
        for (name, stop) in stops {
            b.collect(b.model.node(f, "big")); b.deleteTray(nil)
            #expect(b.tray.phase == .countdown(5), "\(name)")
            stop()
            #expect(b.tray.phase == .collecting && !b.model.isLocked, "\(name)")
        }
        try? await Task.sleep(nanoseconds: 5_600_000_000)
        #expect(f.exists("big/video.mov")); #expect(b.model.tray.count == 1)
    }

    @Test func openedFolderIsNotTheTarget() async {
        let f = Fixture(); let (_, b) = await open(f); let big = b.model.node(f, "big")
        let g = b.ring.geometry, s = b.ring.index.all.first { $0.node == big }!
        let a = g.degrees((s.start + s.end) / 2) * .pi / 180, r = g.inner + g.thickness / 2
        let p = b.ring.convert(NSPoint(x: g.center.x + cos(a) * r, y: g.center.y + sin(a) * r), to: nil)
        let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        b.ring.mouseMoved(with: e)
        #expect(b.target == big)
        b.model.open(big)
        #expect(b.ring.pointed == nil); #expect(b.target == b.selectedNode); #expect(b.target != big)
        b.toggleTray(nil); #expect(b.model.tray == [b.model.node(f, "big/video.mov")])
    }

    @Test func pointerOverTheListDoesNotReplaceTheSelection() async {
        let f = Fixture(); let (_, b) = await open(f)
        b.table.selectRowIndexes([2], byExtendingSelection: false); let chosen = b.selectedNode
        b.table.onHoverRow(1)
        #expect(b.target == chosen)
        b.toggleTray(nil); #expect(b.model.tray == [chosen!]); #expect(b.tray.detail.stringValue.contains(b.model.tree.name(chosen!)))
    }

    @Test func trashChoiceIsFixedWhenTheCountdownStarts() async {
        let f = Fixture(); let (_, b) = await open(f)
        f.settings.moveToTrash = true
        b.collect(b.model.node(f, "mid"))
        #expect(b.tray.detail.stringValue.contains("Trash"))
        f.settings.moveToTrash = false
        #expect(await waitUntil(2) { b.tray.detail.stringValue.contains("for good") })    // the page follows the setting
        b.deleteTray(nil); f.settings.moveToTrash = true
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(!b.tray.toTrash); #expect(b.tray.detail.stringValue.contains("for good"))
        b.cancelDelete(); #expect(b.tray.toTrash)
        b.model.emptyTray()
    }

    @Test func trayIsLockedWhileDeleting() async {
        let f = Fixture(); let (_, b) = await open(f); let m = b.model, mid = m.node(f, "mid"), many = m.node(f, "many")
        b.collect(mid); b.deleteTray(nil)
        m.removeFromTray(mid); m.emptyTray(); m.addToTray(many)
        #expect(m.tray == [mid]); #expect(!m.canChange)
        b.rescan(many); #expect(m.rescans == 0)
        for a in [#selector(BrowserController.toggleTray(_:)), #selector(BrowserController.emptyTray(_:)), #selector(BrowserController.rescanFolder(_:)), #selector(BrowserController.rescanAll(_:))] {
            #expect(!b.validateMenuItem(NSMenuItem(title: "", action: a, keyEquivalent: "")))
        }
        #expect(await waitUntil(10) { !b.isDeleting && b.tray.phase == .collecting && !f.exists("mid") })
        #expect(m.tray.isEmpty); #expect(!b.rows.contains(.item(mid))); #expect(f.exists("many/t1"))
    }

    @Test func rescanBlocksDeletingEvenAfterReopening() async {
        let f = Fixture(); let (main, b) = await open(f); let source = b.source
        b.collect(b.model.node(f, "mid"))
        b.model.rescans = 1                                     // a slow folder scan is under way
        main.goHome(nil); main.open(source)
        main.browser!.deleteTray(nil)
        #expect(main.browser!.tray.phase == .collecting)
        b.model.rescans = 0
    }

    @Test func oldResultAndTrayAreKept() async {
        let f = Fixture(); let (main, b) = await open(f); let s = b.source, old = b.model
        b.collect(old.node(f, "mid")); main.goHome(nil)
        main.center.scan(s); main.center.cancel(s)
        #expect(s.model === old); #expect(old.tray.count == 1)
        main.center.scan(s)
        #expect(await waitUntil { s.model != nil })
        #expect(s.model !== old); #expect(s.model!.tray.map { s.model!.tree.name($0) } == ["mid"])
        try! FileManager.default.moveItem(atPath: f.path, toPath: f.path + "-away")
        let kept = s.model
        main.center.scan(s); #expect(await waitUntil { s.model != nil && s.warning != nil }); #expect(s.model === kept)
        try! FileManager.default.moveItem(atPath: f.path + "-away", toPath: f.path)
    }

    @Test func diskAddedAsFolderFirst() {
        let f = Fixture(), c = ScanCenter(settings: f.settings)
        let early = c.addFolder(f.path)
        c.merge([VolumeInfo(path: f.path, name: "Card", capacity: 10, free: 1)])
        #expect(c.sources.count == 1); #expect(c.sources[0] === early); #expect(!early.isFolder)
    }

    @Test func removedOrSwappedDiskLeavesThePage() async {
        let f = Fixture(), main = MainController(settings: f.settings)
        var v = VolumeInfo(path: f.path, name: "Card", capacity: 100_000_000, free: 1); v.identity = "one"
        main.center.merge([v])
        main.scan(path: f.path); #expect(await waitUntil { main.browser != nil })
        let b = main.browser!
        b.collect(b.model.node(f, "mid")); b.deleteTray(nil)
        v.identity = "two"; main.center.merge([v])
        #expect(main.browser == nil); #expect(main.center.sources[0].model == nil); #expect(b.tray.phase == .collecting)
        try? await Task.sleep(nanoseconds: 5_500_000_000)
        #expect(f.exists("mid/doc"))
    }

    @Test func largeTrayIsFast() async {
        let f = Fixture(); for i in 0..<3000 { FileManager.default.createFile(atPath: f.path + "/f\(i)", contents: Data([1])) }
        let (_, b) = await open(f)
        let start = Date()
        b.collectAll(nil)
        #expect(b.model.tray.count == 3005)
        let list = TrayListController(b.model); _ = list.view; list.view.layoutSubtreeIfNeeded()
        #expect(Date().timeIntervalSince(start) < 2.5)
        b.model.emptyTray()
    }

    @Test func snapshotsStayInTheTrayAfterAnUpdate() {
        let f = Fixture(), v = VolumeInfo(path: f.path, name: "T", capacity: 100_000_000, free: 40_000_000, purgeable: 5_000_000, fileSystem: "hfs")
        let m = f.model(volume: v)
        m.update(volume: v, snapshots: [])
        let hidden = m.tree.children(0).first { m.tree.isVirtual($0) }!
        m.addToTray(m.tree.children(hidden).first { m.tree.virtualKind($0) == .purgeable }!)
        m.update(volume: v, snapshots: [])
        #expect(m.trayVirtual == [.purgeable])
    }

    @Test func previewFollowsTheSelection() async {
        let f = Fixture(); let (_, b) = await open(f)
        b.table.selectRowIndexes([1], byExtendingSelection: false); #expect(b.previewedNode == b.node(atRow: 1))
        b.table.selectRowIndexes([3], byExtendingSelection: false); #expect(b.previewedNode == b.node(atRow: 3))
    }

    @Test func menusReachTheRightController() async {
        let f = Fixture(); let (main, b) = await open(f)
        var chain: [NSResponder] = [], r: NSResponder? = b.table
        while let x = r, chain.count < 100 { chain.append(x); r = x.nextResponder }
        #expect(chain.count < 100)
        #expect(chain.contains { $0 === b }); #expect(chain.contains { $0 === main.window }); #expect(chain.contains { $0 === main })
        for item in MainMenu.make(nil).items.flatMap({ $0.submenu!.items }) {
            guard let a = item.action, item.target == nil else { continue }
            #expect(chain.contains { $0.responds(to: a) } || NSApp.responds(to: a) || a == #selector(AppDelegate.showMain(_:)) || AppDelegate.instancesRespond(to: a), "\(item.title)")
        }
    }

    @Test func helperRunsOnlyWithTheRightHash() throws {
        let f = Fixture(), tool = f.path + "/it's a tool", out = f.path + "/out"
        try "#!/bin/sh\necho \"$1\" > \"$2\"\nexit ${3:-0}\n".write(toFile: tool, atomically: true, encoding: .utf8); chmod(tool, 0o755)
        func sh(_ s: String) -> Int32 { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", s]; p.standardError = FileHandle.nullDevice; try! p.run(); p.waitUntilExit(); return p.terminationStatus }
        let hash = String(decoding: Shell.run("/usr/bin/shasum", ["-a", "256", tool])!.prefix(64), as: UTF8.self)
        #expect(sh(Administrator.checkedScript(program: tool, hash: hash, arguments: ["a 'b' $HOME", out])) == 0)
        #expect(try String(contentsOfFile: out, encoding: .utf8) == "a 'b' $HOME\n")
        #expect(sh(Administrator.checkedScript(program: tool, hash: hash, arguments: ["x", out, "9"])) == 9)       // passes the result on
        try FileManager.default.removeItem(atPath: out)
        #expect(sh(Administrator.checkedScript(program: tool, hash: String(repeating: "0", count: 64), arguments: ["x", out])) != 0)
        #expect(!f.exists("out"))
        #expect(sh(Administrator.checkedScript(program: tool, hash: "", arguments: ["x", out])) != 0); #expect(!f.exists("out"))
        #expect(sh(Administrator.script([["/usr/bin/true"], ["/usr/bin/false"], ["/usr/bin/true"]])) == 1)
        #expect(sh(Administrator.script([["/usr/bin/true"]])) == 0)
    }
}
