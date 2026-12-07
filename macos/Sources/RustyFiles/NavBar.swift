import AppKit

/// The address pill's breadcrumb (workspace.rs `breadcrumb`): ⌂ › Macintosh HD › Users › ali ›
/// Every separator, the one after the last segment too, opens a menu of the folders in that
/// place; the current folder's segment is medium weight in the text colour.
@MainActor
final class BreadcrumbView: HoverView {
    struct Segment {
        let title: String
        let url: URL
    }

    var segments: [Segment] = [] { didSet { needsLayout = true; needsDisplay = true } }
    var onNavigate: ((URL) -> Void)?
    var onHome: (() -> Void)?
    /// A click on empty space: the pill turns into a text field.
    var onEmptyClick: (() -> Void)?
    /// A middle click on a folder of the path: it opens in a new tab (issue 331).
    var onOpenInNewTab: ((URL) -> Void)?
    /// A right click on a folder of the path: the sidebar's menu for it (issue 331).
    var folderMenu: ((URL) -> NSMenu?)?

    private enum Part {
        case home
        case ellipsis
        case segment(Int)
        case separator(Int)
    }

    private var parts: [(Part, NSRect)] = []

    override var mouseDownCanMoveWindow: Bool { false }

    static func segments(for url: URL) -> [Segment] {
        var result: [Segment] = []
        var u = url.standardizedFileURL
        // (at most 256 levels: never a walk that does not end, issue 429)
        for _ in 0..<256 {
            let isVolume = (try? u.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
            if isVolume || u.path == "/" {
                let name = (try? u.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? u.lastPathComponent
                result.append(Segment(title: name, url: u))
                break
            }
            result.append(Segment(title: FileManager.default.displayName(atPath: u.path), url: u))
            // the parent by path: a URL above the root can come back as "/.." (issue 429)
            let up = (u.path as NSString).deletingLastPathComponent
            if up.isEmpty || up == u.path { break }
            u = URL(fileURLWithPath: up, isDirectory: true)
        }
        return result.reversed()
    }

    private static let homeW: CGFloat = 14 + 8
    private static let sepW: CGFloat = 12 + 8

    private func segW(_ s: String, last: Bool) -> CGFloat {
        Draw.textWidth(s, font: last ? Metrics.textSmMedium : Metrics.textSm) + 12
    }

    override func layout() {
        super.layout()
        parts = []
        let h = bounds.height
        let boxH: CGFloat = 26
        let y = (h - boxH) / 2
        // Leading segments fold into "…" while the whole trail does not fit (gap_0p5 between parts).
        let widths = segments.enumerated().map { segW($0.element.title, last: $0.offset == segments.count - 1) + 2 + Self.sepW + 2 }
        var first = 0
        let fixed = Self.homeW + 2 + Self.sepW + 2
        let ellipsisW = Draw.textWidth("…", font: Metrics.textSm) + 12 + 2 + Self.sepW + 2
        while first < segments.count - 1 && fixed + (first > 0 ? ellipsisW : 0) + widths[first...].reduce(0, +) > bounds.width {
            first += 1
        }
        var x: CGFloat = 0
        func add(_ part: Part, _ w: CGFloat) {
            parts.append((part, NSRect(x: x, y: y, width: w, height: boxH)))
            x += w + 2
        }
        add(.home, Self.homeW)
        add(.separator(-1), Self.sepW)
        if first > 0 {
            add(.ellipsis, Draw.textWidth("…", font: Metrics.textSm) + 12)
            add(.separator(first - 1), Self.sepW)
        }
        for i in first..<segments.count {
            add(.segment(i), segW(segments[i].title, last: i == segments.count - 1))
            add(.separator(i), Self.sepW)
        }
    }

    private func part(at p: NSPoint) -> (Part, NSRect)? { parts.first { $0.1.contains(p) } }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let hoveredRect = hoverPoint.flatMap(part(at:))?.1
        for (part, r) in parts {
            let hot = r == hoveredRect
            if hot { Draw.roundedRect(r, radius: Metrics.radiusSmall, fill: p.hover) }
            switch part {
            case .home:
                Draw.icon("house", in: r, size: 14, color: hot ? p.text : p.textSecondary)
            case .separator:
                Draw.icon("chevron-right", in: r, size: 12, color: p.textTertiary)
            case .ellipsis:
                Draw.text("…", in: r, font: Metrics.textSm, color: hot ? p.text : p.textSecondary, align: .center)
            case .segment(let i):
                let last = i == segments.count - 1
                Draw.text(
                    segments[i].title, in: r.insetBy(dx: 6, dy: 0), font: last ? Metrics.textSmMedium : Metrics.textSm,
                    color: (last || hot) ? p.text : p.textSecondary)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let (part, r) = part(at: convert(event.locationInWindow, from: nil)) else {
            onEmptyClick?()
            return
        }
        switch part {
        case .home: onHome?()
        case .segment(let i): onNavigate?(segments[i].url)
        case .ellipsis: popFolders(of: segments.count > 1 ? segments[0].url : nil, at: r, plus: Array(segments.dropLast()))
        case .separator(let i):
            let url = i < 0 ? segments.first?.url : segments[i].url
            popFolders(of: url, at: r, plus: [])
        }
    }

    /// The folder of the path under `event`, if it is one on disk (not Home, Settings, a search…).
    private func folder(at event: NSEvent) -> URL? {
        guard let (part, _) = part(at: convert(event.locationInWindow, from: nil)), case .segment(let i) = part else { return nil }
        let url = segments[i].url
        var dir: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue ? url : nil
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let url = folder(at: event) else { return super.otherMouseUp(with: event) }
        onOpenInNewTab?(url)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let url = folder(at: event) else { return nil }
        return folderMenu?(url)
    }

    /// The folders in `url` as a menu under `r` (listed off the main thread).
    private func popFolders(of url: URL?, at r: NSRect, plus earlier: [Segment]) {
        let menu = NSMenu()
        for s in earlier { menu.addItem(item(s.title, s.url)) }
        if !earlier.isEmpty { menu.addItem(.separator()) }
        guard let url else { return }
        let path = url.path
        Task.detached(priority: .userInitiated) {
            let folder = try? Folder.open(path: path, column: .name, ascending: true, foldersFirst: true, showHidden: false)
            let dirs: [(String, String)] = folder.map { f in
                (0..<f.count()).compactMap { r in
                    guard let it = f.item(row: r), it.isDir, let p = f.childPath(row: r) else { return nil }
                    return (it.name, p)
                }
            } ?? []
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (name, p) in dirs.prefix(200) { menu.addItem(self.item(name, URL(fileURLWithPath: p))) }
                if menu.items.isEmpty {
                    let none = NSMenuItem(title: String(localized: "No folders"), action: nil, keyEquivalent: "")
                    none.isEnabled = false
                    menu.addItem(none)
                }
                menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.maxY + 4), in: self)
            }
        }
    }

