import AppKit
import SwiftUI

// Windows' Alt+Tab, on Option+Tab (the key Mac keyboards label "alt"), and Windows 11's Task View.
// Command stays macOS's own switcher.

/// Windows in Alt+Tab order: on-screen ones front to back, then the rest (minimized, other Spaces) as listed.
func altTabOrder(_ windows: [CGWindowID], zOrder: [CGWindowID]) -> [CGWindowID] {
    let rank = Dictionary(zOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    return windows.enumerated().sorted { a, b in
        (rank[a.element] ?? Int.max, a.offset) < (rank[b.element] ?? Int.max, b.offset)
    }.map(\.element)
}

/// Every size of a card and the panel around it, scaled from a Windows screenshot to this screen.
/// Text and icons never shrink below what stays readable.
struct CardMetrics: Equatable {
    var height, header, icon, font, gap, pad, ring: CGFloat

    init(height: CGFloat, reference: (height: CGFloat, header: CGFloat, gap: CGFloat, pad: CGFloat)) {
        let scale = height / reference.height
        self.height = height
        header = max(28, (reference.header * scale).rounded())
        icon = max(16, (header * 0.42).rounded())
        font = max(12, (header * 0.31).rounded())
        gap = max(8, (reference.gap * scale).rounded())
        pad = max(16, (reference.pad * scale).rounded())
        ring = max(2, (4 * scale).rounded())
    }

    /// Alt+Tab, from a 1080p screenshot (270 cards, 48 header, 32 apart, 70 padding): about 18% of the visible screen.
    static func altTab(visibleHeight: CGFloat) -> CardMetrics {
        CardMetrics(height: max(140, (visibleHeight * 0.18).rounded()), reference: (270, 48, 32, 70))
    }

    /// Task View: proportions from a 1920x1067 screenshot (37 header and 14 apart on 391 cards), at Alt+Tab's size,
    /// 18% of the visible screen; the screenshot's 37% looked far too big on a Mac.
    static func taskView(visibleHeight: CGFloat) -> CardMetrics {
        CardMetrics(height: max(140, (visibleHeight * 0.18).rounded()), reference: (391, 37, 14, 48))
    }

    /// A card's width: the window's own shape under the header, kept between a narrow and a wide limit.
    func width(_ picture: CGSize?) -> CGFloat {
        let body = height - header
        guard let picture, picture.height > 0 else { return (body * 1.6).rounded() }   // 16:10 when there is no picture
        return min(max(body * picture.width / picture.height, body * 0.9), body * 2.35).rounded()
    }
}

/// Indexes of the cards on each row: one row unless it would run wider than `maxWidth`.
func altTabRows(_ widths: [CGFloat], maxWidth: CGFloat, gap: CGFloat) -> [[Int]] {
    var rows: [[Int]] = [], used: CGFloat = 0
    for (i, width) in widths.enumerated() {
        if let last = rows.indices.last, used + gap + width <= maxWidth {
            rows[last].append(i); used += gap + width
        } else {
            rows.append([i]); used = width
        }
    }
    return rows
}

final class AltTabState: ObservableObject {
    @Published var entries: [(window: Win, item: AppItem)] = []
    @Published var selected = 0
    @Published var shots: [CGWindowID: NSImage] = [:]
    var rows: [[Int]] = []
    var metrics = CardMetrics.altTab(visibleHeight: 900)
    @Published var shown = false             // drives the open and close animations
    @Published var launching: CGWindowID?    // Task View: the card that was clicked grows as the rest fade

    /// Cuts the cards into rows and returns the size of the block they make, padding included.
    @discardableResult
    func layout(maxWidth: CGFloat) -> CGSize {
        let widths = entries.map { metrics.width(shots[$0.window.id]?.size) }
        rows = altTabRows(widths, maxWidth: maxWidth - 2 * metrics.pad, gap: metrics.gap)
        var widest: CGFloat = 0
        for row in rows {
            let cards: CGFloat = row.reduce(0) { $0 + widths[$1] }
            widest = max(widest, cards + CGFloat(row.count - 1) * metrics.gap)
        }
        let count = CGFloat(rows.count)
        let height: CGFloat = count * metrics.height + max(count - 1, 0) * metrics.gap + 2 * metrics.pad
        return CGSize(width: widest + 2 * metrics.pad, height: height)
    }

    /// Task View: full size if the cards fit on one row, else smaller (down to 12% of the screen), then rows.
    func fitTaskView(width: CGFloat, visibleHeight: CGFloat) {
        metrics = .taskView(visibleHeight: visibleHeight)
        while layout(maxWidth: width).height > 0, rows.count > 1, metrics.height * 0.9 >= max(120, visibleHeight * 0.12) {
            metrics = CardMetrics(height: (metrics.height * 0.9).rounded(), reference: (391, 37, 14, 48))
        }
    }

    /// Drops a closed window's card, keeping the pick on a card that is still there.
    func remove(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        entries.remove(at: index)
        if selected > index || selected >= entries.count { selected = max(0, selected - 1) }
    }
}

/// Rows of cards, as both overlays lay them out.
private struct CardRows: View {
    @ObservedObject var state: AltTabState
    var ringed: (Int) -> Bool = { _ in false }
    var ringsUnderMouse = false
    let choose: (Int) -> Void
    let closeWindow: (Int) -> Void
    @Namespace private var ring   // one pick ring, which slides from card to card

    var body: some View {
        VStack(spacing: state.metrics.gap) {
            ForEach(Array(state.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: state.metrics.gap) {
                    // Keyed by window, not position, so a closed card leaves and the rest slide over.
                    ForEach(row.filter { state.entries.indices.contains($0) }.map { (index: $0, id: state.entries[$0].window.id) }, id: \.id) { card in
                        WindowCard(entry: state.entries[card.index], shot: state.shots[card.id],
                                   metrics: state.metrics, ringed: ringed(card.index), ringsUnderMouse: ringsUnderMouse,
                                   ringSpace: ring, launching: state.launching == card.id,
                                   close: { closeWindow(card.index) })
                            .onTapGesture { choose(card.index) }
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
            }
        }
    }
}

/// One window as Alt+Tab and Task View draw it: a header with icon, title and (under the mouse) a close X, over its picture.
struct WindowCard: View {
    let entry: (window: Win, item: AppItem)
    let shot: NSImage?
    let metrics: CardMetrics
    var ringed = false
    var ringsUnderMouse = false   // Task View rings the card under the mouse; Alt+Tab only the pick
    var ringSpace: Namespace.ID?
    var launching = false
    var close: (() -> Void)?
    @State private var over = false
    @State private var overClose = false
    private let dark = isWindows11

    var body: some View {
        let width = metrics.width(shot?.size)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: entry.item.icon).resizable().frame(width: metrics.icon, height: metrics.icon)
                Text(entry.window.title).font(Theme.font(metrics.font)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let close, over {
                    // Red under the mouse, like the close button on a Windows title bar.
                    Button(action: close) {
                        Glyph(code: 0xE8BB, fallback: "xmark", size: 10)
                            .frame(width: min(32, metrics.header - 6), height: min(32, metrics.header - 6))
                            .background(overClose ? Color(red: 0.77, green: 0.17, blue: 0.11) : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(overClose ? Color.white : dark ? .white : .black)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { overClose = $0 }
                    .accessibilityLabel("Close")
                    .transition(.opacity)
                }
            }
            .padding(.leading, metrics.header / 3).padding(.trailing, 4)
            .frame(height: metrics.header)
            .foregroundStyle(dark ? Color.white : .black)
            .background(dark ? Color(white: 0.17) : Color(white: 0.95))
            Group {
                if let shot { Image(nsImage: shot).resizable().scaledToFill() }
                else { Image(nsImage: entry.item.icon).resizable().scaledToFit().frame(width: 64, height: 64) }
            }
            .frame(width: width, height: metrics.height - metrics.header)
            .clipped()
            .background(dark ? Color(white: 0.1) : .white)
        }
        .frame(width: width, height: metrics.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        // The pick: a ring in the accent colour (as the active-app pill), as far outside the card as it is thick.
        // One ring slides between cards; Task View's hover ring fades in and out.
        .overlay {
            if ringed, let ringSpace { ringShape.matchedGeometryEffect(id: "ring", in: ringSpace) }
            else if ringed { ringShape }
        }
        .overlay { ringShape.opacity(ringsUnderMouse && over ? 1 : 0) }
        .scaleEffect(launching ? 1.06 : 1)
        .opacity(launching ? 0 : 1)
        .contentShape(Rectangle())
        .onHover { hovering in withAnimation(.easeOut(duration: 0.1)) { over = hovering } }
        .overlay(MiddleClick { close?() })   // as in Task View
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.window.title)
        .accessibilityAddTraits(.isButton)
    }

    private var ringShape: some View {
        RoundedRectangle(cornerRadius: 8 + metrics.ring * 1.5)
            .strokeBorder(Color(nsColor: Theme.accentLight), lineWidth: metrics.ring)
            .padding(-metrics.ring * 2)
            .allowsHitTesting(false)
    }
}

/// Every taskbar window, front to back, then minimized ones: the order Alt+Tab and Task View show.
func switcherEntries(_ model: AppModel) -> [(window: Win, item: AppItem)] {
    let all = model.items.flatMap { item in item.windows.map { (window: $0, item: item) } }
    let zOrder = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        .compactMap { ($0[kCGWindowNumber as String] as? Int).map(CGWindowID.init) }
    return altTabOrder(all.map(\.window.id), zOrder: zOrder).compactMap { id in all.first { $0.window.id == id } }
}

private func capture(_ state: AltTabState) {
    state.shots = [:]
    for entry in state.entries { if let shot = thumbnail(entry.window.id) { state.shots[entry.window.id] = shot } }
}

/// Acrylic behind both overlays: dark in the Windows 11 theme, Windows' light blue-grey in the Windows 10 one.
private struct Acrylic: View {
    var body: some View {
        (isWindows11 ? Color(white: 0.12).opacity(0.62) : Color(red: 0.8, green: 0.86, blue: 0.95).opacity(0.55)).background(Blur())
    }
}

// MARK: - Alt+Tab

private struct AltTabView: View {
    @ObservedObject var state: AltTabState
    let closeWindow: (Int) -> Void

    var body: some View {
        CardRows(state: state, ringed: { $0 == state.selected }, choose: { AltTab.shared?.choose($0) }, closeWindow: closeWindow)
            .padding(state.metrics.pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Acrylic())
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(isWindows11 ? 0.1 : 0.3)))
            .scaleEffect(state.shown ? 1 : 0.95)
            .opacity(state.shown ? 1 : 0)
            .environment(\.colorScheme, isWindows11 ? .dark : .light)
    }
}

final class AltTab {
    static var shared: AltTab?
    private let model: AppModel
    private let state = AltTabState()
    private var panel: NSPanel?
    private var screen = NSRect.zero
    private var tap: CFMachPort?

    init(model: AppModel) {
        self.model = model
        // An active tap, like the media keys': Accessibility covers it, and it can keep Option+Tab from the app in front.
        let callback: CGEventTapCallBack = { _, type, event, info in
            let me = Unmanaged<AltTab>.fromOpaque(info!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        self.callback = callback
        AltTab.shared = self
        if !startTap() {
            // macOS wants Input Monitoring for keyboard taps: ask with its own prompt, once, and try again
            // when it is granted. Until then Option+Tab simply reaches the app in front, as if we weren't here.
            if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
            retry = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] timer in
                if self?.startTap() != false { timer.invalidate() }
            }
        }
    }

    private var callback: CGEventTapCallBack?
    private var retry: Timer?

    /// False while macOS refuses the tap.
    private func startTap() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let callback, let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                                         eventsOfInterest: CGEventMask(mask), callback: callback,
                                                         userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        return true
    }

    /// True when the key was ours, so the app in front never sees it.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let flags = event.flags
        if type == .flagsChanged {
            if panel != nil, !flags.contains(.maskAlternate) { choose(state.selected) }
            return false
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let open = panel != nil
        switch key {
        case 48 where flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && !flags.contains(.maskControl):   // Tab
            if !open { show() } else { step(flags.contains(.maskShift) ? -1 : 1) }
            return true
        case 53 where flags.contains(.maskControl) && flags.contains(.maskShift):   // Ctrl+Shift+Esc: Task Manager
            let taskManager = "/Applications/Task Manager.app"
            NSWorkspace.shared.open(URL(fileURLWithPath: FileManager.default.fileExists(atPath: taskManager)
                ? taskManager : "/System/Applications/Utilities/Activity Monitor.app"))
            return true
        case 53 where open: close(); return true                // Esc
        case 117 where open, 13 where open: closeWindow(state.selected); return true   // Delete or W closes the pick
        case 123 where open: step(-1); return true              // left
        case 124 where open: step(1); return true               // right
        case 36 where open: choose(state.selected); return true // Return
        default: return false
        }
    }

    private func show() {
        guard !screenIsLocked, let screen = NSScreen.underMouse else { return }
        state.entries = switcherEntries(model)
        guard !state.entries.isEmpty else { return }
        state.selected = state.entries.count > 1 ? 1 : 0   // the window before this one, as in Windows
        state.shown = false
        state.metrics = .altTab(visibleHeight: screen.visibleFrame.height)
        capture(state)
        self.screen = screen.frame
        let panel = makePanel(AltTabView(state: state) { [weak self] in self?.closeWindow($0) }, frame: fit())
        panel.level = .popUpMenu
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.orderFrontRegardless()
        self.panel = panel
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.15)) { self.state.shown = true } }
    }

    /// The panel's frame for the cards there are now, centred on the screen.
    private func fit() -> NSRect {
        let size = state.layout(maxWidth: screen.width - 80)
        let height = min(size.height, screen.height - 40)
        return NSRect(x: screen.midX - size.width / 2, y: screen.midY - height / 2, width: size.width, height: height)
    }

    private func step(_ by: Int) {
        guard !state.entries.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.12)) { state.selected = (state.selected + by + state.entries.count) % state.entries.count }
    }

    func choose(_ index: Int) {
        let entry = state.entries.indices.contains(index) ? state.entries[index] : nil
        close()
        if let entry { model.focus(entry.window, of: entry.item) }
    }

    /// The X on a card: closes that window and keeps the switcher open with the rest.
    private func closeWindow(_ index: Int) {
        guard state.entries.indices.contains(index) else { return }
        model.close(state.entries[index].window)
        if state.entries.count == 1 { return close() }
        var frame = NSRect.zero
        withAnimation(.easeOut(duration: 0.2)) {
            state.remove(index)
            frame = fit()
            state.objectWillChange.send()
        }
        panel?.setFrame(frame, display: true, animate: true)
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
        state.entries = []
        state.shots = [:]
    }

    /// For the snapshot: the panel's content with these windows and pictures, the first picked as in the screenshot.
    static func preview(_ entries: [(window: Win, item: AppItem)], shots: [CGWindowID: NSImage], visibleHeight: CGFloat) -> (view: some View, size: CGSize) {
        let state = AltTabState()
        state.entries = entries
        state.shots = shots
        state.selected = 0
        state.shown = true
        state.metrics = .altTab(visibleHeight: visibleHeight)
        let size = state.layout(maxWidth: 1840)
        return (AltTabView(state: state) { _ in }, size)
    }
}

