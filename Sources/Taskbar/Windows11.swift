import AppKit
import ServiceManagement
import SwiftUI

// The Windows 11 (dark) theme: the setting, its wallpaper, the settings window, taskbar and Start menu.

/// How much of a display's bottom edge windows keep clear: none when the bar hides itself or that display has none.
func barReserve(_ screen: NSScreen) -> CGFloat {
    let hasBar = Settings.shared.allDisplays || screen == NSScreen.screens.first
    return hasBar && !Settings.shared.autoHide ? barHeight : 0
}

/// Read directly so layout code can ask without holding the settings object.
var isWindows11: Bool { UserDefaults.standard.string(forKey: "theme") == "win11" }

final class Settings: ObservableObject {
    static let shared = Settings()
    @Published var windows11 = isWindows11
    @Published private(set) var startsAtLogin = SMAppService.mainApp.status == .enabled
    /// Read by the bar to decide how many panels to make, so it is published rather than @AppStorage.
    /// "Automatically hide the taskbar": the bar waits below the edge, as it does over a full-screen app.
    @Published var autoHide = UserDefaults.standard.bool(forKey: "taskbarAutoHide") {
        didSet { UserDefaults.standard.set(autoHide, forKey: "taskbarAutoHide") }
    }
    @Published var allDisplays = UserDefaults.standard.object(forKey: "taskbarAllDisplays") as? Bool ?? true {
        didSet { UserDefaults.standard.set(allDisplays, forKey: "taskbarAllDisplays") }
    }

    func choose(windows11: Bool) {
        guard windows11 != self.windows11 else { return }
        UserDefaults.standard.set(windows11 ? "win11" : "win10", forKey: "theme")   // before publishing: layout reads it
        self.windows11 = windows11
    }

    /// Which page the settings window shows: "personalization" or "taskbar".
    @Published var page = "taskbar"

    func refresh() { startsAtLogin = SMAppService.mainApp.status == .enabled }

    func setStartAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Start at login: %@", error.localizedDescription)
        }
        // macOS may want the user to allow it, or refuse: show them the Login Items page.
        if on, SMAppService.mainApp.status != .enabled { SMAppService.openSystemSettingsLoginItems() }
        refresh()
    }
}

/// Puts the Windows 11 wallpaper up, and puts macOS's whole wallpaper store back afterwards,
/// which covers every Space (the public call only changes the one on screen).
struct Wallpaper {
    var name = "win11-wallpaper"                 // bundled .jpg to put up
    var backupName = "wallpaper-backup.plist"    // where the layout it replaced is kept
    private let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Win10Taskbar")
    private let store = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    private var backup: URL { support.appendingPathComponent(backupName) }
    private var image: URL { support.appendingPathComponent(name + ".jpg") }

    /// Safe to repeat; called again on each Space switch.
    func apply() {
        let files = FileManager.default
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        if !files.fileExists(atPath: image.path), let bundled = Bundle.main.url(forResource: name, withExtension: "jpg") {
            try? files.copyItem(at: bundled, to: image)
        }
        // Without a copy of the user's own setup, change nothing. Never overwrite an earlier copy.
        if !files.fileExists(atPath: backup.path), (try? files.copyItem(at: store, to: backup)) == nil { return }
        for screen in NSScreen.screens where NSWorkspace.shared.desktopImageURL(for: screen)?.path != image.path {
            do {
                try NSWorkspace.shared.setDesktopImageURL(image, for: screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true])
            } catch {
                NSLog("Wallpaper: %@", error.localizedDescription)
            }
        }
    }

    func restore() {
        guard let saved = try? Data(contentsOf: backup) else { return }
        do {
            try saved.write(to: store, options: .atomic)
        } catch {
            NSLog("Wallpaper restore failed, keeping the backup: %@", error.localizedDescription)
            return
        }
        // It holds the store in memory; it restarts by itself and reads the restored file.
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        kill.arguments = ["-9", "WallpaperAgent"]
        try? kill.run()
        kill.waitUntilExit()
        try? FileManager.default.removeItem(at: backup)
    }
}