    private func item(_ title: String, _ url: URL) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(menuNavigate(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = url
        i.image = Icons.menu("folder")
        return i
    }

    @objc private func menuNavigate(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { onNavigate?(url) }
    }
}

/// The address pill (workspace.rs `omnibar`): a capsule in `content_bg` with a 1 px border
/// (accent while typing), the breadcrumb, a divider and the two mode buttons.
@MainActor
final class OmnibarView: FlippedView, NSTextFieldDelegate {
    enum Mode { case breadcrumb, path, filter }

    let breadcrumb = BreadcrumbView()
    let field = NSTextField()
    let commandButton = IconButton(icon: "square-chevron-right", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Go to a path"))
    let searchButton = IconButton(icon: "search", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Filter this folder"))
    let globe = IconButton(icon: "globe", size: NSSize(width: 28, height: 28), iconSize: 15, tooltip: String(localized: "Search everywhere"))
    let dropdown = SuggestDropdown()
    private let divider = Divider()

    private(set) var mode: Mode = .breadcrumb
    var currentPath = ""
    var onSubmitPath: ((String) -> Void)?
    var onFilter: ((String) -> Void)?
    /// Enter in the filter: the folder and every folder under it are searched.
    var onSearch: ((String) -> Void)?

    /// The folder suggestions are looked in; nil: none.
    var suggestRoot: (() -> URL?)?
    /// A suggestion was chosen: open it (false) or show it in its folder (true).
    var onPick: ((URL, Bool) -> Void)?
    /// The folder a path typed without a leading "/" is taken from; nil: the home folder.
    var pathBase: (() -> URL?)?
    /// The rows the folder shows for the text typed: an empty list means the panel is worth asking.
    var localRows: (() -> Int)?
    /// Whether ⌃ is held: a suggestion is then shown in its folder rather than opened. A closure so a
    /// check can say it without a real keyboard.
    var revealKey = { NSEvent.modifierFlags.contains(.control) }
    private(set) var searchEverywhere = false
    private var query: NSMetadataQuery?
    private var queryText = ""
    private var observer: NSObjectProtocol?
    private var poll: Timer?
    private var generation = 0
    private var lastCount = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Metrics.textSm
        field.delegate = self
        field.isHidden = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        commandButton.tint = { $0.textSecondary }
        searchButton.tint = { $0.textSecondary }
        commandButton.action = { [weak self] _ in self?.begin(.path) }
        searchButton.action = { [weak self] _ in
            guard let self else { return }
            self.mode == .filter ? self.end() : self.begin(.filter)
        }
        globe.tint = { $0.textSecondary }
        globe.action = { [weak self] _ in
            guard let self else { return }
            self.setEverywhere(!self.searchEverywhere)
        }
        dropdown.onPick = { [weak self] hit in
            guard let self else { return }
            // a click in the path box walks into the folder, as Tab and Enter do; the search box opens
            if self.mode == .path { _ = self.completePath(hit) } else { self.pick(hit, reveal: NSEvent.modifierFlags.contains(.control)) }
        }
        breadcrumb.onEmptyClick = { [weak self] in self?.begin(.path) }
        [breadcrumb, field, divider, globe, commandButton, searchButton].forEach(addSubview)
    }

    /// Whether a press at `point` (window coordinates) is outside the box and its list, so editing
    /// can end. The list is hidden with no rows, and a hidden view takes no press.
    func isOutsideBoxAndList(_ point: NSPoint) -> Bool {
        let inBox = bounds.contains(convert(point, from: nil))
        let inList = !dropdown.isHidden && dropdown.bounds.contains(dropdown.convert(point, from: nil))
        return !inBox && !inList
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let h = bounds.height
        // pl_2 … gap_1 · divider (mx_1) · 28 · 28 · pr_1
        var right = bounds.width - 4
        searchButton.frame = NSRect(x: right - 28, y: (h - 28) / 2, width: 28, height: 28)
        right -= 28
        commandButton.frame = NSRect(x: right - 28, y: (h - 28) / 2, width: 28, height: 28)
        right -= 28
        globe.isHidden = mode != .filter
        if mode == .filter {
            globe.frame = NSRect(x: right - 28, y: (h - 28) / 2, width: 28, height: 28)
            right -= 28
        }
        right -= 4
        divider.frame = NSRect(x: right - 1, y: (h - 18) / 2, width: 1, height: 18)
        right -= 1 + 4 + 4
        let content = NSRect(x: 8, y: 0, width: max(right - 8, 0), height: h)
        breadcrumb.frame = content
        let fh: CGFloat = 20
        field.frame = NSRect(x: content.minX + 4, y: (h - fh) / 2, width: content.width - 4, height: fh)
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.of(self)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        p.contentBg.setFill()
        path.fill()
        (mode == .breadcrumb ? p.border : p.accent).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func begin(_ m: Mode) {
        cancelQuery()
        dropdown.hide()
        mode = m
        breadcrumb.isHidden = true
        field.isHidden = false
        searchButton.isOn = m == .filter
        commandButton.isOn = m == .path
        if m == .path {
            field.placeholderString = nil
            // a page (Home, Settings, a search) has no path of its own: the box starts at the home
            // folder, so the path button never shows an empty field as if it were on
            field.stringValue = currentPath.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : currentPath
        } else {
            field.placeholderString = String(localized: "Filter by name · Enter searches subfolders")
            field.stringValue = ""
        }
        if m == .path { listPaths(now: true) }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        needsDisplay = true
        globe.isOn = searchEverywhere
        needsLayout = true
    }

    /// Back to the breadcrumb (a filter is cleared).
    func end() {
        cancelQuery()
        dropdown.hide()
        needsLayout = true
        if mode == .filter { onFilter?("") }
        mode = .breadcrumb
        field.isHidden = true
        breadcrumb.isHidden = false
        searchButton.isOn = false
        commandButton.isOn = false
        needsDisplay = true
    }

    /// AppKit's own name for "the text changed": it calls this one, so typing arrives here. The
    /// demo hook calls `textChanged()` without a field event.
    func controlTextDidChange(_ note: Notification) {
        textChanged()
    }

    func textChanged() {
        if mode == .path { return listPaths() }
        if mode == .filter { onFilter?(field.stringValue) }
        scheduleSuggest()
    }

    /// Path mode: the subfolders of what stands before the last "/", for what follows it — and,
    /// when the text already names a folder, that folder's own subfolders. Reading a folder is a
    /// disk call, so it runs off the interface thread; a later keystroke's answer replaces an
    /// earlier one's, and an answer for text that has changed since is dropped.
    ///
    /// `now`: the two cases that expect the list at once (the box opening, Tab completing). A
    /// typist waits the moment instead, so a fast one queues one read rather than one per letter.
    func listPaths(now: Bool = false) {
        guard mode == .path else { return }
        let text = field.stringValue
        let base = (pathBase?() ?? FileManager.default.homeDirectoryForCurrentUser).path
        let showsHidden = AppSettings.showHidden
        generation += 1
        let generation = self.generation
        func read() {
            DispatchQueue.global(qos: .userInitiated).async {
                let rows = PathSuggest.rows(for: text, base: base, showsHidden: showsHidden)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, self.generation == generation, self.mode == .path else { return }
                        self.dropdown.show(rows, nameOnly: true)
                    }
                }
            }
        }
        guard !now else { return read() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                read()
            }
        }
    }

