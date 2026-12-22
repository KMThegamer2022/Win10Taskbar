import AppKit
import SwiftUI

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

func windowID(_ element: AXUIElement) -> CGWindowID? {
    var id = CGWindowID()
    return _AXUIElementGetWindow(element, &id) == .success ? id : nil
}

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> UInt32
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ connection: UInt32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ connection: UInt32) -> Unmanaged<CFArray>?

var barHeight: CGFloat { isWindows11 ? 48 : 40 }

/// Processes that own a real window on any Space. A window closed with the red button is on none.
private func pidsWithWindows() -> Set<pid_t> {
    var result: Set<pid_t> = []
    for info in CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
        guard info[kCGWindowLayer as String] as? Int == 0,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, !result.contains(pid),
              let id = info[kCGWindowNumber as String] as? Int,
              let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              bounds["Width"] ?? 0 > 100, bounds["Height"] ?? 0 > 100 else { continue }
        let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [id] as CFArray)?.takeRetainedValue() as? [Int]
        if spaces?.isEmpty == false { result.insert(pid) }
    }
    return result
}

/// Displays showing a full-screen Space, whichever app has focus.
/// IDs are display UUIDs, or "Main" when "Displays have separate Spaces" is off.
private func displaysInFullScreenSpace() -> Set<String> {
    let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] ?? []
    return Set(displays.compactMap { display in
        (display["Current Space"] as? [String: Any])?["type"] as? Int == 4 ? display["Display Identifier"] as? String : nil
    })
}

extension NSScreen {
    var displayUUID: String {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return "" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The display the mouse is on: popups and drops belong to that taskbar.
    static var underMouse: NSScreen? {
        screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? screens.first
    }
}

/// AppKit measures from the bottom of the primary display, Accessibility from its top.
func axRect(_ frame: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
}

/// How many slots a button at `index` slides while the button at `from` is dragged towards `to`.
func shift(_ index: Int, from: Int, to: Int) -> Int {
    if from < to, index > from, index <= to { return -1 }
    if to < from, index >= to, index < from { return 1 }
    return 0
}

struct Win: Identifiable, Equatable {
    let id: CGWindowID
    let element: AXUIElement
    let title: String
    let minimized: Bool
}

struct AppItem: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let name: String
    let app: NSRunningApplication?
    var windows: [Win]
    let active: Bool
    /// Has a window somewhere; running with every window closed counts as closed, as on Windows.
    let open: Bool
    let badge: String?
    var icon: NSImage { appIcon(url) }
}

/// New frame for a window that would sit under the bar, in top-left coordinates. nil = leave it alone.
func clamped(_ frame: CGRect, screen: CGRect, bar: CGFloat = barHeight) -> CGRect? {
    guard bar > 0 else { return nil }
    let barTop = screen.maxY - bar
    guard screen.contains(CGPoint(x: frame.midX, y: frame.minY)), frame.maxY > barTop else { return nil }
    var result = frame
    if barTop - frame.minY >= 100 {
        result.size.height = barTop - frame.minY
    } else {
        result.origin.y = barTop - frame.height
    }
    return result
}

/// `list` with `item` moved to `index` (clamped).
func moved(_ list: [String], _ item: String, to index: Int) -> [String] {
    guard let from = list.firstIndex(of: item) else { return list }
    var result = list
    result.remove(at: from)
    result.insert(item, at: max(0, min(index, result.count)))
    return result
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func axValue<T>(_ element: AXUIElement, _ name: String, _ type: AXValueType, _ empty: T) -> T? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
          let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    var result = empty
    return AXValueGetValue(raw as! AXValue, type, &result) ? result : nil
}

/// What to print on a badge: a count capped at "9+", "" for a plain dot, nil for none.
func badgeText(_ label: String?) -> String? {
    guard let label, !label.isEmpty else { return nil }
    guard let count = Int(label) else { return label == "•" ? "" : String(label.prefix(3)) }
    return count > 9 ? "9+" : count > 0 ? String(count) : nil
}

/// All the badges added up, for the circle after the Windows 11 clock. A plain dot counts as one.
func unreadTotal<S: Sequence>(_ badges: S) -> String? where S.Element == String {
    badgeText(String(badges.reduce(0) { $0 + ($1.isEmpty ? 1 : Int($1) ?? 10) }))
}

/// Badges apps put on their Dock icons, by app path. The hidden Dock still keeps them.
private func dockBadges() -> [String: String] {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
    let lists: [AXUIElement] = attribute(AXUIElementCreateApplication(dock.processIdentifier), kAXChildrenAttribute) ?? []
    var result: [String: String] = [:]
    for list in lists {
        for item in attribute(list, kAXChildrenAttribute) as [AXUIElement]? ?? [] {
            if let url: URL = attribute(item, kAXURLAttribute), let badge = badgeText(attribute(item, "AXStatusLabel")) {
                result[url.path] = badge
            }
        }
    }
    return result
}

