import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

enum Theme {
    static var bar: Color { isWindows11 ? Color(white: 0.11).opacity(0.5) : Color(red: 0.063, green: 0.063, blue: 0.063).opacity(0.92) }
    static var panel: Color { isWindows11 ? rgb(41, 42, 42).opacity(0.9) : Color(white: 0.12).opacity(0.97) }
    /// Quick settings and the hidden icons sit a shade lighter than Start.
    static var flyout: Color { isWindows11 ? rgb(48, 49, 50).opacity(0.92) : panel }
    static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }
    static var hover: Color { Color.white.opacity(isWindows11 ? 0.08 : 0.12) }
    static var activeFill: Color { Color.white.opacity(isWindows11 ? 0.1 : 0.18) }
    static var underline: Color { isWindows11 ? Color(nsColor: accentLight) : Color(red: 0.46, green: 0.73, blue: 0.93) }
    /// Windows dark mode draws the accent's light shade. Mac's default blue maps to Windows' default; other accents are lightened.
    /// "Show accent color on Start and taskbar": Windows tints both with a deep shade of the accent. Off by default, as there.
    static var accentSurface: Color {
        let chosen = UserDefaults.standard.object(forKey: "AppleAccentColor") as? Int
        let base = chosen == nil || chosen == 4 ? NSColor(srgbRed: 0, green: 120 / 255, blue: 215 / 255, alpha: 1)
            : NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        return Color(nsColor: base.blended(withFraction: 0.6, of: .black) ?? base).opacity(0.85)
    }
    static var accentLight: NSColor {
        let chosen = UserDefaults.standard.object(forKey: "AppleAccentColor") as? Int
        if chosen == nil || chosen == 4 { return NSColor(srgbRed: 76 / 255, green: 194 / 255, blue: 1, alpha: 1) }
        return NSColor.controlAccentColor.usingColorSpace(.sRGB)?.blended(withFraction: 0.35, of: .white) ?? .systemBlue
    }
    static var accent: Color { Color(red: 0, green: 0.47, blue: 0.84) }
    static func font(_ size: CGFloat) -> Font {
        let name = isWindows11 ? "SegoeUIVariableStatic-1900000-a8000" : "SegoeUI"
        return NSFont(name: name, size: size) != nil ? .custom(name, size: size) : .system(size: size)
    }
}

/// A Windows 10 icon from Segoe MDL2 Assets, or an SF Symbol if the font isn't bundled.
struct Glyph: View {
    let code: Int
    let fallback: String
    var size: CGFloat = 16
    var body: some View {
        let name = isWindows11 ? "SegoeFluentIcons" : "SegoeMDL2Assets"
        if NSFont(name: name, size: size) != nil, let scalar = UnicodeScalar(code) {
            Text(String(Character(scalar))).font(.custom(name, fixedSize: size))
        } else {
            Image(systemName: fallback).font(.system(size: size - 1))
        }
    }
}

/// Square-cornered Windows hover highlight.
struct HoverFill: ViewModifier {
    var base = Color.clear
    var inset: CGFloat = 0   // the highlight stops short of the top and bottom; clicks still land there
    @State private var over = false
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: isWindows11 ? 4 : 0).fill(over ? Theme.hover : .clear).padding(.vertical, inset))
            .background(RoundedRectangle(cornerRadius: isWindows11 ? 4 : 0).fill(base).padding(.vertical, inset))
            .animation(.linear(duration: 0.083), value: over)   // Windows' "bare minimum" fade
            .contentShape(Rectangle()).onHover { over = $0 }
    }
}
extension View {
    func hoverFill(_ base: Color = .clear) -> some View { modifier(HoverFill(base: base)) }
    /// Windows 11's tray highlights are 40 high on its 48 bar.
    func trayFill() -> some View { modifier(HoverFill(inset: isWindows11 ? 4 : 0)) }
}

/// Only the Start menu may take the keyboard. If the bar could, macOS would hand it focus
/// whenever Start closes or the Space changes, and typing would stop reaching the app.
private final class KeyPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
}
private final class FirstClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

func makePanel<Content: View>(_ view: Content, frame: NSRect, takesKeyboard: Bool = false) -> NSPanel {
    let panel = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.allowsKey = takesKeyboard
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hidesOnDeactivate = false
    let host = FirstClickHost(rootView: view.environment(\.colorScheme, .dark).foregroundStyle(.white).font(Theme.font(12)))
    host.sizingOptions = []
    panel.contentView = host
    panel.setFrame(frame, display: true)
    return panel
}

/// Which edge a surface comes from, as in Windows: up from behind the taskbar, or in from the right.
enum Entrance { case none, up, right }

/// Windows' motion is close to linear: a plain sine ease, out on the way in and its mirror on the way out.
func sineEase(_ t: Double, entering: Bool) -> Double { entering ? sin(t * .pi / 2) : 1 - cos(t * .pi / 2) }