/// Blurs whatever is behind the window, as Windows 11's transparency effects do.
/// macOS turns it solid by itself when "Reduce transparency" is on.
struct Blur: NSViewRepresentable {
    var radius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active   // our panels are never the active window
        view.appearance = NSAppearance(named: .darkAqua)
        // SwiftUI clipping doesn't reach a behind-window blur, so it needs its own mask.
        if radius > 0 {
            let r = radius, side = radius * 2 + 1
            let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
            mask.resizingMode = .stretch
            view.maskImage = mask
        }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

var screenIsLocked: Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
}

/// macOS draws its lock screen over the desktop picture, so swap the picture only while locked.
final class LockScreen {
    private let windows10 = Wallpaper(name: "win10-lock", backupName: "lock10-backup.plist")
    private let windows11 = Wallpaper(name: "win11-lock", backupName: "lock11-backup.plist")

    func start() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.apply() }
        center.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.restore() }
        // Waking from sleep: put it up again if still locked, take it down if the Mac never locked.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { screenIsLocked ? self?.apply() : self?.restore() }
        }
    }

    private func apply() { (isWindows11 ? windows11 : windows10).apply() }

    /// Back to whatever was up before locking; does nothing if nothing was swapped.
    func restore() {
        windows11.restore()
        windows10.restore()
    }
}

/// Rounded, outlined, blurred surface for Windows 11 flyouts and menus; untouched on Windows 10.
struct Flyout: ViewModifier {
    var corner: CGFloat = 8   // Microsoft: flyouts and menus 8, tooltips 4
    func body(content: Content) -> some View {
        if isWindows11 {
            content.clipShape(RoundedRectangle(cornerRadius: corner))
                .background(Blur(radius: corner))
                .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(Color.white.opacity(0.12)))
        } else {
            content
        }
    }
}

/// The Start button's four panes: one light-to-deep blue sweep across all of them, with a hairline gap.
struct Windows11Logo: View {
    var size: CGFloat = 24
    var body: some View {
        let gap = size / 23, pane = (size - gap) / 2
        LinearGradient(colors: [Color(red: 0.6, green: 0.91, blue: 0.99), Color(red: 0.07, green: 0.65, blue: 0.93)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: size, height: size)
            .mask {
                VStack(spacing: gap) {
                    ForEach(0..<2, id: \.self) { _ in
                        HStack(spacing: gap) {
                            Rectangle().frame(width: pane, height: pane)
                            Rectangle().frame(width: pane, height: pane)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }
}

/// Same geometry as the real icon, with the lower square a soft grey so it doesn't read as a black block.
struct TaskViewIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.4)], startPoint: .top, endPoint: .bottom))
                .frame(width: 17, height: 15)
                .offset(x: -3, y: 3)
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(colors: [.white.opacity(0.96), Color(white: 0.9).opacity(0.78)], startPoint: .top, endPoint: .bottom))
                .frame(width: 17, height: 15)
                .offset(x: 3, y: -3)
        }
        .frame(width: 23, height: 23)
    }
}

// MARK: - settings window

/// Find a setting: every setting we have, by the words on it, and the page it is on.
let settingsIndex: [(title: String, page: String)] = [
    ("Theme", "personalization"), ("Colors", "colors"), ("Show accent color on Start and taskbar", "colors"),
    ("Taskbar", "taskbar"), ("Widgets", "taskbar"), ("Task view", "taskbar"), ("Search", "taskbar"),
    ("Taskbar alignment", "taskbar"), ("Show badges on taskbar apps", "taskbar"), ("Automatically hide the taskbar", "taskbar"),
    ("Show my taskbar on all displays", "taskbar"), ("Select the far corner of the taskbar to show the desktop", "taskbar"),
    ("Check for updates", "update"), ("Start the taskbar when you log in", "update"), ("Exit taskbar", "update")]

func settingsMatches(_ query: String) -> [(title: String, page: String)] {
    let words = query.lowercased().split(separator: " ")
    return settingsIndex.filter { entry in words.allSatisfy { entry.title.lowercased().contains($0) } }
}

