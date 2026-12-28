import Foundation
import ScanCore
import UniformTypeIdentifiers

/// Where the user is in a scan, and what they put in the tray. No drawing here.
final class BrowserModel {
    enum Row: Equatable {
        case item(NodeID)
        case small(count: Int, size: Int64)
        case free(Int64)
    }

    let tree: FileTree
    let volume: VolumeInfo?
    private let settings: Settings
    private let protection: Protection
    private(set) var folder: NodeID = FileTree.root
    private var back: [NodeID] = []
    private var forward: [NodeID] = []
    private var shownSmall: Set<NodeID> = []
    private var openedPackages: Set<NodeID> = []
    private var packageCache: [String: Bool] = [:]
    /// Items chosen for deletion, in the order they were added.
    private(set) var tray: [NodeID] = []
    private var proofs: [NodeID: Doomed] = [:]
    var freeSpace: Int64?
    var onChange: () -> Void = {}

    init(tree: FileTree, volume: VolumeInfo?, settings: Settings = .shared, protection: Protection = Protection()) {
        self.tree = tree; self.volume = volume; self.settings = settings; self.protection = protection
        freeSpace = volume.map(\.free)
    }

    // MARK: Moving around

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var canGoUp: Bool { tree.parent(folder) != nil }

    func canOpen(_ n: NodeID) -> Bool { tree.isDirectory(n) && !tree.isRemoved(n) && !isClosedPackage(n) && n != folder }

    @discardableResult
    func open(_ n: NodeID) -> Bool {
        guard canOpen(n) else { return false }
        back.append(folder); forward.removeAll(); folder = n
        onChange()
        return true
    }
    func goUp() { if let p = tree.parent(folder) { open(p) } }
    func goBack() { move(from: &back, to: &forward) }
    func goForward() { move(from: &forward, to: &back) }

    private func move(from: inout [NodeID], to: inout [NodeID]) {
        while let n = from.popLast() {
            if tree.isRemoved(n) { continue }
            to.append(folder); folder = n
            onChange()
            return
        }
    }

    // MARK: Packages: apps and other folders that act as one file

    func isPackage(_ n: NodeID) -> Bool {
        guard tree.isDirectory(n), !tree.isVirtual(n), n != FileTree.root else { return false }
        let ext = (tree.name(n) as NSString).pathExtension.lowercased()
        if ext.isEmpty { return false }
        if let hit = packageCache[ext] { return hit }
        let type = UTType(filenameExtension: ext, conformingTo: .directory)
        let yes = type.map { !$0.isDynamic && ($0.conforms(to: .package) || $0.conforms(to: .bundle)) } ?? false
        packageCache[ext] = yes
        return yes
    }
    func isClosedPackage(_ n: NodeID) -> Bool { isPackage(n) && !openedPackages.contains(n) }
    func openPackage(_ n: NodeID) { guard isPackage(n) else { return }; openedPackages.insert(n); open(n) }

    // MARK: List

    var showsSmall: Bool { settings.alwaysShowSmall || shownSmall.contains(folder) }
    var hasSmall: Bool { !ItemList.split(tree, folder).small.isEmpty }
    func toggleSmall() {
        if shownSmall.remove(folder) == nil { shownSmall.insert(folder) }
        onChange()
    }

    var rows: [Row] {
        let (shown, small) = ItemList.split(tree, folder)
        var out: [Row] = shown.map { .item($0) }
        if !small.isEmpty {
            if showsSmall { out += small.map { .item($0) } }
            else { out.append(.small(count: small.count, size: small.reduce(0) { $0 + tree.size($1) })) }
        }
        if folder == FileTree.root, let freeSpace { out.append(.free(freeSpace)) }
        return out
    }

    // MARK: Tray

    /// nil when the item may go into the tray, otherwise the reason why not.
    func objection(to n: NodeID) -> String? {
        if tree.isRemoved(n) { return Protection.Reason.missing.message }
        switch tree.virtualKind(n) {
        case .purgeable, .snapshots: return volume == nil ? "Nothing to free here." : nil
        case .snapshot(let name):
            return Snapshots.timeMachineDate(name) == nil ? "Only the app that made this snapshot can delete it." : nil
        case .hidden: return "Open it to see what can be freed."
        case .otherVolumes: return "macOS manages these volumes."
        case .stillHidden: return "TreeRing cannot read this space, so it cannot free it."
        case nil: break
        }
        if n == FileTree.root, tree.rootPath == "/" { return Protection.Reason.volume.message }
        if n == FileTree.root { return "Choose items inside this folder." }
        return protection.reason(against: tree.path(n))?.message
    }

    /// Set while a countdown or a deletion runs. Nothing may enter or leave the tray then.
    private(set) var isLocked = false
    /// Folder scans still under way. Kept here, because the page can be closed and opened again meanwhile.
    var rescans = 0
    var canChange: Bool { !isLocked && rescans == 0 }
    private var traySet: Set<NodeID> = []

