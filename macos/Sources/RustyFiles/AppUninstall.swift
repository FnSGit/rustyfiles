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

    /// Whether a `~/Library` entry called `name` belongs to the app. The identifier as one whole
    /// dot-separated piece at either end, never a prefix of a longer one.
    static func matches(_ name: String, id: String?, appName: String) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix("com.apple.") { return false }
        if let id, !id.isEmpty {
            let i = id.lowercased()
            if n == i { return true }
            // org.test.widget.plist, com.tencent.QQMusicMac.binarycookies, id.savedState
            if n.hasPrefix(i + ".") { return true }
            // the container folders keep the id after their own prefix
            if n.hasSuffix("." + i) { return true }
            return false
        }
        let a = appName.lowercased()
        guard !a.isEmpty else { return false }
        if n == a || n == a + ".plist" || n == a + ".savedState" { return true }
        return n.hasSuffix("." + a)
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
}
