import AppKit

/// The list of what an app left behind, before it and they go to the Trash: one checkbox a
/// row, so anything the search mistook can be left alone. Built from AppKit controls, as
/// `BulkRenameSheet` is.
@MainActor
final class UninstallSheet: NSObject {
    private static var open: [UninstallSheet] = []

    /// Opens the sheet over `window`; `done` gets the URLs the user left ticked, the app first.
    static func show(app: URL, appBytes: Int64, leftovers: [AppUninstall.Leftover], over window: NSWindow?, done: @escaping ([URL]) -> Void) {
        let s = UninstallSheet(app: app, appBytes: appBytes, leftovers: leftovers, done: done)
        open.append(s)
        if let window {
            window.beginSheet(s.panel) { _ in open.removeAll { $0 === s } }
        } else {
            s.panel.center()
            s.panel.makeKeyAndOrderFront(nil)
        }
    }

    private let app: URL
    private let done: ([URL]) -> Void
    private let panel: NSPanel
    private var rows: [(url: URL, box: NSButton)] = []

    private init(app: URL, appBytes: Int64, leftovers: [AppUninstall.Leftover], done: @escaping ([URL]) -> Void) {
        self.app = app
        self.done = done
        let name = AppUninstall.appName(app)
        let all: [(URL, Int64)] = [(app, appBytes)] + leftovers.map { ($0.url, $0.bytes) }
        let rowH: CGFloat = 26
        let head: CGFloat = 92
        let height = min(head + CGFloat(all.count) * rowH + 44, 560)
        let width: CGFloat = 560
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                        styleMask: [.titled], backing: .buffered, defer: false)
        p.title = String(localized: "Uninstall “\(name)”")
        panel = p
        super.init()

        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        p.contentView = root

        let title = NSTextField(labelWithString: String(localized: "Uninstall “\(name)”"))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 20, y: height - 34, width: width - 40, height: 20)
        root.addSubview(title)

        let line = NSTextField(labelWithString: String(localized: "The app and what it left behind go to the Trash together. ⌘Z puts them back."))
        line.font = .systemFont(ofSize: 12)
        line.textColor = .secondaryLabelColor
        line.frame = NSRect(x: 20, y: height - 56, width: width - 40, height: 16)
        root.addSubview(line)

        var y = height - 76 - rowH
        for (url, size) in all {
            let amount = formatSize(bytes: UInt64(max(0, size)))
            let text = url == app
                ? "\(url.lastPathComponent)   \(amount)  —  \(String(localized: "the app itself"))"
                : "\((url.path as NSString).abbreviatingWithTildeInPath)   \(amount)"
            let box = NSButton(checkboxWithTitle: text, target: nil, action: nil)
            box.state = .on
            box.font = .systemFont(ofSize: 12)
            box.frame = NSRect(x: 20, y: y, width: width - 40, height: 18)
            box.toolTip = url.path
            root.addSubview(box)
            rows.append((url: url, box: box))
            y -= rowH
        }

        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        cancel.frame = NSRect(x: width - 20 - 130 - 8 - 130, y: 14, width: 130, height: 28)
        root.addSubview(cancel)

        let go = NSButton(title: String(localized: "Move to Trash"), target: self, action: #selector(confirmPressed))
        go.keyEquivalent = "\r"
        go.bezelStyle = .rounded
        go.hasDestructiveAction = true
        go.frame = NSRect(x: width - 20 - 130, y: 14, width: 130, height: 28)
        root.addSubview(go)
    }

    @objc private func cancelPressed() { close() }

    @objc private func confirmPressed() {
        // the app first, so undoing brings it back before anything that needs it
        close(rows.filter { $0.box.state == .on }.map(\.url))
    }

    private func close(_ chosen: [URL] = []) {
        let d = done
        if let w = panel.sheetParent {
            w.endSheet(panel)
        } else {
            panel.orderOut(nil)
        }
        d(chosen)
    }
}