    func isInTray(_ n: NodeID) -> Bool {
        if traySet.isEmpty { return false }
        var cur: NodeID? = n
        while let c = cur { if traySet.contains(c) { return true }; cur = tree.parent(c) }
        return false
    }

    /// Returns why the item was refused, or nil when it is in the tray.
    @discardableResult
    func addToTray(_ n: NodeID) -> String? { addToTray([n]).first }

    /// Adds many items at once and returns the reasons for the refused ones.
    @discardableResult
    func addToTray(_ nodes: [NodeID]) -> [String] {
        if isLocked { return ["Wait until the deletion is finished."] }
        var refused: [String] = [], added = false
        for n in nodes where !isInTray(n) {
            if let no = objection(to: n) { refused.append(no); continue }
            if !tree.isVirtual(n) {
                guard let proof = Doomed(path: tree.path(n)) else { refused.append(Protection.Reason.missing.message); continue }
                proofs[n] = proof
            }
            tray.append(n); traySet.insert(n); added = true
        }
        if added {
            // A folder replaces its own content.
            tray = tray.filter { n in
                guard let p = tree.parent(n), isInTray(p) else { return true }
                proofs[n] = nil; traySet.remove(n)
                return false
            }
            onChange()
        }
        return refused
    }

    func removeFromTray(_ n: NodeID) {
        guard !isLocked else { return }
        tray.removeAll { $0 == n }; proofs[n] = nil; traySet.remove(n); onChange()
    }
    func emptyTray() { guard !isLocked else { return }; clearTray(); onChange() }
    private func clearTray() { tray.removeAll(); proofs.removeAll(); traySet.removeAll() }

    /// Freezes the tray for a deletion. False when that is not possible now.
    func lock() -> Bool {
        guard canChange, !tray.isEmpty else { return false }
        isLocked = true
        return true
    }
    func unlock() { isLocked = false }

    /// Puts the same items into the tray of a newer scan.
    func copyTray(to newer: BrowserModel) {
        newer.addToTray(tray.compactMap { tree.isVirtual($0) ? nil : newer.tree.find(path: tree.path($0)) })
    }

    /// Snapshots already count as reclaimable space, and have no size of their own.
    var traySize: Int64 { tray.reduce(0) { $0 + tree.size($1) } }
    var trayFiles: [Doomed] { tray.compactMap { proofs[$0] } }
    /// Something in the tray would also disappear from a cloud service.
    var traySynced: Bool { tray.contains { !tree.isVirtual($0) && protection.isSynced(tree.path($0)) } }
    var trayVirtual: [VirtualKind] { tray.compactMap { tree.virtualKind($0) } }

    /// Brings the tree in line with the disk after deleting, and unlocks the tray.
    /// - Returns: folders that were deleted only in part and need a new scan
    func apply(_ outcome: Deleter.Outcome) -> [NodeID] {
        let gone = Set(outcome.removed), partly = Set(outcome.incomplete)
        let done = tray.filter { n in proofs[n].map { gone.contains($0.path) } ?? false }
        let again = tray.filter { n in tree.isDirectory(n) && (proofs[n].map { partly.contains($0.path) } ?? false) }
        isLocked = false
        clearTray()
        tree.remove(done)
        tidy()
        return again
    }

    func graft(_ newer: FileTree, at n: NodeID) {
        guard !tree.isRemoved(n) else { return }
        tree.graft(newer, at: n)
        tidy()
    }

    /// The item was not on the disk any more.
    func markMissing(_ n: NodeID) { tree.remove([n]); tidy() }

    /// Refreshes free space and unaccounted space.
    func update(volume: VolumeInfo, snapshots: [String]) {
        guard !isLocked else { return }
        let shown = tree.virtualKind(folder)
        let chosen = tray.compactMap { tree.virtualKind($0) }
        Accounting.refresh(tree, volume: volume, snapshots: snapshots)
        freeSpace = volume.free
        // The special items were made anew: find the same ones again.
        func find(_ kind: VirtualKind, _ from: NodeID = FileTree.root) -> NodeID? {
            for c in tree.children(from) where tree.isVirtual(c) {
                if tree.virtualKind(c) == kind { return c }
                if let hit = find(kind, c) { return hit }
            }
            return nil
        }
        for kind in chosen { if let n = find(kind) { tray.append(n); traySet.insert(n) } }
        if let shown { folder = find(shown) ?? find(.hidden) ?? FileTree.root }
        tidy()
    }

    /// Drops everything that refers to items that are gone.
    private func tidy() {
        while tree.isRemoved(folder), let p = tree.parent(folder) { folder = p }
        back.removeAll { tree.isRemoved($0) }
        forward.removeAll { tree.isRemoved($0) }
        tray.removeAll { tree.isRemoved($0) }
        traySet = Set(tray)
        proofs = proofs.filter { traySet.contains($0.key) }
        onChange()
    }
}
