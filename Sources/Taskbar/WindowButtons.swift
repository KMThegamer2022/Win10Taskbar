import AppKit
import SwiftUI

/// Windows "maximize": the whole display except the notch strip and the taskbar. Top-left coordinates.
func maximizedFrame(screen: CGRect, topInset: CGFloat, bar: CGFloat = barHeight) -> CGRect {
    CGRect(x: screen.minX, y: screen.minY + topInset, width: screen.width, height: screen.height - topInset - bar)
}

private let captionSize = CGSize(width: 138, height: 30)
private let cornerRadius: CGFloat = 10

/// The slivers between a window's rounded corners and square ones: top left, bottom left, bottom right, top right.
/// Top-left coordinates.
func cornerRects(_ window: CGRect) -> [CGRect] {
    let size = CGSize(width: cornerRadius, height: cornerRadius)
    return [CGPoint(x: window.minX, y: window.minY),
            CGPoint(x: window.minX, y: window.maxY - cornerRadius),
            CGPoint(x: window.maxX - cornerRadius, y: window.maxY - cornerRadius),
            CGPoint(x: window.maxX - cornerRadius, y: window.minY)].map { CGRect(origin: $0, size: size) }
}

/// Windows 11's snap layouts, as fractions of the screen (top-left origin): halves, two-thirds, thirds,
/// half and two quarters, quarters. shortcut: the same five on every display; Windows varies them by size.
let snapLayouts: [[CGRect]] = [
    [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)],
    [CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1), CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)],
    [CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1), CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1), CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)],
    [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)],
    [CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
     CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)],
]

/// A layout zone in a screen area, both top-left origin, in whole points.
func snapFrame(_ zone: CGRect, in area: CGRect) -> CGRect {
    CGRect(x: area.minX + zone.minX * area.width, y: area.minY + zone.minY * area.height,
           width: zone.width * area.width, height: zone.height * area.height).integral
}

/// The zone of `layout` under a point in a tile of `size`, or nil in the gaps between zones.
func snapZone(at point: CGPoint, in layout: [CGRect], size: CGSize) -> Int? {
    layout.firstIndex { zone in
        CGRect(x: zone.minX * size.width + 1, y: zone.minY * size.height + 1,
               width: zone.width * size.width - 2, height: zone.height * size.height - 2).contains(point)
    }
}

struct SnapFlyout: View {
    let pick: (CGRect) -> Void
    // Which layout and which of its zones: layouts share zone shapes, so the shape alone would light several.
    @State private var over: (layout: Int, zone: Int)?
    private let tile = CGSize(width: 84, height: 52)

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(tile.width), spacing: 8), count: 3), spacing: 8) {
            ForEach(snapLayouts.indices, id: \.self) { index in
                let zones = snapLayouts[index]
                ZStack(alignment: .topLeading) {
                    ForEach(zones.indices, id: \.self) { z in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(over?.layout == index && over?.zone == z ? Theme.underline : Color.white.opacity(0.18))
                            .frame(width: zones[z].width * tile.width - 2, height: zones[z].height * tile.height - 2)
                            .offset(x: zones[z].minX * tile.width + 1, y: zones[z].minY * tile.height + 1)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: tile.width, height: tile.height, alignment: .topLeading)
                .contentShape(Rectangle())
                // One hover and one click per layout tile, hit-tested against each zone's own frame.
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): over = snapZone(at: point, in: zones, size: tile).map { (index, $0) }
                    case .ended: if over?.layout == index { over = nil }
                    }
                }
                .onTapGesture { location in
                    if let z = snapZone(at: location, in: zones, size: tile) { pick(zones[z]) }
                }
                .padding(4)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.flyout)
        .modifier(Flyout())
    }
}

final class CaptionState: ObservableObject {
    @Published var maximized = false
    @Published var dark = false
}

private func titleColor(_ dark: Bool) -> Color { Color(white: dark ? 0.17 : 0.96) }

struct CaptionButton: View {
    let code: Int
    let label: String
    let dark: Bool
    var closes = false
    var hover: ((Bool) -> Void)? = nil
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            Glyph(code: code, fallback: closes ? "xmark" : "square", size: 10)
                .foregroundStyle(over && closes || dark ? Color.white : .black)
                .frame(width: captionSize.width / 3, height: captionSize.height)
                .background(over ? (closes ? Color(red: 0.91, green: 0.07, blue: 0.14) : Color.gray.opacity(0.3)) : .clear)
                .background(isWindows11 && dark ? Color.clear : titleColor(dark))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0; hover?($0) }
        .accessibilityLabel(label)
    }
}