    /// Tab and Enter in the path box: one row walked into — its path and a slash in the box, the next
    /// level listed — so the typed word never has to be spelled out. false: no row, nothing done.
    @discardableResult
    func completePath(_ hit: SearchSuggest.Hit) -> Bool {
        guard mode == .path else { return false }
        field.stringValue = hit.url.path + "/"
        field.currentEditor()?.moveToEndOfDocument(nil)
        // the next level is a disk read away: until it lands the rows above must not stay pickable
        dropdown.hide()
        listPaths(now: true)
        return true
    }

    /// Tab: the highlighted subfolder, or the first with none highlighted, as an editor's list does.
    /// false: no row at all, and the text is left as it is.
    func acceptPath() -> Bool {
        guard mode == .path, !dropdown.rows.isEmpty else { return false }
        return completePath(dropdown.rows[dropdown.rows.indices.contains(dropdown.selected) ? dropdown.selected : 0])
    }


    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            guard !dropdown.rows.isEmpty else { return false }
            dropdown.selected = min(dropdown.selected + 1, dropdown.rows.count - 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard !dropdown.rows.isEmpty else { return false }
            dropdown.selected = max(dropdown.selected - 1, 0)
            return true
        case #selector(NSResponder.insertTab(_:)):
            // path mode: Tab completes a row, and with none highlighted it does nothing rather than
            // let the field editor move the focus out of the box
            if mode == .path { _ = acceptPath(); return true }
            return false
        // ⌃Enter arrives as insertLineBreak (AppKit's key bindings), not insertNewline: both run this
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            // the filter box opens a row picked with ↓/↑ (or the mouse); the path box walks into one,
            // so the next level can be typed, and otherwise submits what is typed
            if mode == .filter, dropdown.rows.indices.contains(dropdown.selected) {
                pick(dropdown.rows[dropdown.selected], reveal: revealKey())
                return true
            }
            if mode == .path {
                // as in an editor: a row highlighted is walked into; with none, Enter completes the
                // first one when the text is not a folder yet, and submits once it is
                if dropdown.rows.indices.contains(dropdown.selected) {
                    completePath(dropdown.rows[dropdown.selected])
                    return true
                }
                let base = (pathBase?() ?? FileManager.default.homeDirectoryForCurrentUser).path
                if !PathSuggest.namesFolder(field.stringValue, base: base), let first = dropdown.rows.first, completePath(first) {
                    return true
                }
                let text = field.stringValue
                end()
                onSubmitPath?(text)
            } else {
                // Enter in the filter searches the subfolders too (Location::Search). Newlines are
                // trimmed as well: a key the field did not take can leave one in the text
                let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    window?.makeFirstResponder(nil)
                    return true
                }
                end()
                onSearch?(text)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !dropdown.rows.isEmpty {
                cancelQuery()
                dropdown.hide()
                return true
            }
            end()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ note: Notification) {
        cancelQuery()
        dropdown.hide()
        needsLayout = true
        if mode == .path { end() }
    }

