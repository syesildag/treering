import Foundation
import Testing
@testable import ScanCore

/// One test for each problem found in code review.
@Suite struct EngineReviewTests {
    func tool(_ path: String, _ args: [String]) -> Bool { Shell.run(path, args) != nil }

    @Test(arguments: ["ExFAT", "MS-DOS FAT32", "APFS"]) func swappedDiskIsNotTouched(_ format: String) throws {
        let s = Sandbox(); s.folder("mnt")
        let mount = s.at("mnt")
        func attach(_ n: Int) -> Bool { tool("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mount, s.at("d\(n).dmg")]) }
        func detach() { _ = tool("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount]) }
        for n in 1...2 {
            try #require(tool("/usr/bin/hdiutil", ["create", "-quiet", "-size", "40m", "-fs", format, "-volname", "CARD", s.at("d\(n).dmg")]))
            try #require(attach(n)); s.file("mnt/DCIM/photo\(n)", 1000); detach()
        }
        try #require(attach(1)); defer { detach() }
        let chosen = try #require(Doomed(path: s.at("mnt/DCIM"))), before = try #require(Volumes.info(path: mount))
        detach(); try #require(attach(2))
        #expect(try #require(Volumes.info(path: mount)).identity != before.identity)
        let r = Deleter.delete([chosen], toTrash: false)
        #expect(r.removed.isEmpty); #expect(r.failures.count == 1); #expect(s.exists("mnt/DCIM/photo2"))
        // A folder with a disk attached inside is refused as well, and so is the disk itself.
        s.file("holder/x", 1)
        #expect(Protection().reason(against: mount) == .volume)
        #expect(Protection().reason(against: s.path) == .volume)
        #expect(Protection().reason(against: s.at("holder")) == nil)
        #expect(Protection().reason(against: s.at("mnt/DCIM")) == nil)
    }

    /// Uses the Trash of a throwaway disk, never the one of the person running the tests.
    @Test func trashKeepsTheFile() throws {
        let s = Sandbox(); s.folder("mnt")
        try #require(tool("/usr/bin/hdiutil", ["create", "-quiet", "-size", "40m", "-fs", "APFS", "-volname", "CARD", s.at("d.dmg")]))
        try #require(tool("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", s.at("mnt"), s.at("d.dmg")]))
        defer { _ = tool("/usr/bin/hdiutil", ["detach", "-quiet", "-force", s.at("mnt")]) }
        s.file("mnt/old/a", 5000); s.file("mnt/keep", 10)
        let r = Deleter.delete([try #require(Doomed(path: s.at("mnt/old")))], toTrash: true)
        #expect(r.failures.isEmpty); #expect(r.removed.count == 1)
        #expect(!s.exists("mnt/old")); #expect(s.exists("mnt/keep"))
        #expect(s.exists("mnt/.Trashes/\(getuid())/old/a"))
    }

    @Test func cloudDrivesAndOddSpellings() {
        let p = Protection(home: "/Users/tester", appPath: "/x")
        let l = "/Users/tester/Library/"
        #expect(p.ruleByPath(l + "Mobile Documents/com~apple~CloudDocs") == .appData)
        #expect(p.ruleByPath(l + "CloudStorage/Dropbox") == .appData)
        #expect(p.ruleByPath(l + "CloudStorage/Dropbox/old") == nil)
        #expect(p.isSynced(l + "CloudStorage/Dropbox/old")); #expect(!p.isSynced(l + "Caches/x"))
        #expect(p.ruleByPath(l + "Keychain\u{17F}") == .system)
        #expect(p.ruleByPath("/Users/te\u{17F}ter") != nil)
    }

    @Test func otherSpellingOfAProtectedFolder() {
        let s = Sandbox(); s.file("home/Library/Keychains/k", 5)
        let p = Protection(home: s.at("home"), appPath: "/x")
        #expect(p.reason(against: s.at("home/Library/KEYCHAINS")) == .system)
        #expect(p.reason(against: s.at("home/Library/Keychain\u{17F}")) != nil)
        #expect(p.reason(against: s.at("home/library")) == .home)
        #expect(Paths.onDisk(s.at("HOME/library")) == s.at("home/Library"))
    }

    @Test func veryDeepFolders() throws {
        let s = Sandbox(), part = String(repeating: "d", count: 200)
        var fd = open(s.path, O_RDONLY)
        for _ in 0..<12 { mkdirat(fd, part, 0o755); let n = openat(fd, part, O_RDONLY); close(fd); fd = n }
        let f = openat(fd, "deep", O_CREAT | O_WRONLY, 0o644); let bytes = [UInt8](repeating: 7, count: 300_000)
        #expect(write(f, bytes, bytes.count) == bytes.count); close(f); close(fd)
        let t = try s.scan()
        #expect(t.size(0) >= 300_000); #expect(t.fileCount(0) == 1)
        #expect((0..<NodeID(t.nodeCount)).allSatisfy { !t.flags($0).contains(.restricted) })
        _ = Shell.run("/bin/rm", ["-rf", s.at(part)])
    }

    @Test func absurdSizesDoNotCrash() throws {
        let s = Sandbox(), t = FileTree(rootPath: "/x")
        for _ in 0..<4 { t.append(name: Array("f".utf8), parent: 0, size: .max - 1, flags: []) }
        t.firstChild[0] = 1; t.childCount[0] = 4
        t.recalculate()
        try t.save(to: s.at("bad"))
        #expect(throws: FileTree.FileError.damaged) { try FileTree.load(from: s.at("bad")) }
    }

    /// An administrator scan is written by root and read by the user.
    @Test func savedScanBelongsToTheUser() throws {
        #expect(FileTree.newOwner(writer: 0, folderOwner: 501) == 501)
        #expect(FileTree.newOwner(writer: 0, folderOwner: 0) == nil)
        #expect(FileTree.newOwner(writer: 501, folderOwner: 0) == nil)
        let s = Sandbox(); s.file("a/x", 100)
        try s.scan().save(to: s.at("scan"))
        var i = stat(); #expect(stat(s.at("scan"), &i) == 0)
        #expect(i.st_mode & 0o777 == 0o600); #expect(i.st_uid == getuid())
        #expect(throws: FileTree.FileError.cannotWrite(EEXIST)) { try s.scan().save(to: s.at("scan")) }
    }

    @Test func commandLineTool() {
        let s = Sandbox(); s.file("a/x", 100)
        #expect(ScanTool.main([s.at("a"), "--top", "-1"]) == 0)
        #expect(ScanTool.main([]) == 64); #expect(ScanTool.main([s.at("none")]) == 1)
    }
}
