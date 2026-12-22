import AppKit
import SwiftUI

// Windows 10 right-click menus, tooltips, calendar grid and message boxes, in place of the Mac ones.

struct MenuEntry: Identifiable {
    let id = UUID()
    let title: String
    var checked = false
    /// Entries with a glyph at the start of a menu draw as Windows 11's row of icon buttons.
    var glyph: Int?
    let action: (() -> Void)?

    init(_ title: String, glyph: Int? = nil, checked: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.glyph = glyph
        self.checked = checked
        self.action = action
    }
    private init() {
        title = ""
        action = nil
    }
    static var separator: MenuEntry { MenuEntry() }
}

/// Opens above the pointer when there isn't room below, and never off screen. AppKit coordinates.
func menuOrigin(at point: CGPoint, size: CGSize, screen: CGRect) -> CGPoint {
    let x = min(max(point.x, screen.minX), screen.maxX - size.width)
    let y = point.y - size.height >= screen.minY ? point.y - size.height : min(point.y, screen.maxY - size.height)
    return CGPoint(x: x, y: y)
}

/// The next selectable entry going `by` (+1 or -1), skipping separators and wrapping.
func menuStep(_ selectable: [Bool], from: Int?, by: Int) -> Int? {
    guard selectable.contains(true) else { return nil }
    var index = from ?? (by > 0 ? -1 : selectable.count)
    repeat { index = (index + by + selectable.count) % selectable.count } while !selectable[index]
    return index
}

// MARK: - menu

private var menuRow: CGFloat { isWindows11 ? 32 : 28 }
private let menuIconSize: CGFloat = 36

/// How many leading entries form the icon row.
func menuIconCount(_ entries: [MenuEntry]) -> Int { entries.prefix { $0.glyph != nil && $0.action != nil }.count }

/// Tooltips: a rounded card in Windows 11, a square box in Windows 10.
struct TooltipView: View {
    let text: String
    var body: some View {
        let label = Text(text).lineLimit(1).frame(maxWidth: .infinity, maxHeight: .infinity)
        if isWindows11 { label.background(Theme.flyout).modifier(Flyout(corner: 4)) }
        else { label.background(Color(white: 0.17)).border(Color(white: 0.46)) }
    }
}

final class MenuState: ObservableObject {
    @Published var highlighted: Int?
}

struct MenuView: View {
    let entries: [MenuEntry]
    let light: Bool
    @ObservedObject var state: MenuState

