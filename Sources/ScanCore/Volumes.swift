import DiskArbitration
import Foundation
import IOKit
import IOKit.storage

public struct VolumeInfo: Sendable, Equatable {
    public var path: String
    public var name: String
    public var capacity: Int64
    /// Really empty space.
    public var free: Int64
    /// Space macOS gives back by itself when an app needs it.
    public var purgeable: Int64
    public var fileSystem: String
    public var isNetwork: Bool
    public var isReadOnly: Bool
    public var isRemovable: Bool
    public var isSpinning: Bool
    public var isBackupDisk: Bool
    public var connection: String
    /// Disks with the same value share hardware, so spinning ones are scanned one after another.
    public var hardwareID: String
    /// Changes when another disk takes the same place.
    public var identity = ""

    public init(path: String, name: String, capacity: Int64, free: Int64, purgeable: Int64 = 0, fileSystem: String = "apfs",
                isNetwork: Bool = false, isReadOnly: Bool = false, isRemovable: Bool = false, isSpinning: Bool = false,
                isBackupDisk: Bool = false, connection: String = "", hardwareID: String = "") {
        self.path = path; self.name = name; self.capacity = capacity; self.free = free; self.purgeable = purgeable
        self.fileSystem = fileSystem; self.isNetwork = isNetwork; self.isReadOnly = isReadOnly; self.isRemovable = isRemovable
        self.isSpinning = isSpinning; self.isBackupDisk = isBackupDisk; self.connection = connection; self.hardwareID = hardwareID
    }

    public var isStartup: Bool { path == "/" }
    public var used: Int64 { max(0, capacity - free) }
    public var available: Int64 { min(capacity, free + purgeable) }

    public var summary: String {
        var parts: [String] = []
        if isStartup { parts.append("Startup disk") }
        else if isNetwork { parts.append("Network disk") }
        else if isBackupDisk { parts.append("Time Machine disk") }
        else if !connection.isEmpty { parts.append(connection) }
        else { parts.append(isRemovable ? "Removable disk" : "Disk") }
        parts.append(fileSystem.uppercased())
        if isReadOnly && !isStartup { parts.append("read-only") }
        return parts.joined(separator: " · ")
    }
}

public enum Volumes {
    /// Disks a person would recognise, startup disk first.
    public static func list() -> [VolumeInfo] {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo_r_np(&list, Int32(MNT_NOWAIT))
        guard n > 0, let list else { return [] }
        defer { free(list) }
        let session = DASessionCreate(nil)
        var out: [VolumeInfo] = []
        for i in 0..<Int(n) {
            let hidden = list[i].f_flags & UInt32(MNT_DONTBROWSE) != 0
            let path = text(list[i].f_mntonname)
            if hidden && path != "/" { continue }
            if let v = info(list[i], path: path, session: session) { out.append(v) }
        }
        return out.sorted { a, b in
            a.isStartup != b.isStartup ? a.isStartup : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    public static func info(path: String) -> VolumeInfo? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        return info(fs, path: text(fs.f_mntonname) == path ? path : text(fs.f_mntonname), session: DASessionCreate(nil))
    }

    /// Used bytes of one volume alone; APFS volumes share the free space of their container.
    static func usedByVolume(_ path: String) -> Int64? {
        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrs.volattr = attrgroup_t(ATTR_VOL_INFO) | 0x0080_0000    // ATTR_VOL_SPACEUSED
        var buf = [UInt8](repeating: 0, count: 64)
        guard getattrlist(path, &attrs, &buf, buf.count, 0) == 0 else { return nil }
        return buf.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) >= 12 ? $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) : nil }
    }

    private static func info(_ fs: statfs, path: String, session: DASession?) -> VolumeInfo? {
        let type = text(fs.f_fstypename)
        if ["devfs", "autofs"].contains(type) { return nil }
        // Some servers report nonsense such as "all bits set" when they do not know.
        func bytes(_ blocks: UInt64) -> Int64 {
            let (value, overflow) = blocks.multipliedReportingOverflow(by: UInt64(fs.f_bsize))
            return overflow || value > 1 << 60 ? 0 : Int64(value)
        }
        let local = fs.f_flags & UInt32(MNT_LOCAL) != 0
        var v = VolumeInfo(path: path, name: (path as NSString).lastPathComponent, capacity: bytes(fs.f_blocks),
                           free: min(bytes(fs.f_bfree), bytes(fs.f_blocks)), fileSystem: type, isNetwork: !local,
                           isReadOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0, hardwareID: text(fs.f_mntfromname))
        // Asking a slow server for more details could freeze the disk list.
        v.identity = identity(fs)
        guard local else { return v }
        let url = URL(fileURLWithPath: path)
        if let r = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey]) {
            if let name = r.volumeName, !name.isEmpty { v.name = name }
            if let important = r.volumeAvailableCapacityForImportantUsage {
                v.purgeable = max(0, min(important - v.free, v.capacity - v.free))
            }
        }
        if path != "/" { v.isBackupDisk = Protection.isBackupDisk(path) }
        if let session, let disk = DADiskCreateFromBSDName(nil, session, text(fs.f_mntfromname)),
           let d = DADiskCopyDescription(disk) as? [String: Any] {
            v.isRemovable = d[kDADiskDescriptionMediaRemovableKey as String] as? Bool ?? false
            v.connection = d[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
            if v.connection == "Virtual Interface" { v.connection = "Disk image" }
            let media = DADiskCopyIOMedia(disk)
            if media != 0 {
                defer { IOObjectRelease(media) }
                let up = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
                if let c = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Device Characteristics" as CFString, nil, up) as? [String: Any] {
                    v.isSpinning = c["Medium Type"] as? String == "Rotational"
                    if let serial = c["Serial Number"] as? String { v.hardwareID = serial.trimmingCharacters(in: .whitespaces) }
                }
            }
        }
        return v
    }

    static func identity(_ fs: statfs) -> String {
        let mount = text(fs.f_mntonname)
        var id = withUnsafeBytes(of: fs.f_fsid) { $0.map { String($0) }.joined(separator: ".") } + " " + text(fs.f_mntfromname)
        guard fs.f_flags & UInt32(MNT_LOCAL) != 0 else { return id }
        // UUID and creation time of the volume.
        for (common, volume, size) in [(attrgroup_t(0), attrgroup_t(ATTR_VOL_INFO) | 0x0004_0000, 16), (attrgroup_t(ATTR_CMN_CRTIME), attrgroup_t(ATTR_VOL_INFO), 16)] {
            var attrs = attrlist()
            attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            attrs.commonattr = common; attrs.volattr = volume
            var buf = [UInt8](repeating: 0, count: 64)
            if getattrlist(mount, &attrs, &buf, buf.count, 0) == 0 { id += " " + buf[4..<(4 + size)].map { String($0, radix: 16) }.joined() }
        }
        return id
    }

    static func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// Explains the space that is used on a disk but was not found in files.
