import AppKit
import SQLite3
import SwiftUI

struct Notice: Identifiable, Equatable {
    let id: String
    let bundleID: String
    let title: String
    let body: String
    let date: Date
}

/// macOS's own list of delivered notifications. It needs Full Disk Access.
let notificationDatabase = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db").path

/// Claude Code notifies through AppleScript, which macOS credits to Script Editor. Show it as Claude.
func sender(_ bundleID: String, title: String) -> String {
    bundleID.lowercased() == "com.apple.scripteditor2" && title == "Claude Code" ? "com.anthropic.claudefordesktop" : bundleID
}

/// Newest first. nil when the database can't be read. Opened read-only: nothing in it is ever changed.
func readNotifications(path: String) -> [Notice]? {
    var db: OpaquePointer?
    var query: OpaquePointer?
    defer { sqlite3_finalize(query); sqlite3_close(db) }
    let sql = """
        SELECT a.identifier, hex(r.uuid), r.delivered_date, r.data FROM record r
        JOIN app a ON a.app_id = r.app_id ORDER BY r.delivered_date DESC LIMIT 100
        """
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return nil }
    var result: [Notice] = []
    while sqlite3_step(query) == SQLITE_ROW {
        guard let app = sqlite3_column_text(query, 0), let uuid = sqlite3_column_text(query, 1),
              let bytes = sqlite3_column_blob(query, 3) else { continue }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 3)))
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let request = root["req"] as? [String: Any] else { continue }
        let title = request["titl"] as? String ?? ""
        let body = [request["subt"] as? String, request["body"] as? String].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        if title.isEmpty && body.isEmpty { continue }
        result.append(Notice(id: String(cString: uuid), bundleID: sender(String(cString: app), title: title), title: title, body: body,
                             date: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(query, 2))))
    }
    return result
}

/// What is new since last time. Nothing on the first read, and nothing old.
func arrivals(_ notices: [Notice], seen: Set<String>?, now: Date) -> [Notice] {
    guard let seen else { return [] }
    return notices.filter { !seen.contains($0.id) && now.timeIntervalSince($0.date) < 60 }
}

/// One block per app, apps ordered by their newest notification. `notices` is newest first.
func grouped(_ notices: [Notice]) -> [[Notice]] {
    var order: [String] = []
    var byApp: [String: [Notice]] = [:]
    for notice in notices {
        if byApp[notice.bundleID] == nil { order.append(notice.bundleID) }
        byApp[notice.bundleID, default: []].append(notice)
    }
    return order.compactMap { byApp[$0] }
}

final class NotificationStore: ObservableObject {
    @Published var notices: [Notice] = []
    @Published var allowed = true
    /// Called with each notification that arrives while we're running.
    var arrived: ((Notice) -> Void)?
    private var seen: Set<String>?
    /// Dismissing only hides it here; macOS keeps its own copy.
    private var dismissed = Set(UserDefaults.standard.stringArray(forKey: "dismissedNotices") ?? [])

    func reload() {
        let found = readNotifications(path: notificationDatabase)
        if allowed != (found != nil) { allowed = found != nil }
        // Only a count, never contents, so access can be checked with `defaults read`.
        if UserDefaults.standard.object(forKey: "noticesRead") as? Int != found?.count ?? -1 {
            UserDefaults.standard.set(found?.count ?? -1, forKey: "noticesRead")
        }
        guard let found else { return }
        let fresh = arrivals(found, seen: seen, now: Date())
        seen = Set(found.map(\.id))
        let visible = found.filter { !dismissed.contains($0.id) }
        if visible != notices { notices = visible }
        fresh.reversed().forEach { arrived?($0) }
    }

    func dismiss(_ gone: [Notice]) {
        dismissed.formUnion(gone.map(\.id))
        UserDefaults.standard.set(Array(dismissed), forKey: "dismissedNotices")
        notices.removeAll { dismissed.contains($0.id) }
    }
}

private func appURL(_ bundleID: String) -> URL? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
}

private struct AppHeader: View {
    let bundleID: String
    let dismiss: () -> Void

    var body: some View {
        let url = appURL(bundleID)
        HStack(spacing: 8) {
            if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18) }
            Text(url?.deletingPathExtension().lastPathComponent ?? bundleID).lineLimit(1)
            Spacer()
            Button(action: dismiss) { Glyph(code: 0xE8BB, fallback: "xmark", size: 10).frame(width: 24, height: 24).hoverFill() }
                .accessibilityLabel("Dismiss")
        }
    }
}