    /// What to ask Spotlight for, given what the folder already shows for the text typed; nil when
    /// the panel stays shut. The folder's own list is the first place to look, so its rows decide.
    func wantsSuggest(text: String, localRows: Int) -> NSPredicate? {
        guard mode == .filter, AppSettings.searchSuggestions else { return nil }
        guard SearchSuggest.shouldSuggest(localRows: localRows, everywhere: searchEverywhere) else { return nil }
        return SearchSuggest.predicate(text)
    }

    /// The globe: the whole Mac instead of the open folder.
    func setEverywhere(_ on: Bool) {
        searchEverywhere = on
        globe.isOn = on
        scheduleSuggest()
    }

    private func scheduleSuggest() {
        // cancelQuery bumps the generation too, so it goes first and this keystroke's number is taken after
        cancelQuery()
        dropdown.hide()
        let generation = self.generation
        guard let predicate = wantsSuggest(text: field.stringValue, localRows: localRows?() ?? 0) else { return }
        // every keystroke waits a moment: a fast typist asks once, not once a letter
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation, self.mode == .filter else { return }
                self.startQuery(predicate)
            }
        }
    }

    private func startQuery(_ predicate: NSPredicate) {
        let q = NSMetadataQuery()
        q.predicate = predicate
        q.notificationBatchingInterval = 0
        if searchEverywhere {
            q.searchScopes = [NSMetadataQueryLocalComputerScope]
        } else {
            // a scope that is not a folder on disk makes the query never finish
            var isDir: ObjCBool = false
            guard let root = suggestRoot?(), FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return }
            q.searchScopes = [root.path]
        }
        queryText = field.stringValue
        query = q
        lastCount = -1
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let q = note.object as? NSMetadataQuery else { return }
                self.finished(q)
            }
        }
        q.start()
        // rows are shown while the index is still gathering, not only when it is done
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let q = self.query else { return }
                self.refresh(q)
            }
        }
        poll = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refresh(_ q: NSMetadataQuery) {
        guard query === q, mode == .filter else { return }
        let n = min(q.resultCount, SearchSuggest.maxCandidates)
        if q.isGathering, n == lastCount { return }
        lastCount = n
        var seen = Set<String>()
        var hits: [SearchSuggest.Hit] = []
        for i in 0..<n {
            guard let item = q.result(at: i) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  seen.insert(path).inserted
            else { continue }
            hits.append(SearchSuggest.Hit(url: URL(fileURLWithPath: path), isDir: false, lastUsed: item.value(forAttribute: "kMDItemLastUsedDate") as? Date))
        }
        // the folders visited before are candidates too, whatever the index gave (and when it gave
        // nothing); the disk is asked only about the ten rows that end up listed, below
        let folders = FolderHistory.ranked
        for e in folders where !seen.contains(e.path) && SearchSuggest.nameScore(URL(fileURLWithPath: e.path).lastPathComponent, queryText) != nil {
            hits.append(SearchSuggest.Hit(url: URL(fileURLWithPath: e.path), isDir: true, lastUsed: Date(timeIntervalSince1970: e.last)))
        }
        let history = Dictionary(folders.map { ($0.path, FolderHistory.weight($0)) }, uniquingKeysWith: { a, _ in a })
        // the ten live rows are found first, so a deleted folder in the history costs a place to nobody
        let rows = SearchSuggest.rank(hits, query: queryText, history: history) { url in
            FileManager.default.fileExists(atPath: url.path)
        }.map { hit -> SearchSuggest.Hit in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: hit.url.path, isDirectory: &isDir)
            return SearchSuggest.Hit(url: hit.url, isDir: isDir.boolValue, lastUsed: hit.lastUsed)
        }
        dropdown.rows = rows
        dropdown.selected = -1
    }

    private func finished(_ q: NSMetadataQuery) {
        guard query === q else { return }
        q.disableUpdates()
        poll?.invalidate()
        poll = nil
        lastCount = -1
        refresh(q)
    }

    private func cancelQuery() {
        // bumping the generation also stops a debounce that has not fired yet from starting a query
        generation += 1
        query?.stop()
        query = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        poll?.invalidate()
        poll = nil
        lastCount = -1
    }

    private func pick(_ hit: SearchSuggest.Hit, reveal: Bool) {
        cancelQuery()
        dropdown.hide()
        onPick?(hit.url, reveal)
    }
}