private struct Captions: View {
    @ObservedObject var state: CaptionState
    let minimize, maximize, close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            CaptionButton(code: 0xE921, label: "Minimize", dark: state.dark, action: minimize)
            CaptionButton(code: state.maximized ? 0xE923 : 0xE922, label: state.maximized ? "Restore" : "Maximize", dark: state.dark, action: maximize)
            CaptionButton(code: 0xE8BB, label: "Close", dark: state.dark, closes: true, action: close)
        }
    }
}

/// Where each app's taskbar button is, from its display's left edge. Minimizing aims for it.
var taskbarSpots: [String: CGFloat] = [:]

/// Moves and fades a picture of a window in a see-through panel, then removes it. With `hold`,
/// the arrived picture stays that much longer, covering the real window while it catches up.
@discardableResult
func animateGhost(_ image: NSImage, from: NSRect, to: NSRect, fade: (Float, Float), duration: Double,
                  curve: (Float, Float, Float, Float), hold: Double = 0, arrived: (() -> Void)? = nil) -> NSPanel? {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { arrived?(); return nil }
    let area = from.union(to)
    let panel = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .floating
    let view = NSView(frame: NSRect(origin: .zero, size: area.size))
    view.wantsLayer = true
    panel.contentView = view
    let layer = CALayer()
    layer.contents = image
    let start = from.offsetBy(dx: -area.minX, dy: -area.minY), end = to.offsetBy(dx: -area.minX, dy: -area.minY)
    layer.frame = end
    layer.opacity = fade.1
    view.layer?.addSublayer(layer)
    panel.orderFrontRegardless()
    let timing = CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
    for (key, a, b) in [("position", NSValue(point: NSPoint(x: start.midX, y: start.midY)), NSValue(point: NSPoint(x: end.midX, y: end.midY))),
                        ("bounds", NSValue(rect: NSRect(origin: .zero, size: start.size)), NSValue(rect: NSRect(origin: .zero, size: end.size))),
                        ("opacity", NSNumber(value: fade.0), NSNumber(value: fade.1))] {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = a
        animation.toValue = b
        animation.duration = duration
        animation.timingFunction = timing
        layer.add(animation, forKey: key)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
        arrived?()
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { panel.orderOut(nil) }
    }
    return panel
}

let titleBarHeight: CGFloat = 32
private let titleBarTuck: CGFloat = 12   // hidden behind the window, to fill in its rounded top corners

/// New frame for a window with no room above it for a title bar. `top` is the highest the bar may start.
/// Top-left coordinates; nil = leave it alone.
func titleBarRoom(_ window: CGRect, top: CGFloat) -> CGRect? {
    let wanted = top + titleBarHeight
    guard window.minY < wanted else { return nil }
    var result = window
    result.origin.y = wanted
    // Shrink by what it moved down, so the bottom stays put, unless that would leave nothing.
    result.size.height = max(100, window.height - (wanted - window.minY))
    return result
}

/// A picture of a window alone shows see-through sidebars as one flat grey, not the colour on screen. Reading the
/// screen would give the real one but lights the recording indicator, so swap in what was measured there.
/// shortcut: dark mode only, and the real colour shifts a little with the wallpaper.
func seenColor(_ sampled: NSColor) -> NSColor {
    let near = { (a: CGFloat, b: CGFloat) in abs(a * 255 - b) < 2.5 }
    guard near(sampled.redComponent, 78), near(sampled.greenComponent, 78), near(sampled.blueComponent, 87) else { return sampled }
    return NSColor(srgbRed: 38 / 255, green: 40 / 255, blue: 49 / 255, alpha: 1)
}

/// The mean colour of part of a picture. `area` is in pixels from its top left.
func averageColor(_ image: CGImage, in area: CGRect) -> NSColor? {
    guard let part = image.cropping(to: area), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.interpolationQuality = .medium
        context.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return true
    }
    guard drawn else { return nil }
    return NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
}

