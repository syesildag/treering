import Foundation

public struct ScanOptions: Sendable {
    /// Mount points that belong to this scan (the startup disk's data volume).
    public var enterMounts: Set<String> = []
    /// Folders not to visit because they are reachable, and already counted, somewhere else.
    public var skipPaths: Set<String> = []
    /// Count file lengths instead of blocks. Network servers often report no useful block count.
    public var useLogicalSize = false
    public var threads = min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 8)
    /// Give up when the file system answers nothing for this long.
    public var timeout: TimeInterval = 180
    public init() {}

    /// The right settings for a path, including the split system and data volumes of the startup disk.
    public static func suitable(for path: String) -> ScanOptions {
        var o = ScanOptions()
        if path == "/" {
            let data = "/System/Volumes/Data"
            o.enterMounts = [data]
            o.skipPaths = Set(firmlinkTargets().map { data + "/" + $0 })
        }
        var fs = statfs()
        if statfs(path, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) == 0 {
            o.useLogicalSize = true
            o.timeout = 60
        }
        return o
    }

    static func firmlinkTargets() -> [String] {
        guard let text = try? String(contentsOfFile: "/usr/share/firmlinks", encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let cols = line.split(separator: "\t")
            return cols.count == 2 ? String(cols[1]) : nil
        }
    }
}

public enum ScanError: Error, Equatable {
    case cannotOpen(String, Int32)
    case notAFolder(String)
    case timedOut
    case cancelled
}

/// Scans a folder with several threads, using one bulk system call per batch of files.
public final class DiskScanner: @unchecked Sendable {
    public struct Progress: Sendable {
        public var files = 0
        public var bytes: Int64 = 0
        public var currentPath = ""
        public var restrictedFolders = 0
    }

    private struct Job { var node: NodeID; var path: [UInt8] }

    private let options: ScanOptions
    private let lock = NSCondition()
    private var tree: FileTree
    private var jobs: [Job] = []
    private var busy = 0
    private var stopped = false
    private var timedOut = false
    private var lastActivity = DispatchTime.now()       // stands still while the Mac sleeps
    private var state = Progress()
    private var liveThreads = 0

    public init(path: String, options: ScanOptions? = nil) {
        let real = DiskScanner.realPath(path)
        self.options = options ?? .suitable(for: real)
        tree = FileTree(rootPath: real)
    }

