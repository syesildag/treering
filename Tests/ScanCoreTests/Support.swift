import Foundation
@testable import ScanCore

/// A throwaway folder. Every test that writes or deletes stays inside one of these.
final class Sandbox {
    let path: String
    init() {
        let p = NSTemporaryDirectory() + "treering-test-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        path = DiskScanner.realPath(p)
    }
    deinit {
        _ = chflagsAll()
        try? FileManager.default.removeItem(atPath: path)
    }
    private func chflagsAll() -> Bool {
        for case let f as String in FileManager.default.enumerator(atPath: path) ?? FileManager.DirectoryEnumerator() {
            lchflags(path + "/" + f, 0)
            var s = stat()
            if lstat(path + "/" + f, &s) == 0, s.st_mode & S_IFMT == S_IFDIR { chmod(path + "/" + f, 0o755) }
        }
        return true
    }
    func at(_ name: String) -> String { path + "/" + name }
    func folder(_ name: String) { try! FileManager.default.createDirectory(atPath: at(name), withIntermediateDirectories: true) }
    /// Random content, so that the file system cannot compress or share it.
    func file(_ name: String, _ bytes: Int) {
        folder((name as NSString).deletingLastPathComponent)
        var d = Data(count: bytes)
        if bytes > 0 { d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) } }
        try! d.write(to: URL(fileURLWithPath: at(name)))
    }
    func scan(_ name: String = "") throws -> FileTree { try DiskScanner(path: name.isEmpty ? path : at(name)).run() }
    func exists(_ name: String) -> Bool { var s = stat(); return lstat(at(name), &s) == 0 }
}

func blocks(_ path: String) -> Int64 { var s = stat(); return lstat(path, &s) == 0 ? Int64(s.st_blocks) * 512 : -1 }