/// What to lay over the top of a window so its rounded corners and outline look square and flush with the
/// title bar: each column takes the colour the window has just below. 2x pixels, `cornerRadius` points tall.
private func squaredTop(_ shot: CGImage, width: CGFloat, scale: CGFloat) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let row = shot.cropping(to: CGRect(x: 0, y: 3 * scale, width: CGFloat(shot.width), height: 1)) else { return nil }
    let across = Int(width), info = CGImageAlphaInfo.premultipliedLast.rawValue
    var pixels = [UInt8](repeating: 0, count: across * 4)
    pixels.withUnsafeMutableBytes { bytes in
        CGContext(data: bytes.baseAddress, width: across, height: 1, bitsPerComponent: 8, bytesPerRow: across * 4, space: space, bitmapInfo: info)?
            .draw(row, in: CGRect(x: 0, y: 0, width: across, height: 1))
    }
    guard across > 40 else { return nil }
    let color = { (x: Int) in
        seenColor(NSColor(srgbRed: CGFloat(pixels[x * 4]) / 255, green: CGFloat(pixels[x * 4 + 1]) / 255,
                          blue: CGFloat(pixels[x * 4 + 2]) / 255, alpha: 1)).cgColor
    }
    let height = cornerRadius
    guard let context = CGContext(data: nil, width: across * 2, height: Int(height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { return nil }
    context.scaleBy(x: 2, y: 2)
    // The outline along the top. The row's very ends are the window's own rounding, so start just inside.
    for x in 0..<across {
        context.setFillColor(color(max(12, min(across - 13, x))))
        context.fill(CGRect(x: CGFloat(x), y: height - 1.5, width: 1, height: 1.5))
    }
    // The two corners, outside the curve and over the outline that follows it.
    let inside = CGPath(roundedRect: CGRect(x: 1.5, y: -height * 2, width: CGFloat(across) - 3, height: height * 3 - 1.5),
                        cornerWidth: height - 1, cornerHeight: height - 1, transform: nil)
    for (left, sample) in [(CGFloat(0), 12), (CGFloat(across) - height, across - 13)] {
        context.saveGState()
        context.clip(to: CGRect(x: left, y: 0, width: height, height: height))
        context.addRect(CGRect(x: left, y: 0, width: height, height: height))
        context.addPath(inside)
        context.setFillColor(color(sample))
        context.fillPath(using: .evenOdd)
        context.restoreGState()
    }
    return context.makeImage()
}

private final class TitleState: ObservableObject {
    @Published var title = ""
    @Published var icon = NSImage()
    @Published var active = false
    let caption = CaptionState()
}

/// The title bar's grab area. A plain view hears the mouse from the first point of movement;
/// a SwiftUI gesture waits to be sure it is a drag.
private struct DragArea: NSViewRepresentable {
    let drag: (_ ended: Bool) -> Void
    let doubleClick: () -> Void
    let systemMenu: () -> Void

    final class Catcher: NSView {
        var drag: ((Bool) -> Void)?
        var doubleClick: (() -> Void)?
        var systemMenu: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { doubleClick?() } else { drag?(false) }   // notes where it started
        }
        override func mouseDragged(with event: NSEvent) { drag?(false) }
        override func mouseUp(with event: NSEvent) { drag?(true) }
        override func rightMouseDown(with event: NSEvent) { systemMenu?() }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) {
        view.drag = drag
        view.doubleClick = doubleClick
        view.systemMenu = systemMenu
    }
}

/// Where a window dropped at this point (AppKit coordinates) snaps to, in unit space from the top left:
/// the top edge fills the screen, a side takes its half, a corner its quarter.
func dragSnapZone(_ point: CGPoint, screen: CGRect) -> CGRect? {
    let left = point.x <= screen.minX + 2, right = point.x >= screen.maxX - 3
    let top = point.y >= screen.maxY - 2
    if left || right {
        let x: CGFloat = left ? 0 : 0.5
        if point.y >= screen.maxY - 100 { return CGRect(x: x, y: 0, width: 0.5, height: 0.5) }
        if point.y <= screen.minY + 100 { return CGRect(x: x, y: 0.5, width: 0.5, height: 0.5) }
        return CGRect(x: x, y: 0, width: 0.5, height: 1)
    }
    return top ? CGRect(x: 0, y: 0, width: 1, height: 1) : nil
}

/// Windows' window menu, as on a title bar's right-click: Restore or Maximize (whichever applies), Minimize, Close.
/// shortcut: no Move or Size (Windows' keyboard move mode) and no Alt+Space; add them if anyone asks.
func systemMenuEntries(maximized: Bool, minimize: @escaping () -> Void, maximize: @escaping () -> Void, close: @escaping () -> Void) -> [MenuEntry] {
    (maximized ? [MenuEntry("Restore", action: maximize)] : [])
        + [MenuEntry("Minimize", action: minimize)]
        + (maximized ? [] : [MenuEntry("Maximize", action: maximize)])
        + [.separator, MenuEntry("Close", action: close)]
}