struct ScreenWindow {
    let pid: pid_t
    let layer: Int
    let alpha: Double
    let size: CGSize
}

/// When `front` holds the keyboard but shows nothing (Crisp keeps an invisible panel on every Space),
/// the app whose window is actually on top. `windows` are on screen, front to back.
func focusTarget(front: pid_t, windows: [ScreenWindow], regular: Set<pid_t>) -> pid_t? {
    // The menu bar icon (status level) doesn't count as something to type into.
    let visible = windows.filter { $0.alpha > 0.01 && $0.layer != Int(CGWindowLevelForKey(.statusWindow)) }
    guard !regular.contains(front), !visible.contains(where: { $0.pid == front }) else { return nil }
    return visible.first { $0.layer == 0 && regular.contains($0.pid) && $0.size.width > 100 && $0.size.height > 100 }?.pid
}

private func returnStolenFocus() {
    guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return }
    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        .compactMap { info -> ScreenWindow? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return ScreenWindow(pid: pid, layer: layer, alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                                size: CGSize(width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0))
        }
    let regular = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
    guard let pid = focusTarget(front: front.processIdentifier, windows: windows, regular: regular) else { return }
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    NSRunningApplication(processIdentifier: pid)?.activate()
}

/// Only right after a Space switch, so a menu the user opens is never interfered with.
private func checkFocusAfterSpaceSwitch() {
    for delay in [0.3, 0.8, 1.5] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { returnStolenFocus() }
    }
}

/// Whether the front app's button lights up. macOS keeps an app in front after its window is minimized;
/// Windows lights nothing until you pick a window. `focused` is whether the focused window is minimized, nil if none.
func showsActive(focused: Bool?, anyMinimized: Bool) -> Bool {
    if let focused { return !focused }
    return !anyMinimized
}