// MARK: - Task View

/// Windows 11's Task View: every window as a card over acrylic; the taskbar stays on top.
/// shortcut: no desktops strip. Listing, switching or adding Spaces needs private macOS APIs.
final class TaskView {
    static var shared: TaskView?
    private let model: AppModel
    private let state = AltTabState()
    private var panel: NSPanel?
    private var keys: Any?

    init(model: AppModel) {
        self.model = model
        TaskView.shared = self
    }

    var isOpen: Bool { panel != nil }

    func toggle() { if isOpen { close() } else { show() } }

    private func show() {
        guard !screenIsLocked, let display = NSScreen.underMouse else { return }
        let screen = display.frame
        let frame = NSRect(x: screen.minX, y: screen.minY + barHeight, width: screen.width, height: screen.height - barHeight)
        state.entries = switcherEntries(model)
        state.selected = -1   // nothing ringed until the mouse is over a card
        state.shown = false
        state.launching = nil
        capture(state)
        state.fitTaskView(width: frame.width, visibleHeight: display.visibleFrame.height)
        let panel = makePanel(TaskViewOverlay(state: state, choose: { [weak self] in self?.choose($0) },
                                              closeWindow: { [weak self] in self?.closeWindow($0) },
                                              dismiss: { [weak self] in self?.close() }),
                              frame: frame, takesKeyboard: true)
        panel.level = .floating   // over windows, under the taskbar
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        // Windows 11: the backdrop fades in as the cards grow from 90% and fade in.
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { self.state.shown = true } }
        // Esc closes it, as in Windows.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, self?.isOpen == true else { return event }
            self?.close()
            return nil
        }
    }

    /// The clicked card grows and fades as everything else leaves.
    private func choose(_ index: Int) {
        guard state.entries.indices.contains(index) else { return close() }
        let entry = state.entries[index]
        close(launching: entry.window.id)
        model.focus(entry.window, of: entry.item)
    }

    private func closeWindow(_ index: Int) {
        guard state.entries.indices.contains(index) else { return }
        model.close(state.entries[index].window)
        let size = panel?.frame.size ?? CGSize(width: 1920, height: 1080)
        withAnimation(.easeOut(duration: 0.2)) {
            state.remove(index)
            state.fitTaskView(width: size.width, visibleHeight: NSScreen.underMouse?.visibleFrame.height ?? size.height)
            state.objectWillChange.send()
        }
    }

    /// A quick reverse of the way in: 167ms, as Windows' exits.
    func close(launching: CGWindowID? = nil) {
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        guard let leaving = panel else { return }
        panel = nil
        leaving.ignoresMouseEvents = true
        withAnimation(.easeIn(duration: 0.167)) {
            state.launching = launching
            state.shown = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { leaving.orderOut(nil) }
    }

    /// For the snapshot.
    static func preview(_ entries: [(window: Win, item: AppItem)], shots: [CGWindowID: NSImage], size: CGSize) -> some View {
        let state = AltTabState()
        state.entries = entries
        state.shots = shots
        state.selected = -1
        state.shown = true
        state.fitTaskView(width: size.width, visibleHeight: size.height + barHeight)
        return TaskViewOverlay(state: state, choose: { _ in }, closeWindow: { _ in }, dismiss: {})
    }
}

private struct TaskViewOverlay: View {
    @ObservedObject var state: AltTabState
    let choose: (Int) -> Void
    let closeWindow: (Int) -> Void
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            // Clicking anywhere but a card closes Task View.
            Acrylic().opacity(state.shown ? 1 : 0).contentShape(Rectangle()).onTapGesture(perform: dismiss)
            if state.entries.isEmpty {
                Text("No open windows").font(Theme.font(15)).allowsHitTesting(false)
            } else {
                GeometryReader { geo in
                    ScrollView {
                        CardRows(state: state, ringsUnderMouse: true, choose: choose, closeWindow: closeWindow)
                            .padding(state.metrics.pad)
                            .frame(maxWidth: .infinity, minHeight: geo.size.height)   // centred until it needs scrolling
                            .scaleEffect(state.shown ? 1 : 0.9)
                            .opacity(state.shown || state.launching != nil ? 1 : 0)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .foregroundStyle(isWindows11 ? Color.white : .black)
        .environment(\.colorScheme, isWindows11 ? .dark : .light)
    }
}
