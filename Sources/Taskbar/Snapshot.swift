import AppKit
import SwiftUI

/// `--snapshot <folder>`: draws each surface offscreen at one pixel per point, to lay over Windows
/// screenshots taken at 100% scaling. Run it through snapshot.sh, which gives it its own settings.
func snapshot(into folder: URL) {
    for font in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
        CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
    }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        draw("bar", 1920, barHeight, TaskbarView(bar: bar, model: bar.model, popup: bar.popup))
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
        draw("quick", 360, 387, QuickSettings(tray: bar.tray, open: { _ in }))
        draw("sound", 360, 387, SoundPage(tray: bar.tray, back: {}, open: { _ in }))
        draw("calendar", 280, 330, CalendarFlyout(tray: bar.tray))
        draw("notifications", 360, win11 ? 968 : 1040, NotificationPanel(store: bar.tray.store, doNotDisturb: false) {})
        draw("menu", 200, win11 ? 109 : 97, MenuView(entries: [MenuEntry("Google Chrome") {}, MenuEntry("Pin to taskbar") {}, .separator, MenuEntry("Close window") {}],
                                                   light: false, state: MenuState()).modifier(Flyout()))
        draw("tooltip", 140, win11 ? 30 : 24, TooltipView(text: "File Explorer"))
        draw("overflow", 208, 88, OverflowGrid(bar: bar, tray: bar.tray, columns: 5))
    }
}