/// Mac's minimize always animates towards its Dock, which can't be switched off or aimed. Hiding an app has no
/// animation at all, so with only one window up that is used instead. With more, only a real minimize will do.
func minimizeWindow(_ window: AXUIElement) {
    var pid: pid_t = 0
    AXUIElementGetPid(window, &pid)
    let app = AXUIElementCreateApplication(pid)
    let up = (attribute(app, kAXWindowsAttribute) as [AXUIElement]? ?? []).filter { attribute($0, kAXMinimizedAttribute) != true }
    if up.count == 1, AXUIElementSetAttributeValue(app, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success { return }
    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
}

extension Notification.Name { static let windowsChanged = Notification.Name("windowsChanged") }

let dragSettle = 0.2

final class AppModel: ObservableObject {
    @Published var unread: String?
    @Published var items: [AppItem] = []
    @Published var fullScreen: Set<String> = []
    @Published var pins: [String] = UserDefaults.standard.stringArray(forKey: "pins") ?? [] {
        didSet { UserDefaults.standard.set(pins, forKey: "pins"); refresh() }
    }
    /// Left-to-right button order, pinned and running alike. Changed by dragging.
    private var order: [String] = UserDefaults.standard.stringArray(forKey: "order") ?? [] {
        didSet { if order != oldValue { UserDefaults.standard.set(order, forKey: "order") } }
    }
    /// The button being dragged: where it started, where it would land, and how far the mouse has moved.
    @Published var drag: (id: String, from: Int, to: Int, offset: CGFloat)?
    /// Let go and gliding into place.
    @Published var settling = false
    private var dragSlot: CGFloat = 0
    private var timer: Timer?
    private var spaceTimer: Timer?
    private var onScreen: Set<CGWindowID> = []

    /// Cheap enough for the fast timer: refresh as soon as a window appears or leaves, not at the next poll.
    private func checkWindows() {
        if isSliding || systemQuiet { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let now = Set(list.filter { $0[kCGWindowLayer as String] as? Int == 0 }.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        guard now != onScreen else { return }
        onScreen = now
        refresh()
    }

    init() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2)   // a hung app must not freeze the bar
        // shortcut: polling, switch to AXObserver notifications if CPU use shows up
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.refresh() }
        // Cheap and frequent: the bar must be gone as soon as a full-screen Space shows.
        spaceTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.checkFullScreen()
            self?.checkWindows()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.checkFullScreen()
            self?.refresh()
            checkFocusAfterSpaceSwitch()
        }
        NotificationCenter.default.addObserver(forName: .windowsChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func checkFullScreen() {
        let full = displaysInFullScreenSpace()
        systemQuiet = !full.isEmpty   // a game has the display: the polling stands down until it leaves
        if full != fullScreen {
            fullScreen = full
            noteRepair(full.isEmpty ? "full-screen app gone: polling resumed" : "full-screen app showing: polling paused \(full)")
            checkFocusAfterSpaceSwitch()
        }
    }

    private var refreshWaiting = false

    func refresh() {
        // Over a full-screen game: the Accessibility walk would land on the game's own main thread.
        guard !systemQuiet else { return }
        // Late rather than dropped: a click or app switch may be why it was asked for.
        if isSliding {
            // One catch-up only: a long scroll must not queue a pile of them to run at once.
            if !refreshWaiting {
                refreshWaiting = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refreshWaiting = false; self?.refresh() }
            }
            return
        }
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid() && $0.bundleURL != nil
        }
        let paths = running.map { appPath($0.bundleURL!.path, id: $0.bundleIdentifier, pins: pins) }
        let byPath = Dictionary(zip(paths, running), uniquingKeysWith: { first, _ in first })
        var nextOrder = order.filter { byPath[$0] != nil || pins.contains($0) }
        for path in pins + paths where !nextOrder.contains(path) { nextOrder.append(path) }
        order = nextOrder

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let withWindows = pidsWithWindows()
        let badges = dockBadges()
        let total = unreadTotal(badges.values)
        if total != unread { unread = total }
        let next = order.compactMap { path -> AppItem? in
            let app = byPath[path]
            let url = URL(fileURLWithPath: path)
            let list = app.map(windows(of:)) ?? []
            // AX only lists the current Space, so also ask the window server about the others.
            let open = app.map { !list.isEmpty || withWindows.contains($0.processIdentifier) } ?? false
            // File Explorer is always on the bar, as on Windows; it stands where Finder would.
            let explorer = url.lastPathComponent == "Finder.app"
            if !open, !pins.contains(path), !explorer { return nil }
            let shown = open || (explorer && Explorer.shared.isOpen)
            return AppItem(url: url,
                           name: explorer ? "File Explorer" : app?.localizedName ?? url.deletingPathExtension().lastPathComponent,
                           app: app,
                           windows: list,
                           active: (open && app?.processIdentifier == front && app?.isHidden == false && isLit(app!, list)) || (explorer && Explorer.shared.isKey),
                           open: shown,
                           badge: open ? badges[path] ?? badges[app?.bundleURL?.path ?? path] : nil)
        }
        if next != items { items = next }
    }

    private func isLit(_ app: NSRunningApplication, _ windows: [Win]) -> Bool {
        let focused: AXUIElement? = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute)
        return showsActive(focused: focused.map { attribute($0, kAXMinimizedAttribute) ?? false }, anyMinimized: windows.contains(where: \.minimized))
    }

    private func windows(of app: NSRunningApplication) -> [Win] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let all: [AXUIElement] = attribute(element, kAXWindowsAttribute) ?? []
        return all.compactMap { window in
            let subrole: String = attribute(window, kAXSubroleAttribute) ?? ""
            guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return nil }
            var id: CGWindowID = 0
            guard _AXUIElementGetWindow(window, &id) == .success else { return nil }
            // A hidden app's windows count as minimized: that is how the taskbar minimizes a lone window.
            let minimized: Bool = app.isHidden || attribute(window, kAXMinimizedAttribute) ?? false
            let title: String = attribute(window, kAXTitleAttribute) ?? ""
            let fullScreen: Bool = attribute(window, "AXFullScreen") ?? false
            // Not while a mouse button is down, so we don't fight a drag.
            if !minimized, !fullScreen, NSEvent.pressedMouseButtons == 0 { keepAboveBar(window) }
            return Win(id: id, element: window, title: title.isEmpty ? app.localizedName ?? "Window" : title, minimized: minimized)
        }
    }

    private func keepAboveBar(_ window: AXUIElement) {
        guard let primary = NSScreen.screens.first,
              let origin = axValue(window, kAXPositionAttribute, .cgPoint, CGPoint.zero),
              let size = axValue(window, kAXSizeAttribute, .cgSize, CGSize.zero),
              // The one display whose taskbar this window sits under, if any.
              var target = NSScreen.screens.lazy.compactMap({
                  clamped(CGRect(origin: origin, size: size), screen: axRect($0.frame, primaryHeight: primary.frame.height), bar: barReserve($0))
              }).first
        else { return }
        if target.height != size.height, let value = AXValueCreate(.cgSize, &target.size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        } else if let value = AXValueCreate(.cgPoint, &target.origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
    }

    // MARK: actions

    func focus(_ window: Win, of item: AppItem) {
        guard let app = item.app else { return }
        app.unhide()
        AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app.activate()
    }

    func open(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Windows behaviour: launch, focus, or minimize if already in front.
    func click(_ item: AppItem) {
        guard let app = item.app, let window = item.windows.first else { return open(item.url) }
        let focused: AXUIElement? = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute)
        if item.active, !window.minimized, let focused, CFEqual(focused, window.element) {
            minimizeWindow(window.element)
        } else {
            focus(window, of: item)
        }
        refresh()
    }

    func close(_ window: Win) {
        let button: AXUIElement? = attribute(window.element, kAXCloseButtonAttribute)
        if let button { AXUIElementPerformAction(button, kAXPressAction as CFString) }
        refresh()
    }

    /// Follows the mouse; nothing is reordered until `endDrag`.
    func drag(_ path: String, offset: CGFloat, slot: CGFloat) {
        guard !settling, let from = drag?.from ?? items.firstIndex(where: { $0.id == path }) else { return }
        // It can't be pulled past the first or last button.
        let held = max(CGFloat(-from) * slot, min(CGFloat(items.count - 1 - from) * slot, offset))
        let to = max(0, min(items.count - 1, from + Int((held / slot).rounded())))
        dragSlot = slot
        drag = (path, from, to, held)
    }

    /// Glides the button into its slot, then reorders: by then nothing has anywhere left to jump.
    func endDrag() {
        guard let drag, !settling else { return }
        settling = true
        self.drag?.offset = CGFloat(drag.to - drag.from) * dragSlot
        DispatchQueue.main.asyncAfter(deadline: .now() + dragSettle) {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                self.drag = nil
                self.settling = false
                guard drag.to != drag.from, self.items.indices.contains(drag.to),
                      let target = self.order.firstIndex(of: self.items[drag.to].id) else { return }
                // `items` skips closed apps, so translate the slot back into `order`.
                self.order = moved(self.order, drag.id, to: target)
                self.refresh()
            }
        }
    }

    func togglePin(_ path: String) {
        if let index = pins.firstIndex(of: path) { pins.remove(at: index) } else { pins.append(path) }
    }
}

