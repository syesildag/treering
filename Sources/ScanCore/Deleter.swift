import Foundation

/// An item somebody chose to delete, with proof of which file on which disk it was at that moment.
public struct Doomed: Sendable, Equatable {
    public let path: String
    /// Device and file numbers are reused after a disk swap, so the disk's identity and the creation time count too.
    private let disk: String
    private let inode: UInt64
    private let type: UInt16
    private let born: [Int]

    /// nil when the item does not exist any more.
    public init?(path: String) {
        let parent = (path as NSString).deletingLastPathComponent
        var fs = statfs()
        var s = stat()
        guard lstat(path, &s) == 0, statfs(parent, &fs) == 0 else { return nil }
        self.init(path: path, s, disk: Volumes.identity(fs))
    }

    private init(path: String, _ s: stat, disk: String) {
        self.path = path
        self.disk = "\(s.st_dev) \(disk)"
        inode = s.st_ino; type = s.st_mode & S_IFMT
        born = [s.st_birthtimespec.tv_sec, s.st_birthtimespec.tv_nsec]
    }

    /// Checks the item called `name` in an open folder, so that nothing can be swapped in between.
    func matches(folder: Int32, name: String) -> Bool {
        var fs = statfs()
        var s = stat()
        guard fstatfs(folder, &fs) == 0, fstatat(folder, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return Doomed(path: path, s, disk: Volumes.identity(fs)) == self
    }
}

public enum Deleter {
    public struct Failure: Sendable, Equatable {
        public var path: String
        public var message: String
        public init(path: String, message: String) { self.path = path; self.message = message }
    }

    public struct Outcome: Sendable {
        /// Items that are completely gone.
        public var removed: [String] = []
        /// Items that are still there, at least in part.
        public var incomplete: [String] = []
        public var failures: [Failure] = []
    }

    static let maximumFailuresKept = 200

    private final class Context {
        var failures: [Failure] = []
        let isCancelled: () -> Bool
        let parent: String
        init(_ parent: String, _ c: @escaping () -> Bool) { self.parent = parent; isCancelled = c }
    }

    /// Deletes items for good, or moves them to the Trash. Links are removed, never followed, and other disks are never entered.
    public static func delete(_ items: [Doomed], toTrash: Bool, protection: Protection = Protection(),
                              isCancelled: @escaping () -> Bool = { false }) -> Outcome {
        var outcome = Outcome()
        for item in items {
            if isCancelled() { break }
            func refuse(_ why: String) {
                outcome.failures.append(.init(path: item.path, message: why))
                outcome.incomplete.append(item.path)
            }
            if let reason = protection.reason(against: item.path) { refuse(reason.message); continue }
            // From here on everything goes through the open folder. A link anywhere on the way to it is refused.
            let parent = (item.path as NSString).deletingLastPathComponent, name = (item.path as NSString).lastPathComponent
            let folder = Paths.openFolder(Array(parent.utf8), Paths.noFollowAny)
            guard folder >= 0 else { refuse("The folder around this item changed. Rescan the folder."); continue }
            defer { close(folder) }
            guard item.matches(folder: folder, name: name) else { refuse("This item changed after you chose it. Rescan the folder."); continue }
            if toTrash {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                } catch { refuse(error.localizedDescription); continue }
            } else {
                let context = Context(parent, isCancelled)
                erase(name, in: folder, parent, context)
                outcome.failures += context.failures.prefix(max(0, maximumFailuresKept - outcome.failures.count))
            }
            var s = stat()
            if fstatat(folder, name, &s, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT { outcome.removed.append(item.path) } else {
                outcome.incomplete.append(item.path)
                if !toTrash, !outcome.failures.contains(where: { $0.path.hasPrefix(item.path) }), !isCancelled() {
                    outcome.failures.append(.init(path: item.path, message: "Could not be deleted."))
                }
            }
        }
        return outcome
    }

    private static func erase(_ name: String, in folder: Int32, _ parent: String, _ context: Context) {
        guard let state = removefile_state_alloc() else { return }
        defer { removefile_state_free(state) }
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        let onError: removefile_callback_t = { state, path, context in
            let c = Unmanaged<Context>.fromOpaque(context!).takeUnretainedValue()
            var code: Int32 = 0
            removefile_state_get(state, UInt32(REMOVEFILE_STATE_ERRNO), &code)
            // "Not empty" only repeats an earlier failure inside the folder.
            if c.failures.count < Deleter.maximumFailuresKept, code != ENOTEMPTY || c.failures.isEmpty {
                let shown = path.map { String(cString: $0) } ?? ""
                c.failures.append(.init(path: shown.hasPrefix("/") ? shown : (c.parent == "/" ? "/" : c.parent + "/") + shown, message: String(cString: strerror(code))))
            }
            return Int32(c.isCancelled() ? REMOVEFILE_STOP : REMOVEFILE_PROCEED)
        }
        let onConfirm: removefile_callback_t = { _, _, context in
            let c = Unmanaged<Context>.fromOpaque(context!).takeUnretainedValue()
            return Int32(c.isCancelled() ? REMOVEFILE_STOP : REMOVEFILE_PROCEED)
        }
        removefile_state_set(state, UInt32(REMOVEFILE_STATE_ERROR_CALLBACK), unsafeBitCast(onError, to: UnsafeRawPointer.self))
        removefile_state_set(state, UInt32(REMOVEFILE_STATE_ERROR_CONTEXT), pointer)
        removefile_state_set(state, UInt32(REMOVEFILE_STATE_CONFIRM_CALLBACK), unsafeBitCast(onConfirm, to: UnsafeRawPointer.self))
        removefile_state_set(state, UInt32(REMOVEFILE_STATE_CONFIRM_CONTEXT), pointer)
        _ = removefileat(folder, name, state, removefile_flags_t(REMOVEFILE_RECURSIVE))
    }
}
