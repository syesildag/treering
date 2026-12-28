import Foundation

/// One piece of the map. Positions run from 0 to 1 along the open ring.
public struct Segment: Equatable, Sendable {
    /// nil for a group of items too thin to draw.
    public var node: NodeID?
    public var parent: NodeID
    /// 0 is the innermost ring.
    public var ring: Int
    public var start: Double
    public var end: Double
    /// Position of its top-level ancestor's middle; used for colour.
    public var hue: Double
    public var width: Double { end - start }
}

public enum RingLayout {
    public static func segments(of tree: FileTree, from root: NodeID, rings: Int = 6, minimum: Double = 0.0022,
                                isLeaf: (NodeID) -> Bool = { _ in false }) -> [Segment] {
        var out: [Segment] = []
        let whole = Double(tree.size(root))
        guard whole > 0 else { return out }
        func place(_ folder: NodeID, _ ring: Int, _ start: Double, _ hue: Double?) {
            guard ring < rings else { return }
            var at = start
            var rest = 0.0
            for child in tree.sortedChildren(folder) {
                let width = Double(tree.size(child)) / whole
                if width < minimum { rest += width; continue }
                let h = hue ?? at + width / 2
                out.append(Segment(node: child, parent: folder, ring: ring, start: at, end: at + width, hue: h))
                if tree.isDirectory(child), !isLeaf(child) { place(child, ring + 1, at, h) }
                at += width
            }
            if rest >= minimum {
                out.append(Segment(node: nil, parent: folder, ring: ring, start: at, end: at + rest, hue: hue ?? at + rest / 2))
            }
        }
        place(root, 0, 0, nil)
        return out
    }
}

public enum ItemList {
    /// Splits a folder's items into those worth showing one by one and a tail of small ones.
    public static func split(_ tree: FileTree, _ folder: NodeID, always: Int = 12, limit: Int = 200) -> (shown: [NodeID], small: [NodeID]) {
        let all = tree.sortedChildren(folder)
        let threshold = max(1, tree.size(folder) / 500)
        var cut = all.count
        for (i, n) in all.enumerated() where i >= always && (tree.size(n) < threshold || i >= limit) && !tree.isVirtual(n) { cut = i; break }
        if all.count - cut < 2 { cut = all.count }
        return (Array(all[..<cut]), Array(all[cut...]))
    }
}

public enum CSVExport {
    /// Everything of at least `minimum` bytes under `folder`, largest first within each folder.
    public static func write(_ tree: FileTree, from folder: NodeID, minimum: Int64, to url: URL) throws {
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        var text = "Path,Type,Bytes,Files\r\n"
        func visit(_ n: NodeID) throws {
            guard !tree.isVirtual(n) else { return }
            let kind = tree.isDirectory(n) ? "folder" : tree.flags(n).contains(.symlink) ? "link" : "file"
            text += "\(quote(tree.path(n))),\(kind),\(tree.size(n)),\(tree.fileCount(n))\r\n"
            if text.utf8.count > 1 << 20 { try file.write(contentsOf: Data(text.utf8)); text = "" }
            for c in tree.sortedChildren(n) where tree.size(c) >= minimum { try visit(c) }
        }
        try visit(folder)
        try file.write(contentsOf: Data(text.utf8))
    }

    static func quote(_ s: String) -> String {
        s.contains(where: { ",\"\n\r".contains($0) }) || s.contains("\r\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}