/// How Start and a new notification arrive in a 60fps recording of Windows 11: 0.3s, cubic ease out.
func windowsEase(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

/// Moves a window, or a view inside one, once per screen refresh. AppKit's own frame animation redraws
/// the contents and runs on a plain timer, which stutters; moving in step with the display does not.
private final class Glide: NSObject {
    private static var running: [ObjectIdentifier: Glide] = [:]
    private let key: ObjectIdentifier
    private let from: NSPoint
    private let to: NSPoint
    private let entering: Bool
    private let move: (NSPoint) -> Void
    private let fade: ((CGFloat) -> Void)?
    private let done: (() -> Void)?
    private var link: CADisplayLink?
    private var start: CFTimeInterval?
    private let measured: Bool
    private var duration: Double { measured ? 0.3 : entering ? 0.25 : 0.167 }

    static func run(_ item: AnyObject, in window: NSWindow, from: NSPoint, to: NSPoint, entering: Bool, measured: Bool = false,
                    move: @escaping (NSPoint) -> Void, fade: ((CGFloat) -> Void)? = nil, done: (() -> Void)?) {
        let key = ObjectIdentifier(item)
        let takingOver = running[key] != nil
        running[key]?.link?.invalidate()   // a new move takes over from wherever the last one got to
        running[key] = nil
        if entering, !takingOver { fade?(0) }   // a fresh entrance starts unseen; one taking over keeps its fade
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            move(to)
            fade?(1)
            done?()
            return
        }
        window.displayIfNeeded()   // draw first, so the opening frames aren't spent on it
        let glide = Glide(key: key, from: from, to: to, entering: entering, measured: measured, move: move, fade: fade, done: done)
        running[key] = glide
        // The screen's link, not the window's: a window waiting wholly off screen never gets a tick.
        glide.link = (window.screen ?? NSScreen.main)?.displayLink(target: glide, selector: #selector(step))
        glide.link?.add(to: .main, forMode: .common)
        // The link goes quiet if the window or screen does; finish regardless.
        DispatchQueue.main.asyncAfter(deadline: .now() + glide.duration + 0.15) { glide.finish() }
    }

    private init(key: ObjectIdentifier, from: NSPoint, to: NSPoint, entering: Bool, measured: Bool, move: @escaping (NSPoint) -> Void,
                 fade: ((CGFloat) -> Void)?, done: (() -> Void)?) {
        (self.key, self.from, self.to, self.entering, self.measured, self.move, self.fade, self.done) = (key, from, to, entering, measured, move, fade, done)
    }

    @objc private func step(_ link: CADisplayLink) {
        let began = start ?? link.timestamp
        start = began
        let t = min(1, (link.targetTimestamp - began) / duration)
        let progress = measured ? windowsEase(t) : sineEase(t, entering: entering)
        move(NSPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress))
        fade?(slideFade(elapsed: t * duration, duration: duration, entering: entering))
        if t >= 1 { finish() }
    }

    private func finish() {
        guard Self.running[key] === self else { return }   // already done, or taken over
        link?.invalidate()
        Self.running[key] = nil
        move(to)
        fade?(entering ? 1 : 0)
        done?()
        if !entering { fade?(1) }   // done has hidden it; next time it must not come back see-through
    }
}

/// Windows' flyouts fade as they slide (83ms linear): in at the start, out in the last 83ms.
func slideFade(elapsed: Double, duration: Double, entering: Bool) -> CGFloat {
    CGFloat(max(0, min(1, (entering ? elapsed : duration - elapsed) / 0.083)))
}

private var slidingUntil: CFTimeInterval = 0
/// True while a surface is moving or being scrolled. The app's polling waits: one window refresh costs several frames.
var isSliding: Bool { CACurrentMediaTime() < slidingUntil }
/// A full-screen Space has the display, so a game is showing. The polling stands down until it goes:
/// window captures and Accessibility queries contend with the game for the WindowServer and its main thread.
var systemQuiet = false
private func holdPolling(for seconds: Double) { slidingUntil = max(slidingUntil, CACurrentMediaTime() + seconds) }
private func holdPolling(entering: Bool) { holdPolling(for: entering ? 0.3 : 0.22) }

/// Slides a whole window. Skipped with Reduce Motion.
func slide(_ window: NSWindow, to frame: NSRect, entering: Bool, measured: Bool = false, fades: Bool = false, done: (() -> Void)? = nil) {
    holdPolling(entering: entering)
    if window.frame.size != frame.size { window.setFrame(NSRect(origin: window.frame.origin, size: frame.size), display: true) }
    Glide.run(window, in: window, from: window.frame.origin, to: frame.origin, entering: entering, measured: measured,
              move: { window.setFrameOrigin($0) }, fade: fades ? { window.alphaValue = $0 } : nil, done: done)
}

/// Where a surface waits before sliding in: wholly below the bar's top edge, or past the right edge.
func hiddenFrame(_ rest: NSRect, from entrance: Entrance, screen: NSRect) -> NSRect {
    switch entrance {
    case .none: return rest
    case .up: return rest.offsetBy(dx: 0, dy: screen.minY - rest.minY - rest.height + barHeight)
    case .right: return rest.offsetBy(dx: screen.maxX - rest.minX, dy: 0)
    }
}

/// Whether sliding a window out past the right edge would carry it onto the monitor next door.
func spills(_ rest: NSRect, screen: NSRect, others: [NSRect]) -> Bool {
    let away = hiddenFrame(rest, from: .right, screen: screen)
    return others.contains { $0 != screen && $0.intersects(away) }
}

/// The window a clipped slide happens in. Coming up, it stops at the taskbar's top edge.
func slideWindow(_ rest: NSRect, from entrance: Entrance, screen: NSRect) -> NSRect {
    guard entrance == .up else { return rest }
    let floor = screen.minY + barHeight
    return NSRect(x: rest.minX, y: floor, width: rest.width, height: rest.maxY - floor)
}

