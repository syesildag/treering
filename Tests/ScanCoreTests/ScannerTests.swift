import Foundation
import Testing
@testable import ScanCore

@Suite struct ScannerTests {
    @Test func sizesNamesAndCounts() throws {
        let s = Sandbox()
        s.file("a/big.bin", 300_000); s.file("a/deep/er/x", 5_000); s.file("b.txt", 10); s.file("empty", 0); s.folder("nothing")
        s.file("été 日本 🎵/ñ", 9_000)
        let t = try s.scan()
        #expect(t.fileCount(0) == 5)
        let expected = ["a/big.bin", "a/deep/er/x", "b.txt", "empty", "été 日本 🎵/ñ"].map { blocks(s.at($0)) }.reduce(0, +)
        #expect(t.size(0) == expected)
        let names = Set(t.children(0).map { t.name($0).precomposedStringWithCanonicalMapping })
        #expect(names == ["a", "b.txt", "empty", "nothing", "été 日本 🎵"])
        #expect(t.name(t.sortedChildren(0)[0]) == "a")
        let deep = try #require(t.find(path: s.at("a/deep/er/x")))
        #expect(t.path(deep) == s.at("a/deep/er/x"))
        #expect(t.ancestry(deep).count == 5)
        #expect(t.isInside(deep, t.find(path: s.at("a"))!))
    }

