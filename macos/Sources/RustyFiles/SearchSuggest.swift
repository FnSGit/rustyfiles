import AppKit

/// The folders and files the search box lists under itself while typing, from Spotlight
/// (`NSMetadataQuery`, in process). macOS has no file-name index of its own, and a disk walk is
/// the slow path Enter already uses, so nothing falls back to one: a folder Spotlight does not
/// index gives no rows.
@MainActor
enum SearchSuggest {
    /// Rows shown under the box.
    static let maxRows = 10
    /// Index hits read and ranked per query (about 10 ms); beyond this the pool is the index's own order.
    static let maxCandidates = 2000
    /// The shortest text worth asking Spotlight for.
    static let minChars = 2

    struct Hit {
        let url: URL
        let isDir: Bool
        let lastUsed: Date?
    }
    /// Whether the panel is worth asking Spotlight for: the folder has nothing to show for what was
    /// typed, so the rows are where else it could be. The globe asks whatever the folder has.
    static func shouldSuggest(localRows: Int, everywhere: Bool) -> Bool {
        everywhere || localRows == 0
    }


    /// What to ask Spotlight for `text`; nil when nothing should be asked.
    static func predicate(_ text: String) -> NSPredicate? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard trimmed.count >= minChars, words.contains(where: { $0.count >= minChars }) else { return nil }
        let each = words.map { NSPredicate(format: "kMDItemFSName CONTAINS[cd] %@", $0) }
        // a compound predicate of one subpredicate makes NSMetadataQuery throw on start()
        return each.count == 1 ? each[0] : NSCompoundPredicate(andPredicateWithSubpredicates: each)
    }

    /// How well `name` answers `query`; nil when it does not. Every word must be in the name.
    static func nameScore(_ name: String, _ query: String) -> Int? {
        let n = name.lowercased(), q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if n == q { return 1000 }
        if n.hasPrefix(q) { return 800 }
        var worst = Int.max
        for w in q.split(whereSeparator: \.isWhitespace) {
            guard let s = CommandPalette.score(String(w), name) else { return nil }
            worst = min(worst, s)
        }
        return worst == Int.max ? nil : worst
    }

    /// The points of a hit: name match, then how often its folder was visited, how lately it was
    /// used, and how deep it lies (as rf-app's `search_files` weighs them).
    static func points(name: String, query: String, depth: Int, lastUsed: Date?, history: Double, now: Date) -> Int? {
        guard let base = nameScore(name, query) else { return nil }
        var recency = 0
        if let lastUsed {
            // 120 points just used, down to nothing about half a year later
            recency = Int((120 / (1 + max(0, now.timeIntervalSince(lastUsed)) / 86_400 / 14)).rounded())
        }
        let visits = Int(min(max(history, 0), 240).rounded())
        return base + visits + recency - 4 * depth
    }

    /// The rows, best first, at most `maxRows`; equal points fall back to the path so the order never
    /// flickers. `exists` says whether a candidate is still there: it is asked while the rows are
    /// taken, so the ten are ten live ones (a deleted folder in the visit history takes no place).
    static func rank(
        _ hits: [Hit], query: String, history: [String: Double], now: Date = Date(),
        exists: (URL) -> Bool = { _ in true }
    ) -> [Hit] {
        let scored = hits.compactMap { h -> (Int, String, Hit)? in
            guard let p = points(name: h.url.lastPathComponent, query: query, depth: h.url.pathComponents.count, lastUsed: h.lastUsed, history: history[h.url.path] ?? 0, now: now) else { return nil }
            return (p, h.url.path, h)
        }
        var rows: [Hit] = []
        for (_, _, h) in scored.sorted(by: { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }) {
            guard exists(h.url) else { continue }
            rows.append(h)
            if rows.count == maxRows { break }
        }
        return rows
    }
}

/// The subfolders of a folder, for the address box in path mode: what stands before the last "/"
/// says which folder, what follows it says which of its subfolders. One read of the folder's names
/// is all it takes, so nothing here asks Spotlight (a folder Spotlight does not index still lists).
/// (Not `@MainActor`: it reads a folder and sorts names, so a default argument may use `maxRows`.)
enum PathSuggest {
    static let maxRows = 10

    /// The folder named up to and including the last "/" (empty when there is none), and the rest.
    static func split(_ text: String) -> (parent: String, fragment: String) {
        guard let i = text.lastIndex(of: "/") else { return ("", text) }
        return (String(text[...i]), String(text[text.index(after: i)...]))
    }

    /// How well `name` answers `fragment`: its letters in order, a run of them worth more than
    /// scattered ones, a word's first letter worth more still, and the further into the name a
    /// letter sits the less it is worth. nil: no match. 0: nothing typed.
    static func score(_ fragment: String, _ name: String) -> Int? {
        let f = Array(fragment.lowercased())
        guard !f.isEmpty else { return 0 }
        let chars = Array(name)
        let n = Array(name.lowercased())
        var fi = 0, score = 0, run = 0
        for (i, c) in n.enumerated() {
            guard fi < f.count, c == f[fi] else {
                run = 0
                continue
            }
            let before = i == 0 ? nil : chars[i - 1]
            let wordStart = before == nil || !(before!.isLetter || before!.isNumber)
            score += (run > 0 ? 12 : 6) + (wordStart ? 10 : 0) - (run == 0 ? i : 0)
            run += 1
            fi += 1
        }
        return fi == f.count ? score - n.count / 4 : nil
    }

