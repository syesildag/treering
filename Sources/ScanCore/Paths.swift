import Foundation

enum Paths {
    static let noFollowAny: Int32 = 0x2000_0000      // O_NOFOLLOW_ANY: refuse a link anywhere in the path

    /// Opens a folder, step by step when its path is longer than one system call accepts.
    static func openFolder(_ path: [UInt8], _ flags: Int32) -> Int32 {
        func open1(_ base: Int32, _ part: ArraySlice<UInt8>) -> Int32 {
            (Array(part) + [0]).withUnsafeBufferPointer { p in
                p.withMemoryRebound(to: CChar.self) { openat(base, $0.baseAddress!, O_RDONLY | O_DIRECTORY | O_CLOEXEC | flags) }
            }
        }
        let limit = 1000
        if path.count < limit { return open1(AT_FDCWD, path[...]) }
        var fd = AT_FDCWD, at = 0
        while at < path.count {
            var end = min(path.count, at + limit)
            if end < path.count {
                while end > at + 1, path[end] != 0x2F { end -= 1 }
                if end <= at + 1 { if fd >= 0 { close(fd) }; errno = ENAMETOOLONG; return -1 }
            }
            let next = open1(fd, path[at..<end])
            let code = errno
            if fd >= 0 { close(fd) }
            if next < 0 { errno = code; return -1 }
            fd = next
            at = end
            while at < path.count, path[at] == 0x2F { at += 1 }
        }
        return fd
    }

    /// The spelling stored on the disk, without opening the item or following a final link.
    static func onDisk(_ path: String) -> String? {
        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = 0x0800_0000           // ATTR_CMN_FULLPATH
        var buf = [UInt8](repeating: 0, count: 8192)
        guard getattrlist(path, &attrs, &buf, buf.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return nil }
        return buf.withUnsafeBytes { b in
            let ref = b.loadUnaligned(fromByteOffset: 4, as: attrreference_t.self)
            let start = 4 + Int(ref.attr_dataoffset), end = start + Int(ref.attr_length)
            guard start >= 12, end <= b.count, end > start else { return nil }
            return String(decoding: b[start..<end].prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func mountPoints() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo_r_np(&list, Int32(MNT_NOWAIT))
        guard n > 0, let list else { return [] }
        defer { free(list) }
        return (0..<Int(n)).map { Volumes.text(list[$0].f_mntonname) }
    }
}