private struct TitleBar: View {
    @ObservedObject var state: TitleState
    let drag: (_ ended: Bool) -> Void
    let minimize, maximize, close: () -> Void
    let snapHover: (Bool) -> Void

    var body: some View {
        let dark = state.caption.dark
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(nsImage: state.icon).resizable().frame(width: 16, height: 16)
                    Text(state.title).font(Theme.font(12)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .frame(maxHeight: .infinity)
                .foregroundStyle((dark ? Color.white : .black).opacity(state.active ? 1 : 0.5))
                .contentShape(Rectangle())
                .overlay(DragArea(drag: drag, doubleClick: maximize, systemMenu: {
                    WindowsMenu.shared.show(systemMenuEntries(maximized: state.caption.maximized, minimize: minimize, maximize: maximize, close: close),
                                            light: !dark)
                }))
                CaptionButton(code: 0xE921, label: "Minimize", dark: dark, action: minimize)
                CaptionButton(code: state.caption.maximized ? 0xE923 : 0xE922, label: state.caption.maximized ? "Restore" : "Maximize",
                              dark: dark, hover: snapHover, action: maximize)
                CaptionButton(code: 0xE8BB, label: "Close", dark: dark, closes: true, action: close)
            }
            .frame(height: titleBarHeight)
            Spacer(minLength: 0)
        }
        .background(dark ? Color(white: isWindows11 ? 0.125 : 0.17) : Color(white: 0.96))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: isWindows11 ? 8 : 0, topTrailingRadius: isWindows11 ? 8 : 0))
    }
}

/// A Windows title bar sitting on top of each app's windows. It covers nothing: the window
/// is moved down to make room, and the bar is ordered just behind it. Full-screen windows are left alone.
/// shortcut: polled; use AXObserver if it shows up in CPU use.
final class TitleBars {
    private struct Bar {
        let panel: NSPanel
        let state: TitleState
        var window: AXUIElement
        var frame = CGRect.zero   // the window's, top-left coordinates
        let cover: NSPanel        // a patch of the window's own colour over the Mac's three buttons
        var buttons: CGRect?      // where that goes, from the window's top left
        var sampled = (tick: 0, active: false)
        let edge: NSPanel         // paints the window's own colours over its rounded top corners

        func hideCovers() { cover.orderOut(nil); edge.orderOut(nil) }
        /// Window, then the corner paint, then the button patch.
        func stack(over id: CGWindowID) {
            edge.order(.above, relativeTo: Int(id))
            cover.order(.above, relativeTo: edge.windowNumber)
        }
    }
    private var bars: [CGWindowID: Bar] = [:]
    private var restoreFrames: [CGWindowID: CGRect] = [:]
    private var snapPanel: NSPanel?
    private var overMaximize: CGWindowID?
    private var timer: Timer?
    private var tick = 0
    private var dragStart: (mouse: NSPoint, origin: CGPoint, panel: NSPoint)?   // dragging our bar
    private var grabbed: (id: CGWindowID, mouse: NSPoint, window: CGRect, panel: NSPoint)?   // pressed elsewhere
    private var monitor: Any?
    // Moving another app's window waits for that app to answer, so it happens off the main thread,
    // and only the newest position is sent: a slow app skips steps instead of falling behind.
    private let mover = DispatchQueue(label: "window-mover", qos: .userInteractive)
    private var pending: (() -> Void, () -> Void)?   // move the window, then bring the bar along
    private var moving = false

    private func pump() {
        guard !moving, let (move, follow) = pending else { return }
        pending = nil
        moving = true
        mover.async {
            move()
            DispatchQueue.main.async {
                follow()
                self.moving = false
                self.pump()
            }
        }
    }

    init() {
        // Not while the mouse is down: asking every window about itself would hold up the drag.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            if NSEvent.pressedMouseButtons & 1 == 0, !isSliding, !systemQuiet { self?.update() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] in self?.follow($0) }
    }