final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: ExplorerWindow?   // reused: a borderless window that may take the keyboard

    func show() {
        Settings.shared.refresh()
        if window == nil {
            let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
            window.title = "Taskbar settings"
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.contentView = NSHostingView(rootView: SettingsView(settings: .shared) { [weak self] in self?.window?.orderOut(nil) })
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    let close: () -> Void

    @State private var query = ""

    /// Windows 11's left pane: who you are, Find a setting, then the categories. Only ones we have pages for.
    private static let categories: [(page: String, title: String, glyph: Int, fallback: String)] = [
        ("personalization", "Personalization", 0xE771, "paintbrush"),
        ("update", "Updates", 0xE895, "arrow.triangle.2.circlepath")]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings").font(Theme.font(12)).padding(.bottom, 10)
                HStack(spacing: 12) {
                    Glyph(code: 0xE77B, fallback: "person", size: 26)
                        .frame(width: 60, height: 60).background(Color(white: 0.85), in: Circle()).foregroundStyle(.black)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSFullUserName()).font(Theme.font(14)).lineLimit(1)
                        Text("Local Account").font(Theme.font(12)).foregroundStyle(Color(white: 0.7))
                    }
                }
                .padding(.bottom, 12)
                HStack {
                    TextField("Find a setting", text: $query).textFieldStyle(.plain)
                    Glyph(code: 0xE721, fallback: "magnifyingglass", size: 12).foregroundStyle(Color(white: 0.7))
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.3)).frame(height: 1).padding(.horizontal, 1) }
                .padding(.bottom, 8)
                if query.isEmpty {
                    ForEach(Self.categories, id: \.page) { item in
                        navItem(item.title, glyph: item.glyph, fallback: item.fallback, selected: category == item.page) { settings.page = item.page }
                    }
                } else {
                    let found = settingsMatches(query)
                    if found.isEmpty { Text("No results").foregroundStyle(Color(white: 0.7)).padding(10) }
                    ForEach(found, id: \.title) { hit in
                        navItem(hit.title, selected: false) { settings.page = hit.page; query = "" }
                    }
                }
                Spacer()
                Toggle(isOn: Binding(get: { settings.startsAtLogin }, set: settings.setStartAtLogin)) {
                    HStack(spacing: 14) { Glyph(code: 0xE7E8, fallback: "power"); Text("Start at login"); Spacer() }
                }
                .toggleStyle(.switch).padding(.horizontal, 12).frame(height: 36)
                navItem("Quit taskbar", glyph: 0xE7E8, fallback: "power", selected: false) { NSApp.terminate(nil) }
            }
            .padding(14).frame(width: 260)

            ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    // The breadcrumb: Personalization > Taskbar, the parent a link back.
                    if let sub = Self.subpages[settings.page] {
                        Button { settings.page = "personalization" } label: { Text("Personalization").foregroundStyle(Color(white: 0.75)) }
                        Glyph(code: 0xE76C, fallback: "chevron.right", size: 14).foregroundStyle(Color(white: 0.75))
                        Text(sub)
                    } else {
                        Text(Self.categories.first { $0.page == settings.page }?.title ?? "Personalization")
                    }
                    Spacer()
                    Button(action: close) { Glyph(code: 0xE8BB, fallback: "xmark", size: 11).frame(width: 36, height: 28).contentShape(Rectangle()) }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close settings")
                }
                .font(Theme.font(26))
                switch settings.page {
                case "taskbar": taskbarPage
                case "colors": colorsPage
                case "update": updatePage
                default: personalizationPage
                }
                Spacer()
            }
            }
            .padding(20)
        }
        .buttonStyle(.plain)
        .font(Theme.font(13))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background {
            if isWindows11 { Mica(corners: [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
            else { Color(white: 0.125) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.14)))
    }

    private static let subpages = ["taskbar": "Taskbar", "colors": "Colors"]
    /// The left-pane category a page belongs to.
    private var category: String { Self.subpages[settings.page] != nil ? "personalization" : settings.page }

    /// A left-pane entry; the chosen one gets a faint fill and the accent pill at its left edge.
    private func navItem(_ title: String, glyph: Int? = nil, fallback: String = "", selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if let glyph { Glyph(code: glyph, fallback: fallback) }
                Text(title).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Color.white.opacity(selected ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(Theme.underline).frame(width: 3, height: 16) }
            }
            .hoverFill()
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var colorsPage: some View {
        row("Show accent color on Start and taskbar", "Uses your Mac's accent color") {
            Toggle("", isOn: Binding(get: { UserDefaults.standard.bool(forKey: "accentOnStartTaskbar") },
                                     set: { UserDefaults.standard.set($0, forKey: "accentOnStartTaskbar"); settings.objectWillChange.send() }))
                .toggleStyle(.switch).labelsHidden()
        }
    }

    private var updatePage: some View {
        VStack(spacing: 2) {
        row("Check for updates", "Looks for a newer version of the taskbar") {
            Button("Check for updates") { Updater.check(asked: true) }.buttonStyle(.bordered)
        }
        row("Start the taskbar when you log in") { Toggle("", isOn: Binding(get: { settings.startsAtLogin }, set: settings.setStartAtLogin)).toggleStyle(.switch).labelsHidden() }
        row("Exit taskbar") {
            Button("Exit taskbar") { NSApp.terminate(nil) }.buttonStyle(.bordered)
        }
        }
    }

    @ViewBuilder private var personalizationPage: some View {
        Text("Theme").font(Theme.font(14))
        HStack(spacing: 16) {
            card("Windows 10", chosen: !settings.windows11, windows11: false)
            card("Windows 11 (dark)", chosen: settings.windows11, windows11: true)
        }
        VStack(spacing: 2) {
            Button { settings.page = "colors" } label: {
                row("Colors", "Accent color on Start and taskbar") { Glyph(code: 0xE76C, fallback: "chevron.right", size: 12) }
            }
            Button { settings.page = "taskbar" } label: {
                row("Taskbar", "Taskbar items, taskbar behaviors") { Glyph(code: 0xE76C, fallback: "chevron.right", size: 12) }
            }
        }
        Divider()
        if !peopleTBCharacterIDs.isEmpty { PeopleTBSettingsSection() }
    }

    /// Windows 11's Personalization > Taskbar, keeping only what a Mac taskbar can do:
    /// no flashing (macOS doesn't tell us), and no Copilot or "Share any window".
    @ViewBuilder private var taskbarPage: some View {
        Text("Taskbar items").font(Theme.font(14))
        VStack(spacing: 2) {
            row("Widgets") { toggle("taskbarWidgets") }
            row("Task view") { toggle("taskbarTaskView") }
            row("Search") {
                Picker("", selection: $search) { ForEach(TaskbarSearch.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                    .labelsHidden().fixedSize().buttonStyle(.bordered)
            }
        }
        Text("Taskbar behaviors").font(Theme.font(14))
        VStack(spacing: 2) {
            row("Taskbar alignment") {
                Picker("", selection: $alignment) { Text("Left").tag("left"); Text("Center").tag("center") }.labelsHidden().fixedSize().buttonStyle(.bordered)
            }
            row("Show badges on taskbar apps") { toggle("taskbarBadges") }
            row("Automatically hide the taskbar") { Toggle("", isOn: $settings.autoHide).toggleStyle(.switch).labelsHidden() }
            row("Show my taskbar on all displays") { Toggle("", isOn: $settings.allDisplays).toggleStyle(.switch).labelsHidden() }
            row("Select the far corner of the taskbar to show the desktop") { toggle("taskbarShowDesktop") }
        }
    }
    @AppStorage("taskbarSearch") private var search = TaskbarSearch.box.rawValue
    @AppStorage("taskbarAlignment") private var alignment = "center"

    private func toggle(_ key: String) -> some View {
        Toggle("", isOn: Binding(get: { UserDefaults.standard.object(forKey: key) as? Bool ?? true },
                                 set: { UserDefaults.standard.set($0, forKey: key); settings.objectWillChange.send() }))
            .toggleStyle(.switch).labelsHidden()
    }

    /// A Windows 11 settings card: title (and grey description) left, control right.
    private func row<Control: View>(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(Theme.font(12)).foregroundStyle(Color(white: 0.7)) }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 16).frame(minHeight: 60)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
    }

    private func card(_ title: String, chosen: Bool, windows11: Bool) -> some View {
        Button { settings.choose(windows11: windows11) } label: {
            VStack(spacing: 8) {
                Group {
                    if windows11, let url = Bundle.main.url(forResource: "win11-wallpaper", withExtension: "jpg"), let picture = NSImage(contentsOf: url) {
                        Image(nsImage: picture).resizable().scaledToFill()
                    } else {
                        Color(red: 0, green: 0.35, blue: 0.62)
                    }
                }
                .frame(width: 220, height: 124).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(chosen ? Color(red: 0.38, green: 0.8, blue: 1) : .clear, lineWidth: 3))
                Text(title)
            }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: - taskbar

/// Windows 11's Search choices, in its menu's order and wording.
enum TaskbarSearch: String, CaseIterable {
    case hidden, icon, label, box
    var title: String {
        switch self {
        case .hidden: "Hide"
        case .icon: "Search icon only"
        case .label: "Search icon and label"
        case .box: "Search box"
        }
    }
}

/// Start, search, Task View and apps centred together; the tray stays at the right.
struct Windows11Bar: View {
    let bar: Bar
    @ObservedObject var model: AppModel
    @ObservedObject var popup: Popup

    @AppStorage("taskbarSearch") private var search = TaskbarSearch.box.rawValue
    @AppStorage("taskbarTaskView") private var showTaskView = true
    @AppStorage("taskbarWidgets") private var showWidgets = true
    @AppStorage("taskbarAlignment") private var alignment = "center"

    var body: some View {
        // shortcut: with very many apps the centred group can run under the tray; add overflow if it happens.
        if alignment == "left" {
            // Left-aligned, Windows moves the weather over beside the tray.
            HStack(spacing: 0) {
                apps.padding(.leading, 12)
                Spacer()
                if showWidgets { WeatherButton() }
                TrayView(bar: bar, tray: bar.tray)
            }
        } else {
            ZStack {
                apps
                HStack(spacing: 0) {
                    if showWidgets { WeatherButton() }
                    Spacer()
                    TrayView(bar: bar, tray: bar.tray)
                }
            }
        }
    }

    private var apps: some View {
        HStack(spacing: 4) {
            square("Start", lit: popup.id == "start", action: bar.toggleStart) { Windows11Logo(size: 23) }
                .winMenu { bar.startButtonEntries() }
            switch TaskbarSearch(rawValue: search) ?? .box {
            case .box, .label:
                let box = search == TaskbarSearch.box.rawValue
                Button(action: bar.toggleStart) {
                    HStack(spacing: 8) {
                        Glyph(code: 0xE721, fallback: "magnifyingglass", size: 16).frame(width: 16)
                        Text("Search").font(Theme.font(14)).offset(x: 1, y: -1)   // Segoe sits low on macOS
                        if box { Spacer(minLength: 0) }
                    }
                    .padding(.horizontal, 12)
                    .foregroundStyle(Color(white: 0.8))
                    .frame(width: box ? 220 : nil, height: 32)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.08)))
                }
                .accessibilityLabel("Search")
            case .icon:
                square("Search", action: bar.toggleStart) { Glyph(code: 0xE721, fallback: "magnifyingglass", size: 18) }
            case .hidden:
                EmptyView()
            }
            if showTaskView {
                square("Task view", lit: TaskView.shared?.isOpen == true) {
                    bar.popup.close()
                    TaskView.shared?.toggle()
                } label: { TaskViewIcon() }
            }
            ForEach(model.items) { AppButton(bar: bar, model: model, item: $0) }
        }
        .fixedSize()
    }

    private func square<Label: View>(_ title: String, lit: Bool = false, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label().frame(width: 40, height: 40).hoverFill(lit ? Theme.hover : .clear)
        }
        .buttonStyle(PressDip())
        .accessibilityLabel(title)
    }
}

