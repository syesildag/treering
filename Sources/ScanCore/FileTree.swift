import Foundation

public typealias NodeID = Int32

public struct NodeFlags: OptionSet, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let directory  = NodeFlags(rawValue: 1 << 0)
    public static let symlink    = NodeFlags(rawValue: 1 << 1)
    /// The folder exists but could not be read.
    public static let restricted = NodeFlags(rawValue: 1 << 2)
    public static let removed    = NodeFlags(rawValue: 1 << 3)
    /// First member of a hard link or clone family: carries the size.
    public static let sharedPrimary = NodeFlags(rawValue: 1 << 4)
    /// Other members of the family: count as zero.
    public static let sharedSecondary = NodeFlags(rawValue: 1 << 5)
    /// Not a file: hidden space, purgeable space and so on.
    public static let virtual    = NodeFlags(rawValue: 1 << 6)
    /// Another disk is attached here; its content is not part of this scan.
    public static let mountPoint = NodeFlags(rawValue: 1 << 7)
    /// The content lives in the cloud and takes no local space.
    public static let dataless   = NodeFlags(rawValue: 1 << 8)
}

public enum VirtualKind: Sendable, Equatable {
    case hidden, purgeable, otherVolumes, stillHidden, snapshots
    case snapshot(name: String)
}

/// Files that share the same blocks on disk.
struct LinkEntry {
    enum Kind: UInt8 { case hardLink = 0, clone = 1 }
    var node: NodeID
    var kind: Kind
    var device: Int32
    var id: UInt64
}

/// A whole scanned folder hierarchy, stored as parallel arrays to stay small with millions of files.
///
/// Invariant: a parent always has a lower index than its children. `recalculate()` relies on it.
/// Not thread safe: the scanner owns it while scanning, then the main thread does.
public final class FileTree {
    public static let root: NodeID = 0
    /// Bigger claims (1 PB) are treated as nonsense, so that sums cannot overflow.
    static let largestFile: Int64 = 1 << 50

    public let rootPath: String
    var names: [UInt8] = []
    var nameOffset: [UInt64] = []
    var nameLength: [UInt16] = []
    var parents: [NodeID] = []
    var firstChild: [NodeID] = []
    var childCount: [Int32] = []
    var ownSize: [Int64] = []
    var totalSize: [Int64] = []
    var fileCounts: [Int32] = []
    var flagStore: [NodeFlags] = []
    var links: [LinkEntry] = []
    var extraChildren: [NodeID: [NodeID]] = [:]
    var virtualKinds: [NodeID: VirtualKind] = [:]
    private var sortedCache: [NodeID: [NodeID]] = [:]

    /// Goes up each time sizes or structure change.
    public private(set) var generation = 0

    public init(rootPath: String) {
        self.rootPath = rootPath
        let name = rootPath == "/" ? "/" : (rootPath as NSString).lastPathComponent
        _ = append(name: Array(name.utf8), parent: -1, size: 0, flags: .directory)
    }

    // MARK: Building

    @discardableResult
    func append(name: [UInt8], parent: NodeID, size: Int64, flags: NodeFlags) -> NodeID {
        name.withUnsafeBufferPointer { append(name: $0, parent: parent, size: size, flags: flags) }
    }

    @discardableResult
    func append(name: UnsafeBufferPointer<UInt8>, parent: NodeID, size: Int64, flags: NodeFlags) -> NodeID {
        let id = NodeID(parents.count)
        nameOffset.append(UInt64(names.count))
        nameLength.append(UInt16(min(name.count, Int(UInt16.max))))
        names.append(contentsOf: name)
        parents.append(parent)
        firstChild.append(-1)
        childCount.append(0)
        ownSize.append(size)
        totalSize.append(0)
        fileCounts.append(0)
        flagStore.append(flags)
        return id
    }

    // MARK: Reading