    /// A window moved by its Mac title bar: its Windows one rides along with the same mouse travel.
    private func follow(_ event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            let click = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.height ?? 0) - mouse.y)
            grabbed = bars.first { $0.value.frame.insetBy(dx: -4, dy: -4).contains(click) }
                .map { ($0.key, mouse, $0.value.frame, $0.value.panel.frame.origin) }
            // The click raises the window over its patch; put the patch back at once.
            if let id = grabbed?.id { DispatchQueue.main.async { self.bars[id]?.stack(over: id) } }
        case .leftMouseDragged:
            guard let grabbed, let bar = bars[grabbed.id], let now = frame(of: bar.window) else { return }
            if now.size != grabbed.window.size { bar.hideCovers(); return bar.panel.orderOut(nil) }   // resizing: back on release
            if now.origin != grabbed.window.origin {
                bar.panel.setFrameOrigin(NSPoint(x: grabbed.panel.x + mouse.x - grabbed.mouse.x, y: grabbed.panel.y + mouse.y - grabbed.mouse.y))
                place(bar, over: now)
            }
        default:
            grabbed = nil
        }
    }

    private var signature = 0

    private func update() {
        guard let primary = NSScreen.screens.first else { return }
        tick += 1
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = onScreen.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        // Asking every window about itself is the costly part: at once if a window moved, opened or
        // changed places, otherwise twice a second to catch titles.
        let now = windowsSignature(onScreen, front: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
        guard now != signature || tick % 5 == 0 else { return }
        signature = now
        let visible = Set(order)
        var seen: Set<CGWindowID> = []
        // Only apps with something on screen are asked, and a hung one may not hold up the rest.
        let owners = Set(onScreen.filter { $0[kCGWindowLayer as String] as? Int == 0 }.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular
            && owners.contains(app.processIdentifier) && app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.2)
            let focused: AXUIElement? = attribute(element, kAXFocusedWindowAttribute)
            for window in attribute(element, kAXWindowsAttribute) as [AXUIElement]? ?? [] {
                guard let id = windowID(window), visible.contains(id),
                      attribute(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
                      attribute(window, kAXMinimizedAttribute) != true, (attribute(window, kAXCloseButtonAttribute) as AXUIElement?) != nil, attribute(window, "AXFullScreen") != true,
                      var frame = frame(of: window), frame.width >= 240,
                      let screen = screen(of: frame, primaryHeight: primary.frame.height) else { continue }
                // Not while a mouse button is down, so we don't fight a drag.
                if NSEvent.pressedMouseButtons == 0,
                   let target = titleBarRoom(frame, top: primary.frame.height - screen.visibleFrame.maxY) {
                    set(window, target)
                    frame = self.frame(of: window) ?? target
                }
                seen.insert(id)
                var bar = bars[id] ?? makeBar(id, window)
                bar.window = window
                bar.state.icon = app.icon ?? NSImage()
                let title: String = attribute(window, kAXTitleAttribute) ?? app.localizedName ?? ""
                if bar.state.title != title { bar.state.title = title }
                let active = app.isActive && focused.map { CFEqual($0, window) } == true
                if bar.state.active != active { bar.state.active = active }
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                if bar.state.caption.dark != dark { bar.state.caption.dark = dark }
                let maximized = maximizedTarget(for: frame) == frame
                if bar.state.caption.maximized != maximized { bar.state.caption.maximized = maximized }
                let place = axRect(CGRect(x: frame.minX, y: frame.minY - titleBarHeight, width: frame.width,
                                          height: titleBarHeight + titleBarTuck), primaryHeight: primary.frame.height)
                if bar.panel.frame != place { bar.panel.setFrame(place, display: true) }
                // Keep it directly behind its window, wherever that is in the stack.
                let behind = order.firstIndex(of: CGWindowID(bar.panel.windowNumber))
                if behind == nil || behind != order.firstIndex(of: id).map({ $0 + 1 }) { bar.panel.order(.below, relativeTo: Int(id)) }
                bar.frame = frame
                // Resampled when focus changes, and about once a second in case the window's colour does.
                if bar.buttons == nil || bar.sampled.active != active || bar.edge.frame.width != frame.width || tick - bar.sampled.tick >= 10 {
                    bar.buttons = buttonArea(window, in: frame)
                    bar.sampled = (tick, active)
                    paint(bar, id)
                }
                if bar.buttons == nil {
                    bar.hideCovers()
                } else {
                    self.place(bar, over: frame)
                    let places = [bar.cover.windowNumber, bar.edge.windowNumber].map { order.firstIndex(of: CGWindowID($0)) }
                    if let own = order.firstIndex(of: id), places != [own - 2, own - 1] { bar.stack(over: id) }
                }
                bars[id] = bar
            }
        }
        for (id, bar) in bars where !seen.contains(id) {
            bar.panel.orderOut(nil)
            bar.hideCovers()
            bars[id] = nil
        }
    }

    private func makeBar(_ id: CGWindowID, _ window: AXUIElement) -> Bar {
        let state = TitleState()
        let view = TitleBar(state: state, drag: { [weak self] in self?.drag(id, ended: $0) },
                            minimize: { [weak self] in self?.minimize(id) }, maximize: { [weak self] in self?.toggleMaximize(id) },
                            close: { [weak self] in self?.close(id) }, snapHover: { [weak self] in self?.snapHover(id, $0) })
        let panel = makePanel(view, frame: NSRect(x: 0, y: 0, width: 300, height: titleBarHeight + titleBarTuck))
        panel.level = .normal
        panel.hasShadow = false
        panel.collectionBehavior = [.transient, .ignoresCycle]   // stays on its Space, gone in Mission Control
        let cover = makePanel(Color.clear, frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        cover.level = .normal
        cover.hasShadow = false
        cover.collectionBehavior = panel.collectionBehavior
        cover.contentView = NSView()
        cover.contentView?.wantsLayer = true
        cover.contentView?.layer?.cornerRadius = 4
        let edge = makePanel(Color.clear, frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        edge.level = .normal
        edge.hasShadow = false
        edge.collectionBehavior = panel.collectionBehavior
        edge.ignoresMouseEvents = true   // resizing from the top edge still reaches the window
        edge.contentView = NSView()
        edge.contentView?.wantsLayer = true
        return Bar(panel: panel, state: state, window: window, cover: cover, edge: edge)
    }

    /// The space taken by the red, yellow and green buttons, from the window's top left. nil if it has none.
    private func buttonArea(_ window: AXUIElement, in frame: CGRect) -> CGRect? {
        let frames = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute].compactMap { name -> CGRect? in
            guard let button: AXUIElement = attribute(window, name) else { return nil }
            return self.frame(of: button)
        }
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
            .insetBy(dx: -3, dy: -3).offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// Fills the patch with the average of the strip of window just above the buttons, which is plain background.
    private func paint(_ bar: Bar, _ id: CGWindowID) {
        guard let area = bar.buttons, bar.frame.width > 0,
              let shot = thumbnail(id)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let scale = CGFloat(shot.width) / bar.frame.width
        bar.edge.contentView?.layer?.contents = squaredTop(shot, width: bar.frame.width, scale: scale)
        let strip = CGRect(x: area.minX, y: 2, width: area.width, height: max(2, area.minY - 2))
        guard let color = averageColor(shot, in: strip.applying(CGAffineTransform(scaleX: scale, y: scale))) else { return }
        bar.cover.contentView?.layer?.backgroundColor = seenColor(color).cgColor
    }

    private func place(_ bar: Bar, over window: CGRect) {
        guard let area = bar.buttons, let primary = NSScreen.screens.first else { return }
        let rect = axRect(area.offsetBy(dx: window.minX, dy: window.minY), primaryHeight: primary.frame.height)
        if bar.cover.frame != rect { bar.cover.setFrame(rect, display: true) }
        let top = axRect(CGRect(x: window.minX, y: window.minY, width: window.width, height: cornerRadius), primaryHeight: primary.frame.height)
        if bar.edge.frame != top { bar.edge.setFrame(top, display: true) }
    }

    private func screen(of frame: CGRect, primaryHeight: CGFloat) -> NSScreen? {
        NSScreen.screens.first { axRect($0.frame, primaryHeight: primaryHeight).contains(CGPoint(x: frame.midX, y: frame.minY)) }
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = axValue(window, kAXPositionAttribute, .cgPoint, CGPoint.zero),
              let size = axValue(window, kAXSizeAttribute, .cgSize, CGSize.zero) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func set(_ window: AXUIElement, _ frame: CGRect) {
        var origin = frame.origin, size = frame.size
        if let value = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
    }

    private func raise(_ window: AXUIElement) {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private func drag(_ id: CGWindowID, ended: Bool) {
        guard !ended, let bar = bars[id] else {
            var zone: CGRect?
            let mouse = NSEvent.mouseLocation
            // Let go against an edge and the window snaps there, as in Windows.
            if let start = dragStart, hypot(mouse.x - start.mouse.x, mouse.y - start.mouse.y) > 8, let bar = bars[id],
               let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.frame,
               let hit = dragSnapZone(mouse, screen: screen) {
                zone = hit
                if restoreFrames[id] == nil { restoreFrames[id] = CGRect(origin: start.origin, size: bar.frame.size) }
            }
            dragStart = nil
            // After the last move has landed.
            return mover.async { DispatchQueue.main.async {
                self.update()
                if let zone { self.snap(id, to: zone) }
            } }
        }
        let mouse = NSEvent.mouseLocation
        let start = dragStart ?? (mouse, bar.frame.origin, bar.panel.frame.origin)
        let first = dragStart == nil
        dragStart = start
        let dx = mouse.x - start.mouse.x, dy = mouse.y - start.mouse.y
        if first {
            return DispatchQueue.main.async {
                self.raise(bar.window)
                bar.stack(over: id)
            }
        }
        let origin = CGPoint(x: start.origin.x + dx, y: start.origin.y - dy)
        pending = ({
            var point = origin
            if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(bar.window, kAXPositionAttribute as CFString, value) }
        }, {
            bar.panel.setFrameOrigin(NSPoint(x: start.panel.x + dx, y: start.panel.y + dy))
            self.place(bar, over: CGRect(origin: origin, size: bar.frame.size))
        })
        pump()
    }

    private func maximizedTarget(for frame: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first, let screen = screen(of: frame, primaryHeight: primary.frame.height) else { return nil }
        let full = maximizedFrame(screen: axRect(screen.frame, primaryHeight: primary.frame.height), topInset: screen.safeAreaInsets.top, bar: barReserve(screen))
        return titleBarRoom(full, top: primary.frame.height - screen.visibleFrame.maxY) ?? full
    }

    /// A picture of the title bar and window as they look now, and where on screen that is.
    private func snapshot(_ id: CGWindowID, _ bar: Bar) -> (image: NSImage, rect: NSRect)? {
        guard let primary = NSScreen.screens.first, let body = thumbnail(id, sharp: true), let now = frame(of: bar.window) else { return nil }
        let top = thumbnail(CGWindowID(bar.panel.windowNumber), sharp: true)
        let window = axRect(now, primaryHeight: primary.frame.height)
        let rect = NSRect(x: window.minX, y: window.minY, width: window.width, height: window.height + titleBarHeight)
        let patch = bar.cover.contentView?.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
        let image = NSImage(size: rect.size, flipped: false) { _ in
            top?.draw(in: NSRect(x: 0, y: window.height - titleBarTuck, width: window.width, height: titleBarHeight + titleBarTuck))
            body.draw(in: NSRect(origin: .zero, size: window.size))
            if let patch, let area = bar.buttons {
                patch.setFill()
                NSBezierPath(roundedRect: NSRect(x: area.minX, y: window.height - area.maxY, width: area.width, height: area.height),
                             xRadius: 4, yRadius: 4).fill()
            }
            return true
        }
        return (image, rect)
    }

    private func minimize(_ id: CGWindowID) {
        guard let bar = bars[id] else { return }
        let shot = snapshot(id, bar)
        var pid: pid_t = 0
        AXUIElementGetPid(bar.window, &pid)
        if let shot, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: shot.rect.midX, y: shot.rect.midY)) }) {
            // Down into the app's own taskbar button, or the middle of the bar if we don't know where it is.
            let path = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path ?? ""
            let x = screen.frame.minX + (taskbarSpots[path] ?? screen.frame.width / 2)
            let size = NSSize(width: shot.rect.width * 0.12, height: shot.rect.height * 0.12)
            animateGhost(shot.image, from: shot.rect, to: NSRect(x: x - size.width / 2, y: screen.frame.minY, width: size.width, height: size.height),
                         fade: (1, 0), duration: 0.25, curve: (0.5, 0, 0.8, 0.6))
        }
        minimizeWindow(bar.window)
        bar.panel.orderOut(nil)
        bar.hideCovers()
        // So the taskbar button reacts now, not at its next poll.
        NotificationCenter.default.post(name: .windowsChanged, object: nil)
    }

    private func toggleMaximize(_ id: CGWindowID) {
        guard let bar = bars[id], let now = frame(of: bar.window), let target = maximizedTarget(for: now) else { return }
        raise(bar.window)
        let restoring = now == target
        if restoring && restoreFrames[id] == nil { return }
        let new = restoring ? restoreFrames.removeValue(forKey: id)! : target
        if !restoring { restoreFrames[id] = now }
        let move = { self.set(bar.window, new); self.update() }
        guard let primary = NSScreen.screens.first, let shot = snapshot(id, bar) else { return move() }
        let end = axRect(CGRect(x: new.minX, y: new.minY - titleBarHeight, width: new.width, height: new.height + titleBarHeight),
                         primaryHeight: primary.frame.height)
        // Growing: the picture covers the old window, which jumps once it has arrived.
        // Shrinking: the window jumps first, underneath the picture that is coming down onto it.
        let ghost = animateGhost(shot.image, from: shot.rect, to: end, fade: (1, 1), duration: 0.25, curve: (0.1, 0.9, 0.2, 1),
                                 hold: restoring ? 0 : 0.12) { if !restoring { move() } }
        if restoring { DispatchQueue.main.async { if ghost != nil { move() } } }
    }

    /// Windows 11 opens snap layouts after a moment over Maximize, and keeps them while the mouse is on either.
    private func snapHover(_ id: CGWindowID, _ over: Bool) {
        overMaximize = over ? id : overMaximize == id ? nil : overMaximize
        guard over, snapPanel == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.overMaximize == id, self.snapPanel == nil, let bar = self.bars[id] else { return }
            let buttonWidth = captionSize.width / 3
            let size = CGSize(width: 3 * (92 + 8) + 12, height: 2 * (60 + 8) + 12)
            let screen = bar.panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            let x = min(max(bar.panel.frame.maxX - buttonWidth * 1.5 - size.width / 2, screen.minX), screen.maxX - size.width)
            let top = bar.panel.frame.maxY - titleBarHeight + 4
            let panel = makePanel(SnapFlyout { [weak self] zone in self?.snap(id, to: zone) },
                                  frame: NSRect(x: x, y: top - size.height, width: size.width, height: size.height))
            panel.level = .popUpMenu
            panel.orderFrontRegardless()
            self.snapPanel = panel
            self.closeSnapSoon()
        }
    }

    private func closeSnapSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let panel = self.snapPanel else { return }
            if self.overMaximize != nil || panel.frame.contains(NSEvent.mouseLocation) { self.closeSnapSoon() } else { self.closeSnap() }
        }
    }

    private func closeSnap() {
        snapPanel?.orderOut(nil)
        snapPanel = nil
    }

    private func snap(_ id: CGWindowID, to zone: CGRect) {
        closeSnap()
        guard let bar = bars[id], let now = frame(of: bar.window), let full = maximizedTarget(for: now) else { return }
        // The zone includes our title bar, which sits above the window itself.
        let area = CGRect(x: full.minX, y: full.minY - titleBarHeight, width: full.width, height: full.height + titleBarHeight)
        let place = snapFrame(zone, in: area)
        if restoreFrames[id] == nil { restoreFrames[id] = now }
        raise(bar.window)
        set(bar.window, CGRect(x: place.minX, y: place.minY + titleBarHeight, width: place.width, height: place.height - titleBarHeight))
        update()
    }

    private func close(_ id: CGWindowID) {
        guard let bar = bars[id], let button: AXUIElement = attribute(bar.window, kAXCloseButtonAttribute) else { return }
        let shot = snapshot(id, bar)
        AXUIElementPerformAction(button, kAXPressAction as CFString)
        // Only if it really closed: it may be asking to save instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let open = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            guard let shot, !open.contains(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }) else { return }
            bar.panel.orderOut(nil)
            bar.hideCovers()
            animateGhost(shot.image, from: shot.rect, to: shot.rect.insetBy(dx: shot.rect.width * 0.04, dy: shot.rect.height * 0.04),
                         fade: (1, 0), duration: 0.17, curve: (0.4, 0, 1, 1))
        }
    }
}

/// Changes whenever a window on screen opens, closes, moves, resizes or restacks, or another app comes forward.
func windowsSignature(_ windows: [[String: Any]], front: pid_t) -> Int {
    var hash = Hasher()
    hash.combine(front)
    for window in windows {
        hash.combine(window[kCGWindowNumber as String] as? Int)
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
        for key in ["X", "Y", "Width", "Height"] { hash.combine(bounds[key]) }
    }
    return hash.finalize()
}