/// Brings a surface in or takes it out. The window stays put and its contents slide inside it, so
/// nothing shows through the taskbar or on the monitor next door.
func slideSurface(_ window: NSWindow, rest: NSRect, screen: NSRect, from entrance: Entrance, entering: Bool, measured: Bool = false, done: (() -> Void)? = nil) {
    if entrance == .right, !spills(rest, screen: screen, others: NSScreen.screens.map(\.frame)) {
        let away = hiddenFrame(rest, from: .right, screen: screen)
        if entering { window.setFrame(away, display: true) }
        slide(window, to: entering ? rest : away, entering: entering, measured: measured, fades: true, done: done)
        return
    }
    let frame = slideWindow(rest, from: entrance, screen: screen)
    let home = NSPoint(x: 0, y: rest.minY - frame.minY)
    let out = entrance == .up ? NSPoint(x: 0, y: -rest.height) : NSPoint(x: rest.width, y: 0)
    guard let content = window.contentView else { return }
    let wrapped = content is SlideClip
    if window.frame != frame { window.setFrame(frame, display: false) }
    if !wrapped {
        let clip = SlideClip(frame: NSRect(origin: .zero, size: frame.size))
        clip.wantsLayer = true
        window.contentView = clip
        content.autoresizingMask = []
        content.frame = NSRect(origin: entering ? out : home, size: rest.size)
        clip.addSubview(content)
    }
    guard let clip = window.contentView as? SlideClip, let host = clip.subviews.first else { return }
    holdPolling(entering: entering)
    // The shadow is taken from what is showing, so it would be left behind while the contents move.
    if window.hasShadow { clip.shadow_ = true }
    window.hasShadow = false
    Glide.run(host, in: window, from: host.frame.origin, to: entering ? home : out, entering: entering, measured: measured,
              move: { host.setFrameOrigin($0) }, fade: { host.alphaValue = $0 }, done: {
        if entering { window.hasShadow = clip.shadow_; window.invalidateShadow() }
        done?()
    })
}

private final class SlideClip: NSView { var shadow_ = false }

/// Where a notched wheel should end up: `lines` as the event gives them, kept inside the content.
func wheelTarget(from y: CGFloat, lines: CGFloat, end: CGFloat) -> CGFloat {
    // Windows moves about 100pt for its three lines a notch; AppKit would move 30.
    max(0, min(max(0, end), y - lines * 33))
}

/// Windows' wheel scrolling for our lists: starts on the next frame and eases to the stop.
/// Trackpads report precise deltas and are left to macOS.
final class WheelScroll: NSObject {
    private static var running: WheelScroll?
    private let scroll: NSScrollView
    private var target: CGFloat
    private var link: CADisplayLink?

    private var end: CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height }

    static func handle(_ event: NSEvent) -> Bool {
        guard !event.hasPreciseScrollingDeltas, event.scrollingDeltaY != 0, let content = event.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
              let scroll = (hit as? NSScrollView) ?? hit.enclosingScrollView else { return false }
        return move(scroll, lines: event.scrollingDeltaY)
    }

    /// False for a list that has nowhere to go up or down, such as a sideways strip.
    static func move(_ scroll: NSScrollView, lines: CGFloat) -> Bool {
        let going = running?.scroll === scroll ? running : nil
        let glide = going ?? WheelScroll(scroll)
        guard glide.end > 0 else { return false }
        // Notches in a row add up from where the last one was heading.
        glide.target = wheelTarget(from: glide.target, lines: lines, end: glide.end)
        if going == nil {
            running?.link?.invalidate()
            running = glide
            glide.link = scroll.displayLink(target: glide, selector: #selector(step))
            glide.link?.add(to: .main, forMode: .common)
        }
        return true
    }

    private init(_ scroll: NSScrollView) {
        self.scroll = scroll
        target = scroll.contentView.bounds.origin.y
    }

    @objc private func step(_ link: CADisplayLink) {
        let clip = scroll.contentView, y = clip.bounds.origin.y
        let goal = min(target, max(0, end))
        var next = y + (goal - y) * (1 - exp(-(link.targetTimestamp - link.timestamp) / 0.045))
        let arrived = abs(goal - next) < 0.5 || scroll.window?.isVisible != true
        if arrived { next = goal }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: next))
        scroll.reflectScrolledClipView(clip)
        if arrived {
            link.invalidate()
            if Self.running === self { Self.running = nil }
        }
    }
}

/// What the mouse at `height` above a full-screen display's bottom edge does: true shows the bar,
/// false puts it away, nil leaves it.
func edgeReveal(height: CGFloat, shown: Bool, menuOpen: Bool, bar: CGFloat) -> Bool? {
    if !shown { return height <= 1 ? true : nil }
    return height > bar && !menuOpen ? false : nil
}

/// The one popup above the bar: Start menu, previews, calendar or volume.
final class Popup: ObservableObject {
    @Published private(set) var id: String?
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var entrance = Entrance.none
    private var rest = NSRect.zero
    private var screenFrame = NSRect.zero
    var overFullScreen = false   // the bar has been brought over a full-screen app
    var onClose: (() -> Void)?