    @Test func manyFilesInOneFolderAndManyFolders() throws {
        let s = Sandbox()
        for i in 0..<6000 { FileManager.default.createFile(atPath: s.at("file-with-a-rather-long-name-\(i)"), contents: nil) }
        for i in 0..<300 { s.file("d\(i)/e\(i)/f", 1) }
        let t = try s.scan()
        #expect(t.fileCount(0) == 6300)
        #expect(t.children(0).count == 6300)
        for n in 1..<NodeID(t.nodeCount) { #expect(t.parents[Int(n)] < n) }
    }

    @Test func hardLinksCountOnce() throws {
        let s = Sandbox()
        s.file("one", 200_000); link(s.at("one"), s.at("two")); s.folder("d"); link(s.at("one"), s.at("d/three"))
        let t = try s.scan()
        #expect(t.size(0) == blocks(s.at("one")))
        let nodes = ["one", "two", "d/three"].map { t.find(path: s.at($0))! }
        #expect(nodes.filter { t.flags($0).contains(.sharedPrimary) }.count == 1)
        #expect(nodes.filter { t.flags($0).contains(.sharedSecondary) && t.size($0) == 0 }.count == 2)
        // Removing the counted one hands the size to another link: nothing was freed.
        let primary = nodes.first { t.flags($0).contains(.sharedPrimary) }!
        t.remove([primary])
        #expect(t.size(0) == blocks(s.at("one")))
        t.remove(nodes)
        #expect(t.size(0) == 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 14, minorVersion: 0, patchVersion: 0))))
    func clonesCountOnce() throws {
        let s = Sandbox()
        s.file("orig", 400_000)
        #expect(clonefile(s.at("orig"), s.at("copy"), 0) == 0)
        s.file("other", 100_000)
        let t = try s.scan()
        #expect(t.size(0) == blocks(s.at("orig")) + blocks(s.at("other")))
    }

    @Test func linksAreNotFollowed() throws {
        let s = Sandbox()
        s.file("real/x", 50_000); symlink(s.at("real"), s.at("shortcut")); symlink(s.path, s.at("real/loop"))
        let t = try s.scan()
        #expect(t.size(0) == blocks(s.at("real/x")))
        #expect(t.flags(t.find(path: s.at("shortcut"))!).contains(.symlink))
    }

    @Test func unreadableFolderIsMarked() throws {
        let s = Sandbox()
        s.file("locked/x", 50_000); chmod(s.at("locked"), 0); defer { chmod(s.at("locked"), 0o755) }
        let t = try s.scan()
        #expect(t.flags(t.find(path: s.at("locked"))!).contains(.restricted))
        #expect(t.size(0) == 0)
    }

    @Test func errorsAndCancel() throws {
        let s = Sandbox(); s.file("f", 1)
        #expect(throws: ScanError.notAFolder(s.at("f"))) { try s.scan("f") }
        #expect(throws: ScanError.cannotOpen(s.at("missing"), ENOENT)) { try s.scan("missing") }
        let scanner = DiskScanner(path: s.path); scanner.cancel()
        #expect(throws: ScanError.cancelled) { try scanner.run() }
    }

    @Test func skippedAndVirtualPaths() throws {
        let s = Sandbox(); s.file("in/x", 9000); s.file("out/y", 9000)
        var o = ScanOptions(); o.skipPaths = [s.at("out")]
        let t = try DiskScanner(path: s.path, options: o).run()
        #expect(t.find(path: s.at("out")) == nil)
        #expect(t.size(0) == blocks(s.at("in/x")))
        t.setVirtualItems([.init(kind: .hidden, name: "hidden space", size: 0,
                                 children: [.init(kind: .purgeable, name: "p", size: 700), .init(kind: .stillHidden, name: "s", size: 300)])])
        #expect(t.size(0) == blocks(s.at("in/x")) + 1000)
        #expect(t.scannedSize == blocks(s.at("in/x")))
        #expect(t.fileCount(0) == 1)
        t.setVirtualItems([])
        #expect(t.size(0) == blocks(s.at("in/x")))
        #expect(t.children(0).count == 1)
    }

    @Test func rescanReplacesOneFolder() throws {
        let s = Sandbox(); s.file("a/old", 90_000); s.file("a/sub/deep", 8_000); s.file("b/keep", 40_000); link(s.at("b/keep"), s.at("a/linked"))
        let t = try s.scan()
        unlink(s.at("a/old")); s.file("a/new/file", 20_000)
        let a = t.find(path: s.at("a"))!
        t.graft(try s.scan("a"), at: a)
        #expect(t.find(path: s.at("a/old")) == nil)
        #expect(t.path(t.find(path: s.at("a/new/file"))!) == s.at("a/new/file"))
        let fresh = try s.scan()
        #expect(t.size(0) == fresh.size(0))
        #expect(t.fileCount(0) == fresh.fileCount(0))
        for n in 1..<NodeID(t.nodeCount) { #expect(t.parents[Int(n)] < n) }
    }

    @Test func saveAndLoad() throws {
        let s = Sandbox(); s.file("a/b/c", 70_000); s.file("d", 3); link(s.at("d"), s.at("a/d2"))
        let t = try s.scan()
        let file = s.at("scan.bin")
        try t.save(to: file)
        let u = try FileTree.load(from: file)
        #expect(u.size(0) == t.size(0)); #expect(u.fileCount(0) == t.fileCount(0)); #expect(u.rootPath == t.rootPath)
        #expect(u.find(path: s.at("a/b/c")) != nil)
        #expect(throws: FileTree.FileError.cannotWrite(EEXIST)) { try t.save(to: file) }
        // Damaged files must be refused, never crash.
        let good = try Data(contentsOf: URL(fileURLWithPath: file))
        for cut in stride(from: 0, to: good.count - 1, by: 7) {
            try good.prefix(cut).write(to: URL(fileURLWithPath: file))
            #expect(throws: FileTree.FileError.damaged) { try FileTree.load(from: file) }
        }
        for i in stride(from: 10, to: good.count, by: 3) {
            var bad = good; bad[i] = 0xFF
            try bad.write(to: URL(fileURLWithPath: file))
            _ = try? FileTree.load(from: file)
        }
    }

    @Test func sizeText() {
        #expect(SizeText.string(999) == "999 B"); #expect(SizeText.string(1500) == "2 KB")
        #expect(SizeText.string(1_250_000) == "1.2 MB" || SizeText.string(1_250_000) == "1.3 MB")
        #expect(SizeText.string(999_999_999) == "1.0 GB"); #expect(SizeText.string(120_000_000_000) == "120 GB")
    }
}