    /// Number of stored entries, including removed ones.
    public var nodeCount: Int { parents.count }
    public func flags(_ n: NodeID) -> NodeFlags { flagStore[Int(n)] }
    public func size(_ n: NodeID) -> Int64 { totalSize[Int(n)] }
    /// Number of files inside, itself included when it is a file.
    public func fileCount(_ n: NodeID) -> Int { Int(fileCounts[Int(n)]) }
    public func parent(_ n: NodeID) -> NodeID? { let p = parents[Int(n)]; return p < 0 ? nil : p }
    public func isDirectory(_ n: NodeID) -> Bool { flagStore[Int(n)].contains(.directory) }
    public func isVirtual(_ n: NodeID) -> Bool { flagStore[Int(n)].contains(.virtual) }
    public func isRemoved(_ n: NodeID) -> Bool { flagStore[Int(n)].contains(.removed) }
    public func virtualKind(_ n: NodeID) -> VirtualKind? { virtualKinds[n] }

    public func name(_ n: NodeID) -> String {
        let start = Int(nameOffset[Int(n)])
        return String(decoding: names[start..<(start + Int(nameLength[Int(n)]))], as: UTF8.self)
    }

    /// Absolute path. For a virtual item, the path of the folder it belongs to.
    public func path(_ n: NodeID) -> String {
        var parts: [String] = []
        var cur = n
        while cur > 0 {
            if !flagStore[Int(cur)].contains(.virtual) { parts.append(name(cur)) }
            cur = parents[Int(cur)]
        }
        if parts.isEmpty { return rootPath }
        let tail = parts.reversed().joined(separator: "/")
        return rootPath == "/" ? "/" + tail : rootPath + "/" + tail
    }

    /// From the scanned folder down to `n`, both included.
    public func ancestry(_ n: NodeID) -> [NodeID] {
        var out: [NodeID] = []
        var cur = n
        while cur >= 0 { out.append(cur); cur = parents[Int(cur)] }
        return out.reversed()
    }

    public func isInside(_ n: NodeID, _ ancestor: NodeID) -> Bool {
        var cur = n
        while cur >= 0 { if cur == ancestor { return true }; cur = parents[Int(cur)] }
        return false
    }

    /// Live children, unsorted.
    public func children(_ n: NodeID) -> [NodeID] {
        let i = Int(n)
        var out: [NodeID] = []
        if childCount[i] > 0 {
            out.reserveCapacity(Int(childCount[i]))
            for c in firstChild[i]..<(firstChild[i] + childCount[i]) where !flagStore[Int(c)].contains(.removed) {
                out.append(c)
            }
        }
        if let extra = extraChildren[n] { out += extra.filter { !flagStore[Int($0)].contains(.removed) } }
        return out
    }

    /// Live children, largest first.
    public func sortedChildren(_ n: NodeID) -> [NodeID] {
        if let hit = sortedCache[n] { return hit }
        let sorted = children(n).sorted {
            let a = totalSize[Int($0)], b = totalSize[Int($1)]
            return a != b ? a > b : $0 < $1
        }
        sortedCache[n] = sorted
        return sorted
    }

    /// Finds the live node for a path at or below the root.
    public func find(path: String) -> NodeID? {
        if path == rootPath { return Self.root }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var cur = Self.root
        for part in path.dropFirst(prefix.count).split(separator: "/") {
            guard let next = children(cur).first(where: { !isVirtual($0) && name($0) == part }) else { return nil }
            cur = next
        }
        return cur
    }

    // MARK: Changing

    /// Marks items as gone and recalculates every size.
    public func remove(_ nodes: [NodeID]) {
        for n in nodes where n != Self.root { flagStore[Int(n)].insert(.removed) }
        recalculate()
    }

    /// Replaces the content of `node` with the result of a newer scan of the same folder.
    public func graft(_ other: FileTree, at node: NodeID) {
        let i = Int(node)
        if childCount[i] > 0 {
            for c in firstChild[i]..<(firstChild[i] + childCount[i]) { flagStore[Int(c)].insert(.removed) }
        }
        let shift = NodeID(parents.count) - 1        // node 1 of `other` lands at parents.count
        func map(_ n: NodeID) -> NodeID { n == Self.root ? node : n + shift }
        let nameShift = UInt64(names.count)
        names.append(contentsOf: other.names)
        for j in 1..<max(1, other.parents.count) {
            nameOffset.append(other.nameOffset[j] + nameShift)
            nameLength.append(other.nameLength[j])
            parents.append(map(other.parents[j]))
            firstChild.append(other.childCount[j] > 0 ? map(other.firstChild[j]) : -1)
            childCount.append(other.childCount[j])
            ownSize.append(other.ownSize[j])
            totalSize.append(0)
            fileCounts.append(0)
            flagStore.append(other.flagStore[j])
        }
        firstChild[i] = other.childCount[0] > 0 ? map(other.firstChild[0]) : -1
        childCount[i] = other.childCount[0]
        flagStore[i].remove(.restricted)
        if other.flagStore[0].contains(.restricted) { flagStore[i].insert(.restricted) }
        links += other.links.map { LinkEntry(node: map($0.node), kind: $0.kind, device: $0.device, id: $0.id) }
        recalculate()
    }

