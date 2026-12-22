import AppKit
import SwiftUI

func matches<T>(_ items: [T], _ query: String, name: (T) -> String) -> [T] {
    query.isEmpty ? items : items.filter { name($0).localizedCaseInsensitiveContains(query) }
}

/// Windows' best match: a name starting with the query beats a word starting with it, which beats the middle of one.
func bestFirst<T>(_ items: [T], _ query: String, name: (T) -> String) -> [T] {
    func rank(_ item: T) -> Int {
        let text = name(item).lowercased(), wanted = query.lowercased()
        return text.hasPrefix(wanted) ? 0 : text.contains(" " + wanted) ? 1 : 2
    }
    let found = matches(items, query, name: name)
    return (0...2).flatMap { place in found.filter { rank($0) == place } }
}

struct InstalledApp: Identifiable {
    var id: String { url.path }
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var icon: NSImage { appIcon(url) }
}

final class StartModel: ObservableObject {
    @Published var apps: [InstalledApp] = []
    @Published var query = ""
    @Published var tiles: [String] = UserDefaults.standard.stringArray(forKey: "tiles") ?? [] {
        didSet { UserDefaults.standard.set(tiles, forKey: "tiles") }
    }

    func reload() {
        query = ""
        let files = FileManager.default
        func scan(_ folder: URL, depth: Int) -> [URL] {
            let children = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            return children.flatMap { url -> [URL] in
                if url.pathExtension == "app" { return [url] }
                return depth > 0 && url.hasDirectoryPath ? scan(url, depth: depth - 1) : []
            }
        }
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        var urls = roots.flatMap { scan(URL(fileURLWithPath: $0), depth: 1) }
        urls.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        apps = urls.map(InstalledApp.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension StartModel {
    func pinEntries(_ path: String, bar: Bar) -> [MenuEntry] {
        [MenuEntry((isWindows11 && tiles.isEmpty ? defaultStartPins : tiles).contains(path) ? "Unpin from Start" : "Pin to Start") { [self] in
             // The first change to the default pins makes them the user's own list.
             if isWindows11, tiles.isEmpty { tiles = defaultStartPins }
             if let index = tiles.firstIndex(of: path) { tiles.remove(at: index) } else { tiles.append(path) }
         },
         MenuEntry(bar.model.pins.contains(path) ? "Unpin from taskbar" : "Pin to taskbar") { bar.model.togglePin(path) }]
    }
}

func sleepNow() {
    _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["sleepnow"])
}

/// Windows' account picture menu. No Switch user: macOS gives other apps no public way to open the login window.
func accountEntries() -> [MenuEntry] {
    [MenuEntry("Change account settings") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/PreferencePanes/Accounts.prefPane")) },
     MenuEntry("Lock") { lockNow() },
     MenuEntry("Sign out") { power("aevtlogo") }]   // loginwindow asks first, as with shut down
}

/// Locks the Mac as Control-Command-Q does. shortcut: a private call in login.framework; if it ever goes,
/// falls back to sleeping the display, which locks only when a password is asked for after sleep.
func lockNow() {
    typealias Lock = @convention(c) () -> Int32
    if let lib = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
       let fn = dlsym(lib, "SACLockScreenImmediate") {
        _ = unsafeBitCast(fn, to: Lock.self)()
    } else {
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
    }
}

func power(_ action: String) {
    // loginwindow shows its own confirmation dialog for restart and shut down.
    var error: NSDictionary?
    NSAppleScript(source: "tell application \"loginwindow\" to «event \(action)»")?.executeAndReturnError(&error)
    if let error { NSLog("Power action failed: %@", error) }
}

struct StartMenuView: View {
    let bar: Bar
    @ObservedObject var start: StartModel
    @FocusState private var searching: Bool
    @State private var showPower = false

    private var found: [InstalledApp] { matches(start.apps, start.query) { $0.name } }

    var body: some View {
        HStack(spacing: 0) {
            rail
            list.frame(width: 260)
            tiles
        }
        .overlay(alignment: .bottomLeading) { if showPower { powerMenu } }
        .buttonStyle(.plain)
        .background(Theme.panel)
    }

    private func open(_ url: URL) {
        bar.popup.close()
        // Folders (and Finder itself) open in File Explorer; apps and other bundles have an extension.
        if url.lastPathComponent == "Finder.app" {
            bar.openFileExplorer()
        } else if url.hasDirectoryPath, url.pathExtension.isEmpty {
            Explorer.shared.show(url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private var rail: some View {
        VStack(spacing: 0) {
            Spacer()
            railButton(0xE77B, "person.circle", "Account") { WindowsMenu.shared.show(accountEntries(), light: false) }
            railButton(0xE8A5, "doc", "Documents") { open(URL(fileURLWithPath: NSHomeDirectory() + "/Documents")) }
            railButton(0xE91B, "photo", "Pictures") { open(URL(fileURLWithPath: NSHomeDirectory() + "/Pictures")) }
            railButton(0xE713, "gearshape", "Settings") { open(URL(fileURLWithPath: "/System/Applications/System Settings.app")) }
            railButton(0xE7E8, "power", "Power") { showPower.toggle() }
        }
        .frame(width: 48)
    }

    /// Windows 10 opens these in a small panel just above the power button.
    private var powerMenu: some View {
        VStack(spacing: 0) {
            powerItem("Sleep") { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["sleepnow"]) }
            powerItem("Shut down") { power("aevtrsdn") }
            powerItem("Restart") { power("aevtrrst") }
        }
        .padding(.vertical, 4)
        .frame(width: 150)
        .background(Color(white: 0.18))
        .padding(.bottom, 44)
    }

    private func powerItem(_ title: String, action: @escaping () -> Void) -> some View {
        Button { bar.popup.close(); action() } label: {
            Text(title).font(Theme.font(13)).padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).hoverFill()
        }
    }

    private func railButton(_ code: Int, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Glyph(code: code, fallback: symbol).frame(width: 48, height: 44).hoverFill() }
            .accessibilityLabel(label)
            .winHelp(label)
    }

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Type here to search", text: $start.query)
                .textFieldStyle(.plain)
                .padding(8)
                .background(Color.white.opacity(0.1))
                .padding(6)
                .focused($searching)
                .onSubmit { if let first = found.first { open(first.url) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(found.enumerated()), id: \.element.id) { index, app in
                        if index == 0 || initial(found[index - 1]) != initial(app) {
                            Text(initial(app)).padding(.horizontal, 10).frame(height: 30)
                        }
                        row(app)
                    }
                }
            }
        }
        .onAppear { searching = true }
    }

    private func initial(_ app: InstalledApp) -> String {
        guard let first = app.name.first, first.isLetter else { return "#" }
        return first.uppercased()
    }

    private func row(_ app: InstalledApp) -> some View {
        Button { open(app.url) } label: {
            HStack(spacing: 10) {
                Image(nsImage: app.icon).resizable().frame(width: 24, height: 24)
                Text(app.name).font(Theme.font(13)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 34).hoverFill()
        }
        .winMenu { start.pinEntries(app.id, bar: bar) }
    }

    private var tiles: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pinned").font(Theme.font(13))
                if start.tiles.isEmpty {
                    Text("Right-click an app to pin it here.").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(100), spacing: 4), count: 3), spacing: 4) {
                    ForEach(start.tiles, id: \.self) { path in
                        let app = InstalledApp(url: URL(fileURLWithPath: path))
                        Button { open(app.url) } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Image(nsImage: app.icon).resizable().frame(width: 40, height: 40)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                Text(app.name).font(Theme.font(11)).lineLimit(1)
                            }
                            .padding(6).frame(width: 100, height: 100).hoverFill().background(Theme.accent)
                        }
                        .winMenu { start.pinEntries(path, bar: bar) }
                    }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