private struct NoticeText: View {
    let notice: Notice
    var lines = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !notice.title.isEmpty { Text(notice.title).font(Theme.font(14)).fontWeight(.semibold).lineLimit(2) }
            if !notice.body.isEmpty { Text(notice.body).font(Theme.font(13)).opacity(0.75).lineLimit(lines) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

/// One app's block: header, its newest notification, and the rest behind "+N notifications".
private struct NoticeGroup: View {
    let notices: [Notice]   // newest first, never empty
    let open: () -> Void
    let dismiss: ([Notice]) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppHeader(bundleID: notices[0].bundleID) { dismiss(notices) }
            ForEach(expanded ? notices : [notices[0]]) { notice in
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(notice.date, format: Calendar.current.isDateInToday(notice.date)
                             ? .dateTime.hour().minute() : .dateTime.weekday(.wide)).opacity(0.7)
                        NoticeText(notice: notice)
                    }
                }
            }
            if notices.count > 1 {
                Button { expanded.toggle() } label: {
                    Text(expanded ? "See fewer" : "+\(notices.count - 1) notification\(notices.count > 2 ? "s" : "")")
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .hoverFill(Color.white.opacity(0.06))
                }
            }
        }
        .padding(14)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }
}

/// Windows 11: a notifications card that grows with its contents, above a calendar card.
/// Windows 10: the full-height action center.
struct NotificationPanel: View {
    @ObservedObject var store: NotificationStore
    var doNotDisturb = false
    let close: () -> Void
    @State private var calendarOpen = true
    @State private var listHeight: CGFloat = 0
    @State private var leaving: Set<String> = []   // sliding out

