import AppKit

/// Taking an application away for good: the app itself plus what it left in `~/Library`,
/// which is what dragging it to the Trash does not remove. Nothing here deletes: the caller
/// moves what this returns through `FileOps.trash`, so ⌘Z puts it back.
enum AppUninstall {
    /// One item the app left behind.
    struct Leftover: Sendable, Equatable {
        let url: URL
        let bytes: Int64
    }

    /// Where an app keeps its own things. `Group Containers` is left out on purpose: those
    /// belong to several apps at once, and removing one harms the others.
    static let searchDirs = [
        "Application Support", "Caches", "Preferences", "Saved Application State", "Containers",
        "HTTPStorages", "WebKit", "Logs", "Cookies", "Application Scripts", "LaunchAgents", "Services",
    ]

    /// The app's `CFBundleIdentifier`; nil when the bundle has none or its `Info.plist` cannot be read.
    static func bundleID(of app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let id = dict["CFBundleIdentifier"] as? String
        return (id?.isEmpty == false) ? id : nil
    }

    /// The name on disk without one trailing `.app`; dots inside the name stay.
    static func appName(_ app: URL) -> String {
        let n = app.lastPathComponent
        return n.lowercased().hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    /// Whether a `~/Library` entry called `name` belongs to the app: the whole identifier as one
    /// dot-separated piece at either end, never a prefix of a longer one. The identifier's last
    /// part is not a key: `desktop` and `music` are generic, and treating them as one would let
    /// this app's uninstall take dsh.desktop's Quark cache and cookies, or a music app's `Music`.
    /// An app that names its folder something else (Obsidian's `md.obsidian` → `obsidian`) is
    /// found by neither rule, which is the visible cost; a wrong deletion is the silent one.
    static func matches(_ name: String, id: String?, appName: String) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix("com.apple.") { return false }
        let key: String?
        if let id, !id.isEmpty {
            key = id.lowercased()
        } else {
            // the name is a guess; the identifier is not, so it is used only when the bundle has none
            let a = appName.lowercased()
            key = a.count >= 4 ? a : nil
        }
        guard let k = key else { return false }
        if n == k || n == k + ".plist" || n == k + ".savedState" { return true }
        // org.test.widget.binarycookies, com.tencent.QQMusicMac.<id>
        return n.hasPrefix(k + ".") || n.hasSuffix("." + k)
    }

    /// Bytes on disk, summed through a folder; a plain file's own size.
    static func bytes(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let top = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        guard top.isDirectory == true else { return Int64(top.totalFileAllocatedSize ?? top.fileSize ?? 0) }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        while let item = walker?.nextObject() as? URL {
            let v = try? item.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true { continue }
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
        }
        return total
    }

    /// What the app left in `~/Library`, biggest first. Reads only the given `home`'s own
    /// directories, one level deep.
    static func leftovers(of app: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Leftover] {
        let id = bundleID(of: app)
        let name = appName(app)
        let lib = home.appendingPathComponent("Library")
        var out: [Leftover] = []
        for dir in searchDirs {
            let d = lib.appendingPathComponent(dir)
            guard let entries = try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: []) else { continue }
            for e in entries where matches(e.lastPathComponent, id: id, appName: name) {
                out.append(Leftover(url: e, bytes: bytes(of: e)))
            }
        }
        return out.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.url.path < $1.url.path }
    }

    /// Moves what the sheet was left ticked to the Trash, and returns what undoes it. Unlike
    /// `FileOps.trash`, one item failing does not lose the rest: an item that went away between
    /// the scan and the click (a cache cleaner, the app itself quitting) is skipped, and the app
    /// already moved stays undoable instead of throwing its record away.
    static func trash(_ urls: [URL]) -> AppUninstall.Result {
        let fm = FileManager.default
        var moved: [(from: URL, to: URL)] = []
        var failed: [String] = []
        for u in urls {
            guard fm.fileExists(atPath: u.path) else { continue }
            var result: NSURL?
            do {
                try fm.trashItem(at: u, resultingItemURL: &result)
                if let r = result as URL? { moved.append((from: r, to: u)) }
            } catch {
                failed.append(u.lastPathComponent + ": " + error.localizedDescription)
            }
        }
        TrashBin.remember(moved)
        return Result(moved: moved, failed: failed)
    }

    /// What `trash` did: the pairs for the undo, and the items it could not move.
    struct Result: Sendable {
        let moved: [(from: URL, to: URL)]
        let failed: [String]
        var isEmpty: Bool { moved.isEmpty }
    }
}
