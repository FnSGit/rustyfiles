import AppKit

/// Development aid (RF_SELFTEST): the file operation engine and its undo, run for real in a
/// scratch folder, each step checked; prints PASS or FAIL lines and quits.
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "PASS " : "FAIL ") + what)
        if !ok { failures += 1 }
    }

    private static func finish(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    static func run() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rf-selftest-\(UUID().uuidString)")
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try? fm.createDirectory(at: a.appendingPathComponent("folder/inner"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: b, withIntermediateDirectories: true)
        try? Data(repeating: 7, count: 3_000_000).write(to: a.appendingPathComponent("big.bin"))
        try? "hello".write(to: a.appendingPathComponent("folder/inner/note.txt"), atomically: true, encoding: .utf8)
        let um = FileUndo.shared.manager

        let tileItem = TileItem()
        tileItem.tile.hoverPoint = NSPoint(x: 10, y: 10)
        tileItem.tile.hovered = true
        tileItem.prepareForReuse()
        check(!tileItem.tile.hovered && tileItem.tile.hoverPoint == nil, "a reused grid tile forgets the old item's hover")

        var crc = CRC32()
        crc.update(Data("123456789".utf8))
        check(crc.value == 0xCBF4_3926, "CRC32 gives the standard check value")
        check(PropertiesWindow.normalizedHash(" 0xAB-CD:ef 12 ") == "abcdef12", "a pasted hash is compared without spaces, dashes and 0x")
        let sample = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
                <DT><H3 ADD_DATE="1" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
                <DL><p>
                    <DT><A HREF="file:///Users/me/My%20Folder" ICON="data:x">My Folder</A>
                    <DT><H3>More</H3>
                    <DL><p>
                        <DT><A HREF="https://example.com/a?b=1&amp;c=2">Web &amp; more</A>
                    </DL><p>
                </DL><p>
                <DT><A HREF="file:///Applications">Apps</A>
            </DL><p>
            """
        let marks = Bookmarks.parse(sample)
        check(marks == [
            .link(name: "My Folder", target: "/Users/me/My Folder"),
            .folder(name: "More", children: [.link(name: "Web & more", target: "https://example.com/a?b=1&c=2")]),
            .link(name: "Apps", target: "/Applications"),
        ], "a browser's bookmark file is read, its toolbar folder first")
        check(Bookmarks.parse(Bookmarks.toHTML(marks)) == marks, "the bookmarks bar is written as a bookmark file that reads back the same")
        check(GitRepo.isValidBranchName("feature/new-look") && !GitRepo.isValidBranchName("bad name")
              && !GitRepo.isValidBranchName("a..b") && !GitRepo.isValidBranchName("-x") && !GitRepo.isValidBranchName("x.lock"),
              "a branch name is checked as git does")
        let tagged: [String: Set<String>] = ["red": ["/a", "/b"], "work": ["/b", "/c"], "done": ["/c"]]
        let tq = { (q: String) in TagQuery.eval(TagQuery.parse(TagQuery.expression(q) ?? ""), with: { tagged[$0] ?? [] }, all: { ["/a", "/b", "/c"] }) }
        check(tq("tag:red AND work") == ["/b"] && tq("tag:red OR work NOT done") == ["/a", "/b"] && tq("etiket:değil done") == ["/a", "/b"],
              "tag searches with AND, OR and NOT read left to right")
        let held = root.appendingPathComponent("held.txt")
        try? "x".write(to: held, atomically: true, encoding: .utf8)
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        holder.arguments = ["-f", held.path]
        holder.standardOutput = FileHandle.nullDevice
        try? holder.run()
        Thread.sleep(forTimeInterval: 0.3)
        check(Lockers.holders([held]).contains { $0.pid == holder.processIdentifier }, "\"Programs using it\" finds a program that has the file open")
        holder.terminate()
        let qa = QuickCommands.arguments("--open \"two words\" {selection} -C {folder}", folder: URL(fileURLWithPath: "/tmp/d"),
                                         selection: [URL(fileURLWithPath: "/a b"), URL(fileURLWithPath: "/c")])
        check((try? qa.get()) == ["--open", "two words", "/a b", "/c", "-C", "/tmp/d"], "a command's arguments get the folder and the selection")
        if case .failure(.noSelection) = QuickCommands.arguments("{selection}", folder: nil, selection: []) {
            check(true, "a command that needs a selection says so when there is none")
        } else { check(false, "a command that needs a selection says so when there is none") }

        // 0. the Git look-up ends at the disk's root and finds a repository from inside it (issue 429)
        check(GitRepo.repoRoot(URL(fileURLWithPath: "/")) == nil, "no repository above the root")
        check(GitRepo.repoRoot(URL(string: "file:///../")!) == nil, "a URL above the root ends too")
        let repo = root.appendingPathComponent("repo")
        try? fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: repo.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
        check(GitRepo.repoRoot(repo.appendingPathComponent("src/deep"))?.standardizedFileURL.path == repo.standardizedFileURL.path,
              "a folder in a repository finds its root")

        // 0b. a two-finger swipe as macOS 26 sends it: a .began with no movement, movement on
        // .changed, the end as .cancelled (issue 430); and a vertical scroll that is not one
        func scroll(_ v: SwipeScrollView, _ phase: Int64, dx: Int32, dy: Int32 = 0) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            if let e = NSEvent(cgEvent: cg) { v.scrollWheel(with: e) }
        }
        let sv = SwipeScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        sv.documentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
        var swiped: [Bool] = []
        sv.onSwipe = { swiped.append($0) }
        sv.canSwipe = { _ in true }
        let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
        scroll(sv, began, dx: 0)
        for _ in 0..<5 { scroll(sv, changed, dx: 30) }
        scroll(sv, cancelled, dx: 0)
        check(swiped.count == 1, "a swipe that starts still and ends cancelled counts (\(swiped))")
        swiped = []
        scroll(sv, began, dx: 0)
        for _ in 0..<5 { scroll(sv, changed, dx: 4, dy: -40) }
        scroll(sv, ended, dx: 0)
        check(swiped.isEmpty, "a vertical scroll is not a swipe")
        scroll(sv, began, dx: 0)
        for _ in 0..<2 { scroll(sv, changed, dx: 20) }
        scroll(sv, ended, dx: 0)
        check(swiped.isEmpty, "a short sideways nudge is not a swipe")

        // 0c. a full folder keeps room under its last row whose right click opens the
        // folder's own menu (Open in Terminal…): the inset below the document
        let room = SwipeScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        room.documentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
        room.automaticallyAdjustsContentInsets = false
        room.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4 + FileListController.tailRoom, right: 0)
        let roomWin = NSWindow(contentRect: room.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        roomWin.contentView = room
        room.contentView.scroll(to: NSPoint(x: 0, y: 2000 - 300 + 4 + FileListController.tailRoom))
        room.reflectScrolledClipView(room.contentView)
        let below = room.hitTest(NSPoint(x: 200, y: 20))
        check(below != nil && below !== room.documentView, "the room under the last row is not a row (\(String(describing: below)))")
        let marker = NSMenu(title: "folder")
        room.emptyMenu = { marker }
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 200, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: roomWin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        check(click.map { room.menu(for: $0) === marker } ?? false, "a right click there opens the folder's menu")
        // 0d. light mode contrast and glass appearance (issue 682): active tabs, lenses and option
        // labels stay readable in light mode across Liquid Glass, Translucent and Solid materials
        do {
            let d = UserDefaults.standard
            let savedMaterial = d.object(forKey: "material")
            let savedWash = d.object(forKey: "surfaceWash")
            let savedAccent = d.object(forKey: "accent")
            defer {
                if let savedMaterial { d.set(savedMaterial, forKey: "material") } else { d.removeObject(forKey: "material") }
                if let savedWash { d.set(savedWash, forKey: "surfaceWash") } else { d.removeObject(forKey: "surfaceWash") }
                if let savedAccent { d.set(savedAccent, forKey: "accent") } else { d.removeObject(forKey: "accent") }
                Palette.invalidate()
            }
            d.set(50, forKey: "surfaceWash")
            d.set("", forKey: "accent")
            let lightHost = NSView()
            lightHost.appearance = NSAppearance(named: .aqua)
            let darkHost = NSView()
            darkHost.appearance = NSAppearance(named: .darkAqua)
            let darkWallpaper = Palette.hex(0x1E1E1E)
            let whiteBg = Palette.hex(0xFFFFFF)

            for mat in AppSettings.Material.allCases {
                d.set(mat.rawValue, forKey: "material")
                Palette.invalidate()
                let p = Palette.of(lightHost)
                check(!p.dark, "aqua view resolves light palette (\(mat.rawValue))")
                let baseBg: NSColor
                switch mat {
                case .glass:
                    baseBg = Palette.composite(p.windowBg, over: darkWallpaper)
                case .finder:
                    baseBg = Palette.hex(0xE6E6E6)
                case .solid:
                    baseBg = Palette.composite(p.windowBg, over: darkWallpaper)
                }
                let contentSurface = Palette.composite(p.contentBg, over: baseBg)
                let tabSurface = Palette.composite(mat == .glass ? p.tabActive.withAlphaComponent(0.65) : p.tabActive, over: baseBg)
                check(Palette.contrastRatio(p.text, over: tabSurface) >= 7.0, "light active tab text contrast (\(mat.rawValue))")
                check(Palette.contrastRatio(p.text, over: contentSurface) >= 7.0, "light option title contrast (\(mat.rawValue))")
                check(Palette.contrastRatio(p.textSecondary, over: contentSurface) >= 4.5, "light option detail contrast (\(mat.rawValue))")
                check(Palette.contrastRatio(p.textTertiary, over: whiteBg) >= 4.5, "light tertiary label contrast on white (\(mat.rawValue))")
            }

            d.set("glass", forKey: "material")
            Palette.invalidate()
            for hex in AppSettings.swatches {
                d.set(String(format: "#%06X", hex), forKey: "accent")
                Palette.invalidate()
                let p = Palette.of(lightHost)
                check(Palette.contrastRatio(p.accentText, over: p.accent) >= 4.5, String(format: "light accentText contrast on #%06X", hex))
            }

            let lightLens = LensView(cornerRadius: 8)
            lightLens.appearance = NSAppearance(named: .aqua)
            lightLens.applyAppearance()
            let darkLens = LensView(cornerRadius: 8)
            darkLens.appearance = NSAppearance(named: .darkAqua)
            darkLens.applyAppearance()
            check(lightLens.style == .regular, "light lens uses frosted regular glass")
            check(darkLens.style == .clear, "dark lens keeps clear glass")
            check(Palette.of(darkHost).dark, "darkAqua view resolves dark palette")
        }

        // suggestions under the search box (SearchSuggest)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let hit = { (p: String, _ dir: Bool, _ daysAgo: Double?) in
            SearchSuggest.Hit(url: URL(fileURLWithPath: p), isDir: dir, lastUsed: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) })
        }
        let ranked = SearchSuggest.rank([
            hit("/x/deep/deeper/deeper/folder_view.rs", false, nil),
            hit("/x/folder", true, nil),
            hit("/x/a/folder notes.txt", false, 60),
        ], query: "folder", history: ["/x/folder": 50], now: now)
        check(ranked.map(\.url.path) == ["/x/folder", "/x/a/folder notes.txt", "/x/deep/deeper/deeper/folder_view.rs"],
              "suggestions: an often visited folder first, then a lately used file, then the deepest path (\(ranked.map(\.url.path)))")
        // a history entry whose folder is gone must not take a place a live hit could have: eleven
        // candidates, the top one gone, and ten rows still come back (the 11th is not needed here,
        // so this pins the skip rather than a top-up)
        let stale = SearchSuggest.rank([
            hit("/x/gone/folder", true, nil),
            hit("/x/folder", true, nil),
        ], query: "folder", history: ["/x/gone/folder": 240], now: now, exists: { $0.path != "/x/gone/folder" })
        check(stale.map(\.url.path) == ["/x/folder"],
              "suggestions: a gone folder is skipped, not shown and not left as a hole (\(stale.map(\.url.path)))")
        check(SearchSuggest.predicate("a") == nil && SearchSuggest.predicate("a b") == nil && SearchSuggest.predicate("  ") == nil,
              "suggestions: one character, two one-letter words and nothing ask Spotlight nothing")
        check((SearchSuggest.predicate("fold rs") as? NSCompoundPredicate)?.subpredicates.count == 2,
              "suggestions: two words are asked as one AND")
        check(!(SearchSuggest.predicate("folder") is NSCompoundPredicate),
              "suggestions: one word is a plain predicate (a compound of one makes NSMetadataQuery throw)")
        check(SearchSuggest.nameScore("Report 2024.pdf", "2024") != nil && SearchSuggest.nameScore("Report 2024.pdf", "2025") == nil,
              "suggestions: a word must be in the name")
        check(SearchSuggest.rank([], query: "folder", history: [:], now: now).isEmpty, "suggestions: no hit, no row")
        // path mode: the subfolders of what stands before the last "/", matched as a subsequence
        check(PathSuggest.split("/Users/f").parent == "/Users/" && PathSuggest.split("/Users/f").fragment == "f",
              "path: the parent is what ends with the last slash")
        check(PathSuggest.split("/Users/").fragment == "" && PathSuggest.split("Doc").parent == "" && PathSuggest.split("Doc").fragment == "Doc",
              "path: a trailing slash has nothing to match, a bare word has no parent")
        check(PathSuggest.score("fen", "fengshuai") != nil && PathSuggest.score("fs", "fengshuai") != nil,
              "path: letters in order match, however far apart")
        check(PathSuggest.score("nf", "fengshuai") == nil && PathSuggest.score("x", "fengshuai") == nil,
              "path: letters out of order do not match")
        check(PathSuggest.score("fen", "fengshuai")! > PathSuggest.score("fs", "fengshuai")!,
              "path: a run of letters beats scattered ones")
        check(PathSuggest.score("", "fengshuai") == 0, "path: nothing typed matches every name equally")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let homeRows = PathSuggest.rows(in: home + "/", fragment: "")
        check(!homeRows.isEmpty && homeRows.allSatisfy(\.isDir) && homeRows.allSatisfy { $0.url.deletingLastPathComponent().path == home },
              "path: a trailing slash lists the folder's own subfolders, files left out (\(homeRows.count) rows)")
        check(PathSuggest.rows(in: home + "/", fragment: "zzzz").isEmpty, "path: no match, no row")
        check(PathSuggest.rows(in: "/no/such/folder/", fragment: "").isEmpty, "path: a folder that cannot be read lists nothing")
        check(PathSuggest.rows(in: "/", fragment: "", limit: 2).count <= 2, "path: at most `limit` rows")
        // a name with a space and non-ASCII letters is listed as it is
        let odd = NSTemporaryDirectory() + "/rf-path-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: odd + "/我的 项目", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: odd) }
        check(PathSuggest.rows(in: odd + "/", fragment: "我的").map(\.url.lastPathComponent) == ["我的 项目"],
              "path: a name with a space and non-ASCII letters is listed as it is")
        // path rows use the panel's own list: a folder icon and its name
        let pathPanel = SuggestDropdown()
        let listed = PathSuggest.rows(in: home + "/", fragment: "")
        pathPanel.show(listed)
        check(pathPanel.rows.count == listed.count && !pathPanel.isHidden && pathPanel.selected == -1,
              "path: shown rows are the folder's subfolders, none highlighted (\(pathPanel.rows.count) rows)")
        pathPanel.show([])
        check(pathPanel.isHidden && pathPanel.rows.isEmpty, "path: no rows closes the panel")
        // typing must reach the box: AppKit only ever calls the delegate's own name for it
        let typing = OmnibarView()
        typing.begin(.filter)
        var heard: String?
        typing.onFilter = { heard = $0 }
        typing.field.stringValue = "folder"
        (typing as NSTextFieldDelegate).controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: typing.field))
        check(heard == "folder", "suggestions: typing reaches the box (heard \(String(describing: heard)))")
        // 丙: the panel is for what the folder does not have; a local match stays in the list
        check(SearchSuggest.shouldSuggest(localRows: 0, everywhere: false), "suggestions: an empty local list asks Spotlight")
        check(!SearchSuggest.shouldSuggest(localRows: 3, everywhere: false), "suggestions: a local match keeps the panel shut")
        check(SearchSuggest.shouldSuggest(localRows: 3, everywhere: true), "suggestions: the globe lists matches whatever the folder has")
        // the gate wired to the box's own state: the setting, the text, the folder, the globe
        let savedSetting = UserDefaults.standard.object(forKey: "searchSuggestions")
        defer {
            if let savedSetting { UserDefaults.standard.set(savedSetting, forKey: "searchSuggestions") }
            else { UserDefaults.standard.removeObject(forKey: "searchSuggestions") }
        }
        let gated = OmnibarView()
        gated.begin(.filter)
        AppSettings.searchSuggestions = false
        check(gated.wantsSuggest(text: "folder", localRows: 0) == nil, "suggestions: the setting off asks nothing")
        AppSettings.searchSuggestions = true
        check(gated.wantsSuggest(text: "f", localRows: 0) == nil, "suggestions: one character asks nothing")
        check(gated.wantsSuggest(text: "folder", localRows: 4) == nil, "suggestions: a local match asks nothing")
        check(gated.wantsSuggest(text: "folder", localRows: 0) != nil, "suggestions: an empty folder asks for that text")
        gated.setEverywhere(true)
        check(gated.wantsSuggest(text: "folder", localRows: 4) != nil, "suggestions: the globe asks despite a local match")
        // the list's keys, through the pill's own field delegate: ↓/↑ stop at the ends, Esc closes
        // the list first and Enter opens the highlighted row
        let omni = OmnibarView()
        let field = NSTextField()
        let textView = NSTextView()
        func key(_ selector: Selector) -> Bool { omni.control(field, textView: textView, doCommandBy: selector) }
        // the box is in filter mode for these: a path-mode box submits rather than opens
        omni.begin(.filter)
        // the approved design: Enter with nothing highlighted searches the subfolders, as before;
        // only a row picked with ↓/↑ (or the mouse) is opened
        var opened: URL?
        var searched: String?
        gated.onPick = { url, _ in opened = url }
        gated.onSearch = { searched = $0 }
        gated.field.stringValue = "folder"
        gated.dropdown.rows = ranked
        gated.dropdown.selected = -1
        check(gated.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) && opened == nil && searched == "folder",
              "suggestions: Enter with nothing highlighted searches the subfolders (\(String(describing: searched)))")
        // a page has no path to edit: ⌘L enters path mode with the home folder in it, not an empty box
        let paged = OmnibarView()
        paged.currentPath = ""
        paged.begin(.path)
        check(paged.mode == .path && paged.field.stringValue == FileManager.default.homeDirectoryForCurrentUser.path,
              "suggestions: no path to edit falls back to the home folder (\(paged.field.stringValue))")
        let foldered = OmnibarView()
        foldered.currentPath = "/Users/x/projects"
        foldered.begin(.path)
        check(foldered.field.stringValue == "/Users/x/projects", "suggestions: a folder's path is edited as it is")
        // path mode: the box lists the subfolders of what stands before the last slash, and of the
        // folder itself when the text names one
        let namedRows = PathSuggest.rows(for: home, base: home)
        check(!namedRows.isEmpty && namedRows.allSatisfy { $0.url.deletingLastPathComponent().path == home },
              "path: a text that names a folder lists that folder's own subfolders (\(namedRows.count) rows)")
        let typedRows = PathSuggest.rows(for: home + "/fe", base: home)
        check(typedRows.allSatisfy { $0.url.deletingLastPathComponent().path == home },
              "path: typing after the slash still lists that folder's subfolders")
        // a relative path lists the folder the tab is in
        let relativeRows = PathSuggest.rows(for: "", base: home)
        check(relativeRows.allSatisfy { $0.url.deletingLastPathComponent().path == home },
              "path: a box with no slash lists the current folder's subfolders")
        // a relative path with a slash is joined to the tab's folder, not to the process's own folder
        let twoLevel = home + "/rf-path-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: twoLevel + "/sub/TAB-Subfolder", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: twoLevel) }
        let joined = PathSuggest.rows(for: "sub/TAB", base: twoLevel)
        check(joined.map(\.url.lastPathComponent) == ["TAB-Subfolder"],
              "path: a relative path with a slash is joined to the tab's folder (\(joined.map(\.url.path)))")
        // leading spaces are trimmed, as submitPath trims them
        check(PathSuggest.rows(for: "  sub/TAB", base: twoLevel).map(\.url.lastPathComponent) == ["TAB-Subfolder"],
              "path: a pasted leading space does not lose the path")
        // hidden folders stay out of the first list unless the settings show them
        let dots = twoLevel + "/.hidden-one"
        try? FileManager.default.createDirectory(atPath: dots, withIntermediateDirectories: true)
        check(!PathSuggest.rows(for: "", base: twoLevel).contains { $0.url.lastPathComponent.hasPrefix(".") },
              "path: a folder hidden from the list is not offered either")
        // the panel's name-only state must not leak into the search box's rows, which are assigned
        // to `rows` directly (hide() is what sits between the two lists)
        let shared = SuggestDropdown()
        shared.show(PathSuggest.rows(in: twoLevel + "/", fragment: ""), nameOnly: true)
        shared.hide()
        check(!shared.nameOnly, "path: a later list drawn the search box's way keeps the parent path")
        // the path box never asks Spotlight
        let quiet = OmnibarView()
        quiet.begin(.path)
        quiet.field.stringValue = home + "/"
        quiet.listPaths()
        check(quiet.wantsSuggest(text: home + "/", localRows: 0) == nil, "path: the path box asks nothing of Spotlight")
        // Tab and Enter both walk into a row, so the typed word never has to be spelled out
        let completing = OmnibarView()
        completing.pathBase = { URL(fileURLWithPath: home) }
        completing.begin(.path)
        completing.field.stringValue = home + "/"
        completing.dropdown.show(PathSuggest.rows(for: home + "/", base: home))
        completing.dropdown.selected = 0
        let first = completing.dropdown.rows[0].url.path
        check(completing.acceptPath() && completing.field.stringValue == first + "/",
              "path: Tab completes to the folder with a slash, ready for the next level (\(completing.field.stringValue))")
        check(PathSuggest.rows(for: completing.field.stringValue, base: home).allSatisfy { $0.url.deletingLastPathComponent().path == first },
              "path: after Tab the list is the next level down")
        // Enter on a highlighted row completes it instead of submitting the half-typed text
        let entering = OmnibarView()
        entering.pathBase = { URL(fileURLWithPath: twoLevel) }
        entering.begin(.path)
        entering.field.stringValue = twoLevel + "/su"
        entering.dropdown.show(PathSuggest.rows(for: twoLevel + "/su", base: twoLevel))
        entering.dropdown.selected = 0
        var enteredPath: String?
        entering.onSubmitPath = { enteredPath = $0 }
        let picked2 = entering.dropdown.rows[0].url.path
        check(entering.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))),
              "path: Enter on a row is taken by the box, not the window")
        check(entering.field.stringValue == picked2 + "/" && enteredPath == nil && entering.mode == .path,
              "path: Enter walks into the highlighted row and leaves the box open (\(entering.field.stringValue), \(String(describing: enteredPath)))")
        // with no row highlighted, a half-typed name is completed rather than submitted
        let halfTyped = OmnibarView()
        halfTyped.pathBase = { URL(fileURLWithPath: twoLevel) }
        halfTyped.begin(.path)
        halfTyped.field.stringValue = twoLevel + "/su"
        let onlyRow = PathSuggest.rows(for: twoLevel + "/su", base: twoLevel)
        halfTyped.dropdown.show(onlyRow)
        halfTyped.dropdown.selected = -1
        var halfSubmitted: String?
        halfTyped.onSubmitPath = { halfSubmitted = $0 }
        halfTyped.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check(halfTyped.field.stringValue == onlyRow[0].url.path + "/" && halfSubmitted == nil && halfTyped.mode == .path,
              "path: Enter with no row completes a half-typed name (\(halfTyped.field.stringValue))")
        // once the text names a folder, Enter submits it
        var submitted: String?
        entering.onSubmitPath = { submitted = $0 }
        entering.dropdown.selected = -1
        entering.field.stringValue = picked2 + "/"
        entering.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check(submitted == picked2 + "/" && entering.mode == .breadcrumb,
              "path: Enter on a folder's own path submits it (\(String(describing: submitted)))")
        // Tab with nothing highlighted takes the first row, as an editor's list does
        let bare = OmnibarView()
        bare.pathBase = { URL(fileURLWithPath: home) }
        bare.begin(.path)
        bare.field.stringValue = home + "/"
        bare.dropdown.show(PathSuggest.rows(for: home + "/", base: home))
        bare.dropdown.selected = -1
        let bareFirst = bare.dropdown.rows[0].url.path
        check(bare.acceptPath() && bare.field.stringValue == bareFirst + "/",
              "path: Tab with no row highlighted completes the first one (\(bare.field.stringValue))")
        // and with no row at all it leaves the text alone
        let empty2 = OmnibarView()
        empty2.begin(.path)
        empty2.field.stringValue = "/Us"
        empty2.dropdown.hide()
        check(!empty2.acceptPath() && empty2.field.stringValue == "/Us" && empty2.mode == .path,
              "path: Tab with no row at all leaves the text alone")
        check(empty2.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertTab(_:))),
              "path: Tab in the path box never takes the focus away")
        // the window's top rows: the navigation row (address box, buttons) sits right under the
        // title bar, and the cards start under both — losing one is what hid the address box
        let rows = BrowserWindowController.topRows(width: 1200, height: 800, bookmarks: false)
        check(rows.navBar == NSRect(x: 0, y: Metrics.titleBarHeight, width: 1200, height: Metrics.navRowHeight),
              "layout: the navigation row is right under the title bar (\(rows.navBar))")
        check(rows.titleBar.maxY == rows.navBar.minY, "layout: no gap between the title bar and the navigation row")
        let withBar = BrowserWindowController.topRows(width: 1200, height: 800, bookmarks: true)
        check(withBar.margin == BookmarksBar.height && withBar.bookmarksBar.minY == rows.navBar.maxY,
              "layout: the bookmarks bar is right under the navigation row")
        check(rows.navBar.height > 0 && rows.navBar.width == 1200, "layout: the navigation row spans the window")
        // uninstalling an app: what it left behind in ~/Library
        let uroot = fm.temporaryDirectory.appendingPathComponent("rf-uninstall-\(UUID().uuidString)")
        let uhome = uroot.appendingPathComponent("home")
        let ulib = uhome.appendingPathComponent("Library")
        let uapp = uroot.appendingPathComponent("Widget 4.5.app")
        try? fm.createDirectory(at: uapp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: ulib.appendingPathComponent("Preferences"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: ulib.appendingPathComponent("Caches"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: ulib.appendingPathComponent("Group Containers"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: ulib.appendingPathComponent("Caches/org.test.widget"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: ulib.appendingPathComponent("Caches/com.tencent.QQMusicMac2"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: ulib.appendingPathComponent("Group Containers/shared.thing"), withIntermediateDirectories: true)
        try? Data(repeating: 1, count: 4096).write(to: ulib.appendingPathComponent("Caches/org.test.widget/blob"))
        try? Data(repeating: 1, count: 2048).write(to: ulib.appendingPathComponent("Caches/com.tencent.QQMusicMac2/blob"))
        try? Data().write(to: ulib.appendingPathComponent("Preferences/org.test.widget.plist"))
        let uplist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.test.widget</string></dict></plist>
        """
        try? uplist.write(to: uapp.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)

        check(AppUninstall.bundleID(of: uapp) == "org.test.widget", "uninstall: the identifier is read from Info.plist")
        check(AppUninstall.appName(uapp) == "Widget 4.5", "uninstall: only the trailing .app is taken off the name, dots inside stay")
        check(AppUninstall.matches("org.test.widget", id: "org.test.widget", appName: "Widget 4.5"),
              "uninstall: a folder named exactly the identifier matches")
        check(AppUninstall.matches("org.test.widget.plist", id: "org.test.widget", appName: "Widget 4.5"),
              "uninstall: a file the identifier starts matches")
        check(AppUninstall.matches("com.tencent.QQMusicMac2", id: "com.tencent.QQMusicMac", appName: "QQMusic") == false,
              "uninstall: a name that only starts like the identifier does not match")
        check(AppUninstall.matches("Widget 4.5", id: nil, appName: "Widget 4.5"),
              "uninstall: with no identifier the name matches")
        // the identifier's last part is too generic to be a key of its own: `desktop` and `music`
        // let one app's uninstall take another app's cache and cookies
        check(AppUninstall.matches("com.quark.desktop", id: "ai.deepseek.dsh.desktop", appName: "DSH Desktop") == false,
              "uninstall: a folder carrying another vendor's identifier is never taken by dsh.desktop")
        check(AppUninstall.matches("Music", id: "com.soda.music", appName: "汽水音乐") == false,
              "uninstall: a bare folder like Music is not taken by an identifier ending in .music")
        check(AppUninstall.matches("obsidian", id: "md.obsidian", appName: "Obsidian") == false,
              "uninstall: only the whole identifier counts, so Obsidian's bare folder is left to the user")
        check(AppUninstall.matches("metal", id: "org.test.widget", appName: "Metal") == false,
              "uninstall: an unrelated name matches neither the identifier nor the app's")
        check(AppUninstall.matches("com.apple.Safari.plist", id: nil, appName: "Safari") == false,
              "uninstall: Apple's own files are never listed by name")
        check(!AppUninstall.searchDirs.contains("Group Containers"), "uninstall: Group Containers is never looked in")
        let ufound = AppUninstall.leftovers(of: uapp, home: uhome).map(\.url.lastPathComponent).sorted()
        check(ufound == ["org.test.widget", "org.test.widget.plist"],
              "uninstall: exactly what carries the identifier is found, and nothing shared (\(ufound))")
        check(AppUninstall.leftovers(of: uroot.appendingPathComponent("Missing.app"), home: uhome).isEmpty,
              "uninstall: an app that is not there leaves nothing")
        check(AppUninstall.bytes(of: ulib.appendingPathComponent("Caches/org.test.widget")) >= 4096,
              "uninstall: a folder's size counts the files inside it")
        // the whole trip: what Uninstall… passes to FileOps.trash goes to the Trash and ⌘Z takes it back
        let toTrash = [uapp] + AppUninstall.leftovers(of: uapp, home: uhome).map(\.url)
        let gone = (try? FileOps.trash(toTrash)) ?? []
        check(gone.count == 3 && toTrash.allSatisfy { !fm.fileExists(atPath: $0.path) },
              "uninstall: the app and its leftovers all leave for the Trash (\(gone.count) of \(toTrash.count))")
        let undoOp = FileOp.moves(gone)
        _ = try? undoOp.perform()
        check(toTrash.allSatisfy { fm.fileExists(atPath: $0.path) },
              "uninstall: undoing brings the app and every leftover back")
        // a leftover that went away between the scan and the click (a cache cleaner, or the app
        // itself) must not stop the rest: the app already moved must still be undoable
        let vanished = ulib.appendingPathComponent("Caches/org.test.widget")   // the folder just came back
        let stillThere = ulib.appendingPathComponent("Preferences/org.test.widget.plist")
        let skipMissing = [uapp, vanished.appendingPathComponent("no-such-thing"), stillThere]
        let goneSome = AppUninstall.trash(skipMissing).moved
        check(goneSome.count == 2,
              "uninstall: an item that is already gone is skipped, the rest still go (\(goneSome.count) of 2)")
        check(!fm.fileExists(atPath: uapp.path) && !fm.fileExists(atPath: stillThere.path),
              "uninstall: the app and the leftover that was there both moved")
        _ = try? FileOp.moves(goneSome).perform()
        check(fm.fileExists(atPath: uapp.path), "uninstall: what did move can still be undone")
        // a long list must not reach the buttons: the list stops above them and scrolls instead
        for n in [2, 5, 10, 18, 30] {
            let h = UninstallSheet.panelHeight(rows: n)
            let listH = UninstallSheet.listHeight(rows: n, panelHeight: h)
            let bottom = UninstallSheet.buttonsMargin + 28 + 8
            // the list sits between the buttons' top and the note's bottom
            check(bottom + listH <= h - UninstallSheet.headHeight,
                  "uninstall: \(n) rows keep the list under the note (top \(Int(bottom + listH)), note at \(Int(h - UninstallSheet.headHeight)))")
            check(listH <= h - UninstallSheet.headHeight - UninstallSheet.bottomHeight + 0.5,
                  "uninstall: \(n) rows never draw over the buttons")
            // the app is the first row and sits at the document's top, where the list starts
            check(UninstallSheet.rowY(0) == 0, "uninstall: the app's row is at the list's top, seen before scrolling")
            // every row must be reachable by scrolling: the document is tall enough for all of them
            let doc = max(listH, CGFloat(n) * UninstallSheet.rowHeight)
            check(UninstallSheet.rowY(n - 1) + UninstallSheet.rowHeight <= doc,
                  "uninstall: \(n) rows all fit the scrolling document")
        }
        // the size is what a person compares, so it keeps a column wide enough for every size a
        // leftover can be; a long path is what gets shortened, never the size
        for amount in ["0 bytes", "4.00 KB", "512 KB", "12.4 MB", "1.07 GB", "999.9 GB"] {
            check(UninstallSheet.sizeFits(amount),
                  "uninstall: the size column is wide enough for “\(amount)”")
        }
        check(!UninstallSheet.sizeFits(String(repeating: "9", count: 80)),
              "uninstall: an absurd size is reported as not fitting (the check is real)")
        let longest = "~/Library/Saved Application State/com.microsoft.OneDriveStandaloneSuite.savedState"
        check(UninstallSheet.pathRoom > 120,
              "uninstall: a long path still gets readable room (\(Int(UninstallSheet.pathRoom))pt for “\(longest)”'s row)")
        try? fm.removeItem(at: uroot)
        // a press outside the box and its list ends the editing; one inside either does not
        let windowed = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        let surface = FlippedView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let box = OmnibarView(frame: NSRect(x: 100, y: 20, width: 400, height: 36))
        windowed.contentView = surface
        surface.addSubview(box)
        surface.addSubview(box.dropdown)
        box.dropdown.frame = NSRect(x: 100, y: 60, width: 400, height: 8 + CGFloat(ranked.count) * SuggestDropdown.rowHeight)
        box.dropdown.show(ranked)
        // points are taken in each view's own coordinates and converted, so the flipped layout
        // needs no arithmetic here
        check(!box.isOutsideBoxAndList(box.convert(NSPoint(x: 20, y: 18), to: nil)), "path: a press inside the box keeps the editing")
        check(!box.isOutsideBoxAndList(box.dropdown.convert(NSPoint(x: 20, y: 20), to: nil)), "path: a press on a row keeps the editing")
        check(box.isOutsideBoxAndList(surface.convert(NSPoint(x: 800, y: 550), to: nil)), "path: a press on the file list ends the editing")
        check(box.isOutsideBoxAndList(box.dropdown.convert(NSPoint(x: 20, y: box.dropdown.height + 30), to: nil)),
              "path: a press under the last row ends the editing")
        box.dropdown.hide()
        check(box.isOutsideBoxAndList(box.dropdown.convert(NSPoint(x: 20, y: 20), to: nil)), "path: with no rows, that place is outside again")

        gated.begin(.filter)
        gated.field.stringValue = "folder"
        gated.dropdown.rows = ranked
        gated.dropdown.selected = 1
        check(gated.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) && opened == ranked[1].url,
              "suggestions: Enter opens the highlighted row (\(String(describing: opened)))")
        // ⌃Enter reaches the reveal path through the selector AppKit really sends for it
        gated.begin(.filter)
        gated.field.stringValue = "folder"
        gated.dropdown.rows = ranked
        gated.dropdown.selected = 1
        var revealed: URL?
        gated.revealKey = { true }
        gated.onPick = { url, reveal in if reveal { revealed = url } }
        check(gated.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertLineBreak(_:))) && revealed == ranked[1].url,
              "suggestions: Ctrl+Enter (insertLineBreak) shows the highlighted row in its folder (\(String(describing: revealed)))")
        gated.revealKey = { NSEvent.modifierFlags.contains(.control) }
        // …and a line separator in the text must not turn the next Enter into a silent whole-tree search
        gated.begin(.filter)
        gated.field.stringValue = "folder\u{2028}"
        var badSearch: String?
        gated.onSearch = { badSearch = $0 }
        gated.dropdown.rows = []
        _ = gated.control(field, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check(badSearch == "folder", "suggestions: a stray line separator is trimmed off the search (\(String(describing: badSearch)))")
        check(!key(#selector(NSResponder.moveDown(_:))), "suggestions: ↓ with no row is the field's own")
        omni.dropdown.rows = ranked
        check(key(#selector(NSResponder.moveDown(_:))) && omni.dropdown.selected == 0, "suggestions: the first ↓ picks the first row")
        for _ in 0..<20 { _ = key(#selector(NSResponder.moveDown(_:))) }
        check(omni.dropdown.selected == ranked.count - 1, "suggestions: ↓ stops at the last row")
        for _ in 0..<20 { _ = key(#selector(NSResponder.moveUp(_:))) }
        check(omni.dropdown.selected == 0, "suggestions: ↑ stops at the first row")
        var picked: URL?
        omni.onPick = { url, _ in picked = url }
        check(key(#selector(NSResponder.insertNewline(_:))) && picked == ranked[0].url, "suggestions: Enter opens the highlighted row (\(String(describing: picked)))")
        check(omni.dropdown.rows.isEmpty, "suggestions: opening a row takes the list away")
        omni.dropdown.rows = ranked
        check(key(#selector(NSResponder.cancelOperation(_:))) && omni.dropdown.rows.isEmpty, "suggestions: Esc closes the list first")
        check(key(#selector(NSResponder.cancelOperation(_:))) && omni.mode == .breadcrumb, "suggestions: a second Esc leaves the box")
        let drop = SuggestDropdown()
        check(drop.height == 0 && drop.isHidden, "suggestions: no rows, no height")
        drop.rows = ranked
        check(drop.height == CGFloat(ranked.count) * SuggestDropdown.rowHeight + 8, "suggestions: the height fits the rows")
        drop.hide()
        check(drop.rows.isEmpty && drop.selected == -1 && drop.isHidden, "suggestions: hiding the list takes its rows and highlight away")

        // 1. copy a file and a folder: both arrive whole
        Transfer(.copy, [a.appendingPathComponent("big.bin"), a.appendingPathComponent("folder")], into: b).start(window: nil) { made in
            check(made.count == 2, "copy reports two new items")
            check((try? Data(contentsOf: b.appendingPathComponent("big.bin")).count) == 3_000_000, "copied file is whole")
            check(fm.fileExists(atPath: b.appendingPathComponent("folder/inner/note.txt").path), "copied folder keeps its inside")
            // 2. undo the copy: the copies go to the Trash, the originals stay
            um.undo()
            check(!fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "undo copy removes the copy")
            check(fm.fileExists(atPath: a.appendingPathComponent("big.bin").path), "undo copy keeps the original")
            // 3. redo: they come back
            um.redo()
            check(fm.fileExists(atPath: b.appendingPathComponent("folder/inner/note.txt").path), "redo copy brings the copies back")
            // 4. a copy into its own folder is "name - Copy"
            Transfer(.copy, [a.appendingPathComponent("big.bin")], into: a).start(window: nil) { made in
                check(made.first?.lastPathComponent == "big - Copy.bin", "copy into its own folder is named “- Copy”")
                // 5. move within the volume, then undo it
                let note = b.appendingPathComponent("folder/inner/note.txt")
                Transfer(.move, [note], into: b).start(window: nil) { made in
                    check(fm.fileExists(atPath: b.appendingPathComponent("note.txt").path) && !fm.fileExists(atPath: note.path), "move puts it in its new place")
                    um.undo()
                    check(fm.fileExists(atPath: note.path) && !fm.fileExists(atPath: b.appendingPathComponent("note.txt").path), "undo move puts it back")
                    // 6. Trash and back
                    let pairs = (try? FileOps.trash([b.appendingPathComponent("big.bin")])) ?? []
                    FileUndo.shared.record(.moves(pairs), title: "Move to Trash")
                    check(!fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "trash takes it away")
                    um.undo()
                    check(fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "undo trash brings it back")
                    // 7. rename and back
                    let renamed = try? FileOps.rename(b.appendingPathComponent("big.bin"), to: "huge.bin")
                    if let renamed { FileUndo.shared.record(.moves([(from: renamed, to: b.appendingPathComponent("big.bin"))]), title: "Rename") }
                    check(um.undoMenuItemTitle.contains("Rename"), "Edit says what undo does (\(um.undoMenuItemTitle))")
                    um.undo()
                    check(fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "undo rename gives the old name back")
                    // 8. the Trash remembers where things came from, and puts them back
                    let pb = (try? FileOps.trash([b.appendingPathComponent("big.bin")])) ?? []
                    check(pb.count == 1 && TrashBin.origin(of: pb[0].from) == b.appendingPathComponent("big.bin"), "Trash remembers the origin")
                    if let t = pb.first { _ = try? TrashBin.putBack([(trashed: t.from, origin: t.to)]) }
                    check(fm.fileExists(atPath: b.appendingPathComponent("big.bin").path), "Put Back returns it")
                    // 9. the organizer: pictures into Pictures/, then ⌘Z brings them back
                    let inbox = root.appendingPathComponent("inbox")
                    try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
                    for n in ["one.jpg", "two.png", "note.txt"] { fm.createFile(atPath: inbox.appendingPathComponent(n).path, contents: Data("x".utf8)) }
                    let rule = Organizer.Rule(id: 1, name: "Pictures", enabled: true, folder: inbox.path, subfolders: false, join: "all",
                                              conditions: [.init(type: "kind", kinds: ["image"])], action: .init(type: "move_to", folder: "Pictures"), auto: false)
                    let plan = Organizer.plan(Organizer.json([rule]), only: nil)
                    check(plan?.steps.count == 2, "organizer plans the two pictures (\(plan?.steps.count ?? -1))")
                    if let plan { Organizer.execute(plan, quiet: true) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        check(fm.fileExists(atPath: inbox.appendingPathComponent("Pictures/one.jpg").path), "organizer moved the pictures")
                        check(fm.fileExists(atPath: inbox.appendingPathComponent("note.txt").path), "organizer left the text file")
                        um.undo()
                        check(fm.fileExists(atPath: inbox.appendingPathComponent("one.jpg").path), "undo puts the pictures back")
                        // 10. a paused copy writes nothing until it is resumed (issue 322)
                        let c = root.appendingPathComponent("c")
                        try? fm.createDirectory(at: c, withIntermediateDirectories: true)
                        let paused = Transfer(.copy, [a.appendingPathComponent("big.bin")], into: c)
                        paused.paused = true
                        paused.start(window: nil) { made in
                            check(made.count == 1 && fm.fileExists(atPath: c.appendingPathComponent("big.bin").path), "a resumed copy finishes")
                            // 11. dragged out of an archive: to another app (a promise) and within the app
                            let zip = root.appendingPathComponent("drag.zip")
                            let p = Process()
                            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                            p.arguments = ["-c", "-k", a.appendingPathComponent("folder").path, zip.path]
                            try? p.run()
                            p.waitUntilExit()
                            guard let arc = try? Archive.open(path: zip.path, password: nil) else {
                                check(false, "a test archive opens")
                                return finish(root)
                            }
                            let out = root.appendingPathComponent("out"), d = root.appendingPathComponent("d")
                            try? fm.createDirectory(at: out, withIntermediateDirectories: true)
                            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
                            let promise = ArchiveDrag.provider(arc, inner: "inner/note.txt", isDir: false)
                            var promiseError: Error? = CocoaError(.fileWriteUnknown)
                            ArchivePromises.shared.filePromiseProvider(promise, writePromiseTo: out.appendingPathComponent("note.txt")) { promiseError = $0 }
                            check(promiseError == nil && (try? String(contentsOf: out.appendingPathComponent("note.txt"), encoding: .utf8)) == "hello",
                                  "a member dragged to another app is written there")
                            ArchiveDrag.current = .init(archive: arc, inner: ["inner"])
                            ArchiveDrag.drop(into: d, window: nil)
                            ArchiveDrag.current = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                check(fm.fileExists(atPath: d.appendingPathComponent("inner/note.txt").path), "a folder dragged out of an archive arrives whole")
                                unreadable(root) { links(root) { inside(root) { finish(root) } } }
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            check(!fm.fileExists(atPath: c.appendingPathComponent("big.bin").path), "a paused copy writes nothing")
                            paused.paused = false
                        }
                    }
                }
            }
        }
    }

    /// Runs hdiutil (a test disk image: another volume, so moves copy and then delete).
    private static func hdiutil(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// 12. what can't be copied stops the copy, and a move to another disk keeps its source
    /// (issue 712): a folder holding a file nobody may read, copied, then moved onto an exFAT
    /// disk image; readable again, the move goes through.
    private static func unreadable(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let src = root.appendingPathComponent("locked"), to = root.appendingPathComponent("e")
        let secret = src.appendingPathComponent("sub/secret.txt")
        try? fm.createDirectory(at: secret.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        fm.createFile(atPath: src.appendingPathComponent("a.txt").path, contents: Data("a".utf8))
        fm.createFile(atPath: secret.path, contents: Data("s".utf8), attributes: [.posixPermissions: 0])
        func readable() { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path) }
        var copied = false
        Transfer(.copy, [src], into: to).start(window: nil) { _ in copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            check(!copied, "a copy that can't read a file does not finish as done")
            let image = root.appendingPathComponent("disk.dmg"), volume = root.appendingPathComponent("volume")
            guard hdiutil(["create", "-size", "8m", "-fs", "ExFAT", "-volname", "RFTEST", image.path]),
                  hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path]) else {
                check(false, "a test disk image mounts")
                readable()
                return done()
            }
            var moved = false
            Transfer(.move, [src], into: volume).start(window: nil) { _ in moved = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check(!moved && fm.fileExists(atPath: secret.path), "a move to another disk that can't copy a file keeps its source")
                readable()
                try? fm.removeItem(at: volume.appendingPathComponent("locked"))
                var made: [URL] = []
                Transfer(.move, [src], into: volume).start(window: nil) { made = $0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    check(made.count == 1 && !fm.fileExists(atPath: src.path)
                          && (try? String(contentsOf: volume.appendingPathComponent("locked/sub/secret.txt"), encoding: .utf8)) == "s",
                          "a move to another disk that copied everything deletes its source")
                    _ = hdiutil(["detach", volume.path])
                    done()
                }
            }
        }
    }

    /// 13. links are checked as links: a folder holding a link to nothing arrives whole on an
    /// APFS image, so its move removes the source, and a copy of it back passes Check copies.
    private static func links(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let src = root.appendingPathComponent("links")
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        fm.createFile(atPath: src.appendingPathComponent("f.txt").path, contents: Data("f".utf8))
        try? fm.createSymbolicLink(atPath: src.appendingPathComponent("to-f").path, withDestinationPath: "f.txt")
        try? fm.createSymbolicLink(atPath: src.appendingPathComponent("to-nothing").path, withDestinationPath: "/nonexistent")
        let image = root.appendingPathComponent("apfs.dmg"), volume = root.appendingPathComponent("apfs")
        guard hdiutil(["create", "-size", "20m", "-fs", "APFS", "-volname", "RFTEST2", image.path]),
              hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path]) else {
            check(false, "a test APFS image mounts")
            return done()
        }
        var made: [URL] = []
        Transfer(.move, [src], into: volume).start(window: nil) { made = $0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let link = try? fm.destinationOfSymbolicLink(atPath: volume.appendingPathComponent("links/to-nothing").path)
            check(made.count == 1 && !fm.fileExists(atPath: src.path) && link == "/nonexistent",
                  "a move to another disk of a folder holding a link to nothing goes through")
            // Check copies (full) on for this one copy back: the copy is read through, the links compared as links
            let d = UserDefaults.standard, was = d.object(forKey: "verifyCopies")
            d.set("full", forKey: "verifyCopies")
            var back: [URL] = []
            Transfer(.copy, [volume.appendingPathComponent("links")], into: root).start(window: nil) { back = $0 }
            if let was { d.set(was, forKey: "verifyCopies") } else { d.removeObject(forKey: "verifyCopies") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check(back.count == 1 && fm.fileExists(atPath: src.appendingPathComponent("f.txt").path),
                      "a checked copy of a folder holding a link to nothing goes through")
                _ = hdiutil(["detach", volume.path])
                done()
            }
        }
    }

    /// 14. a folder can't be put inside itself by another spelling of the way in (issue 759):
    /// through a link to its own subfolder, or in other letter case on a disk that ignores it.
    private static func inside(_ root: URL, then done: @escaping () -> Void) {
        let fm = FileManager.default
        let box = root.appendingPathComponent("Box"), sub = box.appendingPathComponent("sub")
        let link = root.appendingPathComponent("to-sub"), other = root.appendingPathComponent("box/sub")
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
        fm.createFile(atPath: box.appendingPathComponent("f.txt").path, contents: Data("f".utf8))
        try? fm.createSymbolicLink(at: link, withDestinationURL: sub)
        let caseless = fm.fileExists(atPath: other.path)
        var done1 = false, done2 = false
        Transfer(.copy, [box], into: link).start(window: nil) { _ in done1 = true }
        if caseless { Transfer(.copy, [box], into: other).start(window: nil) { _ in done2 = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            check(!done1 && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                  "a copy into a link to its own subfolder is refused")
            if caseless {
                check(!done2 && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                      "a copy into its own subfolder in other letter case is refused")
            }
            check((try? FileOps.paste([box], into: link, move: false)) == nil
                  && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                  "a paste into a link to its own subfolder is refused")
            if caseless {
                check((try? FileOps.paste([box], into: other, move: false)) == nil
                      && !fm.fileExists(atPath: sub.appendingPathComponent("Box").path),
                      "a paste into its own subfolder in other letter case is refused")
            }
            let toBox = root.appendingPathComponent("to-box")
            try? fm.createSymbolicLink(at: toBox, withDestinationURL: box)
            let pasted = (try? FileOps.paste([toBox], into: sub, move: false))?.first
            check(pasted.flatMap { try? fm.destinationOfSymbolicLink(atPath: $0.path) } != nil,
                  "a link to a folder pastes into that folder as a link")
            // the same two ways in on exFAT, a disk without APFS's file identities of its own
            let image = root.appendingPathComponent("inside.dmg"), volume = root.appendingPathComponent("inside")
            guard hdiutil(["create", "-size", "8m", "-fs", "ExFAT", "-volname", "RFTEST3", image.path]),
                  hdiutil(["attach", "-nobrowse", "-mountpoint", volume.path, image.path]) else {
                check(false, "a test exFAT image mounts")
                return done()
            }
            let xbox = volume.appendingPathComponent("Box"), xsub = xbox.appendingPathComponent("sub")
            let xlink = volume.appendingPathComponent("to-sub")
            try? fm.createDirectory(at: xsub, withIntermediateDirectories: true)
            fm.createFile(atPath: xbox.appendingPathComponent("f.txt").path, contents: Data("f".utf8))
            try? fm.createSymbolicLink(at: xlink, withDestinationURL: xsub)
            var xdone1 = false, xdone2 = false
            Transfer(.copy, [xbox], into: xlink).start(window: nil) { _ in xdone1 = true }
            Transfer(.copy, [xbox], into: volume.appendingPathComponent("box/sub")).start(window: nil) { _ in xdone2 = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                check(!xdone1 && !xdone2 && !fm.fileExists(atPath: xsub.appendingPathComponent("Box").path),
                      "on exFAT a copy into its own subfolder by a link or other letter case is refused")
                let vol = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
                check(vol.map { HomeView.freeBytes($0) > 0 } ?? false, "an exFAT disk's free space is not 0 (issue 758)")
                _ = hdiutil(["detach", volume.path])
                done()
            }
        }
    }
}
