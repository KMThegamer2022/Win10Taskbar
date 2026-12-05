import AppKit
import UniformTypeIdentifiers

/// Gives the items directly inside Desktop, Documents, Downloads and home Windows 10 icons as macOS custom icons, and takes them off again.
/// Items that already have a custom icon are never touched.
final class DesktopIcons {
    private let folders: [URL]
    private let recordURL: URL
    private let icon: (String) -> NSImage?
    private let queue = DispatchQueue(label: "desktop-icons")
    private var timer: DispatchSourceTimer?
    private var refused: Set<String> = []   // don't retry those every few seconds

    init(folders: [URL] = ["Desktop", "Documents", "Downloads", ""].map {
             FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0)
         },
         recordURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Win10Taskbar/desktop-icons.json"),
         icon: @escaping (String) -> NSImage? = { kind in
            Bundle.main.url(forResource: (isWindows11 ? "win11-" : "desktop-") + kind, withExtension: "ico").flatMap { NSImage(contentsOf: $0) }
         }) {
        self.folders = folders
        self.recordURL = recordURL
        self.icon = icon
    }

    /// Which Windows icon an item gets. nil: apps, aliases, and files Windows shows as thumbnails.
    static func kind(of url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isSymbolicLink != true, values.isAliasFile != true, values.isPackage != true else { return nil }
        let ext = url.pathExtension.lowercased()
        if ["app", "download", "crdownload", "part"].contains(ext) { return nil }
        // A git project would show the icon file as a change.
        if values.isDirectory == true { return FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) ? nil : "folder" }
        if ["zip", "rar", "7z", "tar", "gz", "tgz"].contains(ext) { return "zip" }
        if ["txt", "rtf", "log", "md", "ini"].contains(ext) { return "text" }
        let type = UTType(filenameExtension: ext)
        if let type, type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .pdf) { return nil }
        return "generic"
    }

    /// Setting an icon counts as an edit to macOS, so the person's own "date modified" is put back.
    static func setIconKeepingDate(_ icon: NSImage?, _ url: URL) -> Bool {
        let files = FileManager.default
        let date = (try? files.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let done = NSWorkspace.shared.setIcon(icon, forFile: url.path)
        if let date { try? files.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        return done
    }

    /// Finder's "has custom icon" flag.
    static func hasCustomIcon(_ url: URL) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        return getxattr(url.path, "com.apple.FinderInfo", &info, info.count, 0, XATTR_NOFOLLOW) == 32 && info[8] & 0x04 != 0
    }

    /// In iCloud only: touching it fails or forces a download. It gets its icon once downloaded.
    private static func isCloudOnly(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    private func load() -> [Data] {
        (try? JSONDecoder().decode([Data].self, from: Data(contentsOf: recordURL))) ?? []
    }

    private func save(_ records: [Data]) -> Bool {
        if records.isEmpty {
            try? FileManager.default.removeItem(at: recordURL)
            return true
        }
        try? FileManager.default.createDirectory(at: recordURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? JSONEncoder().encode(records).write(to: recordURL, options: .atomic)) != nil
    }

    func apply() {
        // An unreadable record is the only list of what to undo: don't overwrite it.
        if FileManager.default.fileExists(atPath: recordURL.path), load().isEmpty { return }
        let items = folders.flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        let wanted = items.compactMap { url -> (url: URL, image: NSImage, bookmark: Data)? in
            guard !refused.contains(url.path), !Self.hasCustomIcon(url), !Self.isCloudOnly(url),
                  let kind = Self.kind(of: url), let image = icon(kind),
                  // A bookmark still finds the item after a rename or move.
                  let bookmark = try? url.bookmarkData() else { return nil }
            return (url, image, bookmark)
        }
        guard !wanted.isEmpty else { return }
        let before = load()
        // Recorded first, so a crash can't leave an icon we don't know about.
        guard save(before + wanted.map(\.bookmark)) else { return }
        var failed: Set<Data> = []
        for item in wanted where !Self.setIconKeepingDate(item.image, item.url) {
            refused.insert(item.url.path)
            failed.insert(item.bookmark)
        }
        if !failed.isEmpty { _ = save(before + wanted.map(\.bookmark).filter { !failed.contains($0) }) }
    }

    /// Applies now, then keeps catching new items.
    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 3)
        timer.setEventHandler { [weak self] in self?.apply() }
        timer.resume()
        self.timer = timer
    }

    func restore() {
        timer?.cancel()
        timer = nil
        queue.sync {
            let records = load()
            guard !records.isEmpty else { return }
            let left = records.filter { bookmark in
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withoutUI, bookmarkDataIsStale: &stale),
                      FileManager.default.fileExists(atPath: url.path) else { return false }   // deleted
                // Keep the record when removal fails, to retry next time.
                return Self.hasCustomIcon(url) && !Self.setIconKeepingDate(nil, url)
            }
            if !left.isEmpty { NSLog("Could not restore %d desktop icons", left.count) }
            _ = save(left)
        }
    }
}

