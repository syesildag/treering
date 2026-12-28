import AppKit
import Foundation
import Testing
@testable import ScanCore
@testable import TreeRingUI

/// Preferences that never reach the disk.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey k: String) -> Any? { values[k] }
    override func bool(forKey k: String) -> Bool { values[k] as? Bool ?? false }
    override func stringArray(forKey k: String) -> [String]? { values[k] as? [String] }
    override func set(_ v: Any?, forKey k: String) { values[k] = v }
    override func set(_ v: Bool, forKey k: String) { values[k] = v }
}

/// A small folder hierarchy in the temporary directory, removed at the end.
final class Fixture {
    let path: String
    let settings = Settings(MemoryDefaults())
    init() {
        path = DiskScanner.realPath(NSTemporaryDirectory()) + "/treering-ui-" + UUID().uuidString
        file("big/video.mov", 3_000_000); file("big/inner/a", 900_000); file("mid/doc", 700_000)
        file("Thing.app/Contents/x", 400_000); for i in 0..<30 { file("many/t\(i)", 20_000) }
        file("readme.txt", 60_000)
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    func file(_ n: String, _ bytes: Int) {
        let p = path + "/" + n
        try! FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var d = Data(count: bytes); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try! d.write(to: URL(fileURLWithPath: p))
    }
    func model(volume: VolumeInfo? = nil) -> BrowserModel {
        BrowserModel(tree: try! DiskScanner(path: path).run(), volume: volume, settings: settings)
    }
    func exists(_ n: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + n) }
}

extension BrowserModel { func node(_ f: Fixture, _ n: String) -> NodeID { tree.find(path: f.path + "/" + n)! } }

@Suite struct ModelTests {
    @Test func history() {
        let f = Fixture(), m = f.model()
        let big = m.node(f, "big"), inner = m.node(f, "big/inner")
        #expect(!m.canGoBack && !m.canGoUp)
        #expect(m.open(big)); #expect(m.open(inner)); m.goBack(); #expect(m.folder == big)
        m.goForward(); #expect(m.folder == inner); m.goUp(); #expect(m.folder == big); #expect(!m.canGoForward)
        #expect(!m.open(m.node(f, "readme.txt")))
    }

    @Test func packagesActAsFiles() {
        let f = Fixture(), m = f.model(); let app = m.node(f, "Thing.app")
        #expect(m.isPackage(app)); #expect(!m.open(app)); m.openPackage(app); #expect(m.folder == app)
        #expect(!m.isPackage(m.node(f, "big")))
    }

    @Test func smallItems() {
        let f = Fixture(); for i in 0..<20 { f.file("speck\(i)", 1) }
        let m = f.model()
        guard case .small(let count, _)? = m.rows.last else { Issue.record("no group"); return }
        #expect(count > 2)
        let before = m.rows.count; m.toggleSmall(); #expect(m.rows.count == before - 1 + count)
        m.toggleSmall(); f.settings.alwaysShowSmall = true; #expect(m.showsSmall)
    }

    @Test func trayRules() {
        let f = Fixture(), m = f.model()
        let video = m.node(f, "big/video.mov"), big = m.node(f, "big")
        #expect(m.addToTray(video) == nil); #expect(m.tray == [video])
        #expect(m.addToTray(big) == nil); #expect(m.tray == [big]); #expect(m.isInTray(video))
        #expect(m.addToTray(video) == nil); #expect(m.tray == [big])          // already covered by its folder
        #expect(m.traySize == m.tree.size(big))
        #expect(m.addToTray(FileTree.root) != nil)
        m.removeFromTray(big); #expect(m.tray.isEmpty && m.trayFiles.isEmpty)
        try! FileManager.default.removeItem(atPath: f.path + "/readme.txt")
        #expect(m.addToTray(m.node(f, "readme.txt")) != nil)
    }