// MARK: - Start menu

/// Newest files directly inside `folders`, for the Recommended section.
func recentFiles(in folders: [URL], limit: Int, hiding hidden: Set<String> = []) -> [(url: URL, date: Date)] {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
    return folders.flatMap { folder in
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
    }
    .compactMap { url -> (url: URL, date: Date)? in
        guard !hidden.contains(url.path), let values = try? url.resourceValues(forKeys: keys), values.isDirectory != true,
              let date = values.contentModificationDate else { return nil }
        return (url, date)
    }
    .sorted { $0.date > $1.date }
    .prefix(limit).map { $0 }
}

/// Runs of an already sorted list that share a first letter; anything else goes under "#".
func letterGroups(_ names: [String]) -> [(letter: String, range: Range<Int>)] {
    var groups: [(letter: String, range: Range<Int>)] = []
    for (i, name) in names.enumerated() {
        let first = name.folding(options: .diacriticInsensitive, locale: nil).first
        let letter = first.map { $0.isLetter ? $0.uppercased() : "#" } ?? "#"
        if groups.last?.letter == letter { groups[groups.count - 1].range = groups[groups.count - 1].range.lowerBound..<(i + 1) }
        else { groups.append((letter, i..<(i + 1))) }
    }
    return groups
}

/// The Start menu's category names, from an app's Mac category.
func windowsCategory(_ uti: String?) -> String {
    let kind = uti?.replacingOccurrences(of: "public.app-category.", with: "") ?? ""
    if kind.hasSuffix("games") { return "Games" }
    switch kind {
    case "productivity", "business", "finance": return "Productivity"
    case "developer-tools": return "Developer Tools"
    case "graphics-design", "photography", "video", "music": return "Creativity"
    case "entertainment", "sports": return "Entertainment"
    case "social-networking": return "Social"
    case "utilities": return "Utilities & tools"
    case "news", "reference", "books", "education", "weather", "travel", "navigation": return "Information & reading"
    default: return "Other"
    }
}