/// Windows order: down the first column from the top left, then the next column. Finder positions are icon centres.
func windowsSlot(_ index: Int, height: CGFloat, cell: CGSize = CGSize(width: 108, height: 108)) -> CGPoint {
    // Room for a two-line name under a 48pt icon, and for half a name left of the first column.
    let rows = max(1, Int((height - 20) / cell.height))
    return CGPoint(x: cell.width / 2 + 8 + CGFloat(index / rows) * cell.width, y: 44 + CGFloat(index % rows) * cell.height)
}

/// Lays the desktop out like Windows through Finder, and puts the old layout back.
final class DesktopArranger {
    struct Layout: Codable {
        var arrangement: String
        var iconSize: Int
        var textSize: Int
        var positions: [String: [Int]]
    }

    private let backupURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Win10Taskbar/desktop-layout.json")
    private var seen: Set<String> = []
    private var timer: Timer?
    private var binFull = false

    private static let arrangements = ["not arranged", "snap to grid", "arranged by name", "arranged by modification date",
                                       "arranged by creation date", "arranged by size", "arranged by kind", "arranged by label"]

    private func run(_ body: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: "tell application \"Finder\"\n\(body)\nend tell")?.executeAndReturnError(&error)
        if let error { NSLog("Desktop layout: %@", error); return nil }
        return result
    }

    private func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func current() -> Layout? {
        guard let reply = run("""
            set o to icon view options of window of desktop
            set found to {}
            repeat with f in (get items of desktop)
                try
                    set p to desktop position of f
                    set end of found to {POSIX path of (f as alias), item 1 of p, item 2 of p}
                end try
            end repeat
            return {(arrangement of o) as string, icon size of o, text size of o, found}
            """), reply.numberOfItems == 4,
              let arrangement = reply.atIndex(1)?.stringValue, let found = reply.atIndex(4) else { return nil }
        var positions: [String: [Int]] = [:]
        for i in 0..<found.numberOfItems {
            guard let row = found.atIndex(i + 1), let path = row.atIndex(1)?.stringValue,
                  let x = row.atIndex(2)?.int32Value, let y = row.atIndex(3)?.int32Value else { continue }
            positions[path] = [Int(x), Int(y)]
        }
        return Layout(arrangement: arrangement, iconSize: Int(reply.atIndex(2)?.int32Value ?? 64),
                      textSize: Int(reply.atIndex(3)?.int32Value ?? 12), positions: positions)
    }

    private func place(_ positions: [(String, Int, Int)]) -> String {
        positions.map { "try\nset desktop position of ((POSIX file \(quoted($0.0))) as alias) to {\($0.1), \($0.2)}\nend try" }
            .joined(separator: "\n")
    }

    private func arrange() {
        guard let now = current(), let screen = NSScreen.screens.first else { return }
        // The first layout saved is the user's own: never overwrite it.
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            try? FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? JSONEncoder().encode(now).write(to: backupURL, options: .atomic)) != nil else { return }
        }
        // Recycle Bin, then folders, then files, by name.
        let sorted = now.positions.keys.sorted { a, b in
            let (aBin, bBin) = (a.hasSuffix("/Recycle Bin.app/"), b.hasSuffix("/Recycle Bin.app/"))
            if aBin != bBin { return aBin }
            let (aFolder, bFolder) = (a.hasSuffix("/"), b.hasSuffix("/"))
            return aFolder != bFolder ? aFolder : a.localizedStandardCompare(b) == .orderedAscending
        }
        let height = screen.frame.height - barHeight - screen.safeAreaInsets.top
        let positions = sorted.enumerated().map { index, path in
            // Windows 11 packs its columns closer than Windows 10 as laid out here.
            let slot = windowsSlot(index, height: height, cell: isWindows11 ? CGSize(width: 100, height: 96) : CGSize(width: 108, height: 108))
            return (path, Int(slot.x), Int(slot.y))
        }
        _ = run("""
            set o to icon view options of window of desktop
            set arrangement of o to not arranged
            set icon size of o to 48
            set text size of o to 11
            \(place(positions))
            """)
        redraw(at: 48)
    }

    /// The size Finder is really drawing the first desktop icon at, which can lag behind its setting.
    private func drawnIconSize() -> Int? {
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        func role(_ e: AXUIElement) -> String {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &value)
            return value as? String ?? ""
        }
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let desktop = children(AXUIElementCreateApplication(finder.processIdentifier)).first(where: { role($0) == "AXScrollArea" }),
              let icon = children(desktop).flatMap(children).first(where: { role($0) == "AXImage" }) else { return nil }
        var value: CFTypeRef?
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(icon, kAXSizeAttribute as CFString, &value) == .success,
              AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return Int(size.width)
    }

    /// Finder only draws a new icon size after restarting. Quitting it properly keeps the positions,
    /// and `launch` brings it back without opening a window.
    private func redraw(at size: Int) {
        guard let drawn = drawnIconSize(), drawn != size else { return }
        var error: NSDictionary?
        NSAppleScript(source: """
            tell application "Finder" to quit
            delay 2
            tell application id "com.apple.finder" to launch
            """)?.executeAndReturnError(&error)
        if let error { NSLog("Finder restart: %@", error) }
    }

    private func desktopNames() -> Set<String> {
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        return Set((try? FileManager.default.contentsOfDirectory(atPath: desktop.path))?.filter { !$0.hasPrefix(".") } ?? [])
    }

    /// After a theme change, if the desktop has been taken over.
    func rearrange() {
        guard timer?.isValid == true else { return }
        RecycleBin().setFull(binFull)
        arrange()
    }

    /// Arranges now, and again when files are added or removed; dragging an icon is otherwise left alone.
    func start() {
        seen = desktopNames()
        arrange()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, !isSliding else { return }
            let names = desktopNames()
            if names != seen { seen = names; arrange() }
            if let count = run("return count of items of trash")?.int32Value, (count > 0) != binFull {
                binFull = count > 0
                RecycleBin().setFull(binFull)
            }
        }
    }

    func restore() {
        timer?.invalidate()
        guard let data = try? Data(contentsOf: backupURL), let saved = try? JSONDecoder().decode(Layout.self, from: data),
              Self.arrangements.contains(saved.arrangement) else { return }
        // Kept if Finder can't be reached, to retry next time.
        guard run("""
            set o to icon view options of window of desktop
            set arrangement of o to not arranged
            set icon size of o to \(saved.iconSize)
            set text size of o to \(saved.textSize)
            \(place(saved.positions.map { ($0.key, $0.value[0], $0.value[1]) }))
            set arrangement of o to \(saved.arrangement)
            """) != nil else { return }
        redraw(at: saved.iconSize)
        try? FileManager.default.removeItem(at: backupURL)
    }
}

/// A small droplet on the Desktop while the taskbar runs: opens the Trash, and takes dropped files.
struct RecycleBin {
    static let identifier = "local.win10taskbar.recyclebin"
    var url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Recycle Bin.app")
    var template = Bundle.main.url(forResource: "Recycle Bin", withExtension: "app")

    /// Only a bundle we built may be replaced or deleted.
    var isOurs: Bool {
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return info?["CFBundleIdentifier"] as? String == Self.identifier
    }

    func install() {
        remove()
        guard let template, !FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.copyItem(at: template, to: url)
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            try (url as NSURL).setResourceValue(true, forKey: .hasHiddenExtensionKey)
        } catch {
            NSLog("Recycle Bin: %@", error.localizedDescription)
        }
        setFull(false)
    }

    func setFull(_ full: Bool) {
        guard isOurs, let icon = Bundle.main.url(forResource: (isWindows11 ? "win11-" : "") + (full ? "bin-full" : "bin-empty"), withExtension: "ico")
            .flatMap({ NSImage(contentsOf: $0) }) else { return }
        NSWorkspace.shared.setIcon(icon, forFile: url.path)
    }

    func remove() {
        if isOurs { try? FileManager.default.removeItem(at: url) }
    }
}