    public static func realPath(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    public var progress: Progress { lock.withLock { state } }

    public func cancel() {
        lock.withLock { stopped = true; lock.broadcast() }
    }

    /// Blocks until the scan ends. Call it from a background thread.
    public func run() throws -> FileTree {
        let root = tree.rootPath
        let fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 {
            throw errno == ENOTDIR ? ScanError.notAFolder(root) : ScanError.cannotOpen(root, errno)
        }
        close(fd)

        lock.lock()
        if stopped { lock.unlock(); throw ScanError.cancelled }
        jobs = [Job(node: FileTree.root, path: Array(root.utf8))]
        lastActivity = .now()
        liveThreads = options.threads
        lock.unlock()
        for _ in 0..<options.threads {
            let t = Thread { [self] in work() }
            t.stackSize = 1 << 20
            t.qualityOfService = .userInitiated
            t.start()
        }

        lock.lock()
        while liveThreads > 0 {
            _ = lock.wait(until: Date().addingTimeInterval(1))
            if idle() > options.timeout, !stopped {
                timedOut = true
                stopped = true
                lock.broadcast()
            }
            // A thread stuck inside the kernel cannot be stopped, so leave it behind.
            if stopped, liveThreads > 0, busy > 0, idle() > 5 { break }
        }
        let (wasStopped, wasTimedOut) = (stopped, timedOut)
        lock.unlock()

        if wasTimedOut { throw ScanError.timedOut }
        if wasStopped { throw ScanError.cancelled }
        tree.recalculate()
        return tree
    }

    private func idle() -> TimeInterval { Double(DispatchTime.now().uptimeNanoseconds - lastActivity.uptimeNanoseconds) / 1e9 }

    private func work() {
        // Looking at a cloud folder must not download it.
        setiopolicy_np(3, 1, 1)     // IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, ..._OFF
        let reader = BulkReader()
        reader.onBatch = { [self] in lock.withLock { lastActivity = .now() } }
        defer { lock.withLock { liveThreads -= 1; lock.broadcast() } }
        while true {
            lock.lock()
            while jobs.isEmpty && busy > 0 && !stopped { lock.wait() }
            if stopped || jobs.isEmpty { lock.broadcast(); lock.unlock(); return }
            let job = jobs.removeLast()
            busy += 1
            lock.unlock()

            let ok = reader.read(path: job.path, logical: options.useLogicalSize)
            var subfolders: [(index: Int, path: [UInt8])] = []
            for i in reader.entries.indices where reader.entries[i].flags.contains(.directory) {
                let path = job.path + (job.path == [0x2F] ? [] : [0x2F]) + reader.name(i)
                if !options.enterMounts.isEmpty || !options.skipPaths.isEmpty {
                    let text = String(decoding: path, as: UTF8.self)
                    if options.skipPaths.contains(text) { reader.entries[i].skip = true; continue }
                    if options.enterMounts.contains(text) { reader.entries[i].flags.remove(.mountPoint) }
                }
                if reader.entries[i].flags.isDisjoint(with: [.mountPoint, .dataless]) { subfolders.append((i, path)) }
            }

            lock.lock()
            if !stopped { store(job, reader, subfolders, readable: ok) }
            busy -= 1
            lastActivity = .now()
            lock.broadcast()
            lock.unlock()
        }
    }

    /// Adds one folder's content to the tree. The lock is held.
    private func store(_ job: Job, _ reader: BulkReader, _ subfolders: [(index: Int, path: [UInt8])], readable: Bool) {
        if !readable {
            tree.flagStore[Int(job.node)].insert(.restricted)
            state.restrictedFolders += 1
        }
        let first = NodeID(tree.nodeCount)
        var added: Int32 = 0
        var next = 0
        reader.names.withUnsafeBufferPointer { pool in
            for (i, e) in reader.entries.enumerated() where !e.skip {
                let name = UnsafeBufferPointer(rebasing: pool[e.nameStart..<(e.nameStart + e.nameLength)])
                let id = tree.append(name: name, parent: job.node, size: e.size, flags: e.flags)
                added += 1
                if e.flags.contains(.directory) {
                    if next < subfolders.count, subfolders[next].index == i {
                        jobs.append(Job(node: id, path: subfolders[next].path))
                        next += 1
                    }
                    continue
                }
                state.files += 1
                state.bytes += e.size
                if e.linkCount > 1 {
                    tree.links.append(LinkEntry(node: id, kind: .hardLink, device: e.device, id: e.fileID))
                }
                if e.cloneID != 0 {
                    tree.links.append(LinkEntry(node: id, kind: .clone, device: e.device, id: e.cloneID))
                }
            }
        }
        if added > 0 {
            tree.firstChild[Int(job.node)] = first
            tree.childCount[Int(job.node)] = added
        }
        state.currentPath = String(decoding: job.path, as: UTF8.self)
    }
}

/// Reads one folder with `getattrlistbulk`. Each thread keeps its own.
final class BulkReader {
    struct Entry {
        var nameStart = 0
        var nameLength = 0
        var size: Int64 = 0
        var flags: NodeFlags = []
        var linkCount: UInt32 = 1
        var device: Int32 = 0
        var fileID: UInt64 = 0
        var cloneID: UInt64 = 0
        var skip = false
    }

    private(set) var names: [UInt8] = []
    var entries: [Entry] = []
    var onBatch: () -> Void = {}
    private let capacity = 256 * 1024
    private let buffer: UnsafeMutableRawPointer

    // Values from <sys/attr.h> and <sys/stat.h> that Swift does not import.
    private static let extended: UInt64 = 0x20                 // FSOPT_ATTR_CMN_EXTENDED
    private static let cloneIDBit: attrgroup_t = 0x100         // ATTR_CMNEXT_CLONEID
    private static let extFlagsBit: attrgroup_t = 0x200        // ATTR_CMNEXT_EXT_FLAGS
    private static let sharesAllBlocks: UInt64 = 0x40          // EF_SHARES_ALL_BLOCKS
    private static let datalessBit: UInt32 = 0x4000_0000       // SF_DATALESS

