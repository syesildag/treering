import AppKit
import Foundation
import Testing
@testable import ScanCore
@testable import TreeRingUI

/// Makes the pictures for the README from invented files: TREERING_SHOTS=docs TREERING_DEMO=1 swift test --filter DemoTests
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["TREERING_DEMO"] != nil)) struct DemoTests {
    static let root = "/Users/Shared/Studio"

    /// Folder, how many files, the size of the largest in MB, and a name for them.
    static let files: [(String, Int, Int, String)] = [
        ("Films/Iceland 2025/Raw clips", 9, 21_000, "clip %d.mov"), ("Films/Iceland 2025/Exports", 4, 14_000, "cut %d.mp4"),
        ("Films/Iceland 2025/Sound", 7, 2_600, "wind %d.wav"), ("Films/Harbour at night/Raw clips", 6, 17_000, "take %d.mov"),
        ("Films/Harbour at night/Proxies", 6, 3_900, "proxy %d.mov"), ("Films/Old projects", 5, 6_500, "archive %d.zip"),
        ("Photos/2023", 14, 2_300, "album %d.zip"), ("Photos/2024/Mountains", 12, 1_900, "raw %d.dng"), ("Photos/2024/Family", 9, 1_700, "raw %d.dng"),
        ("Photos/2025/Lisbon", 10, 2_100, "raw %d.dng"), ("Photos/2025/Garden", 8, 1_100, "raw %d.dng"),
        ("Virtual machines/Linux", 2, 24_000, "disk %d.img"), ("Virtual machines/Test server", 2, 12_000, "disk %d.img"),
        ("Games/Rally/Tracks", 8, 3_600, "track %d.pak"), ("Games/Rally/Cars", 9, 1_500, "car %d.pak"), ("Games/Chess", 3, 2_200, "book %d.dat"),
        ("Music/Recordings/Piano", 9, 1_600, "session %d.aiff"), ("Music/Recordings/Guitar", 7, 1_200, "session %d.aiff"), ("Music/Samples", 11, 700, "loop %d.wav"),
        ("Code/website/build", 10, 620, "bundle %d.tar"), ("Code/robot/models", 5, 2_700, "model %d.bin"), ("Code/robot/logs", 12, 260, "run %d.log"),
        ("Documents/Scans", 9, 420, "scan %d.pdf"), ("Documents/Books", 8, 260, "book %d.epub"), ("Backups/Phone", 3, 11_000, "backup %d.tar"),
    ]

    @Test func pictures() async throws {
        let fm = FileManager.default
        try #require(!fm.fileExists(atPath: Self.root))
        defer { try? fm.removeItem(atPath: Self.root) }
        // Every file holds nothing but the size it pretends to have.
        for (folder, count, largest, name) in Self.files {
            try fm.createDirectory(atPath: Self.root + "/" + folder, withIntermediateDirectories: true)
            for i in 1...count {
                let size = Double(largest) * 1_000_000 * pow(0.74, Double(i - 1)) * (1 + 0.13 * sin(Double(i * largest)))
                try String(Int64(size)).write(toFile: Self.root + "/\(folder)/" + String(format: name, i), atomically: false, encoding: .utf8)
            }
        }
        let tree = try DiskScanner(path: Self.root).run()
        for n in 0..<NodeID(tree.nodeCount) {
            tree.ownSize[Int(n)] = tree.isDirectory(n) ? 0 : Int64(try String(contentsOfFile: tree.path(n), encoding: .utf8))!
        }
        tree.recalculate()

        let main = MainController(settings: Settings(MemoryDefaults())), view = main.window!.contentView!
        let used = tree.size(0) + 9_000_000_000
        let studio = VolumeInfo(path: Self.root, name: "Studio", capacity: 1_000_000_000_000, free: 1_000_000_000_000 - used)
        main.center.merge([VolumeInfo(path: "/example", name: "Macintosh HD", capacity: 494_000_000_000, free: 71_000_000_000, purgeable: 18_000_000_000), studio,
                           VolumeInfo(path: "/example2", name: "Camera card", capacity: 128_000_000_000, free: 97_000_000_000, fileSystem: "exfat")])
        let source = main.center.sources.first { $0.path == Self.root }!
        Accounting.refresh(tree, volume: studio, snapshots: [])
        source.state = .done(BrowserModel(tree: tree, volume: studio, settings: Settings(MemoryDefaults())), seconds: 2)
        main.goHome(nil); view.layoutSubtreeIfNeeded()
        shoot(view, "home")

        main.open(source); view.layoutSubtreeIfNeeded()
        let b = main.browser!, m = b.model
        func node(_ p: String) -> NodeID { m.tree.find(path: Self.root + "/" + p)! }
        shoot(view, "map"); shoot(view, "map-dark", dark: true)
        for p in ["Virtual machines/Test server", "Backups/Phone/backup 3.tar", "Films/Old projects"] { #expect(m.addToTray(node(p)) == nil) }
        b.deleteTray(nil)
        #expect(b.tray.phase == .countdown(5))
        shoot(view, "countdown")
        b.cancelDelete()
        m.emptyTray()
        #expect(fm.fileExists(atPath: Self.root + "/Films/Old projects"))
    }
}