/// The 48 px row under the tabs: sidebar toggle · back · forward · up · refresh · address
/// pill · status centre. (On Windows the toggle is in the title bar's lead column; here the
/// window buttons are there.)
@MainActor
final class NavBarView: FlippedView {
    let sidebarToggle = IconButton(icon: "panel-left", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Show or hide the sidebar"))
    let back = IconButton(icon: "arrow-left", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Back"))
    let forward = IconButton(icon: "arrow-right", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Forward"))
    let up = IconButton(icon: "arrow-up", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Up"))
    let refresh = IconButton(icon: "rotate-cw", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Refresh"))
    let omnibar = OmnibarView()
    let statusCenter = IconButton(icon: "list-checks", size: NSSize(width: 32, height: 32), tooltip: String(localized: "Operations"))

    override init(frame: NSRect) {
        super.init(frame: frame)
        [sidebarToggle, back, forward, up, refresh, omnibar, statusCenter].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // px_2, gap_1; the pill is flex with mx_1
        let h = bounds.height
        var x: CGFloat = 8
        for b in [sidebarToggle, back, forward, up, refresh] {
            b.frame = NSRect(x: x, y: (h - 32) / 2, width: 32, height: 32)
            x += 32 + 4
        }
        let right = bounds.width - 8 - 32
        statusCenter.frame = NSRect(x: right, y: (h - 32) / 2, width: 32, height: 32)
        x += 4
        let oh: CGFloat = Metrics.compact ? 32 : 36
        omnibar.frame = NSRect(x: x, y: (h - oh) / 2, width: max(right - 4 - 4 - x, 160), height: oh)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}