// Mac app icons keep a margin around their art; this one fills its square, so give it the same margin.
private let explorer11Icon = Bundle.main.url(forResource: "win11-explorer", withExtension: "ico").flatMap { NSImage(contentsOf: $0) }.map { art in
    NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
        art.draw(in: rect.insetBy(dx: rect.width * 0.09, dy: rect.height * 0.09))
        return true
    }
}
private let explorerIcon = Bundle.main.url(forResource: "file-explorer", withExtension: "png").flatMap { NSImage(contentsOf: $0) }

private let appIcons = NSCache<NSString, NSImage>()

/// Apple's apps that have a Windows counterpart wear its icon in Windows 11. Names and files are untouched.
let windowsIconNames = ["System Settings.app": "settings", "TextEdit.app": "notepad", "App Store.app": "store", "Mail.app": "outlook",
                        "Calculator.app": "calculator", "Safari.app": "edge", "Terminal.app": "terminal"]
private let windowsIcons: [String: NSImage] = windowsIconNames.compactMapValues { name in
    guard let url = Bundle.main.url(forResource: "win11-app-\(name)", withExtension: name == "store" ? "png" : "svg"),
          let art = NSImage(contentsOf: url) else { return nil }
    let longest = max(art.size.width, art.size.height, 1)
    return NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
        // The same margin a Mac icon keeps, a little less, as these are drawn into the same boxes.
        let side = rect.width * 0.8 / longest, size = NSSize(width: art.size.width * side, height: art.size.height * side)
        art.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
        return true
    }
}

/// The app's own icon, except Finder, which wears Windows 10's File Explorer folder.
func appIcon(_ url: URL) -> NSImage {
    if url.lastPathComponent == "Finder.app", let icon = isWindows11 ? explorer11Icon : explorerIcon { return icon }
    if isWindows11, let icon = windowsIcons[url.lastPathComponent] { return icon }
    // Only apps are kept: a file's icon can be changed under us, and lists ask again for every row they draw.
    guard url.pathExtension == "app" else { return NSWorkspace.shared.icon(forFile: url.path) }
    if let kept = appIcons.object(forKey: url.path as NSString) { return kept }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    appIcons.setObject(icon, forKey: url.path as NSString)
    return icon
}

/// Self-updating apps (Discord) run from a new folder each version. One button: the pin with the same id, else the copy in /Applications.
func appPath(_ running: String, id: String?, pins: [String], idAt: (String) -> String? = { Bundle(path: $0)?.bundleIdentifier }) -> String {
    guard let id, !pins.contains(running) else { return running }
    let home = "/Applications/" + (running as NSString).lastPathComponent
    return (pins + [home]).first { idAt($0) == id } ?? running
}
