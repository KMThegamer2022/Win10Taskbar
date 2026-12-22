import CoreImage
import AppKit
import SwiftUI

/// `--snapshot <folder>`: draws each surface offscreen at one pixel per point, to lay over Windows
/// screenshots taken at 100% scaling. Run it through snapshot.sh, which gives it its own settings.
func snapshot(into folder: URL) {
    for font in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
        CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
    }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // Mica as it would sit on the 3440x1440 screen the reference recording was made on.
    if let url = Bundle.main.url(forResource: "win11-wallpaper", withExtension: "jpg"), let wallpaper = CIImage(contentsOf: url),
       let mica = micaImage(wallpaper, screen: CGSize(width: 3440, height: 1440)) {
        try? NSBitmapImageRep(cgImage: mica).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("mica.png"))
    }
    for theme in ["win11", "win10"] {
        UserDefaults.standard.set(theme, forKey: "theme")
        let bar = Bar()
        bar.start.reload()
        bar.model.refresh()
        func draw<V: View>(_ name: String, _ width: CGFloat, _ height: CGFloat, _ view: V) {
            let styled = view.environment(\.colorScheme, .dark).foregroundStyle(.white).font(Theme.font(12))
                .buttonStyle(.plain).frame(width: width, height: height).background(Color(white: 0.13))
            let host = NSHostingView(rootView: styled)
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = NSSize(width: width, height: height)
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(theme)-\(name).png"))
            window.orderOut(nil)
        }
        let win11 = theme == "win11"
        if win11 { Weather.shared.now = .init(temperature_2m: 9, weather_code: 3, is_day: 0) }
        draw("bar", 1920, barHeight, TaskbarView(bar: bar, model: bar.model, popup: bar.popup))
        if win11 {
            UserDefaults.standard.set(true, forKey: "accentOnStartTaskbar")
            draw("bar-accent", 1920, barHeight, TaskbarView(bar: bar, model: bar.model, popup: bar.popup))
            UserDefaults.standard.removeObject(forKey: "accentOnStartTaskbar")
            // The Taskbar settings variants, then back to the defaults.
            for (name, search, alignment) in [("bar-left-icon", "icon", "left"), ("bar-label", "label", "center")] {
                UserDefaults.standard.set(search, forKey: "taskbarSearch")
                UserDefaults.standard.set(alignment, forKey: "taskbarAlignment")
                draw(name, 1920, barHeight, TaskbarView(bar: bar, model: bar.model, popup: bar.popup))
            }
            ["taskbarSearch", "taskbarAlignment"].forEach(UserDefaults.standard.removeObject)
        }
        if win11 {
            for layout in ["Category", "Grid", "List"] {
                UserDefaults.standard.set(layout, forKey: "startView")
                draw("start-\(layout)", 832, 864, Windows11Start(bar: bar, start: bar.start))
            }
            bar.start.query = "ca"
            draw("start-search", 832, 864, Windows11Start(bar: bar, start: bar.start))
            bar.start.query = ""
        } else {
            draw("start", 648, 520, StartMenuView(bar: bar, start: bar.start))
        }
        if let item = bar.model.items.first(where: { !$0.windows.isEmpty }) {
            draw("preview", CGFloat(min(item.windows.count, 3)) * previewCardWidth + 8, previewHeight, PreviewStrip(bar: bar, model: bar.model, itemID: item.id))
        }
        draw("quick", 360, 387, QuickSettings(tray: bar.tray, open: { _ in }))
        if win11 {
            NowPlaying.shared.track = .init(title: "Lords of the Boards", artist: "Guano Apes", bundleID: "com.apple.Music", playing: false)
            draw("media", 360, 178, MediaCard())
        }
        draw("sound", 360, 387, SoundPage(tray: bar.tray, back: {}, open: { _ in }))
        draw("calendar", 280, 330, CalendarFlyout(tray: bar.tray))
        draw("notifications", win11 ? 334 : 360, win11 ? 968 : 1040, NotificationPanel(store: bar.tray.store, doNotDisturb: false) {})
        draw("menu", 200, win11 ? 109 : 97, MenuView(entries: [MenuEntry("Google Chrome") {}, MenuEntry("Pin to taskbar") {}, .separator, MenuEntry("Close window") {}],
                                                   light: false, state: MenuState()).modifier(Flyout()))
        let fileMenu = [MenuEntry("Cut", glyph: 0xE8C6) {}, MenuEntry("Copy", glyph: 0xE8C8) {}, MenuEntry("Rename", glyph: 0xE8AC) {},
                        MenuEntry("Share", glyph: 0xE72D) {}, MenuEntry("Delete", glyph: 0xE74D) {}, MenuEntry("Open") {},
                        MenuEntry("Compress to ZIP file") {}, MenuEntry("Copy as path") {}, MenuEntry("Properties") {}, .separator, MenuEntry("Open in Finder") {}]
        draw("filemenu", 200, 6 + 5 * (win11 ? 32 : 28) + 7 + 47, MenuView(entries: fileMenu, light: false, state: MenuState()).modifier(Flyout()))
        Settings.shared.page = "taskbar"
        draw("settings", 880, 560, SettingsView(settings: .shared) {})
        Settings.shared.page = "personalization"
        draw("settings-personalization", 880, 560, SettingsView(settings: .shared) {})
        Settings.shared.page = "update"
        draw("settings-update", 880, 560, SettingsView(settings: .shared) {})
        Settings.shared.page = "taskbar"
        // Explorer over a scratch folder of its own, so the picture is the same every time.
        let sample = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-snapshot", isDirectory: true)
        try? FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
        for (name, bytes) in [("Notes.txt", 2_000), ("Budget.csv", 40_000), ("Report.pdf", 900_000), ("zebra.txt", 0)] {
            let url = sample.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: Data(count: bytes)) }
        }
        let tabs = TabState()
        tabs.current.go(sample)
        tabs.current.groupBy = .type
        draw("explorer-grouped", 940, 420, ExplorerView(tabs: tabs, state: CaptionState()))
        tabs.current.groupBy = nil
        tabs.current.largeIcons = true
        tabs.current.showExtensions = false
        draw("explorer-icons", 940, 420, ExplorerView(tabs: tabs, state: CaptionState()))
        let fakeApps = [("/System/Applications/Notes.app", "Notes", "Shopping list"), ("/Applications/Safari.app", "Safari", "Start Page"),
                        ("/System/Applications/Calendar.app", "Calendar", "December 2026")].enumerated().map { i, app in
            let item = AppItem(url: URL(fileURLWithPath: app.0), name: app.1, app: nil, windows: [], active: false, open: true, badge: nil)
            return (window: Win(id: CGWindowID(900_000 + i), element: AXUIElementCreateSystemWide(), title: app.2, minimized: false), item: item)
        }
        // Pictures shaped like the screenshot's three windows: wide, narrow, wide.
        let shapes: [CGSize] = [CGSize(width: 425, height: 223), CGSize(width: 257, height: 223), CGSize(width: 428, height: 223)]
        var fakeShots: [CGWindowID: NSImage] = [:]
        for (i, shape) in shapes.enumerated() {
            fakeShots[CGWindowID(900_000 + i)] = NSImage(size: shape, flipped: false) { rect in
                NSColor(white: win11 ? 0.2 : 0.98, alpha: 1).setFill(); rect.fill()
                NSColor(white: win11 ? 0.3 : 0.85, alpha: 1).setFill(); NSRect(x: 0, y: rect.height - 24, width: rect.width, height: 24).fill()
                return true
            }
        }
        let altTab = AltTab.preview(fakeApps, shots: fakeShots, visibleHeight: 875)   // a laptop screen
        draw("alttab", altTab.size.width, altTab.size.height, altTab.view)
        draw("taskview", 1440, 900 - barHeight, TaskView.preview(fakeApps, shots: fakeShots, size: CGSize(width: 1440, height: 900 - barHeight)))
        draw("snap", 312, 148, SnapFlyout { _ in })
        for (name, body) in [("toast", "Your file has finished downloading."),
                             ("toast-long", "The meeting moved to 3 pm. Bring the printed agenda, the budget sheet and last week's notes, and tell the others in the team.")] {
            let toast = ToastView(notice: Notice(id: name, bundleID: "com.apple.mail", title: "Sam", body: body, date: Date()), open: {}, close: {})
            let height = ceil(NSHostingView(rootView: toast.font(Theme.font(12))).fittingSize.height)
            draw(name, 364, height, toast)
        }
        draw("tooltip", 140, win11 ? 30 : 24, TooltipView(text: "File Explorer"))
        let home = FileManager.default.homeDirectoryForCurrentUser
        draw("folders", 360, 56, HStack(spacing: 8) {
            ForEach(["Desktop", "Documents", "Downloads", "Music", "Pictures", "Movies"], id: \.self) { name in
                Image(nsImage: Files.icon(FileEntry(url: home.appendingPathComponent(name, isDirectory: true), name: name, modified: nil, type: "", size: nil, isFolder: true))).resizable().frame(width: 48, height: 48)
            }
        }.padding(4).background(Color(white: 0.1)))
        draw("overflow", 208, 88, OverflowGrid(bar: bar, tray: bar.tray, columns: 5))
    }
}
