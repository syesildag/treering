import AppKit
import ScanCore
@preconcurrency import UserNotifications

/// A disk or folder on the start page.
@MainActor final class Source {
    enum State { case idle, waiting, scanning(since: Date), done(BrowserModel, seconds: Double), failed(String) }
    let path: String
    var name: String
    var volume: VolumeInfo?
    var state: State = .idle
    var asAdministrator = false
    /// Kept until a newer scan succeeds.
    fileprivate var previous: (model: BrowserModel, seconds: Double)?
    /// Why the last attempt failed, when an older result is still shown.
    var warning: String?
    fileprivate var scanner: DiskScanner?
    fileprivate var adminScan: AdminScan?
    fileprivate var ticket = 0

    init(path: String, name: String, volume: VolumeInfo?) { self.path = path; self.name = name; self.volume = volume }

    var isFolder: Bool { volume == nil }
    var isScanning: Bool { if case .scanning = state { return true }; return false }
    var isBusy: Bool { if case .waiting = state { return true }; return isScanning }
    var model: BrowserModel? { if case .done(let m, _) = state { return m }; return nil }
    var progress: DiskScanner.Progress? { scanner?.progress }
    /// 0 to 1, or nil when it cannot be known.
    var fraction: Double? {
        guard let volume, volume.used > 0, let p = progress else { return nil }
        return min(0.99, Double(p.bytes) / Double(volume.used))
    }
}

/// Owns all sources and runs their scans. Several run at once, but only one per spinning disk.
@MainActor final class ScanCenter {
    private(set) var sources: [Source] = []
    var onChange: () -> Void = {}
    var onFinished: (Source) -> Void = { _ in }
    /// The disk of this source is gone or was replaced, so its result must not be used any more.
    var onLost: (Source) -> Void = { _ in }
    private let settings: Settings
    private var timer: Timer?
    private var refreshing = false

    init(settings: Settings = .shared) { self.settings = settings }