    /// The subfolders of `parent` (a path, "~" allowed) that `fragment` matches, best first; equal
    /// points fall back to the name, so the order never flickers. Only folders: a path is walked
    /// into, not opened. `showsHidden` false leaves out the folders the list hides, unless what is
    /// typed asks for them (".").
    static func rows(in parent: String, fragment: String, limit: Int = maxRows, showsHidden: Bool = false) -> [SearchSuggest.Hit] {
        guard !parent.isEmpty else { return [] }
        let dir = URL(fileURLWithPath: (parent as NSString).expandingTildeInPath)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let wantsHidden = showsHidden || fragment.hasPrefix(".")
        let scored = names.compactMap { name -> (Int, String)? in
            guard wantsHidden || !name.hasPrefix(".") else { return nil }
            guard let s = score(fragment, name) else { return nil }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return (s, name)
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(limit)
            .map { SearchSuggest.Hit(url: dir.appendingPathComponent($0.1), isDir: true, lastUsed: nil) }
    }

    /// Whether the box names a folder as it stands: Enter then submits it rather than completing a row.
    static func namesFolder(_ text: String, base: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return false }
        let path = typed.hasPrefix("/") || typed.hasPrefix("~") ? (typed as NSString).expandingTildeInPath : base + "/" + typed
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// The rows for what is typed: when the text names a folder, that folder's own subfolders;
    /// otherwise the subfolders of the folder before the last "/" that the rest matches. A text
    /// without a leading "/" is taken from `base`, as `submitPath` takes it from the tab's folder;
    /// leading spaces are trimmed, as `submitPath` trims them.
    static func rows(for text: String, base: String, showsHidden: Bool = false) -> [SearchSuggest.Hit] {
        let typed = text.trimmingCharacters(in: .whitespaces)
        if namesFolder(typed, base: base) {
            let path = typed.hasPrefix("/") || typed.hasPrefix("~") ? (typed as NSString).expandingTildeInPath : base + "/" + typed
            return rows(in: path, fragment: "", showsHidden: showsHidden)
        }
        let parts = split(typed)
        let parent = parts.parent.isEmpty || parts.parent.hasPrefix("/") || parts.parent.hasPrefix("~")
            ? parts.parent
            : base + "/" + parts.parent
        return rows(in: parent.isEmpty ? base + "/" : parent, fragment: parts.fragment, showsHidden: showsHidden)
    }
}

/// The list of `SearchSuggest` rows under the search box. It is added to the window's root, not
/// to the pill: a subview outside the pill's bounds gets no mouse events, and a subview of the
/// pill would be drawn under the bookmarks bar, a later sibling of the navigation row.
@MainActor
final class SuggestDropdown: HoverView {
    static let rowHeight: CGFloat = 28
    var rows: [SearchSuggest.Hit] = [] {
        didSet {
            isHidden = rows.isEmpty
            needsDisplay = true
            onChange?()
        }
    }
    /// The highlighted row; -1: none.
    var selected = -1 { didSet { needsDisplay = true } }
    var onPick: ((SearchSuggest.Hit) -> Void)?
    /// The rows changed: the window lays the list out again.
    var onChange: (() -> Void)?
    /// Whether a row leaves out the parent path (path mode's rows all share one).
    private(set) var nameOnly = false

    var height: CGFloat { rows.isEmpty ? 0 : CGFloat(rows.count) * Self.rowHeight + 8 }

    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func hide() {
        rows = []
        selected = -1
        // the search box fills `rows` directly, so the path list's own way of drawing must not
        // outlive the path list
        nameOnly = false
    }

    /// The rows to list, with nothing highlighted: a new list starts from its top. `nameOnly`
    /// leaves the parent path out — every row of a path list shares it, so it would only repeat
    /// what the box already says.
    func show(_ hits: [SearchSuggest.Hit], nameOnly: Bool = false) {
        selected = -1
        self.nameOnly = nameOnly
        rows = hits
    }

    private func row(at point: NSPoint) -> Int? {
        let i = Int((point.y - 4) / Self.rowHeight)
        return rows.indices.contains(i) ? i : nil
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        selected = row(at: convert(event.locationInWindow, from: nil)) ?? -1
    }

    override func mouseDown(with event: NSEvent) {
        guard let i = row(at: convert(event.locationInWindow, from: nil)) else { return }
        onPick?(rows[i])
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let box = NSBezierPath(roundedRect: r, xRadius: Metrics.radius, yRadius: Metrics.radius)
        p.cardBg.setFill()
        box.fill()
        p.border.setStroke()
        box.lineWidth = 1
        box.stroke()
        for (i, hit) in rows.enumerated() {
            let y = 4 + CGFloat(i) * Self.rowHeight
            if i == selected {
                Draw.roundedRect(NSRect(x: 4, y: y, width: bounds.width - 8, height: Self.rowHeight), radius: Metrics.radiusSmall, fill: p.selection)
            }
            Draw.icon(hit.isDir ? "folder" : "file", in: NSRect(x: 10, y: y, width: 24, height: Self.rowHeight), size: 15, color: hit.isDir ? p.accent : p.textSecondary)
            let name = hit.url.lastPathComponent + (nameOnly ? "/" : "")
            let nameW = min(Draw.textWidth(name, font: Metrics.textSm), bounds.width * (nameOnly ? 0.9 : 0.4))
            Draw.text(name, in: NSRect(x: 40, y: y, width: nameW, height: Self.rowHeight), font: Metrics.textSm, color: p.text)
            guard !nameOnly else { continue }
            let x = 40 + nameW + 8
            Draw.text((hit.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                      in: NSRect(x: x, y: y, width: max(bounds.width - 10 - x, 0), height: Self.rowHeight),
                      font: Metrics.textXs, color: p.textSecondary, truncation: .byTruncatingMiddle)
        }
    }
}
