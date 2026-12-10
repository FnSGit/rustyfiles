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

    // MARK: geometry

    static let rowHeight: CGFloat = 26
    /// From the panel's top to the note's bottom: the title (20) and the note (16) with margins.
    static let headHeight: CGFloat = 92
    /// From the panel's bottom up to the buttons' top: the button row and its margin.
    static let bottomHeight: CGFloat = 56
    static let maxPanelHeight: CGFloat = 560
    /// The panel's bottom margin under the buttons.
    static let buttonsMargin: CGFloat = 14

    static func panelHeight(rows: Int) -> CGFloat {
        min(headHeight + CGFloat(rows) * rowHeight + bottomHeight, maxPanelHeight)
    }

    /// The scrolling list's height: what is left between the note and the buttons. Rows beyond
    /// that are reached by scrolling, so a long list can never be drawn over the buttons.
    static func listHeight(rows: Int, panelHeight h: CGFloat) -> CGFloat {
        min(CGFloat(rows) * rowHeight, h - headHeight - bottomHeight)
    }

    /// A row's y inside the list's document, counted down from its top (the document is flipped,
    /// so the app — the first row — is what the sheet shows before anything is scrolled).
    static func rowY(_ index: Int) -> CGFloat {
        CGFloat(index) * rowHeight
    }

    static let panelWidth: CGFloat = 620
    /// Widths a row spends before its two columns: the panel's margins and the checkbox itself.
    static let rowChrome: CGFloat = 40 + 22
    /// The size's own column, wide enough for the longest size a leftover prints.
    static let sizeColumn: CGFloat = 96
    /// What is left for the path at this width.
    static var pathRoom: CGFloat { panelWidth - rowChrome - sizeColumn }

    /// Whether `size` fits its column whole. The column is what keeps the size readable: a path
    /// too long for its room is shortened instead.
    static func sizeFits(_ size: String) -> Bool {
        let w = (size as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        return w + 8 <= sizeColumn
    }


    private init(app: URL, appBytes: Int64, leftovers: [AppUninstall.Leftover], done: @escaping ([URL]) -> Void) {
        self.app = app
        self.done = done
        let name = AppUninstall.appName(app)
        let all: [(URL, Int64)] = [(app, appBytes)] + leftovers.map { ($0.url, $0.bytes) }
        let height = Self.panelHeight(rows: all.count)
        let width = Self.panelWidth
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

        // the rows live in a scroll view: with many leftovers they would otherwise be drawn over
        // the buttons, which made "Move to Trash" impossible to click
        let bottom = Self.buttonsMargin + 28 + 8
        let listH = Self.listHeight(rows: all.count, panelHeight: height)
        let scroller = NSScrollView(frame: NSRect(x: 20, y: bottom, width: width - 40, height: listH))
        scroller.hasVerticalScroller = CGFloat(all.count) * Self.rowHeight > listH + 0.5
        scroller.autohidesScrollers = true
        scroller.drawsBackground = false
        // a flipped document so the first row — the app itself — is at the top, where it is seen
        let column = FlippedView(frame: NSRect(x: 0, y: 0, width: width - 40, height: max(listH, CGFloat(all.count) * Self.rowHeight)))
        scroller.documentView = column
        root.addSubview(scroller)

        for (i, pair) in all.enumerated() {
            let (url, size) = pair
            let amount = formatSize(bytes: UInt64(max(0, size)))
            let label = url == app
                ? url.lastPathComponent + "  —  " + String(localized: "the app itself")
                : (url.path as NSString).abbreviatingWithTildeInPath
            // the size has a column of its own: a long path shortens, the size never does
            let sizeW = Self.sizeColumn
            let box = NSButton(checkboxWithTitle: label, target: nil, action: nil)
            box.state = .on
            box.font = .systemFont(ofSize: 12)
            box.lineBreakMode = .byTruncatingMiddle
            box.frame = NSRect(x: 0, y: Self.rowY(i), width: width - 40 - sizeW, height: 18)
            box.toolTip = url.path
            column.addSubview(box)
            let amountLabel = NSTextField(labelWithString: amount)
            amountLabel.font = .systemFont(ofSize: 12)
            amountLabel.textColor = .secondaryLabelColor
            amountLabel.alignment = .right
            amountLabel.frame = NSRect(x: width - 40 - sizeW, y: Self.rowY(i), width: sizeW, height: 18)
            column.addSubview(amountLabel)
            rows.append((url: url, box: box))
        }

        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        cancel.frame = NSRect(x: width - 20 - 130 - 8 - 130, y: Self.buttonsMargin, width: 130, height: 28)
        root.addSubview(cancel)

        let go = NSButton(title: String(localized: "Move to Trash"), target: self, action: #selector(confirmPressed))
        go.keyEquivalent = "\r"
        go.bezelStyle = .rounded
        go.hasDestructiveAction = true
        go.frame = NSRect(x: width - 20 - 130, y: Self.buttonsMargin, width: 130, height: 28)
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