    public struct VirtualItem {
        public var kind: VirtualKind
        public var name: String
        public var size: Int64
        public var children: [VirtualItem]
        public init(kind: VirtualKind, name: String, size: Int64, children: [VirtualItem] = []) {
            self.kind = kind; self.name = name; self.size = size; self.children = children
        }
    }

    /// Replaces the virtual items shown at the top level. A parent's size is the sum of its children plus its own.
    public func setVirtualItems(_ items: [VirtualItem]) {
        for n in virtualKinds.keys { flagStore[Int(n)].insert(.removed) }
        virtualKinds.removeAll()
        extraChildren.removeAll()
        func add(_ item: VirtualItem, to parent: NodeID) {
            let id = append(name: Array(item.name.utf8), parent: parent, size: item.size, flags: [.directory, .virtual])
            virtualKinds[id] = item.kind
            extraChildren[parent, default: []].append(id)
            for c in item.children { add(c, to: id) }
        }
        for item in items { add(item, to: Self.root) }
        recalculate()
    }

    /// Total of real files, without virtual items.
    public var scannedSize: Int64 {
        (extraChildren[Self.root] ?? []).reduce(totalSize[0]) { sum, n in
            flagStore[Int(n)].contains(.removed) ? sum : sum - totalSize[Int(n)]
        }
    }

    public func recalculate() {
        let n = parents.count
        parents.withUnsafeBufferPointer { parents in
            flagStore.withUnsafeMutableBufferPointer { flags in
                for i in 0..<n {
                    flags[i].subtract([.sharedPrimary, .sharedSecondary])
                    if parents[i] >= 0, flags[Int(parents[i])].contains(.removed) { flags[i].insert(.removed) }
                    let countsAsFile = !flags[i].contains(.directory) && !flags[i].contains(.removed)
                    totalSize[i] = flags[i].contains(.removed) ? 0 : ownSize[i]
                    fileCounts[i] = countsAsFile ? 1 : 0
                }
            }
        }
        links.removeAll { flagStore[Int($0.node)].contains(.removed) }
        // Hard links first: a secondary hard link must not become the "first" clone.
        settleSharedBlocks(.hardLink)
        settleSharedBlocks(.clone)
        parents.withUnsafeBufferPointer { parents in
            totalSize.withUnsafeMutableBufferPointer { total in
                fileCounts.withUnsafeMutableBufferPointer { files in
                    var i = n - 1
                    while i > 0 {
                        let p = Int(parents[i])
                        total[p] &+= total[i]
                        files[p] += files[i]
                        i -= 1
                    }
                }
            }
        }
        sortedCache.removeAll(keepingCapacity: true)
        generation += 1
    }

    private func settleSharedBlocks(_ kind: LinkEntry.Kind) {
        var group = links.filter { $0.kind == kind && !flagStore[Int($0.node)].contains(.sharedSecondary) }
        group.sort { ($0.device, $0.id, $0.node) < ($1.device, $1.id, $1.node) }
        var i = 0
        while i < group.count {
            var j = i + 1
            while j < group.count, group[j].id == group[i].id, group[j].device == group[i].device {
                let n = Int(group[j].node)
                totalSize[n] = 0
                flagStore[n].remove(.sharedPrimary)
                flagStore[n].insert(.sharedSecondary)
                j += 1
            }
            if j > i + 1 { flagStore[Int(group[i].node)].insert(.sharedPrimary) }
            i = j
        }
    }
}
