import Foundation
import ScanCore

/// Runs one fixed command with the standard macOS password window.
enum Administrator {
    enum Failure: Error, Equatable { case refused, failed(String) }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The command is passed as an argument, not pasted into the script, so AppleScript never interprets it.
    static func process(script: String, prompt: String) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv",
                       "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                       "-e", "end run", script, prompt]
        p.standardOutput = FileHandle.nullDevice
        return p
    }

    /// One script for all commands, so there is one password window. It fails if any of them fails.
    static func script(_ commands: [[String]]) -> String {
        "r=0; " + commands.map { $0.map(quote).joined(separator: " ") + " || r=1; " }.joined() + "exit $r"
    }

    /// Runs a program as root only after checking a private copy of it. The app folder can be changed by any program
    /// of the same user, so running it directly would let another program get administrator rights.
    static func checkedScript(program: String, hash: String, arguments: [String]) -> String {
        "umask 077; d=$(/usr/bin/mktemp -d /private/tmp/treering.XXXXXXXX) || exit 71; /bin/cp \(quote(program)) \"$d/tool\" && "
            + "[ \"$(/usr/bin/shasum -a 256 < \"$d/tool\" | /usr/bin/cut -c1-64)\" = \(quote(hash)) ] && "
            + "{ \"$d/tool\" \(arguments.map(quote).joined(separator: " ")); r=$?; } || r=${r:-72}; /bin/rm -f \"$d/tool\"; /bin/rmdir \"$d\"; exit $r"
    }

    static func run(_ p: Process) throws {
        let err = Pipe()
        p.standardError = err
        try p.run()
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus == 0 { return }
        throw text.contains("(-128)") ? Failure.refused : Failure.failed(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Commands that free space held by local snapshots. nil when there is nothing valid to do.
    static func commands(for kinds: [VirtualKind], volume: VolumeInfo) -> [[String]] {
        let path = volume.path
        var out: [[String]] = []
        if kinds.contains(.snapshots) { return [["/usr/bin/tmutil", "deletelocalsnapshots", path]] }
        for case .snapshot(let name) in kinds {
            if let date = Snapshots.timeMachineDate(name) { out.append(["/usr/bin/tmutil", "deletelocalsnapshots", date]) }
        }
        if kinds.contains(.purgeable) {
            out.append(["/usr/bin/tmutil", "thinlocalsnapshots", path, String(volume.capacity), "4"])
        }
        return out
    }
}

/// Scans with administrator rights: the helper reads the disk and leaves the result in a private folder.
final class AdminScan: @unchecked Sendable {
    typealias Failure = Administrator.Failure
    private let path: String
    private let folder: String
    private let helper: String
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    /// Read once at launch. The build script writes it into Info.plist, which the signature covers.
    static let helperHash = Bundle.main.object(forInfoDictionaryKey: "TreeRingHelperSHA256") as? String ?? ""

    init(path: String, helper: String = AdminScan.bundledHelper) {
        self.path = path
        self.helper = helper
        folder = NSTemporaryDirectory() + "treering-" + UUID().uuidString
    }

    static var bundledHelper: String { Bundle.main.bundlePath + "/Contents/Helpers/treering-scan" }

    func run() throws -> FileTree {
        defer { try? FileManager.default.removeItem(atPath: folder) }
        guard FileManager.default.isExecutableFile(atPath: helper) else { throw Failure.failed("The scan helper is missing. Install TreeRing again.") }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder + "/scan"
        let script = Administrator.checkedScript(program: helper, hash: Self.helperHash, arguments: [path, "--save", file])
        let p = Administrator.process(script: script, prompt: "TreeRing wants to read folders that belong to macOS and other users. It will not change anything.")
        try lock.withLock {
            if cancelled { throw ScanError.cancelled }
            process = p
        }
        do {
            if lock.withLock({ cancelled }) { throw ScanError.cancelled }
            try Administrator.run(p)
        } catch { if lock.withLock({ cancelled }) { throw ScanError.cancelled }; throw error }
        return try FileTree.load(from: file)
    }

    func cancel() {
        lock.withLock { cancelled = true; if let process, process.isRunning { process.terminate() } }
        try? FileManager.default.removeItem(atPath: folder)      // tells the helper to stop
    }
}

enum DiskAccess {
    /// Whether macOS lets TreeRing read private folders. Asking this way shows no permission window.
    static var isFull: Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd) }
        return fd >= 0
    }
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
}
