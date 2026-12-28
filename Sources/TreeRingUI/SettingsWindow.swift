import AppKit

final class SettingsController: NSWindowController, NSWindowDelegate {
    private let settings: Settings
    private let access = Style.label("", size: 12)
    private let accessButton = NSButton(title: "Open System Settings…", target: nil, action: nil)

    init(settings: Settings = .shared) {
        self.settings = settings
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 330), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Settings"; w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        func check(_ title: String, _ on: Bool, _ action: Selector) -> NSButton {
            let b = NSButton(checkboxWithTitle: title, target: self, action: action); b.state = on ? .on : .off; return b
        }
        func note(_ t: String) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: t)
            l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor; l.preferredMaxLayoutWidth = 440
            return l
        }
        accessButton.target = self; accessButton.action = #selector(openAccess); accessButton.bezelStyle = .rounded
        let stack = NSStackView(views: [
            Style.label("Deleting", weight: .semibold),
            check("Move items to the Trash instead of deleting them", settings.moveToTrash, #selector(toggleTrash(_:))),
            note("Safer, but the space is only free again after you empty the Trash."),
            Style.label("General", weight: .semibold),
            check("Tell me when a scan is done and I am using another app", settings.notifyWhenDone, #selector(toggleNotify(_:))),
            check("Always list small items one by one", settings.alwaysShowSmall, #selector(toggleSmall(_:))),
            Style.label("Full Disk Access", weight: .semibold), access,
            note("In System Settings, switch on TreeRing in the list, or drag the app into it. Then quit and reopen TreeRing. TreeRing reads names and sizes, never the content, and sends nothing over the network."),
            accessButton,
        ])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 7
        stack.setCustomSpacing(18, after: stack.views[2]); stack.setCustomSpacing(18, after: stack.views[5])
        w.contentView!.add(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: w.contentView!.leadingAnchor, constant: 28), stack.trailingAnchor.constraint(equalTo: w.contentView!.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: w.contentView!.topAnchor, constant: 22), stack.bottomAnchor.constraint(equalTo: w.contentView!.bottomAnchor, constant: -22),
        ])
        w.center()
        updateAccess()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowDidBecomeKey(_ n: Notification) { updateAccess() }
    private func updateAccess() {
        let on = DiskAccess.isFull
        access.stringValue = on ? "On. TreeRing can measure private folders." : "Off. Private folders show up as unaccounted space."
        access.textColor = on ? Style.accent : .systemOrange
    }
    @objc private func toggleTrash(_ b: NSButton) { settings.moveToTrash = b.state == .on }
    @objc private func toggleNotify(_ b: NSButton) { settings.notifyWhenDone = b.state == .on }
    @objc private func toggleSmall(_ b: NSButton) { settings.alwaysShowSmall = b.state == .on }
    @objc private func openAccess() { NSWorkspace.shared.open(DiskAccess.settingsURL) }
}

/// Short built-in manual.
final class GuideController: NSWindowController {
    static let shared = GuideController()
    static let text: [(String, String)] = [
        ("Start", "Press Scan next to a disk, or drop a folder on the window. Several scans can run at the same time."),
        ("Read the ring", "The inner ring is the folder you are in. Each ring further out is one level deeper. A longer piece takes more space. Coloured pieces are folders, grey ones are files."),
        ("Move around", "Click a piece to open it and click the middle to go back up. Arrow keys, Return, ⌘↑, ⌘[ and ⌘] work too, and so does pinching on a trackpad."),
        ("Look before you delete", "Point at something and press Space for a preview, or ⌘-click a piece to see it in Finder."),
        ("Remove things", "Drag items to the tray, or press ⌘⌫. Nothing happens until you press Delete, and then you have five seconds to cancel. Items are deleted for good, unless you choose the Trash in Settings."),
        ("Unaccounted space", "Space that is used but was not found in files: caches and snapshots that macOS frees by itself, other volumes, and folders TreeRing may not read. Full Disk Access and Scan as Administrator make it smaller."),
        ("The ⧉ sign", "This file shares its space with another copy. It is counted once. The space is only freed when every copy is gone."),
        ("Purple names", "macOS did not allow TreeRing to read this folder."),
    ]
    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "TreeRing Guide"; w.isReleasedWhenClosed = false
        super.init(window: w)
        let scroll = NSTextView.scrollableTextView(), view = scroll.documentView as! NSTextView
        view.isEditable = false; view.textContainerInset = NSSize(width: 22, height: 20); view.drawsBackground = false
        let out = NSMutableAttributedString()
        for (title, body) in Self.text {
            out.append(NSAttributedString(string: title + "\n", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            out.append(NSAttributedString(string: body + "\n\n", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        }
        view.textStorage?.setAttributedString(out)
        w.contentView = scroll
        w.center()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}