    func startWatchingDisks() {
        refreshDisks()
        for path in settings.starred { addFolder(path) }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisks() }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDisks() }
            }
        }
    }

    private func refreshDisks() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            let found = Volumes.list()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.refreshing = false; self.merge(found) } }
        }
    }

    func merge(_ found: [VolumeInfo]) {
        var changed = false
        var disks: [Source] = []
        for v in found {
            if let s = sources.first(where: { $0.path == v.path }) {      // also a folder added before the disk list was known
                if let old = s.volume, old.identity != v.identity { lose(s) }
                if s.volume != v { s.volume = v; s.name = v.name; changed = true }
                disks.append(s)
            } else { disks.append(Source(path: v.path, name: v.name, volume: v)); changed = true }
        }
        let folders = sources.filter(\.isFolder)
        for s in sources where s.volume != nil && !disks.contains(where: { $0 === s }) { lose(s); changed = true }
        sources = disks + folders
        if changed { onChange() }
    }

    private func lose(_ disk: Source) {
        for s in sources where s === disk || (s.isFolder && disk.path != "/" && s.path.hasPrefix(disk.path + "/")) {
            cancel(s)
            onLost(s)
            s.state = .idle
        }
    }

    @discardableResult
    func addFolder(_ path: String) -> Source {
        let real = DiskScanner.realPath(path)
        if let s = sources.first(where: { $0.path == real }) { return s }
        let s = Source(path: real, name: FileManager.default.displayName(atPath: real), volume: nil)
        sources.append(s)
        onChange()
        return s
    }

    func isStarred(_ s: Source) -> Bool { settings.starred.contains(s.path) }
    func toggleStar(_ s: Source) { settings.toggleStar(s.path); onChange() }
    func forgetFolder(_ s: Source) {
        cancel(s)
        if isStarred(s) { settings.toggleStar(s.path) }
        sources.removeAll { $0 === s }
        onChange()
    }
    func forgetResult(_ s: Source) { if s.model != nil { s.state = .idle; onChange() } }

    // MARK: Scanning

    func scan(_ s: Source, asAdministrator: Bool = false) {
        guard !s.isBusy, s.model?.canChange != false else { return }
        if case .done(let m, let seconds) = s.state { s.previous = (m, seconds) }
        s.warning = nil
        s.asAdministrator = asAdministrator
        s.state = .waiting
        startWaiting()
    }

    private func mustWait(_ s: Source) -> Bool {
        let own = hardware(s)
        return own.spinning && sources.contains { $0 !== s && $0.isScanning && hardware($0).id == own.id }
    }

    private func hardware(_ s: Source) -> (id: String, spinning: Bool) {
        let v = s.volume ?? sources.compactMap(\.volume).filter { $0.path == "/" || s.path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
        return (v?.hardwareID ?? "", v?.isSpinning ?? false)
    }

    private func startWaiting() {
        for s in sources { if case .waiting = s.state, !mustWait(s) { begin(s) } }
        onChange()
    }

    private func begin(_ s: Source) {
        let started = Date()
        s.state = .scanning(since: started)
        s.ticket += 1
        let ticket = s.ticket, path = s.path, isDisk = s.volume != nil
        let job: () throws -> FileTree
        if s.asAdministrator {
            let a = AdminScan(path: path); s.adminScan = a; s.scanner = nil
            job = { try a.run() }
        } else {
            let scanner = DiskScanner(path: path); s.scanner = scanner; s.adminScan = nil
            job = { try scanner.run() }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try job() }
            let names = isDisk ? Snapshots.list(volume: path) : []
            let volume = isDisk ? Volumes.info(path: path) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finish(s, ticket, result, volume, names, Date().timeIntervalSince(started)) }
            }
        }
    }

    private func finish(_ s: Source, _ ticket: Int, _ result: Result<FileTree, Error>, _ volume: VolumeInfo?, _ snapshots: [String], _ seconds: Double) {
        guard s.ticket == ticket else { return }       // cancelled or replaced in the meantime
        s.scanner = nil; s.adminScan = nil
        switch result {
        case .success(let tree):
            if let volume { s.volume = volume; Accounting.refresh(tree, volume: volume, snapshots: snapshots) }
            let model = BrowserModel(tree: tree, volume: s.volume, settings: settings)
            s.previous?.model.copyTray(to: model)
            s.previous = nil
            s.state = .done(model, seconds: seconds)
            notify("\(s.name) is ready", "\(SizeText.string(tree.scannedSize)) scanned in \(max(1, Int(seconds.rounded()))) s")
        case .failure(let e):
            if case ScanError.cancelled = e { restore(s) } else {
                if s.previous != nil { restore(s); s.warning = Self.explain(e) } else { s.state = .failed(Self.explain(e)) }
                notify("\(s.name) could not be scanned", Self.explain(e))
            }
        }
        startWaiting()
        if case .success = result { onFinished(s) }
    }

    private func restore(_ s: Source) {
        if let p = s.previous { s.state = .done(p.model, seconds: p.seconds) } else { s.state = .idle }
        s.previous = nil
    }

    func cancel(_ s: Source) {
        guard s.isBusy else { return }
        s.ticket += 1
        s.scanner?.cancel(); s.adminScan?.cancel()
        s.scanner = nil; s.adminScan = nil
        restore(s)
        startWaiting()
    }

    static func explain(_ e: Error) -> String {
        switch e {
        case ScanError.cannotOpen(_, EACCES), ScanError.cannotOpen(_, EPERM): return "macOS did not allow access."
        case ScanError.cannotOpen(_, ENOENT): return "It is no longer there."
        case ScanError.cannotOpen(_, let code): return String(cString: strerror(code))
        case ScanError.notAFolder: return "This is not a folder."
        case ScanError.timedOut: return "The disk stopped answering. Check it with Disk Utility."
        case AdminScan.Failure.refused: return "Administrator access was not given."
        case AdminScan.Failure.failed(let text): return text
        default: return e.localizedDescription
        }
    }

    private func notify(_ title: String, _ body: String) {
        guard settings.notifyWhenDone, !NSApp.isActive, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
}
