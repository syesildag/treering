import Foundation

/// Saves and loads a scan, so that the administrator helper can hand it over to the app.
extension FileTree {
    private static let magic = Array("TREERING2\n".utf8)
    public enum FileError: Error, Equatable { case damaged, cannotWrite(Int32) }

    public func save(to path: String) throws {
        var data = Data(Self.magic)
        func put<T>(_ a: [T]) {
            withUnsafeBytes(of: UInt64(a.count)) { data.append(contentsOf: $0) }
            a.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        put(Array(rootPath.utf8)); put(names); put(nameOffset); put(nameLength); put(parents)
        put(firstChild); put(childCount); put(ownSize); put(flagStore.map(\.rawValue))
        put(links.map(\.node)); put(links.map(\.kind.rawValue)); put(links.map(\.device)); put(links.map(\.id))
        let parent = (path as NSString).deletingLastPathComponent
        let folder = open(parent.isEmpty ? "." : parent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw FileError.cannotWrite(errno) }
        defer { close(folder) }
        // The helper may run as root: never follow a link or reuse a file somebody else put there.
        let fd = openat(folder, (path as NSString).lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FileError.cannotWrite(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // Only the owner may read the list of files. When root writes it, that must be the user who asked for the scan.
        var s = stat()
        guard fstat(folder, &s) == 0 else { throw FileError.cannotWrite(errno) }
        if let owner = Self.newOwner(writer: geteuid(), folderOwner: s.st_uid), fchown(fd, owner, s.st_gid) != 0 { throw FileError.cannotWrite(errno) }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// Who should get a file written by `writer`, or nil when it can stay as it is.
    static func newOwner(writer: uid_t, folderOwner: uid_t) -> uid_t? { writer == 0 && folderOwner != 0 ? folderOwner : nil }

    public static func load(from path: String) throws -> FileTree {
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        guard data.starts(with: magic) else { throw FileError.damaged }
        var at = magic.count
        func get<T>(_: T.Type) throws -> [T] {
            guard data.count - at >= 8 else { throw FileError.damaged }
            let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }
            at += 8
            guard raw <= UInt64((data.count - at) / MemoryLayout<T>.stride) else { throw FileError.damaged }
            let count = Int(raw), bytes = count * MemoryLayout<T>.stride
            defer { at += bytes }
            return [T](unsafeUninitializedCapacity: count) { out, used in
                data.withUnsafeBytes { src in
                    if bytes > 0 { memcpy(out.baseAddress!, src.baseAddress! + at, bytes) }
                }
                used = count
            }
        }
        let tree = FileTree(rootPath: String(decoding: try get(UInt8.self), as: UTF8.self))
        tree.names = try get(UInt8.self)
        tree.nameOffset = try get(UInt64.self)
        tree.nameLength = try get(UInt16.self)
        tree.parents = try get(NodeID.self)
        tree.firstChild = try get(NodeID.self)
        tree.childCount = try get(Int32.self)
        tree.ownSize = try get(Int64.self)
        tree.flagStore = try get(UInt16.self).map(NodeFlags.init(rawValue:))
        let nodes = try get(NodeID.self), kinds = try get(UInt8.self), devices = try get(Int32.self), ids = try get(UInt64.self)

        // Check everything that later code uses as an index.
        let n = tree.parents.count
        guard n > 0, tree.parents[0] == -1, n < Int(Int32.max),
              [tree.nameOffset.count, tree.nameLength.count, tree.firstChild.count, tree.childCount.count,
               tree.ownSize.count, tree.flagStore.count].allSatisfy({ $0 == n }),
              nodes.count == kinds.count, nodes.count == devices.count, nodes.count == ids.count else { throw FileError.damaged }
        for i in 0..<n {
            guard tree.nameOffset[i] <= UInt64(tree.names.count), Int(tree.nameOffset[i]) + Int(tree.nameLength[i]) <= tree.names.count,
                  tree.ownSize[i] >= 0, tree.ownSize[i] <= largestFile,
                  i == 0 || (tree.parents[i] >= 0 && Int(tree.parents[i]) < i),
                  tree.childCount[i] >= 0,
                  tree.childCount[i] == 0 || (Int(tree.firstChild[i]) > i && Int(tree.firstChild[i]) + Int(tree.childCount[i]) <= n)
            else { throw FileError.damaged }
        }
        tree.links = try nodes.indices.map { i in
            guard nodes[i] >= 0, Int(nodes[i]) < n, let kind = LinkEntry.Kind(rawValue: kinds[i]) else { throw FileError.damaged }
            return LinkEntry(node: nodes[i], kind: kind, device: devices[i], id: ids[i])
        }
        tree.totalSize = Array(repeating: 0, count: n)
        tree.fileCounts = Array(repeating: 0, count: n)
        tree.recalculate()
        return tree
    }
}