    /// `x` is the wanted left edge; the popup is kept on screen.
    func show<Content: View>(_ id: String, size: CGSize, x: CGFloat, key: Bool = false, from entrance: Entrance = .up, bare: Bool = false, @ViewBuilder view: () -> Content) {
        close()
        guard let screen = NSScreen.underMouse?.frame else { return }
        // Windows 11 flyouts float clear of the bar and the screen edges.
        let gap: CGFloat = isWindows11 ? 12 : 0
        let left = max(screen.minX + gap, min(x, screen.maxX - size.width - gap))
        let frame = NSRect(x: left, y: screen.minY + barHeight + gap, width: size.width, height: size.height)
        let panel = bare ? makePanel(view(), frame: frame, takesKeyboard: key) : makePanel(view().modifier(Flyout()), frame: frame, takesKeyboard: key)
        if bare && isWindows11 { panel.hasShadow = false }
        // Below the bar, so a sliding surface comes out from behind it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        // Start may open over a full-screen app, and anything may while the bar is showing there.
        if id == "start" || overFullScreen { panel.collectionBehavior.insert(.fullScreenAuxiliary) }
        self.entrance = entrance
        self.rest = frame
        self.screenFrame = screen
        // Placed out of sight before it is ordered in, so the search box keeps the focus it takes.
        if entrance != .none { slideSurface(panel, rest: frame, screen: screen, from: entrance, entering: true, measured: isWindows11 && id == "start") }
        if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        self.panel = panel
        self.id = id
        // Clicks in other apps, or Escape, dismiss it.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { self?.close(); return nil }
                return event
            },
        ].compactMap { $0 }
    }

    var containsMouse: Bool { panel?.frame.contains(NSEvent.mouseLocation) ?? false }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if entrance != .none, let closing = panel {
            closing.ignoresMouseEvents = true
            (closing as? KeyPanel)?.allowsKey = false
            slideSurface(closing, rest: rest, screen: screenFrame, from: entrance, entering: false) { closing.orderOut(nil) }
        } else {
            panel?.orderOut(nil)
        }
        panel = nil
        id = nil
        if NSApp.isActive, !(NSApp.mainWindow is ExplorerWindow) { NSApp.deactivate() }   // give the keyboard back
        let finished = onClose
        onClose = nil
        finished?()
    }
}

/// Recognises Command pressed and released on its own, like the Windows key.
struct CommandTap {
    private var downAt: TimeInterval?
    private var wasIdle = true

    /// Call on every modifier change. `sinceInput` is the time since the last key press, click or scroll.
    mutating func flagsChanged(_ flags: NSEvent.ModifierFlags, now: TimeInterval, sinceInput: TimeInterval) -> Bool {
        let held = flags.intersection([.command, .shift, .option, .control, .function])
        defer { wasIdle = held.isEmpty }
        // Only a press from rest counts, so letting go of Shift after Cmd+Shift+4 doesn't arm it.
        if held == .command, wasIdle {
            downAt = now
            return false
        }
        defer { downAt = nil }
        guard held.isEmpty, let downAt else { return false }
        let duration = now - downAt
        return duration < 0.5 && sinceInput > duration
    }
}

/// The system answers "how long since a key" as of now, which may be well after Command was let go if the
/// app was busy. Without taking that off, a shortcut's key looks older than the press, and Start opens.
func sinceInputAtEvent(_ sinceInput: TimeInterval, lag: TimeInterval) -> TimeInterval { sinceInput - max(0, lag) }

/// What a bar needs: true to be shown, false to be hidden, nil if it is already right.
func barRepair(fullScreen: Bool, onScreen: Bool, startOpen: Bool) -> Bool? {
    if !fullScreen { return onScreen ? nil : true }
    return onScreen && !startOpen ? false : nil   // Start may show the bar over full screen
}

/// Kept so a disappearance that gets repaired can still be diagnosed. Internal: polling notes here too.
func noteRepair(_ message: String) {
    let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Win10Taskbar.log")
    var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    text = String((text + "\(Date()) \(message)\n").suffix(50_000))
    try? text.write(to: url, atomically: true, encoding: .utf8)
}

final class Bar {
    let model = AppModel()
    let popup = Popup()
    let tray = TrayModel()
    let start = StartModel()
    private var panels: [(screen: NSScreen, panel: NSPanel)] = []   // one taskbar per display
    private var fullScreenWatch: AnyCancellable?
    private var repairTimer: Timer?
    private var commandTap = CommandTap()
    private var keyMonitors: [Any] = []
    private var revealed: NSScreen?   // a full-screen display whose bar the mouse has brought up
    private var themeWatch: AnyCancellable?
    private var displaysWatch: AnyCancellable?
    private var autoHideWatch: AnyCancellable?