    var body: some View {
        VStack(spacing: 0) {
            let icons = menuIconCount(entries)
            if icons > 0 {
                HStack(spacing: 4) {
                    ForEach(0..<icons, id: \.self) { index in
                        Button { WindowsMenu.shared.choose(index) } label: {
                            Glyph(code: entries[index].glyph ?? 0, fallback: "circle", size: 16).frame(width: menuIconSize, height: menuIconSize)
                                .background(state.highlighted == index ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 { state.highlighted = index } }
                        .accessibilityLabel(entries[index].title)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4).padding(.vertical, 2)
                Color.gray.opacity(0.25).frame(height: 1).padding(.vertical, 3)
            }
            ForEach(Array(entries.enumerated()).dropFirst(icons), id: \.element.id) { index, entry in
                if entry.action == nil {
                    Color.gray.opacity(isWindows11 ? 0.25 : 0.4).frame(height: 1).padding(.vertical, 3).padding(.horizontal, isWindows11 ? 0 : 10)
                } else {
                    Button { WindowsMenu.shared.choose(index) } label: {
                        HStack(spacing: 8) {
                            Glyph(code: 0xE73E, fallback: "checkmark", size: 11).opacity(entry.checked ? 1 : 0).frame(width: 14)
                            Text(entry.title).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: menuRow)
                        // Windows 11 rounds the highlight and keeps it off the menu's edges.
                        .background(state.highlighted == index ? (isWindows11 ? Theme.hover : Color.gray.opacity(light ? 0.3 : 0.35)) : .clear,
                                    in: RoundedRectangle(cornerRadius: isWindows11 ? 4 : 0))
                        .padding(.horizontal, isWindows11 ? 4 : 0)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { if $0 { state.highlighted = index } }
                    .accessibilityAddTraits(entry.checked ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(isWindows11 ? Theme.flyout : Color(white: light ? 0.94 : 0.17))
        .border(isWindows11 ? .clear : Color(white: light ? 0.7 : 0.35))   // Flyout draws Windows 11's
        .foregroundStyle(light ? Color.black : .white)
    }
}

final class WindowsMenu {
    static let shared = WindowsMenu()
    private var panel: NSPanel?
    private var entries: [MenuEntry] = []
    private let state = MenuState()
    private var monitors: [Any] = []
    var isOpen: Bool { panel != nil }

    func show(_ entries: [MenuEntry], light: Bool, at point: CGPoint = NSEvent.mouseLocation) {
        close()
        Tooltip.shared.hide()
        guard !entries.isEmpty, let screen = NSScreen.underMouse?.frame else { return }
        self.entries = entries
        state.highlighted = nil
        let widest = entries.map { ($0.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width }.max() ?? 0
        let icons = menuIconCount(entries)
        let rows = entries.dropFirst(icons).reduce(6) { $0 + ($1.action == nil ? 7 : menuRow) }
        let size = CGSize(width: max(180, widest + 70, CGFloat(icons) * (menuIconSize + 4) + 8), height: rows + (icons > 0 ? menuIconSize + 4 + 7 : 0))
        // The Windows 11 theme is dark everywhere.
        let panel = makePanel(MenuView(entries: entries, light: light && !isWindows11, state: state).modifier(Flyout()),
                              frame: NSRect(origin: menuOrigin(at: point, size: size, screen: screen), size: size))
        panel.level = .popUpMenu
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.orderFrontRegardless()
        self.panel = panel
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, let panel = self.panel else { return event }
                if event.type == .keyDown { return self.key(event) }
                if event.window !== panel { self.close() }
                return event
            },
        ].compactMap { $0 }
    }

    private func key(_ event: NSEvent) -> NSEvent? {
        let selectable = entries.map { $0.action != nil }
        switch event.keyCode {
        case 125: state.highlighted = menuStep(selectable, from: state.highlighted, by: 1)
        case 126: state.highlighted = menuStep(selectable, from: state.highlighted, by: -1)
        case 36, 76: if let index = state.highlighted { choose(index) }
        case 53: close()
        default: return event
        }
        return nil
    }

    func choose(_ index: Int) {
        let action = entries.indices.contains(index) ? entries[index].action : nil
        close()
        action?()
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel?.orderOut(nil)
        panel = nil
    }
}

/// An invisible marker of where a menu applies. It never takes clicks itself.
final class RegionView: NSView {
    var entries: () -> [MenuEntry] = { [] }
    var light = false
    static let all = NSHashTable<RegionView>.weakObjects()
    private static var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func region(at point: NSPoint, in window: NSWindow) -> RegionView? {
        all.allObjects
            // Both: visibleRect can reach far past a view's own edges, and bounds ignores scrolling.
            .filter { view in
                let local = view.convert(point, from: nil)
                return view.window === window && !view.isHiddenOrHasHiddenAncestor && view.bounds.contains(local) && view.visibleRect.contains(local)
            }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    static func register(_ view: RegionView) {
        all.add(view)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control), let window = event.window else { return event }
            // Regions nest (an app button inside the bar): the smallest one under the pointer wins.
            guard let hit = region(at: event.locationInWindow, in: window) else { return event }
            WindowsMenu.shared.show(hit.entries(), light: hit.light)
            return nil
        }
    }
}

private struct Region: NSViewRepresentable {
    let light: Bool
    let entries: () -> [MenuEntry]

    func makeNSView(context: Context) -> RegionView {
        let view = RegionView()
        RegionView.register(view)
        return view
    }

    func updateNSView(_ view: RegionView, context: Context) {
        view.entries = entries
        view.light = light
    }
}

// MARK: - tooltip

final class Tooltip {
    static let shared = Tooltip()
    private var panel: NSPanel?
    private var pending: DispatchWorkItem?
    private var monitors: [Any] = []

    func schedule(_ text: String) {
        hide()
        guard !text.isEmpty else { return }
        let item = DispatchWorkItem { [weak self] in self?.show(text) }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func show(_ text: String) {
        guard let screen = NSScreen.underMouse?.frame else { return }
        let mouse = NSEvent.mouseLocation
        let width = min(360, (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width + 22)
        let size = CGSize(width: width, height: isWindows11 ? 30 : 24)
        let panel = makePanel(TooltipView(text: text),
                              frame: NSRect(origin: menuOrigin(at: CGPoint(x: mouse.x, y: mouse.y - 18), size: size, screen: screen), size: size))
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.orderFrontRegardless()
        self.panel = panel
        // A click usually changes what's under the pointer without a hover-out.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.hide() },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.hide()
                return event
            },
        ].compactMap { $0 }
    }

    func hide() {
        pending?.cancel()
        pending = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel?.orderOut(nil)
        panel = nil
    }
}

extension View {
    /// A Windows style right-click (or Control-click) menu. VoiceOver gets the same entries as actions.
    func winMenu(light: Bool = false, _ entries: @escaping () -> [MenuEntry]) -> some View {
        background(Region(light: light, entries: entries))
            .accessibilityActions {
                ForEach(entries().filter { $0.action != nil }) { entry in
                    Button(entry.title) { entry.action?() }
                }
            }
    }

    func winHelp(_ text: String) -> some View {
        onHover { inside in if inside { Tooltip.shared.schedule(text) } else { Tooltip.shared.hide() } }
            .onDisappear { Tooltip.shared.hide() }
            .accessibilityHint(text)
    }
}

// MARK: - calendar

/// Six weeks covering `date`'s month, starting on the calendar's first weekday.
func monthGrid(_ date: Date, calendar: Calendar) -> [Date] {
    guard let first = calendar.dateInterval(of: .month, for: date)?.start else { return [] }
    let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
    return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0 - lead, to: first) }
}

struct MonthView: View {
    @State private var month = Date()
    @State private var selected = Date()
    private let calendar = Calendar.current

    private func arrow(_ code: Int, _ label: String, _ by: Int) -> some View {
        Button { month = calendar.date(byAdding: .month, value: by, to: month) ?? month } label: {
            Glyph(code: code, fallback: by < 0 ? "chevron.up" : "chevron.down", size: isWindows11 ? 8 : 12)
                .frame(width: isWindows11 ? 40 : 30, height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    var body: some View {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let weekdays = (0..<7).map { String(symbols[($0 + calendar.firstWeekday - 1) % 7].prefix(2)) }
        // Windows 11's rows, measured from a recording: a 56pt title, 44pt weekdays and 42pt weeks.
        let eleven = isWindows11
        VStack(spacing: eleven ? 0 : 4) {
            HStack(spacing: eleven ? 0 : 8) {
                Text(month, format: .dateTime.month(.wide).year()).font(Theme.font(14)).fontWeight(eleven ? .semibold : .regular)
                Spacer()
                arrow(eleven ? 0xEDDB : 0xE70E, "Previous month", -1)
                arrow(eleven ? 0xEDDC : 0xE70D, "Next month", 1)
            }
            .padding(.leading, eleven ? 14 : 0).padding(.trailing, eleven ? 2 : 0).frame(height: eleven ? 56 : nil)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                ForEach(weekdays, id: \.self) { Text($0).fontWeight(isWindows11 ? .semibold : .regular).frame(height: isWindows11 ? 44 : 22) }
                ForEach(monthGrid(month, calendar: calendar), id: \.self) { day in
                    let today = calendar.isDateInToday(day)
                    Button { selected = day } label: {
                        Text("\(calendar.component(.day, from: day))")
                            .opacity(calendar.isDate(day, equalTo: month, toGranularity: .month) ? 1 : 0.4)
                            .foregroundStyle(today && isWindows11 ? Color.black : Color.white)
                            .frame(maxWidth: .infinity, minHeight: isWindows11 ? 42 : 26)
                            .background {
                                if isWindows11 { Circle().fill(today ? Theme.underline : .clear).frame(width: 40, height: 40) }
                                else { Rectangle().fill(today ? Theme.accent : .clear) }
                            }
                            .border(!isWindows11 && calendar.isDate(day, inSameDayAs: selected) ? Theme.underline : .clear, width: 2)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                }
            }
        }
        .overlay(ScrollCatcher { delta in
            if delta != 0 { month = calendar.date(byAdding: .month, value: delta > 0 ? -1 : 1, to: month) ?? month }
        })
        .buttonStyle(.plain)
    }
}

// MARK: - message box

private final class DialogWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { NSApp.stopModal() }   // Escape
}

/// A modal Windows message box with an OK button.
func windowsAlert(title: String, message: String) {
    let lines = message.split(separator: "\n", omittingEmptySubsequences: false).count
    let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: CGFloat(max(160, 110 + lines * 20))), styleMask: [.borderless], backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.hasShadow = true
    window.level = .modalPanel
    window.contentView = NSHostingView(rootView:
        VStack(spacing: 0) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 30)
            Text(message).font(Theme.font(13)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16)
            HStack {
                Spacer()
                Button { NSApp.stopModal() } label: {
                    Text("OK").frame(width: 80, height: 26).background(Color(white: 0.88)).border(Theme.accent, width: 2).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
            .padding(10)
            .background(Color(white: 0.94))
        }
        .font(Theme.font(12))
        .foregroundStyle(.black)
        .background(Color.white)
        .border(Theme.accent)
        .environment(\.colorScheme, .light))
    window.center()
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    NSApp.runModal(for: window)
    window.orderOut(nil)
}
