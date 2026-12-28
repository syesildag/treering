import Foundation

/// The command-line helper. The app also runs it, as administrator, for restricted folders. It only reads.
public enum ScanTool {
    static let usage = """
    usage: treering-scan <folder> [--top N] [--skip <folder>]   list the largest items
           treering-scan <folder> --save <file>    save the scan for TreeRing (the file must not exist)

    """

    public static func main(_ args: [String]) -> Int32 {
        guard let path = args.first, !path.hasPrefix("-") else { fputs(usage, stderr); return 64 }
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let start = Date()
        do {
            var options = ScanOptions.suitable(for: DiskScanner.realPath(path))
            for i in args.indices where args[i] == "--skip" && i + 1 < args.count { options.skipPaths.insert(args[i + 1]) }
            let scanner = DiskScanner(path: path, options: options)
            if let file = value("--save") {
                // The app removes the folder when the user cancels. Without it there is nobody to scan for.
                let parent = (file as NSString).deletingLastPathComponent, folder = parent.isEmpty ? "." : parent
                Thread.detachNewThread {
                    while access(folder, F_OK) == 0 { usleep(300_000) }
                    exit(2)
                }
                try scanner.run().save(to: file)
                return 0
            }
            let tree = try scanner.run()
            let seconds = Date().timeIntervalSince(start)
            print("\(tree.rootPath): \(SizeText.string(tree.size(FileTree.root))), \(tree.fileCount(FileTree.root)) files, "
                  + String(format: "%.2f s", seconds))
            for n in tree.sortedChildren(FileTree.root).prefix(max(0, Int(value("--top") ?? "") ?? 20)) {
                print("\(SizeText.string(tree.size(n)))\t\(tree.name(n))\(tree.isDirectory(n) ? "/" : "")")
            }
            return 0
        } catch {
            fputs("treering-scan: \(error)\n", stderr)
            return 1
        }
    }
}

public enum SizeText {
    /// Decimal units, like Finder. Fixed format, so it does not depend on the user's language.
    public static func string(_ bytes: Int64) -> String {
        if bytes < 1000 { return "\(bytes) B" }
        var v = Double(bytes)
        var unit = 0
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        while v >= 999.95, unit < units.count - 1 { v /= 1000; unit += 1 }
        return unit <= 1 || v >= 100 ? String(format: "%.0f %@", v, units[unit]) : String(format: "%.1f %@", v, units[unit])
    }
}