    init() { buffer = .allocate(byteCount: capacity, alignment: 16) }
    deinit { buffer.deallocate() }

    func name(_ i: Int) -> ArraySlice<UInt8> {
        names[entries[i].nameStart..<(entries[i].nameStart + entries[i].nameLength)]
    }

    /// Returns false when the folder could not be read, or only in part.
    func read(path: [UInt8], logical: Bool) -> Bool {
        entries.removeAll(keepingCapacity: true)
        names.removeAll(keepingCapacity: true)
        let fd = Paths.openFolder(path, O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var useClones = true
        while true {
            var attrs = attrlist()
            attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            attrs.commonattr = attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE
                | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ERROR) | 0x8000_0000   // ATTR_CMN_RETURNED_ATTRS
            attrs.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
            attrs.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
            attrs.forkattr = useClones ? Self.cloneIDBit | Self.extFlagsBit : 0
            let n = getattrlistbulk(fd, &attrs, buffer, capacity, useClones ? Self.extended : 0)
            if n == 0 { return true }
            if n < 0 {
                if errno == EINTR { continue }
                if useClones, entries.isEmpty, errno == EINVAL || errno == ENOTSUP {
                    useClones = false
                    continue
                }
                return false
            }
            onBatch()
            var p = buffer
            for _ in 0..<n {
                parse(p, logical: logical)
                p += Int(p.loadUnaligned(as: UInt32.self))
            }
        }
    }

    private func parse(_ start: UnsafeMutableRawPointer, logical: Bool) {
        var p = UnsafeRawPointer(start) + 4
        func take<T>(_: T.Type) -> T {
            defer { p += (MemoryLayout<T>.size + 3) & ~3 }
            return p.loadUnaligned(as: T.self)
        }
        let got = take(attribute_set_t.self)
        func has(_ bit: Int32) -> Bool { got.commonattr & attrgroup_t(bitPattern: bit) != 0 }

        var e = Entry()
        var failed = false
        if has(ATTR_CMN_ERROR) { failed = take(UInt32.self) != 0 }
        guard has(ATTR_CMN_NAME) else { return }
        let ref = p
        let info = take(attrreference_t.self)
        let nameBytes = UnsafeRawBufferPointer(start: ref + Int(info.attr_dataoffset),
                                               count: max(0, Int(info.attr_length) - 1))   // without the final NUL
        e.nameStart = names.count
        e.nameLength = nameBytes.count
        names.append(contentsOf: nameBytes)

        if has(ATTR_CMN_DEVID) { e.device = take(Int32.self) }
        var type: UInt32 = 0
        if has(ATTR_CMN_OBJTYPE) { type = take(UInt32.self) }
        if type == VDIR.rawValue { e.flags.insert(.directory) }
        if type == VLNK.rawValue { e.flags.insert(.symlink) }
        if has(ATTR_CMN_FLAGS), take(UInt32.self) & Self.datalessBit != 0 { e.flags.insert(.dataless) }
        if has(ATTR_CMN_FILEID) { e.fileID = take(UInt64.self) }
        if got.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0, take(UInt32.self) != 0 { e.flags.insert(.mountPoint) }

        if got.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { e.linkCount = take(UInt32.self) }
        var allocated: Int64?
        if got.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { allocated = take(Int64.self) }
        var length: Int64 = 0
        if got.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { length = take(Int64.self) }
        if !e.flags.contains(.directory) { e.size = min(FileTree.largestFile, max(0, logical ? length : allocated ?? length)) }

        var clone: UInt64 = 0
        if got.forkattr & Self.cloneIDBit != 0 { clone = take(UInt64.self) }
        if got.forkattr & Self.extFlagsBit != 0, take(UInt64.self) & Self.sharesAllBlocks != 0, e.size > 0 {
            e.cloneID = clone
        }
        if failed { e.size = 0 }
        entries.append(e)
    }
}