public enum Accounting {
    /// - Parameters:
    ///   - otherVolumes: space used by other volumes in the same APFS container
    ///   - snapshots: names only; macOS does not tell normal apps how big they are
    public static func virtualItems(used: Int64, scanned: Int64, purgeable: Int64, otherVolumes: Int64,
                                    snapshots: [String]) -> [FileTree.VirtualItem] {
        var rest = max(0, used - scanned)
        let others = min(rest, max(0, otherVolumes)); rest -= others
        let reclaimable = min(rest, max(0, purgeable)); rest -= reclaimable
        var parts: [FileTree.VirtualItem] = []
        if reclaimable > 0 { parts.append(.init(kind: .purgeable, name: "Reclaimable by macOS", size: reclaimable)) }
        if others > 0 { parts.append(.init(kind: .otherVolumes, name: "Other volumes on this disk", size: others)) }
        if rest > 0 { parts.append(.init(kind: .stillHidden, name: "Not readable", size: rest)) }
        if !snapshots.isEmpty {
            parts.append(.init(kind: .snapshots, name: "Local snapshots", size: 0,
                               children: snapshots.map { .init(kind: .snapshot(name: $0), name: Snapshots.title($0), size: 0) }))
        }
        return parts.isEmpty ? [] : [.init(kind: .hidden, name: "Unaccounted space", size: 0, children: parts)]
    }

    /// Reads the current numbers of the disk and refreshes the virtual items of a whole-disk scan.
    public static func refresh(_ tree: FileTree, volume: VolumeInfo, snapshots: [String]) {
        guard !volume.isNetwork, volume.capacity > 0 else { return }
        var others: Int64 = 0
        if volume.fileSystem == "apfs", let own = Volumes.usedByVolume(volume.path) {
            let data = volume.isStartup ? Volumes.usedByVolume("/System/Volumes/Data") ?? 0 : 0
            others = volume.used - own - data
        }
        tree.setVirtualItems(virtualItems(used: volume.used, scanned: tree.scannedSize, purgeable: volume.purgeable,
                                          otherVolumes: others, snapshots: snapshots))
    }
}

public enum Snapshots {
    /// Local snapshots of a volume. Calls a system tool, so use a background thread.
    public static func list(volume path: String) -> [String] {
        let target = path == "/" ? "/System/Volumes/Data" : path
        guard let data = Shell.run("/usr/sbin/diskutil", ["apfs", "listSnapshots", "-plist", target]) else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [String] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let all = root["Snapshots"] as? [[String: Any]] else { return [] }
        return all.compactMap { $0["SnapshotName"] as? String }
    }

    /// The date part of a Time Machine snapshot; nil for snapshots made by anything else.
    public static func timeMachineDate(_ name: String) -> String? {
        guard name.hasPrefix("com.apple.TimeMachine."), name.hasSuffix(".local") else { return nil }
        let date = String(name.dropFirst("com.apple.TimeMachine.".count).dropLast(".local".count))
        return date.range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}$"#, options: .regularExpression) != nil ? date : nil
    }

    static func title(_ name: String) -> String {
        guard let d = timeMachineDate(name) else { return name }
        let p = d.split(separator: "-")
        return "Time Machine \(p[0])-\(p[1])-\(p[2]) \(p[3].prefix(2)):\(p[3].dropFirst(2).prefix(2))"
    }
}

public enum Shell {
    /// Runs a system tool and returns what it prints, or nil when it fails.
    public static func run(_ tool: String, _ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}