/// When a Recommended file was touched, worded the way Start words it.
func recentLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "Just now" }
    if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
    if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600))h ago" }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_GB")
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
        format.dateFormat = "HH:mm"
        return "Yesterday at " + format.string(from: date)
    }
    format.dateFormat = "d MMM"
    return format.string(from: date)
}

/// What Pinned shows before anything has been pinned by hand.
let defaultStartPins = ["/Applications/Safari.app", "/System/Applications/Mail.app", "/System/Applications/Calendar.app",
    "/System/Applications/Photos.app", "/System/Applications/Music.app", "/System/Applications/App Store.app",
    "/System/Applications/Notes.app", "/System/Applications/Reminders.app", "/System/Applications/Maps.app",
    "/System/Applications/Messages.app", "/System/Applications/Calculator.app", "/System/Applications/System Settings.app",
    "/System/Applications/TextEdit.app", "/System/Applications/Preview.app", "/System/Applications/Weather.app",
    "/System/Applications/Clock.app", "/System/Applications/FaceTime.app", "/System/Applications/Utilities/Terminal.app"]
    .filter { FileManager.default.fileExists(atPath: $0) }

struct Windows11Start: View {
    let bar: Bar
    @ObservedObject var start: StartModel
    @State private var allRecent = false
    @State private var allPins = false
    @AppStorage("accentOnStartTaskbar") private var accentSurfaces = false
    @AppStorage("startView") private var layout = "Category"
    @State private var categories: [(name: String, apps: [InstalledApp])] = []
    @State private var openCategory: String?
    @State private var recent: [(url: URL, date: Date)] = []
    @FocusState private var searching: Bool