    init() {
        layout()
        repairTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.repair() }
        themeWatch = Settings.shared.$windows11.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.themeChanged() }
        }
        displaysWatch = Settings.shared.$allDisplays.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.popup.close(); self?.layout() }
        }
        autoHideWatch = Settings.shared.$autoHide.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.revealed = nil; self?.layout() }
        }
        // Global covers other apps, local covers our own Start menu so a second tap closes it.
        keyMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] in self?.modifiersChanged($0) },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.modifiersChanged(event)
                return event
            },
        ].compactMap { $0 }
        keyMonitors += [
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in self?.mouseMoved() },
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.mouseMoved()
                return event
            },
        ].compactMap { $0 }
        fullScreenWatch = model.$fullScreen.removeDuplicates().sink { [weak self] full in
            guard let self else { return }
            if !full.isEmpty { popup.close() }
            revealed = nil
            popup.overFullScreen = false
            showPanels(except: full)
        }
        // Scrolling one of our lists stutters, and loses distance, if the polling lands in the middle of it.
        _ = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            holdPolling(for: 0.4)
            return WheelScroll.handle(event) ? nil : event
        }
        // A menu left open across a Space switch would keep the keyboard.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.popup.close()
            if isWindows11, !screenIsLocked { wallpaper.apply() }   // a Space not visited yet may still show the old one
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.popup.close()
            self?.layout()
            // A monitor plugged in while running still has its own picture; give macOS a moment to set it up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if isWindows11, !screenIsLocked { wallpaper.apply() } }
        }
    }

    private func modifiersChanged(_ event: NSEvent) {
        // Asked from the system, so shortcuts that never reach us (Cmd+Tab, Cmd+Space) still count.
        // Scrolling spoils a tap (Cmd+scroll zooms), except over an open Start: there it must still close it.
        let spoilers: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let sinceInput = (popup.id == "start" ? spoilers : spoilers + [.scrollWheel])
            // The hardware's own record too: it has keys that a hotkey tool swallowed before they reached the session.
            .flatMap { type in [CGEventSourceStateID.combinedSessionState, .hidSystemState].map { CGEventSource.secondsSinceLastEventType($0, eventType: type) } }
            .min() ?? 0
        let atEvent = sinceInputAtEvent(sinceInput, lag: ProcessInfo.processInfo.systemUptime - event.timestamp)
        guard commandTap.flagsChanged(event.modifierFlags, now: event.timestamp, sinceInput: atEvent) else { return }
        // Under "secure input" (a password field, or an app that left it on) macOS hides keys from us but not
        // Command itself, so every shortcut looks like a lone tap. Opening nothing beats opening on all of them.
        if IsSecureEventInputEnabled() { return noteRepair("Command tap ignored: secure input is on") }
        // Only timings are kept, never which keys: enough to see why Start opened if it should not have.
        noteRepair(String(format: "Command tap: other input %.2fs before", atEvent))
        toggleStart()
    }

    /// Whether this display's bar waits below the edge: over a full-screen app, or always when it hides itself.
    private func isFull(_ screen: NSScreen) -> Bool {
        Settings.shared.autoHide || model.fullScreen.contains("Main") || model.fullScreen.contains(screen.displayUUID)
    }

    /// Over a full-screen app the bar waits below the bottom edge, as Windows' auto-hidden one does.
    private func mouseMoved() {
        guard let screen = revealed ?? NSScreen.underMouse, isFull(screen),
              let panel = panels.first(where: { $0.screen == screen })?.panel,
              let show = edgeReveal(height: NSEvent.mouseLocation.y - screen.frame.minY, shown: revealed != nil,
                                    menuOpen: popup.id != nil, bar: barHeight) else { return }
        let rest = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: barHeight)
        let below = rest.offsetBy(dx: 0, dy: -barHeight)
        revealed = show ? screen : nil
        popup.overFullScreen = show
        if show {
            panel.collectionBehavior.insert(.fullScreenAuxiliary)
            panel.setFrame(below, display: true)
            panel.orderFrontRegardless()
            slide(panel, to: rest, entering: true)
        } else {
            slide(panel, to: below, entering: false) { [weak self] in
                guard let self, revealed != screen else { return }   // called back meanwhile
                panel.collectionBehavior.remove(.fullScreenAuxiliary)
                if isFull(screen) { panel.orderOut(nil) }
                panel.setFrame(rest, display: false)
            }
        }
    }

    /// Like Windows, the taskbar comes with Start over a full-screen app, and leaves with it.
    private func showBarOverFullScreen() {
        guard let screen = NSScreen.underMouse, isFull(screen),
              let panel = panels.first(where: { $0.screen == screen })?.panel else { return }
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.orderFrontRegardless()
        popup.onClose = { [weak self] in
            // The bar stays until the menu has slid away behind it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                guard let self, self.popup.id != "start", self.revealed != screen else { return }   // reopened meanwhile
                panel.collectionBehavior.remove(.fullScreenAuxiliary)
                self.showPanels(except: self.model.fullScreen)
            }
        }
    }

    /// Showing and hiding happen on a change; macOS can drop that one request mid-transition, so check it took.
    private func repair() {
        guard !isSliding, !screenIsLocked, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        let visible = Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? Int })
        for (screen, panel) in panels {
            let full = isFull(screen)
            guard let show = barRepair(fullScreen: full, onScreen: visible.contains(panel.windowNumber), startOpen: popup.id == "start" || revealed == screen) else { continue }
            noteRepair("bar \(show ? "missing, showing" : "over full screen, hiding"): appKitVisible=\(panel.isVisible) onActiveSpace=\(panel.isOnActiveSpace) fullScreen=\(model.fullScreen) frame=\(panel.frame) screen=\(screen.frame)")
            panel.orderOut(nil)
            if show {
                panel.setFrame(NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: barHeight), display: true)
                panel.orderFrontRegardless()
            }
        }
    }

    private func layout() {
        panels.forEach { $0.panel.orderOut(nil) }
        // "Show my taskbar on all displays" off: only the main display (the first, with the menu bar) keeps one.
        panels = NSScreen.screens.enumerated().filter { $0.offset == 0 || Settings.shared.allDisplays }.map(\.element).map { screen in
            let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: barHeight)
            let panel = makePanel(TaskbarView(bar: self, model: model, popup: popup), frame: frame)
            panel.hasShadow = !isWindows11   // the shadow puts a black rim above the white line
            return (screen, panel)
        }
        showPanels(except: model.fullScreen)
    }

    private func showPanels(except full: Set<String>) {
        for (screen, panel) in panels {
            if Settings.shared.autoHide || full.contains("Main") || full.contains(screen.displayUUID) {
                panel.orderOut(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
    }

    private func themeChanged() {
        popup.close()
        WindowsMenu.shared.close()
        layout()
        if isWindows11 { wallpaper.apply() } else { wallpaper.restore() }
        Explorer.shared.themeChanged()
        // Desktop icons only change by taking the old ones off first.
        desktop.restore()
        desktop.start()
        arranger.rearrange()
        model.refresh()
    }

    /// Windows' right-click on Start (Win+X): the system tools, then the power choices.
    func startButtonEntries() -> [MenuEntry] {
        let open = { (path: String) in _ = NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        let pane = { (id: String) in _ = NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + id)!) }
        let taskManager = "/Applications/Task Manager.app"
        return [MenuEntry("Installed apps") { open("/Applications") },
                MenuEntry("Power Options") { pane("com.apple.Battery-Settings.extension") },
                MenuEntry("System") { pane("com.apple.SystemProfiler.AboutExtension") },
                MenuEntry("Network Connections") { pane("com.apple.Network-Settings.extension") },
                MenuEntry("Terminal") { open("/System/Applications/Utilities/Terminal.app") },
                MenuEntry("Task Manager") {
                    open(FileManager.default.fileExists(atPath: taskManager) ? taskManager : "/System/Applications/Utilities/Activity Monitor.app")
                },
                MenuEntry("Settings") { SettingsWindow.shared.show() },
                MenuEntry("File Explorer") { [weak self] in self?.openFileExplorer() },
                .separator,
                MenuEntry("Sleep") { sleepNow() },
                MenuEntry("Shut down") { power("aevtrsdn") },
                MenuEntry("Restart") { power("aevtrrst") },
                MenuEntry("Sign out") { power("aevtlogo") },
                .separator,
                MenuEntry("Desktop") { [weak self] in self?.tray.toggleDesktop() }]
    }

    func toggleStart() {
        if popup.id == "start" { return popup.close() }
        start.reload()
        if isWindows11, let screen = NSScreen.underMouse?.frame {
            let size = CGSize(width: 832, height: min(864, screen.height - barHeight - 24))
            let left = UserDefaults.standard.string(forKey: "taskbarAlignment") == "left"   // Start follows the bar's alignment
            popup.show("start", size: size, x: left ? screen.minX + 12 : screen.midX - size.width / 2, key: true) {
                Windows11Start(bar: self, start: start)
            }
        } else {
            popup.show("start", size: CGSize(width: 648, height: 520), x: -.greatestFiniteMagnitude, key: true) {
                StartMenuView(bar: self, start: start)
            }
        }
        showBarOverFullScreen()
    }
}

private struct LogoImage: View {
    var body: some View {
        if let url = Bundle.main.url(forResource: "windows-logo", withExtension: "svg"), let image = NSImage(contentsOf: url) {
            Image(nsImage: image).renderingMode(.template).resizable().scaledToFit().frame(width: 16, height: 16)
        } else {
            Image(systemName: "square.grid.2x2.fill")
        }
    }
}

struct TaskbarView: View {
    let bar: Bar
    @ObservedObject var model: AppModel
    @ObservedObject var popup: Popup
    @State private var overStart = false
    @AppStorage("taskbarTaskView") private var showTaskView = true
    @AppStorage("accentOnStartTaskbar") private var accentSurfaces = false

    var body: some View {
        Group {
            if isWindows11 { Windows11Bar(bar: bar, model: model, popup: popup) } else { windows10 }
        }
        .buttonStyle(.plain)
        .frame(height: barHeight)
        .background(accentSurfaces && isWindows11 ? Theme.accentSurface : Theme.bar)
        .background { if isWindows11 { Blur() } else { Rectangle().fill(.ultraThinMaterial) } }
        // Windows 11 dark edges the bar with a dim white hairline (#fff6, one pixel).
        .overlay(alignment: .top) { if isWindows11 { Color.white.opacity(0.4).frame(height: 0.5).allowsHitTesting(false) } }
        .winMenu {
            // Windows 11 offers only these two; login, updates and Exit live in Taskbar settings.
            [MenuEntry("Task Manager") {
                let taskManager = "/Applications/Task Manager.app"
                NSWorkspace.shared.open(URL(fileURLWithPath: FileManager.default.fileExists(atPath: taskManager)
                    ? taskManager : "/System/Applications/Utilities/Activity Monitor.app"))
             },
             MenuEntry("Taskbar settings") { Settings.shared.page = "taskbar"; SettingsWindow.shared.show() }]
        }
        // It can also be switched off in System Settings, so re-read when the mouse comes to the bar.
        .onHover { if $0 { Settings.shared.refresh() } }
    }

    private var windows10: some View {
        HStack(spacing: 0) {
            Button(action: bar.toggleStart) {
                LogoImage()
                    .foregroundStyle(overStart || popup.id == "start" ? Color(red: 0, green: 0.68, blue: 0.94) : .white)
                    .frame(width: 48, height: barHeight)
                    .background(overStart || popup.id == "start" ? Theme.hover : .clear)
                    .contentShape(Rectangle())
            }
            .onHover { overStart = $0 }
            .accessibilityLabel("Start")
            .winMenu { bar.startButtonEntries() }

            Button(action: bar.toggleStart) {
                HStack(spacing: 10) {
                    Glyph(code: 0xE721, fallback: "magnifyingglass")
                    Text("Type here to search").font(Theme.font(13))
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .foregroundStyle(Color(white: 0.3))
                .frame(width: 280, height: barHeight)
                .background(Color(white: 0.95))
            }

            if showTaskView {
                Button {
                    bar.popup.close()
                    TaskView.shared?.toggle()
                } label: {
                    Glyph(code: 0xE7C4, fallback: "rectangle.on.rectangle", size: 22).frame(width: 48, height: barHeight).hoverFill()
                }
                .accessibilityLabel("Task view")
            }

            // shortcut: buttons shrink to fit but never scroll, add an overflow flyout if ~25+ apps matter
            HStack(spacing: 1) {
                ForEach(model.items) { AppButton(bar: bar, model: model, item: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            TrayView(bar: bar, tray: bar.tray)
        }
    }
}

/// The red overlay Windows puts on a taskbar icon: a count, or a bare dot for unread.
/// `text` as outlines whose inked area is centred on `center`. A font's line box isn't centred on its digits.
func centredOutline(_ text: String, font: NSFont, center: CGPoint) -> CGPath {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    let outline = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
        for i in 0..<CTRunGetGlyphCount(run) {
            var glyph = CGGlyph(), position = CGPoint()
            CTRunGetGlyphs(run, CFRange(location: i, length: 1), &glyph)
            CTRunGetPositions(run, CFRange(location: i, length: 1), &position)
            if let path = CTFontCreatePathForGlyph(used, glyph, nil) {
                outline.addPath(path, transform: CGAffineTransform(translationX: position.x, y: position.y))
            }
        }
    }
    // Glyphs are drawn y-up, SwiftUI is y-down.
    let box = outline.boundingBoxOfPath
    var move = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: center.x - box.midX, ty: center.y + box.midY)
    return outline.copy(using: &move) ?? outline
}

/// A badge's number, centred by what is actually drawn.
struct BadgeNumber: Shape {
    let text: String
    let size: CGFloat
    var bold = false
    func path(in rect: CGRect) -> Path {
        let name = isWindows11 ? "SegoeUIVariableStatic-1900000-a8000" : "SegoeUI"
        var font = NSFont(name: name, size: size) ?? .systemFont(ofSize: size)
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        // On a 1x screen a digit only centres exactly if it leaves whole pixels above and below: 4 each.
        if text.count == 1, font.capHeight > 0 {
            font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * (rect.height - 8) / font.capHeight) ?? font
        }
        return Path(centredOutline(text, font: font, center: CGPoint(x: rect.midX, y: rect.midY)))
    }
}

private struct Badge: View {
    let text: String
    var body: some View {
        let size: CGFloat = text.isEmpty ? 9 : 15
        BadgeNumber(text: text, size: text.count > 1 ? 8.5 : 10, bold: true)
            .fill(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(red: 0.95, green: 0.25, blue: 0.26)))
            .offset(x: 5, y: 4)
    }
}

/// Windows 11's taskbar buttons dip when pressed and spring back.
struct PressDip: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && isWindows11 ? 0.82 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.08) : .spring(response: 0.3, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

/// Which way Windows 11 bounces an icon for this change: 1 down (minimized), -1 up (brought back), nil neither. Opening an app is neither.
/// `before` and `after` are window id to minimized. Only a window seen both times can have been minimized or
/// restored: switching Space or a slow app makes windows drop out of the list and come back.
func bounceDirection(before: [CGWindowID: Bool], after: [CGWindowID: Bool]) -> CGFloat? {
    if after.contains(where: { $0.value && before[$0.key] == false }) { return 1 }
    if after.contains(where: { !$0.value && before[$0.key] == true }) { return -1 }
    return nil
}

struct AppButton: View {
    let bar: Bar
    @ObservedObject var model: AppModel
    let item: AppItem
    @State private var over = false
    @State private var x: CGFloat = 0
    @State private var width: CGFloat = 48
    @State private var bounces = 0
    @State private var direction: CGFloat = -1
    @AppStorage("taskbarBadges") private var showBadges = true

    private func bounce(_ way: CGFloat) {
        guard isWindows11, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        direction = way
        bounces += 1
    }

    /// The dragged button follows the mouse; the ones it passes make room.
    private var slide: CGFloat {
        guard let drag = model.drag else { return 0 }
        if drag.id == item.id { return drag.offset }
        guard let index = model.items.firstIndex(where: { $0.id == item.id }) else { return 0 }
        return CGFloat(shift(index, from: drag.from, to: drag.to)) * (width + 1)
    }

    @State private var previewID = ""
    @State private var clicked = false   // a click cancels the preview until the mouse leaves and comes back

    var body: some View {
        Button {
            clicked = true
            if item.url.lastPathComponent == "Finder.app" {
                bar.openFileExplorer(toggle: true)
            } else if item.windows.count > 1 {
                showPreview()
            } else {
                bar.popup.close()
                model.click(item)
            }
        } label: {
            if isWindows11 { windows11Face } else { windows10Face }
        }
        .buttonStyle(PressDip())
        .onChange(of: item) { old, new in
            let states = { (windows: [Win]) in Dictionary(windows.map { ($0.id, $0.minimized) }, uniquingKeysWith: { a, _ in a }) }
            if let way = bounceDirection(before: states(old.windows), after: states(new.windows)) { bounce(way) }
        }
        .accessibilityLabel(item.badge.map { "\(item.name), \($0.isEmpty ? "unread" : $0 + " notifications")" } ?? item.name)
        .winHelp(item.windows.isEmpty ? item.name : "")
        .background(GeometryReader { geo in
            Color.clear.onAppear { x = geo.frame(in: .global).midX; width = geo.size.width; taskbarSpots[item.url.path] = x }
                .onChange(of: geo.frame(in: .global)) { _, frame in x = frame.midX; width = frame.width; taskbarSpots[item.url.path] = x }
        })
        .offset(x: slide)
        .zIndex(model.drag?.id == item.id ? 1 : 0)
        // Neighbours slide aside; the held one sticks to the mouse until let go.
        .animation(model.drag == nil || (model.drag?.id == item.id && !model.settling) ? nil
                   : .timingCurve(0.1, 0.9, 0.2, 1, duration: dragSettle), value: slide)
        .highPriorityGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { drag in
                if model.drag == nil { bar.popup.close() }
                model.drag(item.id, offset: drag.translation.width, slot: width + 1)
            }
            .onEnded { _ in model.endDrag() })
        .onHover { inside in
            over = inside
            if !inside { clicked = false }
            if inside {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if over, !clicked, model.drag == nil, !item.windows.isEmpty, bar.popup.id != "start" { showPreview() } }
            } else {
                closePreviewSoon()
            }
        }
        .winMenu { menu }
    }

    private var iconWithBadge: some View {
        Image(nsImage: item.icon)
            // Mac icons carry their own margin, so they need a bigger box to look Windows 11 sized.
            .resizable().scaledToFit().frame(width: isWindows11 ? 30 : 24, height: isWindows11 ? 30 : 24)
            .overlay(alignment: .bottomTrailing) { if showBadges, let badge = item.badge { Badge(text: badge) } }
            // Timed from a recording of Windows: up 4pt when brought back, down 2pt when minimized; there, a beat, back.
            .keyframeAnimator(initialValue: CGFloat(0), trigger: bounces) { icon, travel in
                icon.offset(y: travel * direction)
            } keyframes: { _ in
                let reach: CGFloat = direction < 0 ? 4 : 2
                CubicKeyframe(reach, duration: 0.16)
                LinearKeyframe(reach, duration: 0.15)
                CubicKeyframe(0, duration: 0.09)
            }
    }

    private var windows10Face: some View {
        iconWithBadge
            .frame(minWidth: 24, maxWidth: 48, minHeight: barHeight, maxHeight: barHeight)
            .background(item.active ? Theme.activeFill : over ? Theme.hover : .clear)
            .overlay(alignment: .bottom) {
                if item.open { Theme.underline.frame(height: 2).padding(.horizontal, item.active || over ? 0 : 4) }
            }
            .contentShape(Rectangle())
    }

    /// Rounded tile with a short pill underneath: long and blue in front, short and grey when open.
    private var windows11Face: some View {
        iconWithBadge
            .frame(width: 40, height: 40)
            .background(item.active ? Theme.activeFill : over ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .bottom) {
                if item.open {
                    Capsule().fill(item.active ? Theme.underline : Color(white: 0.6)).frame(width: item.active ? 16 : 6, height: 3)
                        .offset(y: -1)
                        .animation(.easeOut(duration: 0.17), value: item.active)
                }
            }
            .frame(height: barHeight)
            .contentShape(Rectangle())
    }

    private var menu: [MenuEntry] {
        var entries = item.url.lastPathComponent == "Finder.app"
            ? [MenuEntry("File Explorer") { Explorer.shared.show() }, MenuEntry("Open Finder") { model.open(item.url) }]
            : [MenuEntry(item.app == nil ? "Open \(item.name)" : item.name) { model.open(item.url) }]
        entries.append(MenuEntry(model.pins.contains(item.id) ? "Unpin from taskbar" : "Pin to taskbar") { model.togglePin(item.id) })
        // Windows has no Quit here: closing an app's last window is how it ends, so a windowless running app quits.
        if item.windows.count > 1 {
            entries += [.separator, MenuEntry("Close all windows") { item.windows.forEach(model.close) }]
        } else if let window = item.windows.first {
            entries += [.separator, MenuEntry("Close window") { model.close(window) }]
        } else if let app = item.app {
            entries += [.separator, MenuEntry("Close window") { app.terminate() }]
        }
        return entries
    }

    private func showPreview() {
        guard let screen = NSScreen.underMouse?.frame else { return }
        // The same app has a button on every display, so the ID says which one.
        guard bar.popup.id != previewID else { return }
        let width = min(CGFloat(item.windows.count) * previewCardWidth + 8, screen.width)
        let id = "preview \(item.id) \(screen.minX),\(screen.minY)"
        previewID = id
        bar.popup.show(id, size: CGSize(width: width, height: previewHeight), x: screen.minX + x - width / 2, from: .none) {
            PreviewStrip(bar: bar, model: model, itemID: item.id)
        }
        closePreviewSoon()
    }

    /// Keeps the preview while the mouse is over the button or the preview itself.
    private func closePreviewSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard bar.popup.id == previewID else { return }
            if over || bar.popup.containsMouse { closePreviewSoon() } else { bar.popup.close() }
        }
    }
}
