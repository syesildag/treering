import Foundation
import Testing
@testable import ScanCore

@Suite struct ProtectionTests {
    let p = Protection(home: "/Users/tester", appPath: "/Applications/TreeRing.app")

    @Test(arguments: [
        "/", "//", "/System", "/System/Library/Fonts", "/system/library", "/usr", "/usr/bin", "/usr/bin/ssh", "/bin/ls", "/sbin",
        "/private", "/private/etc/hosts", "/etc/hosts", "/private/var", "/var/db", "/private/var/db/dslocal", "/private/var/vm/sleepimage",
        "/Library", "/Library/LaunchDaemons/x.plist", "/Library/Preferences/a", "/Library/Application Support",
        "/Library/Application Support/com.apple.TCC/TCC.db", "/Applications", "/APPLICATIONS", "/Applications/Utilities",
        "/Applications/TreeRing.app", "/Applications/TreeRing.app/Contents/MacOS/TreeRing", "/opt", "/usr/local", "/cores", "/dev/disk0",
        "/Users", "/Users/tester", "/users/TESTER", "/Users/tester/", "/Users/other", "/Users/other/file", "/Users/Shared",
        "/Users/tester/Desktop", "/Users/tester/Documents", "/Users/tester/Library", "/Users/tester/Library/Application Support",
        "/Users/tester/Library/Containers", "/Users/tester/Library/Mobile Documents", "/Users/tester/Library/Keychains/login.keychain-db",
        "/System/Volumes/Data", "/System/Volumes/Data/Users/tester", "/System/Volumes/Data/private/etc", "/System/Volumes/Preboot/x",
        "/Volumes", "/Volumes/USB", "/Volumes/USB/Backups.backupdb/mac/2024", "/.vol", "/.Spotlight-V100", "/private/var/folders/ab",
        "/private/var/folders/ab/cdef/T", "relative/path", "/Users/tester/Downloads/../Documents", "",
    ]) func refuses(_ path: String) { #expect(p.ruleByPath(path) != nil || p.reason(against: path) != nil, "\(path)") }

    @Test(arguments: [
        "/Users/tester/Downloads/movie.mp4", "/Users/tester/Documents/old", "/Users/tester/project", "/Users/tester/.cache",
        "/Users/tester/Library/Application Support/Game", "/Users/tester/Library/Caches/com.x", "/Users/tester/Library/Developer/Xcode/DerivedData",
        "/Applications/Other.app", "/Applications/TreeRing Old.app", "/Library/Caches/x", "/opt/homebrew/Cellar", "/usr/local/lib/x",
        "/private/tmp/x", "/tmp/x", "/private/var/folders/ab/cdef/T/x", "/Volumes/USB/film", "/Users/Shared/game", "/BigFolder",
        "/System/Volumes/Data/Users/tester/project",
    ]) func allows(_ path: String) { #expect(p.ruleByPath(path) == nil, "\(path)") }

    @Test func realSystemItemsAreRefused() {
        let real = Protection()
        for path in ["/", "/System", "/usr/bin/true", "/Applications", NSHomeDirectory(), "/Volumes/Recovery", "/Applications/Safari.app",
                     "/System/Volumes/Preboot", "/System/Volumes/VM"] {
            #expect(real.reason(against: path) != nil, "\(path)")
        }
        #expect(real.reason(against: "/Users/Shared/no-such-file-\(UUID())") == .missing)
    }
}

@Suite struct DeleterTests {
    @Test func deletesFoldersAndNothingElse() throws {
        let s = Sandbox(); s.file("gone/a/b", 10); s.file("gone/c", 10); s.file("keep/d", 10); s.file("single", 5)
        let r = Deleter.delete([Doomed(path: s.at("gone"))!, Doomed(path: s.at("single"))!], toTrash: false)
        #expect(r.failures.isEmpty); #expect(r.removed.count == 2); #expect(r.incomplete.isEmpty)
        #expect(!s.exists("gone")); #expect(!s.exists("single")); #expect(s.exists("keep/d"))
    }

    @Test func neverFollowsLinks() throws {
        let s = Sandbox(); s.file("precious/data", 10); s.folder("trash")
        symlink(s.at("precious"), s.at("trash/link")); symlink(s.at("precious"), s.at("direct"))
        let r = Deleter.delete([Doomed(path: s.at("trash"))!, Doomed(path: s.at("direct"))!], toTrash: false)
        #expect(r.failures.isEmpty)
        #expect(!s.exists("trash")); #expect(!s.exists("direct")); #expect(s.exists("precious/data"))
    }

    @Test func refusesAnItemThatWasReplaced() throws {
        let s = Sandbox(); s.file("x", 10); s.file("new", 10)
        let d = Doomed(path: s.at("x"))!
        rename(s.at("new"), s.at("x"))
        let r = Deleter.delete([d], toTrash: false)
        #expect(r.removed.isEmpty); #expect(r.failures.count == 1); #expect(s.exists("x"))
    }

    @Test func refusesWhenAParentBecameALink() throws {
        let s = Sandbox(); s.file("dir/x", 10)
        let d = Doomed(path: s.at("dir/x"))!
        rename(s.at("dir"), s.at("elsewhere")); symlink(s.at("elsewhere"), s.at("dir"))
        let r = Deleter.delete([d], toTrash: false)
        #expect(r.removed.isEmpty); #expect(r.failures.count == 1); #expect(s.exists("elsewhere/x"))
    }

    @Test func reportsWhatCouldNotBeDeletedAndContinues() throws {
        let s = Sandbox(); s.file("mix/ok1", 10); s.file("mix/locked/inner", 10); s.file("mix/zz", 10)
        chmod(s.at("mix/locked"), 0o555); defer { chmod(s.at("mix/locked"), 0o755) }
        let r = Deleter.delete([Doomed(path: s.at("mix"))!], toTrash: false)
        #expect(r.removed.isEmpty); #expect(r.incomplete == [s.at("mix")])
        #expect(r.failures.contains { $0.path.hasSuffix("inner") })
        #expect(s.exists("mix/locked/inner")); #expect(!s.exists("mix/ok1")); #expect(!s.exists("mix/zz"))
    }

    @Test func lockedFileIsReported() throws {
        let s = Sandbox(); s.file("locked", 10); chflags(s.at("locked"), UInt32(UF_IMMUTABLE)); defer { chflags(s.at("locked"), 0) }
        let r = Deleter.delete([Doomed(path: s.at("locked"))!], toTrash: false)
        // Whatever macOS decides, the report must match what is really on disk.
        #expect(s.exists("locked") == r.incomplete.contains(s.at("locked")))
        #expect(s.exists("locked") == !r.failures.isEmpty)
    }

    @Test func cancelStops() throws {
        let s = Sandbox(); s.file("a", 1); s.file("b", 1)
        let r = Deleter.delete([Doomed(path: s.at("a"))!, Doomed(path: s.at("b"))!], toTrash: false, isCancelled: { true })
        #expect(r.removed.isEmpty); #expect(s.exists("a")); #expect(s.exists("b"))
    }

    @Test func protectedItemsAreRefusedAtTheLastMoment() {
        let s = Sandbox(); s.file("home/Documents/x", 5)
        let rules = Protection(home: s.at("home"), appPath: "/nowhere")
        let r = Deleter.delete([Doomed(path: s.at("home/Documents"))!, Doomed(path: s.at("home"))!, Doomed(path: s.path)!], toTrash: false, protection: rules)
        #expect(r.removed.isEmpty); #expect(r.failures.count == 3); #expect(s.exists("home/Documents/x"))
    }

    @Test func missingItemsCannotBeChosen() { #expect(Doomed(path: "/nope-\(UUID())") == nil) }
}

@Suite struct DiskTests {
    @Test func startupDisk() throws {
        let all = Volumes.list()
        let v = try #require(all.first)
        #expect(v.isStartup); #expect(v.capacity > 0); #expect(v.free > 0 && v.free < v.capacity); #expect(v.available >= v.free)
        #expect(!v.isSpinning); #expect(!v.name.isEmpty)
        #expect(!all.contains { $0.path.hasPrefix("/System/Volumes") })
        #expect(try #require(Volumes.usedByVolume("/System/Volumes/Data")) > 0)
    }

    @Test func unaccountedSpaceAddsUp() {
        let v = Accounting.virtualItems(used: 1000, scanned: 600, purgeable: 100, otherVolumes: 50, snapshots: ["x"])
        #expect(v.count == 1)
        #expect(v[0].children.reduce(0) { $0 + $1.size } == 400)
        #expect(v[0].children.map(\.size) == [100, 50, 250, 0])
        // Never more than what is really missing, never negative.
        let w = Accounting.virtualItems(used: 1000, scanned: 950, purgeable: 100, otherVolumes: 30, snapshots: [])
        #expect(w[0].children.reduce(0) { $0 + $1.size } == 50)
        #expect(Accounting.virtualItems(used: 10, scanned: 20, purgeable: 5, otherVolumes: 0, snapshots: []).isEmpty)
    }

    @Test func snapshotNames() {
        #expect(Snapshots.timeMachineDate("com.apple.TimeMachine.2026-12-28-101500.local") == "2026-12-28-101500")
        #expect(Snapshots.timeMachineDate("com.apple.TimeMachine.2026-12-28-101500; rm.local") == nil)
        #expect(Snapshots.timeMachineDate("com.bombich.ccc.123") == nil)
        #expect(Snapshots.title("com.apple.TimeMachine.2026-12-28-101500.local") == "Time Machine 2026-12-28 10:15")
        let plist = try! PropertyListSerialization.data(fromPropertyList: ["Snapshots": [["SnapshotName": "a"], ["Other": 1]]], format: .xml, options: 0)
        #expect(Snapshots.parse(plist) == ["a"]); #expect(Snapshots.parse(Data("junk".utf8)).isEmpty)
    }
}

@Suite struct LayoutTests {
    @Test func segmentsNestAndFill() throws {
        let s = Sandbox()
        s.file("a/x", 600_000); s.file("a/y", 200_000); s.file("b", 200_000); for i in 0..<50 { s.file("tiny\(i)", 1000) }
        let t = try s.scan()
        let seg = RingLayout.segments(of: t, from: 0, minimum: 0.01)
        let first = seg.filter { $0.ring == 0 }
        #expect(abs(first.reduce(0) { $0 + $1.width } - 1) < 0.0001)
        #expect(first.filter { $0.node == nil }.count == 1)
        for x in seg where x.ring == 1 {
            let parent = try #require(first.first { $0.node == x.parent })
            #expect(x.start >= parent.start - 1e-9 && x.end <= parent.end + 1e-9)
        }
        #expect(RingLayout.segments(of: t, from: 0, isLeaf: { _ in true }).allSatisfy { $0.ring == 0 })
        #expect(RingLayout.segments(of: t, from: t.find(path: s.at("b"))!).isEmpty)
    }

    @Test func smallItemsAreGrouped() throws {
        let s = Sandbox(); s.file("big", 9_000_000); for i in 0..<60 { s.file("t\(i)", 10) }
        let t = try s.scan(); let l = ItemList.split(t, 0)
        #expect(l.shown.count == 12); #expect(l.small.count == 49)
    }

    @Test func csv() throws {
        let s = Sandbox(); s.file("a,\"b\"/x", 50_000); s.file("small", 10)
        let t = try s.scan(); let out = URL(fileURLWithPath: s.at("out.csv"))
        try CSVExport.write(t, from: 0, minimum: 10_000, to: out)
        let lines = try String(contentsOf: out, encoding: .utf8).components(separatedBy: "\r\n")
        #expect(lines.count == 5)     // title, root, folder, file, end
        #expect(lines.contains { $0.hasPrefix("\"\(s.path)/a,\"\"b\"\"/x\",file,") })
    }
}