    private var found: [InstalledApp] { bestFirst(start.apps, start.query) { $0.name } }
    private var pins: [String] { start.tiles.isEmpty ? Array(defaultStartPins.prefix(16)) : start.tiles }
    private static let columns = Array(repeating: GridItem(.fixed(96), spacing: 0), count: 8)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Glyph(code: 0xE721, fallback: "magnifyingglass", size: 16).frame(width: 16)
                    .foregroundStyle(LinearGradient(colors: [Theme.rgb(110, 220, 150), Theme.rgb(40, 140, 240)], startPoint: .topLeading, endPoint: .bottomTrailing))
                TextField("Search for apps, settings, and documents", text: $start.query)
                    .textFieldStyle(.plain)
                    .font(Theme.font(13))
                    .focused($searching)
                    .onSubmit { if let first = found.first { open(first.url) } }
            }
            .padding(.horizontal, 16).frame(height: 32)
            .background(Color.black.opacity(0.23), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09)))
            .padding(.horizontal, 32).padding(.top, 16).padding(.bottom, 16)
            Color.white.opacity(0.06).frame(height: 1)

            if !start.query.isEmpty { results } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                        // Windows 11 (25H2) shows two rows of pins, and Show all for the rest, as Recommended does.
                        heading("Pinned", button: pins.count > 16 ? (allPins ? "‹  Show less" : "Show all  ›") : nil) { allPins.toggle() }
                            .padding(.top, 28)
                        LazyVGrid(columns: Self.columns, spacing: 0) {
                            ForEach(allPins ? pins : Array(pins.prefix(16)), id: \.self) { tile(InstalledApp(url: URL(fileURLWithPath: $0))) }
                        }
                        heading("Recommended", button: recent.count > 6 ? (allRecent ? "‹  Show less" : "Show all  ›") : nil) { allRecent.toggle() }
                            .padding(.top, 35)
                        recommended(allRecent ? recent : Array(recent.prefix(6))).padding(.leading, 52).padding(.trailing, 12)
                        heading("All", button: "View: \(layout)  ⌄") {
                            WindowsMenu.shared.show(["Category", "Grid", "List"].map { name in
                                MenuEntry(name, checked: layout == name) { layout = name; openCategory = nil }
                            }, light: false)
                        }.padding(.top, 37)
                        allApps
                }
                .padding(.bottom, 16)
            }
            }

            footer
        }
        .buttonStyle(.plain)
        .onAppear {
            searching = true
            categories = Dictionary(grouping: start.apps) {
                windowsCategory(Bundle(url: $0.url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String)
            }.map { (name: $0.key, apps: $0.value) }.sorted { ($1.apps.count, $0.name) < ($0.apps.count, $1.name) }
            loadRecent()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(accentSurfaces ? Theme.accentSurface : Theme.panel)
    }

    /// Windows search: the best match and other apps on the left, what Enter will open on the right.
    private var results: some View {
        HStack(alignment: .top, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let best = found.first {
                        Text("Best match").font(Theme.font(14)).bold().padding(.vertical, 8)
                        result(best, size: 32, height: 60, base: Color.white.opacity(0.08))
                        if found.count > 1 { Text("Apps").font(Theme.font(14)).bold().padding(.vertical, 8) }
                        ForEach(found.dropFirst()) { result($0, size: 20, height: 36) }
                    } else {
                        Text("No results for \u{201C}\(start.query)\u{201D}").padding(.vertical, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 330)
            if let best = found.first {
                VStack(spacing: 8) {
                    Image(nsImage: best.icon).resizable().frame(width: 64, height: 64).padding(.top, 32)
                    Text(best.name).font(Theme.font(18)).lineLimit(2).multilineTextAlignment(.center)
                    Text("App").foregroundStyle(.secondary)
                    Color.white.opacity(0.08).frame(height: 1).padding(.vertical, 12)
                    Button { open(best.url) } label: {
                        HStack(spacing: 12) {
                            Glyph(code: 0xE8A7, fallback: "arrow.up.forward.square", size: 14)
                            Text("Open")
                            Spacer()
                        }
                        .padding(.horizontal, 12).frame(height: 32).hoverFill()
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 24).padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func result(_ app: InstalledApp, size: CGFloat, height: CGFloat, base: Color = .clear) -> some View {
        Button { open(app.url) } label: {
            HStack(spacing: 12) {
                Image(nsImage: app.icon).resizable().frame(width: size, height: size)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).lineLimit(1)
                    if height > 40 { Text("App").foregroundStyle(.secondary).font(Theme.font(11)) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: height).hoverFill(base)
        }
        .winMenu { start.pinEntries(app.id, bar: bar) }
    }

    @ViewBuilder private var allApps: some View {
        if layout == "Category" { categoryView } else { letterView }
    }

    /// Every app under its first letter, numbers and symbols together first.
    private var letterView: some View {
        ForEach(letterGroups(start.apps.map(\.name)), id: \.letter) { group in
            let apps = start.apps[group.range]
            Text(group.letter).font(Theme.font(13)).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 64).frame(height: 34).padding(.bottom, 6)
            if layout == "Grid" {
                LazyVGrid(columns: Self.columns, spacing: 0) { ForEach(apps) { tile($0) } }
            } else {
                ForEach(apps) { row($0) }
            }
        }
    }

    /// Four cards a row; a card's small cluster opens the rest of that category.
    @ViewBuilder private var categoryView: some View {
        if let open = categories.first(where: { $0.name == openCategory }) {
            heading(open.name, button: "‹  Back") { openCategory = nil }
            LazyVGrid(columns: Self.columns, spacing: 0) { ForEach(open.apps) { tile($0) } }
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(156), spacing: 26), count: 4), spacing: 18) {
                ForEach(categories, id: \.name) { category in
                    VStack(spacing: 10) {
                        card(category.name, category.apps)
                            .frame(width: 156, height: 156)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08)))
                        Text(category.name).font(Theme.font(12)).lineLimit(1)
                    }
                }
            }
        }
    }

    private func card(_ name: String, _ apps: [InstalledApp]) -> some View {
        let big = apps.count > 4 ? 3 : apps.count
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 6), count: 2), spacing: 6) {
            ForEach(apps.prefix(big)) { app in
                Button { open(app.url) } label: {
                    Image(nsImage: app.icon).resizable().frame(width: 34, height: 34).frame(width: 64, height: 64).hoverFill()
                }
                .accessibilityLabel(app.name)
                .winMenu { start.pinEntries(app.id, bar: bar) }
            }
            if apps.count > big {
                Button { openCategory = name } label: {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(16), spacing: 2), count: 2), spacing: 2) {
                        ForEach(apps.dropFirst(big).prefix(4)) { Image(nsImage: $0.icon).resizable().frame(width: 16, height: 16) }
                    }
                    .frame(width: 64, height: 64).hoverFill()
                }
                .accessibilityLabel("All \(name) apps")
            }
        }
    }

    /// Files taken off Recommended stay where they are on disk.
    private var hiddenRecent: Set<String> { Set(UserDefaults.standard.stringArray(forKey: "hiddenRecent") ?? []) }

    private func loadRecent() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        recent = recentFiles(in: ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) }, limit: 18, hiding: hiddenRecent)
    }

    private func removeFromRecent(_ url: URL) {
        UserDefaults.standard.set(Array(hiddenRecent.union([url.path])), forKey: "hiddenRecent")
        loadRecent()   // the next newest file moves up into the gap
    }

    private func heading(_ title: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(Theme.font(14)).bold()
            Spacer()
            if let button {
                Button(action: action) {
                    Text(button).padding(.horizontal, 10).frame(height: 24).hoverFill()
                }
            }
        }
        .padding(.leading, 63).padding(.trailing, 54).padding(.bottom, 16)
    }

    private func open(_ url: URL) {
        bar.popup.close()
        if url.lastPathComponent == "Finder.app" { bar.openFileExplorer() } else { NSWorkspace.shared.open(url) }
    }

    private func tile(_ app: InstalledApp) -> some View {
        Button { open(app.url) } label: {
            VStack(spacing: 4) {
                Image(nsImage: app.icon).resizable().frame(width: 32, height: 32)
                Text(app.name).font(Theme.font(12)).lineLimit(2).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 4).padding(.top, 12).frame(width: 96, height: 84, alignment: .top).hoverFill()
        }
        .winMenu { start.pinEntries(app.id, bar: bar) }
    }

    private func recommended(_ files: [(url: URL, date: Date)]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(248), spacing: 8), count: 3), alignment: .leading, spacing: 6) {
            ForEach(files, id: \.url) { file in
                Button { open(file.url) } label: {
                    HStack(spacing: 12) {
                        Image(nsImage: Files.icon(FileEntry(url: file.url, name: "", modified: nil, type: "", size: nil, isFolder: false)))
                            .resizable().scaledToFit().frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.url.lastPathComponent).lineLimit(1)
                            Text(recentLabel(file.date)).foregroundStyle(.secondary).font(Theme.font(11))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).frame(height: 50).hoverFill()
                }
                .winMenu {
                    [MenuEntry("Open") { open(file.url) }, MenuEntry("Remove from this list") { removeFromRecent(file.url) }]
                }
            }
        }
    }

    private func row(_ app: InstalledApp) -> some View {
        Button { open(app.url) } label: {
            HStack(spacing: 20) {
                Image(nsImage: app.icon).resizable().frame(width: 24, height: 24)
                Text(app.name).font(Theme.font(12)).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 40).hoverFill()
        }
        .padding(.horizontal, 52)
        .winMenu { start.pinEntries(app.id, bar: bar) }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { WindowsMenu.shared.show(accountEntries(), light: false) } label: {
                HStack(spacing: 14) {
                    Glyph(code: 0xE77B, fallback: "person", size: 15)
                        .frame(width: 30, height: 30).background(Color(white: 0.85), in: Circle()).foregroundStyle(.black)
                    Text(NSFullUserName())
                }
                .padding(.horizontal, 12).frame(height: 40).hoverFill()
            }
            Spacer()
            Button {
                WindowsMenu.shared.show([MenuEntry("Sleep") { sleepNow() }, MenuEntry("Shut down") { power("aevtrsdn") },
                                         MenuEntry("Restart") { power("aevtrrst") }], light: false)
            } label: {
                Glyph(code: 0xE7E8, fallback: "power").frame(width: 40, height: 40).hoverFill()
            }
            .accessibilityLabel("Power")
        }
        .padding(.horizontal, 52).frame(height: 64)
        .overlay(alignment: .top) { Color.black.opacity(0.14).frame(height: 1) }
    }
}
