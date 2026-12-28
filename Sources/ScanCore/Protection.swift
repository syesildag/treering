import Foundation

/// Decides what may be deleted. When in doubt the answer is no.
public struct Protection: Sendable {
    public enum Reason: Sendable, Equatable {
        case system, home, otherUser, volume, backup, appData, thisApp, readOnly, missing
        public var message: String {
            switch self {
            case .system: return "macOS needs this item."
            case .home: return "This is one of your main folders. Open it and choose items inside."
            case .otherUser: return "This belongs to another user."
            case .volume: return "This is a whole disk, or another disk is attached inside it."
            case .backup: return "Manage backups with Time Machine."
            case .appData: return "Many apps keep data here. Open it and choose items inside."
            case .thisApp: return "TreeRing is running from here."
            case .readOnly: return "This disk is read-only."
            case .missing: return "This item is no longer there. Rescan the folder."
            }
        }
    }

    let home: String
    let appPath: String

    public init(home: String = NSHomeDirectory(), appPath: String = Bundle.main.bundlePath) {
        self.home = DiskScanner.realPath(home)
        self.appPath = DiskScanner.realPath(appPath)
    }

    /// nil when the item may be deleted.
    public func reason(against path: String) -> Reason? {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return .system }
        if let r = ruleByPath(path) { return r }
        // The same item may be reachable under another spelling: judge the one stored on the disk as well.
        if let real = Paths.onDisk(path), let r = ruleByPath(real) { return r }
        var s = stat()
        guard lstat(path, &s) == 0 else { return .missing }
        if s.st_flags & UInt32(SF_RESTRICTED | SF_IMMUTABLE) != 0 || s.st_flags & 0x0090_0000 != 0 { return .system }  // SF_NOUNLINK, SF_FIRMLINK
        var fs = statfs()
        let folder = (path as NSString).deletingLastPathComponent
        guard statfs(folder, &fs) == 0 else { return .missing }
        var parent = stat()
        if lstat(folder, &parent) == 0, parent.st_dev != s.st_dev, s.st_mode & S_IFMT == S_IFDIR { return .volume }
        if fs.f_flags & UInt32(MNT_RDONLY) != 0 { return .readOnly }
        // Another disk attached somewhere inside would go along to the Trash.
        if s.st_mode & S_IFMT == S_IFDIR {
            let inside = Self.normal(path) + "/"
            if Paths.mountPoints().contains(where: { Self.normal($0).hasPrefix(inside) }) { return .volume }
        }
        let mount = Volumes.text(fs.f_mntonname)
        if mount != "/", mount != "/System/Volumes/Data", Self.isBackupDisk(mount) { return .backup }
        return nil
    }

    static func isBackupDisk(_ mount: String) -> Bool {
        ["Backups.backupdb", "backup_manifest.plist"].contains { access(mount + "/" + $0, F_OK) == 0 }
    }

    /// The part that needs no disk access.
    func ruleByPath(_ original: String) -> Reason? {
        // Mac disks usually ignore upper and lower case, so the rules do too.
        let path = Self.normal(original), home = Self.normal(self.home), app = Self.normal(appPath)
        func inside(_ p: String, _ folder: String) -> Bool { p == folder || p.hasPrefix(folder == "/" ? "/" : folder + "/") }
        /// `path` is `folder` itself or something that contains it.
        func covers(_ folder: String) -> Bool { inside(folder, path) }

        if path == "/" { return .volume }
        if path.contains("/backups.backupdb") || path.contains(".timemachine/") { return .backup }
        if covers(home) { return .home }
        if covers(app) { return .thisApp }
        if inside(app, path) == false, inside(path, app) { return .thisApp }

        if inside(path, "/volumes") {
            let depth = path.split(separator: "/").count
            return depth <= 2 ? .volume : nil
        }
        if inside(path, "/users") {
            if inside(path, "/users/shared") { return path == "/users/shared" ? .home : nil }
            guard inside(path, home) else { return .otherUser }
            return ruleInsideHome(String(path.dropFirst(home.count + 1)))
        }
        if inside(path, home) { return ruleInsideHome(String(path.dropFirst(home.count + 1))) }

        // Places where ordinary software and temporary files live. The places themselves stay.
        for open in ["/applications", "/library/caches", "/library/logs", "/library/application support", "/library/fonts",
                     "/library/audio", "/opt", "/usr/local", "/private/tmp", "/private/var/tmp", "/private/var/log"] {
            if path == open { return .system }
            if inside(path, open) {
                if inside(path, "/applications/utilities") && path == "/applications/utilities" { return .system }
                if inside(path, "/library/application support/com.apple.tcc") || inside(path, "/library/application support/apple") { return .system }
                return nil
            }
        }
        // Per-user temporary files: /private/var/folders/xx/yyyy/{T,C}/item
        if inside(path, "/private/var/folders") { return path.split(separator: "/").count >= 7 ? nil : .system }
        // Folders somebody added at the top level of the disk.
        let top = path.split(separator: "/").first.map(String.init) ?? ""
        let system: Set = ["system", "library", "bin", "sbin", "usr", "private", "etc", "var", "tmp", "dev", "cores", "home", "net",
                           "network", ".vol", "applications", "users", "volumes", "opt"]
        return system.contains(top) || top.hasPrefix(".") ? .system : nil
    }

    private func ruleInsideHome(_ rest: String) -> Reason? {
        let main: Set = ["desktop", "documents", "downloads", "library", "movies", "music", "pictures", "public", "applications", ".trash", ".ssh"]
        if main.contains(rest) { return .home }
        let shared: Set = ["application support", "containers", "group containers", "caches", "preferences", "mobile documents",
                           "cloudstorage", "developer", "logs", "mail", "messages", "calendars", "photos", "safari", "cookies",
                           "accounts", "identityservices", "daemon containers", "launchagents"]
        if rest.hasPrefix("library/") {
            let inner = String(rest.dropFirst("library/".count))
            if shared.contains(inner) { return .appData }
            // Each folder in here is a whole cloud drive or the documents of one app.
            for cloud in ["mobile documents/", "cloudstorage/"] where inner.hasPrefix(cloud) && !inner.dropFirst(cloud.count).contains("/") { return .appData }
            if inner == "keychains" || inner.hasPrefix("keychains/") { return .system }
            if inner == "application support/com.apple.tcc" || inner.hasPrefix("application support/com.apple.tcc/") { return .system }
        }
        return nil
    }

    /// Whether deleting this also deletes it from a cloud service.
    public func isSynced(_ path: String) -> Bool {
        let p = Self.normal(path), library = Self.normal(home) + "/library/"
        return p.hasPrefix(library + "mobile documents/") || p.hasPrefix(library + "cloudstorage/")
    }

    /// One spelling per path: without the data volume prefix, in one Unicode form and one letter case.
    static func normal(_ path: String) -> String {
        var p = path.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping.lowercased()
        while p.contains("//") { p = p.replacingOccurrences(of: "//", with: "/") }
        if p.count > 1, p.hasSuffix("/") { p.removeLast() }
        let data = "/system/volumes/data"
        if p == data { return "/" }
        if p.hasPrefix(data + "/") { p = String(p.dropFirst(data.count)) }
        for link in ["/tmp", "/var", "/etc"] where p == link || p.hasPrefix(link + "/") { p = "/private" + p }
        return p
    }
}
