import AppKit
import Foundation
import Testing
@testable import ScanCore
@testable import TreeRingUI

/// Slower checks on real folders and very large trees: TREERING_HEAVY=1 swift test --filter HeavyTests
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["TREERING_HEAVY"] != nil)) struct HeavyTests {
    static func memory() -> Int {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Int(info.phys_footprint) / 1_000_000
    }

    @Test func twoMillionFiles() {
        let before = Self.memory(), t = FileTree(rootPath: "/x")
        var folders: [NodeID] = [0], next = 0
        while t.nodeCount < 2_200_000 {
            let parent = folders[next], first = NodeID(t.nodeCount); next += 1
            for i in 0..<20 {
                let dir = i < 3
                let id = t.append(name: Array("some-usual-file-name-\(i)".utf8), parent: parent, size: dir ? 0 : Int64(4096 * (i + next % 50)), flags: dir ? .directory : [])
                if dir { folders.append(id) }
                else if i == 5 { t.links.append(LinkEntry(node: id, kind: .hardLink, device: 1, id: UInt64(next / 2))) }
            }
            t.firstChild[Int(parent)] = first; t.childCount[Int(parent)] = 20
        }
        func time(_ name: String, _ limit: Double, _ run: () -> Void) {
            let s = Date(); run(); let ms = Date().timeIntervalSince(s) * 1000
            print("HEAVY \(name): \(String(format: "%.1f", ms)) ms"); #expect(ms < limit, "\(name)")
        }
        time("recalculate", 2500) { t.recalculate() }      // debug builds are several times slower
        time("layout", 500) { _ = RingLayout.segments(of: t, from: 0) }
        time("remove one item", 2500) { t.remove([25]) }
        print("HEAVY memory: \(Self.memory() - before) MB for \(t.nodeCount) items")
    }

    @Test func realFolderLooksRight() async throws {
        let f = Fixture(), settings = f.settings, main = MainController(settings: settings)
        let v = try #require(Volumes.info(path: "/"))
        let s = Source(path: "/opt/homebrew", name: "Macintosh HD", volume: v)
        let tree = try DiskScanner(path: "/opt/homebrew").run()
        Accounting.refresh(tree, volume: v, snapshots: Snapshots.list(volume: "/"))
        #expect(abs(tree.size(0) - v.used) < 1_000_000)
        for h in tree.children(0) where tree.isVirtual(h) { for c in tree.children(h) { print("HEAVY \(tree.name(c)): \(SizeText.string(tree.size(c)))") } }
        print("HEAVY disk used \(SizeText.string(v.used)), free \(SizeText.string(v.free)), reclaimable \(SizeText.string(v.purgeable))")
        tree.setVirtualItems([])
        s.state = .done(BrowserModel(tree: tree, volume: v, settings: settings), seconds: 1)
        main.open(s)
        let b = main.browser!
        main.window!.contentView!.layoutSubtreeIfNeeded()
        shoot(main.window!.contentView!, "real-light"); shoot(main.window!.contentView!, "real-dark", dark: true)
        let rep = b.ring.bitmapImageRepForCachingDisplay(in: b.ring.bounds)!
        let start = Date(); for _ in 0..<20 { b.ring.cacheDisplay(in: b.ring.bounds, to: rep) }
        print("HEAVY one frame: \(String(format: "%.1f", Date().timeIntervalSince(start) * 50)) ms, \(b.ring.index.all.count) pieces")
    }
}