    @Test func deletingUpdatesTheTree() {
        let f = Fixture(), m = f.model(); let big = m.node(f, "big"), doc = m.node(f, "mid/doc")
        let before = m.tree.size(0), size = m.tree.size(big) + m.tree.size(doc)
        m.open(big); m.addToTray(big); m.addToTray(doc)
        let outcome = Deleter.delete(m.trayFiles, toTrash: false)
        #expect(m.apply(outcome).isEmpty)
        #expect(!f.exists("big")); #expect(!f.exists("mid/doc")); #expect(f.exists("mid")); #expect(f.exists("readme.txt"))
        #expect(m.folder == FileTree.root); #expect(m.tray.isEmpty); #expect(m.tree.size(0) == before - size)
        #expect(m.tree.size(0) == (try! DiskScanner(path: f.path).run()).size(0))
    }

    @Test func partlyDeletedFolderIsScannedAgain() {
        let f = Fixture(), m = f.model(); let big = m.node(f, "big")
        chmod(f.path + "/big/inner", 0o555); defer { chmod(f.path + "/big/inner", 0o755) }
        m.addToTray(big)
        let again = m.apply(Deleter.delete(m.trayFiles, toTrash: false))
        #expect(again == [big])
        m.graft(try! DiskScanner(path: f.path + "/big").run(), at: big)
        #expect(m.tree.size(0) == (try! DiskScanner(path: f.path).run()).size(0))
        #expect(m.tree.find(path: f.path + "/big/video.mov") == nil)
    }

    @Test func virtualItems() {
        let f = Fixture()
        let v = VolumeInfo(path: f.path, name: "Test", capacity: 100_000_000, free: 40_000_000, purgeable: 5_000_000, fileSystem: "hfs")
        let m = f.model(volume: v)
        m.update(volume: v, snapshots: ["com.apple.TimeMachine.2026-12-28-101500.local", "com.other.app"])
        #expect(m.tree.size(0) == v.used)
        #expect(m.rows.contains(.free(40_000_000)))
        let hidden = m.tree.children(0).first { m.tree.virtualKind($0) == .hidden }!
        #expect(m.addToTray(hidden) != nil)
        m.open(hidden)
        var allowed = 0
        for n in m.tree.children(hidden) {
            if m.addToTray(n) == nil { allowed += 1 }
            for s in m.tree.children(n) { _ = m.objection(to: s) }
        }
        #expect(allowed == 2)            // reclaimable space and snapshots
        #expect(m.trayFiles.isEmpty)     // virtual items never reach the file deleter
        m.update(volume: v, snapshots: [])
        #expect(m.tree.virtualKind(m.folder) == .hidden); #expect(m.trayVirtual == [.purgeable]); #expect(m.tree.size(0) == v.used)   // the snapshot is gone, the reclaimable space is not
    }
}

@Suite struct GeometryTests {
    let g = RingGeometry(bounds: CGRect(x: 0, y: 0, width: 600, height: 560))

    @Test func pointsRoundTrip() {
        for ring in 0..<6 {
            for x in stride(from: 0.01, through: 0.99, by: 0.049) {
                let a = g.degrees(x) * .pi / 180, r = g.inner + g.thickness * (CGFloat(ring) + 0.5)
                let hit = g.locate(CGPoint(x: g.center.x + cos(a) * r, y: g.center.y + sin(a) * r))
                #expect(hit?.ring == ring); #expect(abs((hit?.x ?? -1) - x) < 1e-6)
                #expect(g.path(ring: Double(ring), start: x - 0.005, end: x + 0.005).contains(CGPoint(x: g.center.x + cos(a) * r, y: g.center.y + sin(a) * r)))
            }
        }
        #expect(g.locate(g.center)?.ring == -1)
        #expect(g.locate(CGPoint(x: g.center.x, y: g.center.y - g.inner - 5)) == nil)      // the gap at the bottom
        #expect(g.locate(CGPoint(x: -500, y: 0)) == nil)
    }

    @Test func indexFindsPieces() {
        let f = Fixture(), m = f.model()
        let s = RingLayout.segments(of: m.tree, from: 0); let index = SegmentIndex(s)
        for x in s { #expect(index.segment(ring: x.ring, x: (x.start + x.end) / 2) == x) }
        #expect(index.segment(ring: 9, x: 0.5) == nil)
    }
}