    /// Windows slides them off to the right first, then the card drops to fit what's left.
    private func slideAway(_ gone: [Notice]) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return store.dismiss(gone) }
        let ids = Set(gone.map(\.id))
        withAnimation(.easeIn(duration: 0.2)) { leaving.formUnion(ids) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            withAnimation(.easeOut(duration: 0.25)) { store.dismiss(gone) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { leaving.subtract(ids) }
        }
    }

    var body: some View {
        Group {
            if isWindows11 {
                VStack(spacing: 12) {
                    Spacer(minLength: 0)
                    notifications.background(Theme.panel).modifier(Flyout())
                    calendar.background(Theme.panel).modifier(Flyout())
                }
            } else {
                notifications.frame(maxHeight: .infinity, alignment: .top).background(Theme.panel)
            }
        }
        .buttonStyle(.plain)
        .font(Theme.font(12))
    }

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isWindows11 ? "Notifications" : "ACTION CENTER").font(Theme.font(14)).fontWeight(.semibold)
                Spacer()
                if !store.notices.isEmpty {
                    Button { slideAway(store.notices) } label: {
                        Text(isWindows11 ? "Clear all" : "Clear all notifications").padding(.horizontal, 10).padding(.vertical, 5)
                            .hoverFill(Color.white.opacity(0.06))
                    }
                }
            }
            .padding(14)
            if doNotDisturb {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Glyph(code: isWindows11 ? 0xF285 : 0xE708, fallback: "bell.slash")
                        Text("Do not disturb is on").font(Theme.font(14)).fontWeight(.semibold)
                    }
                    Button { settings("com.apple.Notifications-Settings.extension") } label: {
                        Text("Notification settings").underline().foregroundStyle(Theme.underline)
                    }
                }
                .padding([.horizontal, .bottom], 14)
            }
            if !store.allowed {
                message("Turn on Full Disk Access for Win10Taskbar to see notifications here, then quit and reopen it.") {
                    settings("com.apple.preference.security?Privacy_AllFiles")
                }
            } else if store.notices.isEmpty {
                message("No new notifications")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(grouped(store.notices), id: \.first!.bundleID) { group in
                            NoticeGroup(notices: group, open: {
                                store.dismiss([group[0]])
                                close()
                                if let url = appURL(group[0].bundleID) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                            }, dismiss: slideAway)
                            .offset(x: group.allSatisfy { leaving.contains($0.id) } ? 380 : 0)
                            .transition(.identity)
                        }
                    }
                    .background(GeometryReader { geo in
                        Color.clear.onAppear { listHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, height in
                                withAnimation(leaving.isEmpty ? nil : .easeOut(duration: 0.25)) { listHeight = height }
                            }
                    })
                }
                // As tall as its contents, until the screen runs out.
                .frame(maxHeight: listHeight)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var calendar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(Date(), format: .dateTime.weekday(.wide).month(.wide).day()).font(Theme.font(14))
                Spacer()
                Button { calendarOpen.toggle() } label: {
                    Glyph(code: calendarOpen ? 0xE70D : 0xE70E, fallback: "chevron.down", size: 11).frame(width: 24, height: 24)
                        .hoverFill(Color.white.opacity(0.06))
                }
                .accessibilityLabel(calendarOpen ? "Hide calendar" : "Show calendar")
            }
            .padding(.horizontal, 16).frame(height: 50)
            if calendarOpen {
                Divider()
                MonthView().padding(.horizontal, 2).padding(.bottom, 2)
                Divider()
                FocusBar()
            }
        }
    }

    private func settings(_ pane: String) {
        close()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(pane)")!)
    }

    private func message(_ text: String, openSettings: (() -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            Text(text).multilineTextAlignment(.center).opacity(0.8)
            if let openSettings {
                Button(action: openSettings) { Text("Open settings").padding(.horizontal, 14).padding(.vertical, 6).hoverFill(Theme.activeFill) }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

/// The countdown behind the calendar's Focus button; it carries on while the panel is closed.
/// shortcut: it only counts and chimes. macOS offers no public way to switch Do Not Disturb on.
final class FocusSession: ObservableObject {
    static let shared = FocusSession()
    @Published var minutes = 30
    @Published private(set) var ends: Date?
    private var timer: Timer?

    /// Windows steps in fives, from five minutes to four hours.
    func step(_ by: Int) { minutes = min(240, max(5, minutes + by * 5)) }

    func toggle() {
        timer?.invalidate()
        if ends != nil { ends = nil; return }
        ends = Date().addingTimeInterval(Double(minutes) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: false) { [weak self] _ in
            self?.ends = nil
            NSSound(named: "Glass")?.play()
        }
    }
}

private struct FocusBar: View {
    @ObservedObject private var focus = FocusSession.shared

    var body: some View {
        HStack(spacing: 0) {
            if let ends = focus.ends {
                Text(ends, style: .timer).font(Theme.font(14)).monospacedDigit()
            } else {
                button("Shorter", 0xE949, "minus") { focus.step(-1) }
                (Text("\(focus.minutes)").bold() + Text(" mins")).font(Theme.font(14)).frame(width: 81)
                button("Longer", 0xE948, "plus") { focus.step(1) }
            }
            Spacer()
            Button(action: focus.toggle) {
                HStack(spacing: 6) {
                    Glyph(code: focus.ends == nil ? 0xF5B0 : 0xE71A, fallback: "play.fill", size: 10)
                    Text(focus.ends == nil ? "Focus" : "Stop")
                }
                .frame(width: 72, height: 24).hoverFill(Color.white.opacity(0.06))
            }
        }
        .padding(.horizontal, 16).frame(height: 49)
    }

    private func button(_ label: String, _ code: Int, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Glyph(code: code, fallback: symbol, size: 10).frame(width: 24, height: 24).hoverFill(Color.white.opacity(0.06))
        }
        .accessibilityLabel(label)
    }
}

/// The pop-up for a new notification.
struct ToastView: View {
    let notice: Notice
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppHeader(bundleID: notice.bundleID, dismiss: close)
            Button(action: open) { NoticeText(notice: notice) }
        }
        // Windows 11: the X in the header row is the only way to dismiss, and the toast is as tall as its text.
        .buttonStyle(.plain)
        .font(Theme.font(12))
        .padding(16)
        .frame(width: 364, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panel)
        .modifier(Flyout())
    }
}

/// Slides in from the right above the taskbar, one at a time; the newest replaces the last.
final class Toasts {
    private var panel: NSPanel?
    private var rest = NSRect.zero
    private var screen = NSRect.zero
    private var hide: DispatchWorkItem?

    func show(_ notice: Notice) {
        close()
        guard !screenIsLocked, let screen = NSScreen.underMouse?.frame else { return }
        let view = ToastView(notice: notice, open: { [weak self] in
            self?.close()
            if let url = appURL(notice.bundleID) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        }, close: { [weak self] in self?.close() })
        let height = ceil(NSHostingView(rootView: view.font(Theme.font(12))).fittingSize.height)
        let rest = NSRect(x: screen.maxX - 364 - 12, y: screen.minY + barHeight + 12, width: 364, height: height)
        let panel = makePanel(view, frame: rest)
        panel.level = .popUpMenu
        slideSurface(panel, rest: rest, screen: screen, from: .right, entering: true, measured: isWindows11)
        panel.orderFrontRegardless()
        (self.rest, self.screen) = (rest, screen)
        self.panel = panel
        let work = DispatchWorkItem { [weak self] in self?.close() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    func close() {
        hide?.cancel()
        guard let leaving = panel else { return }
        panel = nil
        leaving.ignoresMouseEvents = true
        slideSurface(leaving, rest: rest, screen: screen, from: .right, entering: false) { leaving.orderOut(nil) }
    }
}
