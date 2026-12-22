import AppKit
import SwiftUI

// A Windows 10 style file window. It creates folders, renames and moves to Trash; it never deletes for good or overwrites.

struct FileEntry: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let name: String
    let modified: Date?
    let type: String
    let size: Int?
    let isFolder: Bool
}

enum SortKey { case name, modified, type, size }

/// Windows' Group by headings. Name goes in letter ranges, size and date in its fixed buckets.
func groupLabel(_ entry: FileEntry, by key: SortKey, now: Date = Date(), calendar: Calendar = .current) -> String {
    switch key {
    case .name:
        guard let first = entry.name.folding(options: .diacriticInsensitive, locale: nil).uppercased().first else { return "Other" }
        if first.isNumber { return "0 - 9" }
        if first >= "A" && first <= "H" { return "A - H" }
        if first >= "I" && first <= "P" { return "I - P" }
        if first >= "Q" && first <= "Z" { return "Q - Z" }
        return "Other"
    case .type: return entry.type.isEmpty ? "Unspecified" : entry.type
    case .size:
        guard !entry.isFolder, let size = entry.size else { return "Unspecified" }
        let kb = 1024, mb = 1024 * kb, gb = 1024 * mb
        switch size {
        case 0: return "Empty"
        case ..<(16 * kb): return "Tiny"
        case ..<mb: return "Small"
        case ..<(128 * mb): return "Medium"
        case ..<gb: return "Large"
        case ..<(4 * gb): return "Huge"
        default: return "Gigantic"
        }
    case .modified:
        guard let date = entry.modified else { return "Unspecified" }
        let day = calendar.startOfDay(for: now)
        let start = { (unit: Calendar.Component) in calendar.dateInterval(of: unit, for: now)?.start ?? day }
        if date >= day { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: day), date >= yesterday { return "Yesterday" }
        if date >= start(.weekOfYear) { return "Earlier this week" }
        if let last = calendar.date(byAdding: .weekOfYear, value: -1, to: start(.weekOfYear)), date >= last { return "Last week" }
        if date >= start(.month) { return "Earlier this month" }
        if let last = calendar.date(byAdding: .month, value: -1, to: start(.month)), date >= last { return "Last month" }
        if date >= start(.year) { return "Earlier this year" }
        return "A long time ago"
    }
}

/// Already sorted rows cut into groups, in the order each group first appears.
func groupRows(_ rows: [FileEntry], by key: SortKey?, now: Date = Date()) -> [(label: String, rows: [FileEntry])] {
    guard let key else { return [("", rows)] }
    var groups: [(label: String, rows: [FileEntry])] = []
    for row in rows {
        let label = groupLabel(row, by: key, now: now)
        if let i = groups.firstIndex(where: { $0.label == label }) { groups[i].rows.append(row) } else { groups.append((label, [row])) }
    }
    return groups
}

enum Files {
    static let thisPC = URL(string: "thispc:///")!

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !name.contains("/") && !name.contains(":") && name != "." && name != ".."
    }

    /// Throws instead of replacing anything already there.
    static func rename(_ url: URL, to name: String) throws -> URL {
        guard validName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if name != url.lastPathComponent { try FileManager.default.moveItem(at: url, to: target) }
        return target
    }

    static func newFolderName(existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        var name = "New folder", number = 2
        while taken.contains(name.lowercased()) {
            name = "New folder (\(number))"
            number += 1
        }
        return name
    }

    static func typeName(_ url: URL, isFolder: Bool) -> String {
        if isFolder { return "File folder" }
        switch url.pathExtension.lowercased() {
        case "": return "File"
        case "app": return "Application"
        case "zip": return "Compressed (zipped) Folder"
        case "txt": return "Text Document"
        case let ext: return ext.uppercased() + " File"
        }
    }

    static func list(_ folder: URL, hidden: Bool) throws -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey]
        let urls: [URL]
        if folder == thisPC {
            let cloud = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
            urls = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [])
                + (FileManager.default.fileExists(atPath: cloud.path) ? [cloud] : [])
        } else {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                               options: hidden ? [] : .skipsHiddenFiles)
        }
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            return FileEntry(url: url, name: title(url), modified: values?.contentModificationDate,
                             type: typeName(url, isFolder: isFolder), size: isFolder ? nil : values?.fileSize, isFolder: isFolder)
        }
    }

    static func title(_ url: URL) -> String {
        if url == thisPC { return "This PC" }
        if url.lastPathComponent == "com~apple~CloudDocs" { return "iCloud Drive" }
        if url.path == "/" { return (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "Macintosh HD" }
        return url.lastPathComponent
    }

    /// Folders always come first, as in Windows.
    static func sorted(_ entries: [FileEntry], by key: SortKey, ascending: Bool) -> [FileEntry] {
        entries.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let (first, second) = ascending ? (a, b) : (b, a)
            switch key {
            case .name: break
            case .modified: if first.modified != second.modified { return (first.modified ?? .distantPast) < (second.modified ?? .distantPast) }
            case .type: if first.type != second.type { return first.type < second.type }
            case .size: if first.size != second.size { return (first.size ?? 0) < (second.size ?? 0) }
            }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }

    private static var cache: [String: NSImage] = [:]

    private static func windowsIcon(_ kind: String) -> NSImage? {
        let name = (isWindows11 ? "win11-" : "desktop-") + kind
        if let found = cache[name] { return found }
        cache[name] = Bundle.main.url(forResource: name, withExtension: "ico").flatMap { NSImage(contentsOf: $0) }
        return cache[name]
    }

    /// The standard folders in your home folder have their own Windows 11 icons.
    private static let specials = ["Desktop": "desktop", "Documents": "documents", "Downloads": "downloads",
                                   "Music": "music", "Pictures": "pictures", "Movies": "movies"]

    private static func specialFolder(_ url: URL) -> NSImage? {
        guard isWindows11, let kind = specials[url.lastPathComponent],
              url.deletingLastPathComponent().path == FileManager.default.homeDirectoryForCurrentUser.path else { return nil }
        let name = "win11-special-" + kind
        if cache[name] == nil { cache[name] = Bundle.main.url(forResource: name, withExtension: "png").flatMap { NSImage(contentsOf: $0) } }
        return cache[name]
    }

    /// Windows icons where we have them; apps, pictures, films and PDFs keep their own.
    static func icon(_ entry: FileEntry) -> NSImage {
        if entry.isFolder, let special = specialFolder(entry.url) { return special }
        let kind = entry.isFolder ? "folder" : DesktopIcons.kind(of: entry.url)
        return kind.flatMap(windowsIcon) ?? appIcon(entry.url)
    }
}

final class ExplorerModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published private(set) var folder = Files.thisPC
    @Published private(set) var entries: [FileEntry] = []
    @Published var selection: Set<URL> = []
    @Published var renaming: URL?
    @Published var draft = ""
    @Published private(set) var message: String?
    @Published var showHidden = false { didSet { reload() } }
    @Published var sortKey = SortKey.modified
    @Published var ascending = false
    @Published private(set) var back: [URL] = []
    @Published private(set) var forward: [URL] = []
    private var anchor: URL?   // where a shift-click range starts

    @Published var query = ""
    @Published var editingPath = false
    @Published var showPreview = false
    @Published var showNavigation = true
    @Published var showExtensions = true
    @Published var showDetailsPane = false
    @Published var searchRequests = 0   // Ctrl+F or Ctrl+E: put the cursor in the search box
    @Published var largeIcons = false   // View > Large icons; otherwise Details
    @Published var groupBy: SortKey?
    @Published var pathDraft = ""
    var rows: [FileEntry] { matches(Files.sorted(entries, by: sortKey, ascending: ascending), query) { $0.name } }

    func reload() {
        do {
            let found = try Files.list(folder, hidden: showHidden)
            if found != entries { entries = found }
            if message != nil { message = nil }
            selection.formIntersection(found.map(\.url))
        } catch {
            entries = []
            message = error.localizedDescription
        }
    }

    private func show(_ url: URL) {
        editingPath = false
        folder = url
        query = ""
        selection = []
        renaming = nil
        entries = []
        reload()
    }

    func go(_ url: URL) {
        guard url != folder else { return reload() }
        back.append(folder)
        forward = []
        show(url)
    }

    func goBack() {
        guard let url = back.popLast() else { return }
        forward.append(folder)
        show(url)
    }

    func goForward() {
        guard let url = forward.popLast() else { return }
        back.append(folder)
        show(url)
    }

    var parent: URL? {
        if folder == Files.thisPC { return nil }
        return folder.path == "/" ? Files.thisPC : folder.deletingLastPathComponent()
    }

    func open(_ entry: FileEntry) {
        if entry.isFolder { go(entry.url) } else if Files.isArchive(entry.url) { extract(entry.url) } else { NSWorkspace.shared.open(entry.url) }
    }

    /// Windows' own extract wizard; the result opens in a new tab, not in Finder.
    func extract(_ archive: URL) {
        Extractor.shared.show(archive) { folder in Explorer.shared.show(folder, newTab: true) }
    }

    func openSelection() {
        let chosen = rows.filter { selection.contains($0.url) }
        if let folder = chosen.first(where: \.isFolder) { return go(folder.url) }
        chosen.forEach(open)
    }

    func click(_ url: URL, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            selection.formSymmetricDifference([url])
            anchor = url
        } else if modifiers.contains(.shift), let anchor, let from = rows.firstIndex(where: { $0.url == anchor }),
                  let to = rows.firstIndex(where: { $0.url == url }) {
            selection = Set(rows[min(from, to)...max(from, to)].map(\.url))
        } else {
            selection = [url]
            anchor = url
        }
    }

    func step(_ by: Int) {
        let list = rows
        guard !list.isEmpty else { return }
        let now = list.firstIndex { selection.contains($0.url) }
        let next = now.map { max(0, min(list.count - 1, $0 + by)) } ?? 0
        selection = [list[next].url]
        anchor = list[next].url
    }

    func startRename() {
        guard folder != Files.thisPC, selection.count == 1, let url = selection.first else { return }
        draft = url.lastPathComponent
        renaming = url
    }

    func commitRename() {
        guard let url = renaming else { return }
        renaming = nil
        attempt { selection = [try Files.rename(url, to: draft)] }
    }

    func newFolder() {
        guard folder != Files.thisPC else { return }
        attempt {
            let name = Files.newFolderName(existing: Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)))
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            reload()
            if let made = entries.first(where: { $0.name == name }) {
                selection = [made.url]
                startRename()
            }
        }
    }

    /// To the Trash, so it can always be got back.
    func trashSelection() {
        guard folder != Files.thisPC else { return }
        attempt { for url in selection { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } }
    }

    func attempt(_ work: () throws -> Void) {
        do { try work() } catch { windowsAlert(title: "File Explorer", message: error.localizedDescription) }
        if renaming == nil { reload() }
    }
}

// MARK: - views

private var line: Color { Color(white: isWindows11 ? 0.2 : 0.88) }
private var selected: Color { isWindows11 ? Color.white.opacity(0.11) : Color(red: 0.80, green: 0.91, blue: 1) }
private var hovered: Color { isWindows11 ? Color.white.opacity(0.06) : Color(red: 0.90, green: 0.95, blue: 1) }
private var primaryText: Color { isWindows11 ? .white : .black }
private var dimText: Color { Color(white: isWindows11 ? 0.7 : 0.38) }

private struct Hover: ViewModifier {
    var base = Color.clear
    @State private var over = false
    func body(content: Content) -> some View {
        content.background(over ? hovered : base, in: RoundedRectangle(cornerRadius: isWindows11 ? 4 : 0))
            .contentShape(Rectangle()).onHover { over = $0 }
    }
}

/// Title-bar drag and double-click to maximize, which a borderless window doesn't give for free.
private struct DragArea: NSViewRepresentable {
    final class View: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { Explorer.shared.toggleMaximize() } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}

final class TabState: ObservableObject {
    @Published var models = [ExplorerModel()]
    @Published var index = 0
    var current: ExplorerModel { models[index] }

    func add(_ folder: URL? = nil) {
        let tab = ExplorerModel()
        tab.go(folder ?? current.folder)
        models.append(tab)
        index = models.count - 1
    }

    /// Moves a tab, keeping the same one selected.
    func move(_ from: Int, to: Int) {
        guard from != to, models.indices.contains(from), models.indices.contains(to) else { return }
        let selected = current
        models.insert(models.remove(at: from), at: to)
        index = models.firstIndex { $0 === selected } ?? index
    }

    /// False when it was the last tab, so the window should close.
    func close(_ at: Int) -> Bool {
        guard models.count > 1 else { return false }
        models.remove(at: at)
        index = min(index > at ? index - 1 : index, models.count - 1)
        return true
    }
}

struct ExplorerView: View {
    @ObservedObject var tabs: TabState
    @ObservedObject var state: CaptionState
    var body: some View { ExplorerContent(model: tabs.current, state: state, tabs: tabs).id(ObjectIdentifier(tabs.current)) }
}

/// Where a tab being dragged belongs: it trades places with a neighbour once it is over half of it.
/// Returns the new index and how far the tab has moved in doing so.
func tabDrop(index: Int, offset: CGFloat, widths: [CGFloat]) -> (index: Int, shift: CGFloat) {
    var (i, shift) = (index, CGFloat(0))
    while i + 1 < widths.count, offset - shift > widths[i + 1] / 2 { shift += widths[i + 1]; i += 1 }
    while i > 0, shift - offset > widths[i - 1] / 2 { shift -= widths[i - 1]; i -= 1 }
    return (i, shift)
}

/// Hears only the middle button, so every other click goes through to the tab.
struct MiddleClick: NSViewRepresentable {
    let action: () -> Void
    final class Catcher: NSView {
        var action: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            [.otherMouseDown, .otherMouseUp].contains(NSApp.currentEvent?.type) ? super.hitTest(point) : nil
        }
        override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { action?() } }
    }
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
}

private struct TabItem: View {
    @ObservedObject var model: ExplorerModel
    let active: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var over = false
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: Files.icon(FileEntry(url: model.folder, name: "", modified: nil, type: "", size: nil, isFolder: true)))
                .resizable().scaledToFit().frame(width: 16, height: 16)
            Text(Files.title(model.folder)).lineLimit(1)
            Spacer(minLength: 8)
            // Windows 11 shows the X on the open tab, and on others only under the mouse.
            Button(action: close) { Glyph(code: 0xE8BB, fallback: "xmark", size: 9).frame(width: 20, height: 20).modifier(Hover()) }
                .accessibilityLabel("Close tab")
                .opacity(active || over ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: 220).frame(height: 32)
        .background(Color.white.opacity(active ? 0.07 : 0), in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
        .contentShape(Rectangle()).onTapGesture(perform: select)
        .onHover { over = $0 }
        .overlay(MiddleClick(action: close))
    }
}

private struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        // Windows turns the bar red when a drive is nearly full.
        ZStack(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.18))
            GeometryReader { geo in Rectangle().fill(fraction > 0.9 ? Color(red: 0.85, green: 0.2, blue: 0.2) : Color(red: 0.38, green: 0.62, blue: 0.9)).frame(width: geo.size.width * fraction) }
        }
        .frame(height: 6).clipShape(RoundedRectangle(cornerRadius: 1))
    }
}

private struct ExplorerContent: View {
    @ObservedObject var model: ExplorerModel
    @ObservedObject var state: CaptionState
    @ObservedObject var tabs: TabState
    @FocusState private var editing: Bool
    @FocusState private var searchFocused: Bool
    @State private var tabWidths: [ObjectIdentifier: CGFloat] = [:]
    @State private var dragging: (tab: ObjectIdentifier, x: CGFloat, shift: CGFloat)?
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if isWindows11 {
                tabStrip.background(Mica(corners: [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]))
                navigation11.background(Mica())
                commandBar
            } else {
                titleBar
                ribbon
                addressBar
            }
            line.frame(height: 1)
            HStack(spacing: 0) {
                if model.showNavigation {
                    sidebar
                    line.frame(width: 1)
                }
                details
                if model.showPreview {
                    line.frame(width: 1)
                    VStack(alignment: .leading, spacing: 8) {
                        QuickLook(url: model.selection.count == 1 ? model.selection.first : nil)
                        // Windows lists the file's facts under its preview.
                        if model.selection.count == 1, let one = model.entries.first(where: { model.selection.contains($0.url) }) {
                            facts(one).padding([.horizontal, .bottom], 12)
                        }
                    }.frame(width: 260)
                } else if model.showDetailsPane {
                    line.frame(width: 1)
                    detailsPane.frame(width: 260)
                }
            }
            line.frame(height: 1)
            status
        }
        .background(isWindows11 ? Color(white: 23.0 / 255) : .white)
        .clipShape(RoundedRectangle(cornerRadius: isWindows11 ? 8 : 0))
        .overlay(RoundedRectangle(cornerRadius: isWindows11 ? 8 : 0).strokeBorder(Color(white: isWindows11 ? 0.28 : 0.6)))
        .buttonStyle(.plain)
        .font(Theme.font(12))
        .foregroundStyle(primaryText)
        .environment(\.colorScheme, isWindows11 ? .dark : .light)
        .onReceive(tick) { _ in if model.renaming == nil { model.reload() } }
    }

    // MARK: Windows 11 header: a tab in the title bar, a navigation row with search, and a command bar.

    private var tabStrip: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(tabs.models.enumerated()), id: \.element.id) { index, tab in
                    let id = ObjectIdentifier(tab)
                    TabItem(model: tab, active: index == tabs.index, select: { tabs.index = index }) {
                        if !tabs.close(index) { Explorer.shared.close() }
                    }
                    .background(GeometryReader { geo in Color.clear.onAppear { tabWidths[id] = geo.size.width }
                        .onChange(of: geo.size.width) { _, width in tabWidths[id] = width } })
                    .offset(x: dragging?.tab == id ? dragging!.x - dragging!.shift : 0)
                    .zIndex(dragging?.tab == id ? 1 : 0)
                    .gesture(DragGesture(minimumDistance: 6).onChanged { value in
                        // Slide it along the strip; it trades places with a neighbour it passes the middle of.
                        guard let at = tabs.models.firstIndex(where: { $0 === tab }) else { return }
                        let widths = tabs.models.map { tabWidths[ObjectIdentifier($0)] ?? 160 }
                        let done = dragging?.tab == id ? dragging!.shift : 0
                        let drop = tabDrop(index: at, offset: value.translation.width - done, widths: widths)
                        if drop.index != at { withAnimation(.easeOut(duration: 0.15)) { tabs.move(at, to: drop.index) } }
                        dragging = (id, value.translation.width, done + drop.shift)
                    }.onEnded { _ in withAnimation(.easeOut(duration: 0.15)) { dragging = nil } })
                }
                Button { tabs.add() } label: { Glyph(code: 0xE710, fallback: "plus", size: 12).frame(width: 32, height: 28).modifier(Hover()) }
                    .accessibilityLabel("New tab").winHelp("New tab (Ctrl+T)")
            }
            .padding(.leading, 8)
            .frame(height: 36, alignment: .bottom)
            DragArea()
            CaptionButton(code: 0xE921, label: "Minimize", dark: true) { Explorer.shared.minimize() }
            CaptionButton(code: state.maximized ? 0xE923 : 0xE922, label: state.maximized ? "Restore" : "Maximize", dark: true) { Explorer.shared.toggleMaximize() }
            CaptionButton(code: 0xE8BB, label: "Close", dark: true, closes: true) { Explorer.shared.close() }
        }
        .frame(height: 36)
    }

    private var navigation11: some View {
        HStack(spacing: 4) {
            arrow(0xE72B, "Back", "arrow.left", enabled: !model.back.isEmpty) { model.goBack() }
            arrow(0xE72A, "Forward", "arrow.right", enabled: !model.forward.isEmpty) { model.goForward() }
            arrow(0xE74A, "Up", "arrow.up", enabled: model.parent != nil) { if let up = model.parent { model.go(up) } }
            arrow(0xE72C, "Refresh", "arrow.clockwise", enabled: true) { model.reload() }
            breadcrumb
                .padding(.horizontal, 6).frame(height: 32)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 8) {
                TextField("Search " + Files.title(model.folder), text: $model.query).textFieldStyle(.plain)
                    .focused($searchFocused).onChange(of: model.searchRequests) { searchFocused = true }
                Glyph(code: 0xE721, fallback: "magnifyingglass", size: 13)
            }
            .padding(.horizontal, 10).frame(width: 200, height: 32)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 10).frame(height: 48)
        .background(Color.white.opacity(0.09))
    }

    private var commandBar: some View {
        let here = model.folder != Files.thisPC, some = !model.selection.isEmpty
        return HStack(spacing: 4) {
            Button { Explorer.shared.showMenu(at: NSEvent.mouseLocation, [
                MenuEntry("Folder") { model.newFolder() }, MenuEntry("Text Document") { model.newTextDocument() }]) } label: {
                HStack(spacing: 8) { Glyph(code: 0xE710, fallback: "plus.circle", size: 16); Text("New"); Glyph(code: 0xE70D, fallback: "chevron.down", size: 8) }
                    .padding(.horizontal, 10).frame(height: 34).modifier(Hover())
            }.disabled(!here).opacity(here ? 1 : 0.4)
            line.frame(width: 1, height: 24)
            iconCommand(0xE8C6, "Cut", "scissors", enabled: some && here) { model.copy(cut: true) }
            iconCommand(0xE8C8, "Copy", "doc.on.doc", enabled: some) { model.copy(cut: false) }
            iconCommand(0xE77F, "Paste", "doc.on.clipboard", enabled: here && FileClipboard.hasFiles) { model.paste() }
            iconCommand(0xE8AC, "Rename", "pencil", enabled: some && here) { model.startRename() }
            iconCommand(0xE72D, "Share", "square.and.arrow.up", enabled: some) { model.share() }
            iconCommand(0xE74D, "Delete", "trash", enabled: some && here) { model.trashSelection() }
            line.frame(width: 1, height: 24)
            command(0xE8CB, "Sort", "arrow.up.arrow.down") { Explorer.shared.showMenu(at: NSEvent.mouseLocation, sortEntries) }
            command(0xE890, "View", "eye") { Explorer.shared.showMenu(at: NSEvent.mouseLocation, viewEntries) }
            Spacer()
            iconCommand(0xE712, "See more", "ellipsis", enabled: true) { Explorer.shared.showMenu(at: NSEvent.mouseLocation, moreEntries) }
        }
        .padding(.horizontal, 10).frame(height: 48)
    }

    private var sortEntries: [MenuEntry] {
        [("Name", SortKey.name), ("Date modified", .modified), ("Type", .type), ("Size", .size)].map { title, key in
            MenuEntry(title, checked: model.sortKey == key) { model.sortKey = key }
        } + [.separator, MenuEntry("Ascending", checked: model.ascending) { model.ascending = true },
             MenuEntry("Descending", checked: !model.ascending) { model.ascending = false }, .separator]
          // shortcut: Windows nests Group by in a submenu; our menus have none, so its choices follow inline.
          + [("Group by: None", nil), ("Group by: Name", SortKey.name), ("Group by: Date modified", .modified),
             ("Group by: Type", .type), ("Group by: Size", .size)].map { title, key in
              MenuEntry(title, checked: model.groupBy == key) { model.groupBy = key }
          }
    }

    private var viewEntries: [MenuEntry] {
        // Windows' layouts, then its Show submenu inline: only what this Explorer can draw.
        [MenuEntry("Large icons", checked: model.largeIcons) { model.largeIcons = true },
         MenuEntry("Details", checked: !model.largeIcons) { model.largeIcons = false }, .separator,
         MenuEntry("Navigation pane", checked: model.showNavigation) { model.showNavigation.toggle() },
         // As in Windows, only one of the two right-hand panes at a time.
         MenuEntry("Details pane", checked: model.showDetailsPane) { model.showDetailsPane.toggle(); model.showPreview = false },
         MenuEntry("Preview pane", checked: model.showPreview) { model.showPreview.toggle(); model.showDetailsPane = false },
         MenuEntry("File name extensions", checked: model.showExtensions) { model.showExtensions.toggle() },
         MenuEntry("Hidden items", checked: model.showHidden) { model.showHidden.toggle() }]
    }

    private var moreEntries: [MenuEntry] {
        [MenuEntry("Select all") { model.selectAll() }, MenuEntry("Select none") { model.selection = [] },
         MenuEntry("Invert selection") { model.invertSelection() }, .separator,
         MenuEntry("Compress to ZIP file") { model.compress() }, MenuEntry("Copy as path") { model.copyPath() },
         MenuEntry("Properties") { model.showProperties() }, .separator,
         MenuEntry("Open in Finder") { if model.folder != Files.thisPC { NSWorkspace.shared.open(model.folder) } }]
    }

    private func iconCommand(_ code: Int, _ label: String, _ fallback: String, enabled: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) { Glyph(code: code, fallback: fallback, size: 16).frame(width: 34, height: 34).modifier(Hover()) }
            .disabled(!enabled).opacity(enabled ? 1 : 0.4).accessibilityLabel(label).winHelp(label)
    }

    private func command(_ code: Int, _ title: String, _ fallback: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Glyph(code: code, fallback: fallback, size: 16)
                Text(title)
            }
            .padding(.horizontal, 10).frame(height: 34).modifier(Hover())
        }
    }

    private var breadcrumb: some View {
        Group {
            if model.editingPath {
                TextField("Address", text: $model.pathDraft).textFieldStyle(.plain).padding(.horizontal, 6)
                    .focused($editing).onAppear { editing = true }
                    .onSubmit { model.goToPath(model.pathDraft) }
                    .onExitCommand { model.editingPath = false }
            } else {
                HStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(crumbs, id: \.self) { url in
                                Button { model.go(url) } label: { Text(Files.title(url)).padding(.horizontal, 6).frame(height: 24).modifier(Hover()) }
                                // Windows: the chevron lists the folder's subfolders; none, no chevron.
                                if url != crumbs.last || model.entries.contains(where: \.isFolder) {
                                    Button { showSubfolders(of: url) } label: {
                                        Glyph(code: 0xE76C, fallback: "chevron.right", size: 8).frame(width: 16, height: 24).modifier(Hover())
                                    }
                                    .accessibilityLabel("Folders in \(Files.title(url))")
                                }
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        guard model.folder != Files.thisPC else { return }
                        model.pathDraft = model.folder.path
                        model.editingPath = true
                    }
                }
            }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            Image(nsImage: appIcon(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))).resizable().frame(width: 16, height: 16)
            Text(Files.title(model.folder)).lineLimit(1)
            DragArea()
            CaptionButton(code: 0xE921, label: "Minimize", dark: false) { Explorer.shared.minimize() }
            CaptionButton(code: state.maximized ? 0xE923 : 0xE922, label: state.maximized ? "Restore" : "Maximize", dark: false) { Explorer.shared.toggleMaximize() }
            CaptionButton(code: 0xE8BB, label: "Close", dark: false, closes: true) { Explorer.shared.close() }
        }
        .padding(.leading, 10)
        .frame(height: 30)
        .background(Color(white: 0.96))
    }

    private var ribbon: some View {
        VStack(spacing: 0) {
            Text("Home").padding(.horizontal, 14).frame(height: 24).background(Color(white: 0.96))
                .frame(maxWidth: .infinity, alignment: .leading).background(Color.white)
            HStack(spacing: 4) {
                action(0xE8F4, "New folder", "folder.badge.plus") { model.newFolder() }
                line.frame(width: 1, height: 44)
                action(0xE8E5, "Open", "doc") { model.openSelection() }
                action(0xE8AC, "Rename", "pencil") { model.startRename() }
                action(0xE74D, "Delete", "trash") { model.trashSelection() }
                line.frame(width: 1, height: 44)
                action(0xE890, model.showHidden ? "Hide hidden" : "Hidden items", "eye") { model.showHidden.toggle() }
                action(0xE8A7, "Open in Finder", "arrow.up.forward.square") {
                    if model.folder != Files.thisPC { NSWorkspace.shared.open(model.folder) }
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 60)
            .background(Color(white: 0.96))
        }
    }

    private func action(_ code: Int, _ title: String, _ fallback: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Glyph(code: code, fallback: fallback, size: 20)
                Text(title).font(Theme.font(11))
            }
            .frame(minWidth: 58, minHeight: 52)
            .padding(.horizontal, 4)
            .modifier(Hover())
        }
    }

    private func showSubfolders(of url: URL) {
        let folders = ((try? Files.list(url, hidden: model.showHidden)) ?? []).filter(\.isFolder)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !folders.isEmpty else { return }
        // shortcut: the menu doesn't scroll, so a huge folder shows its first 30; scroll it if that bites.
        WindowsMenu.shared.show(folders.prefix(30).map { entry in MenuEntry(entry.name) { model.go(entry.url) } }, light: true)
    }

    private var crumbs: [URL] {
        var result = [model.folder]
        var url = model.folder
        while url != Files.thisPC, url.path != "/", url.lastPathComponent != "com~apple~CloudDocs" {
            url = url.deletingLastPathComponent()
            result.insert(url, at: 0)
        }
        if model.folder != Files.thisPC { result.insert(Files.thisPC, at: 0) }
        return result
    }

    private func arrow(_ code: Int, _ label: String, _ fallback: String, enabled: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Glyph(code: code, fallback: fallback, size: 13).opacity(enabled ? 1 : 0.3).frame(width: 28, height: 26).modifier(Hover())
        }
        .accessibilityLabel(label)
    }

    private var addressBar: some View {
        HStack(spacing: 2) {
            arrow(0xE72B, "Back", "arrow.left", enabled: !model.back.isEmpty) { model.goBack() }
            arrow(0xE72A, "Forward", "arrow.right", enabled: !model.forward.isEmpty) { model.goForward() }
            arrow(0xE74A, "Up", "arrow.up", enabled: model.parent != nil) { if let up = model.parent { model.go(up) } }
            breadcrumb
                .frame(height: 26)
                .border(line)
            arrow(0xE72C, "Refresh", "arrow.clockwise", enabled: true) { model.reload() }
        }
        .padding(6)
    }

    private var sidebar: some View {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isWindows11 {
                    place(home, "Home")
                    line.frame(height: 1).padding(.vertical, 6).padding(.horizontal, 10)
                } else {
                    Text("Quick access").foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 28)
                }
                ForEach(["Desktop", "Downloads", "Documents", "Pictures", "Music", "Movies"], id: \.self) { name in
                    place(home.appendingPathComponent(name, isDirectory: true), name == "Movies" ? "Videos" : name)
                }
                place(Files.thisPC, "This PC").padding(.top, 10)
                if !isWindows11 { place(home, home.lastPathComponent) }
            }
            .padding(.vertical, 4)
        }
        .frame(width: 180)
    }

    private func place(_ url: URL, _ title: String) -> some View {
        let isHere = model.folder.path == url.path && model.folder.scheme == url.scheme
        return Button { model.go(url) } label: {
            HStack(spacing: 8) {
                if url == Files.thisPC {
                    Glyph(code: 0xE7F4, fallback: "desktopcomputer", size: 15).frame(width: 18)
                } else {
                    Image(nsImage: Files.icon(FileEntry(url: url, name: title, modified: nil, type: "", size: nil, isFolder: true)))
                        .resizable().scaledToFit().frame(width: 18, height: 18)
                }
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 16)
            .frame(height: 26)
            .modifier(Hover(base: isHere ? selected : .clear))
        }
    }

    private func header(_ title: String, _ key: SortKey, width: CGFloat?) -> some View {
        Button {
            if model.sortKey == key { model.ascending.toggle() } else { model.sortKey = key; model.ascending = true }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if model.sortKey == key { Glyph(code: model.ascending ? 0xE70E : 0xE70D, fallback: "chevron.up", size: 8) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(width: width, height: 26)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .modifier(Hover())
        }
    }

    private var details: some View {
        if model.folder == Files.thisPC { return AnyView(thisPC) }
        return AnyView(listing)
    }

    private var listing: some View {
        VStack(spacing: 0) {
            if !model.largeIcons {
                HStack(spacing: 0) {
                    header("Name", .name, width: nil)
                    if shows("modified") { header("Date modified", .modified, width: 150) }
                    if shows("type") { header("Type", .type, width: 170) }
                    if shows("size") { header("Size", .size, width: 90) }
                }
                .foregroundStyle(dimText)
                // Right-click a column heading to choose the columns, as in Windows. Name always stays.
                .winMenu(light: true) {
                    [("Date modified", "modified"), ("Type", "type"), ("Size", "size")].map { title, key in
                        MenuEntry(title, checked: shows(key)) { toggleColumn(key) }
                    }
                }
                line.frame(height: 1)
            }
            if let message = model.message {
                Text(message).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(groupRows(model.rows, by: model.groupBy), id: \.label) { group in
                                if model.groupBy != nil { section(group.label, group.rows.count) }
                                if model.largeIcons {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 4)], spacing: 4) {
                                        ForEach(group.rows) { iconTile($0).id($0.url) }
                                    }
                                    .padding(8)
                                } else {
                                    ForEach(group.rows) { row($0).id($0.url) }
                                }
                            }
                        }
                    }
                    .onChange(of: model.selection) { _, chosen in if chosen.count == 1, let url = chosen.first { proxy.scrollTo(url) } }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.selection = []; model.renaming = nil }
                .winMenu(light: true) {
                    [MenuEntry("Paste") { model.paste() }, .separator, MenuEntry("New folder") { model.newFolder() },
                     MenuEntry("New text document") { model.newTextDocument() }, .separator,
                     MenuEntry("Refresh") { model.reload() }, MenuEntry("Properties") { model.showProperties() }]
                }
            }
        }
    }

    // MARK: This PC: folder tiles, then drives with a usage bar, as in Windows 11.

    private var thisPC: some View {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Movies"].map { name in
            FileEntry(url: home.appendingPathComponent(name, isDirectory: true), name: name == "Movies" ? "Videos" : name,
                      modified: nil, type: "", size: nil, isFolder: true)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                section("Folders", folders.count)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 300), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(folders) { entry in
                        tile(entry) {
                            Image(nsImage: Files.icon(entry)).resizable().scaledToFit().frame(width: 40, height: 40)
                        } detail: { EmptyView() }
                    }
                }
                section("Devices and drives", model.entries.count).padding(.top, 10)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 300), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(model.entries) { entry in
                        tile(entry) {
                            Glyph(code: 0xEDA2, fallback: "internaldrive", size: 34).frame(width: 40, height: 40)
                        } detail: { usage(entry.url) }
                    }
                }
            }
            .padding(12)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selection = [] }
    }

    private func section(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 8) {
            Glyph(code: 0xE70D, fallback: "chevron.down", size: 9).foregroundStyle(dimText)
            Text("\(title) (\(count))")
            line.frame(height: 1)
        }
        .padding(.horizontal, 4).frame(height: 28)
    }

    private func tile<Icon: View, Detail: View>(_ entry: FileEntry, @ViewBuilder icon: () -> Icon, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(spacing: 10) {
            icon()
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).lineLimit(1)
                detail()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: 64)
        .modifier(Hover(base: model.selection.contains(entry.url) ? selected : .clear))
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 { model.open(entry) } else { model.click(entry.url, modifiers: NSEvent.modifierFlags) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .winMenu(light: true) { tileMenu(entry) }
    }

    private func tileMenu(_ entry: FileEntry) -> [MenuEntry] {
        let select = { model.selection = [entry.url] }
        var entries = [MenuEntry("Open") { select(); model.open(entry) },
                       MenuEntry("Open in new tab") { select(); tabs.add(entry.url) },
                       MenuEntry("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }]
        let info = try? entry.url.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey])
        if model.entries.contains(entry), info?.volumeIsEjectable == true || info?.volumeIsRemovable == true {
            entries.append(MenuEntry("Eject") {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: entry.url) } catch {
                    windowsAlert(title: "File Explorer", message: "\(entry.name) can't be ejected: " + error.localizedDescription)
                }
                model.reload()
            })
        }
        entries += [.separator, MenuEntry("Copy as path") { select(); model.copyPath() }, MenuEntry("Properties") { select(); model.showProperties() }]
        return entries
    }

    @ViewBuilder private func usage(_ url: URL) -> some View {
        let info = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        if let total = info?.volumeTotalCapacity, total > 0, let free = info?.volumeAvailableCapacityForImportantUsage {
            let used = Double(total) - Double(free)
            ProgressBar(fraction: used / Double(total))
            Text("\(gigabytes(Int(free))) free of \(gigabytes(total))").font(Theme.font(11)).foregroundStyle(dimText)
        } else {
            Text("iCloud").font(Theme.font(11)).foregroundStyle(dimText).opacity(url.lastPathComponent == "com~apple~CloudDocs" ? 1 : 0)
        }
    }

    private func gigabytes(_ bytes: Int) -> String {
        let value = Double(bytes) / 1_000_000_000
        return value >= 100 ? "\(Int(value)) GB" : String(format: "%.1f GB", value)
    }

    private func row(_ entry: FileEntry) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: Files.icon(entry)).resizable().scaledToFit().frame(width: 18, height: 18)
                if model.renaming == entry.url {
                    renameField
                } else {
                    Text(shownName(entry)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            if shows("modified") { cell(entry.modified.map(Files.dateLabel) ?? "", width: 150) }
            if shows("type") { cell(entry.type, width: 170) }
            if shows("size") { cell(entry.size.map(Files.sizeLabel) ?? "", width: 90) }
        }
        .frame(height: 24)
        .modifier(Hover(base: model.selection.contains(entry.url) ? selected : .clear))
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 { model.open(entry) } else { model.click(entry.url, modifiers: NSEvent.modifierFlags) }
        }
        .onDrag { NSItemProvider(object: entry.url as NSURL) }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard entry.isFolder else { return false }
            let copy = NSEvent.modifierFlags.contains(.option)
            for provider in providers {
                _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                    guard let url = item as? URL else { return }
                    DispatchQueue.main.async { model.drop([url], into: entry.url, copy: copy) }
                }
            }
            return true
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.selection.contains(entry.url) ? [.isButton, .isSelected] : .isButton)
        .winMenu(light: true) { menu(entry) }
    }

    @AppStorage("explorerHiddenColumns") private var hiddenColumns = ""
    private func shows(_ column: String) -> Bool { !hiddenColumns.split(separator: ",").contains(Substring(column)) }
    private func toggleColumn(_ column: String) {
        var hidden = Set(hiddenColumns.split(separator: ",").map(String.init))
        if hidden.contains(column) { hidden.remove(column) } else { hidden.insert(column) }
        hiddenColumns = hidden.sorted().joined(separator: ",")
    }

    /// With "File name extensions" off, files show their names without one, as Windows does.
    private func shownName(_ entry: FileEntry) -> String {
        model.showExtensions || entry.isFolder ? entry.name : (entry.name as NSString).deletingPathExtension
    }

    private var renameField: some View {
        TextField("Name", text: $model.draft)
            .textFieldStyle(.plain)
            .padding(.horizontal, 3)
            .border(Color(white: 0.4))
            .focused($editing)
            .onAppear { editing = true }
            .onSubmit { model.commitRename() }
            .onExitCommand { model.renaming = nil }
    }

    /// View > Large icons. shortcut: no dropping onto a folder here yet; Details has it.
    private func iconTile(_ entry: FileEntry) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: Files.icon(entry)).resizable().scaledToFit().frame(width: 64, height: 64)
            if model.renaming == entry.url { renameField } else {
                Text(shownName(entry)).lineLimit(2).multilineTextAlignment(.center)
            }
        }
        .padding(6).frame(width: 96, height: 110, alignment: .top)
        .modifier(Hover(base: model.selection.contains(entry.url) ? selected : .clear))
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 { model.open(entry) } else { model.click(entry.url, modifiers: NSEvent.modifierFlags) }
        }
        .onDrag { NSItemProvider(object: entry.url as NSURL) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.selection.contains(entry.url) ? [.isButton, .isSelected] : .isButton)
        .winMenu(light: true) { menu(entry) }
    }

    /// The menu acts on the selection if this row is part of it, otherwise on this row.
    private func menu(_ entry: FileEntry) -> [MenuEntry] {
        let target = { if !model.selection.contains(entry.url) { model.selection = [entry.url] } }
        // Windows 11: icon row first, then the text items. Open in Finder stands where "Show more options" would.
        var items = [MenuEntry("Cut", glyph: 0xE8C6) { target(); model.copy(cut: true) },
                MenuEntry("Copy", glyph: 0xE8C8) { target(); model.copy(cut: false) },
                MenuEntry("Rename", glyph: 0xE8AC) { model.selection = [entry.url]; model.startRename() },
                MenuEntry("Share", glyph: 0xE72D) { target(); model.share() },
                MenuEntry("Delete", glyph: 0xE74D) { target(); model.trashSelection() },
                MenuEntry("Open") { target(); model.openSelection() },
                MenuEntry("Compress to ZIP file") { target(); model.compress() },
                MenuEntry("Copy as path") { target(); model.copyPath() },
                MenuEntry("Properties") { target(); model.showProperties() },
                .separator,
                MenuEntry("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }]
        if Files.isArchive(entry.url) { items.insert(MenuEntry("Extract All...") { model.extract(entry.url) }, at: 6) }
        return items
    }

    private func cell(_ text: String, width: CGFloat) -> some View {
        Text(text).lineLimit(1).foregroundStyle(dimText).padding(.horizontal, 8).frame(width: width, alignment: .leading)
    }

    private func viewButton(_ code: Int, _ label: String, _ fallback: String, large: Bool) -> some View {
        Button { model.largeIcons = large } label: {
            Glyph(code: code, fallback: fallback, size: 12).frame(width: 22, height: 20)
                .background(Color.gray.opacity(model.largeIcons == large ? 0.25 : 0), in: RoundedRectangle(cornerRadius: 3))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label).winHelp(label)
    }

    /// Windows 11's Details pane: the picked item's icon, name and facts; with nothing picked, the folder's.
    private var detailsPane: some View {
        let picked = model.entries.filter { model.selection.contains($0.url) }
        let one = picked.count == 1 ? picked[0] : nil
        return VStack(alignment: .leading, spacing: 10) {
            Image(nsImage: one.map { Files.icon($0) } ?? NSWorkspace.shared.icon(for: .folder))
                .resizable().scaledToFit().frame(width: 96, height: 96).frame(maxWidth: .infinity).padding(.vertical, 14)
            Text(one?.name ?? (picked.isEmpty ? Files.title(model.folder) : "\(picked.count) items selected"))
                .font(Theme.font(16)).lineLimit(3)
            if let one {
                fact("Type", one.type)
                facts(one)
            } else if picked.isEmpty {
                fact("Items", "\(model.entries.count)")
            }
            Spacer()
        }
        .padding(16)
    }

    @ViewBuilder private func facts(_ one: FileEntry) -> some View {
        if let size = one.size { fact("Size", Files.sizeLabel(size)) }
        if let date = one.modified { fact("Date modified", date.formatted(date: .numeric, time: .shortened)) }
        if let pixels = imageDimensions(one.url) { fact("Dimensions", pixels) }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(name).foregroundStyle(dimText).frame(width: 100, alignment: .leading)
            Text(value)
            Spacer(minLength: 0)
        }
    }

    private var status: some View {
        HStack(spacing: 18) {
            Text("\(model.entries.count) item\(model.entries.count == 1 ? "" : "s")")
            if !model.selection.isEmpty {
                let bytes = model.entries.filter { model.selection.contains($0.url) }.compactMap(\.size).reduce(0, +)
                Text("\(model.selection.count) item\(model.selection.count == 1 ? "" : "s") selected" + (bytes > 0 ? "   \(Files.sizeLabel(bytes))" : ""))
            }
            Spacer()
            // Windows 11's two view buttons at the right end.
            viewButton(0xE8FD, "Details", "list.bullet", large: false)
            viewButton(0xF0E2, "Large icons", "square.grid.2x2", large: true)
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
    }
}

/// "1920 x 1080" for a picture; nil for anything else. Reads only the file's header.
func imageDimensions(_ url: URL) -> String? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = info[kCGImagePropertyPixelWidth], let height = info[kCGImagePropertyPixelHeight] else { return nil }
    return "\(width) x \(height)"
}

// MARK: - window

final class ExplorerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// shortcut: one window at a time; keep an array of these if several are wanted.
final class Explorer {
    static let shared = Explorer()
    private let tabs = TabState()
    private var model: ExplorerModel { tabs.current }
    private let state = CaptionState()
    private var window: ExplorerWindow?
    private var restoreFrame: NSRect?
    private var keys: Any?

    var isOpen: Bool { window != nil }
    var isKey: Bool { window?.isKeyWindow == true }

    func show(_ folder: URL? = nil, newTab: Bool = false) {
        if window == nil { create() }
        if newTab, let folder { tabs.add(folder) } else if let folder { model.go(folder) }
        model.reload()
        window?.deminiaturize(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// The taskbar button: minimize if in front, otherwise bring up.
    func toggle() {
        if isKey, window?.isMiniaturized == false { minimize() } else { show() }
    }

    func minimize() { window?.miniaturize(nil) }

    func showMenu(at point: CGPoint, _ entries: [MenuEntry]) { WindowsMenu.shared.show(entries, light: true, at: point) }

    /// Rebuilt so the new look applies.
    func themeChanged() {
        guard isOpen else { return }
        close()
        show()
    }

    func close() {
        window?.orderOut(nil)
        window = nil
        state.maximized = false
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
    }

    func toggleMaximize() {
        guard let window, let screen = window.screen else { return }
        if state.maximized, let restoreFrame {
            window.setFrame(restoreFrame, display: true, animate: true)
        } else {
            restoreFrame = window.frame
            var full = screen.frame
            full.size.height -= screen.safeAreaInsets.top + barHeight
            full.origin.y += barHeight
            window.setFrame(full, display: true, animate: true)
        }
        state.maximized.toggle()
    }

    private func create() {
        let screen = NSScreen.underMouse?.visibleFrame ?? .zero
        let size = NSSize(width: min(940, screen.width), height: min(580, screen.height - barHeight))
        let window = ExplorerWindow(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height),
                                    styleMask: [.borderless, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "File Explorer"
        window.minSize = NSSize(width: 720, height: 400)
        window.hasShadow = true
        let host = NSHostingView(rootView: ExplorerView(tabs: tabs, state: state))
        host.sizingOptions = []
        if isWindows11 {
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        window.contentView = host
        self.window = window
        addEditMenu()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in self?.handle(event) == true ? nil : event }
        // Ctrl+wheel changes the view size, as in Windows.
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window, event.modifierFlags.contains(.command), event.scrollingDeltaY != 0 else { return event }
            self.model.largeIcons = event.scrollingDeltaY > 0
            return nil
        }
        // The mouse's side buttons go back and forward, as in Windows.
        NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { [weak self] event in
            guard let self, event.window === self.window, event.buttonNumber == 3 || event.buttonNumber == 4 else { return event }
            if event.buttonNumber == 3 { self.model.goBack() } else { self.model.goForward() }
            return nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.window === window, model.renaming == nil, !WindowsMenu.shared.isOpen else { return false }
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 36 where event.modifierFlags.contains(.option): model.showProperties()   // Alt+Enter
        case 36, 76: model.openSelection()
        case 35 where event.modifierFlags.contains(.option):                          // Alt+P, Alt+Shift+P
            if event.modifierFlags.contains(.shift) { model.showDetailsPane.toggle(); model.showPreview = false }
            else { model.showPreview.toggle(); model.showDetailsPane = false }
        case 48 where event.modifierFlags.contains(.control):                         // Ctrl+Tab, Ctrl+Shift+Tab
            tabs.index = (tabs.index + (event.modifierFlags.contains(.shift) ? tabs.models.count - 1 : 1)) % tabs.models.count
        case 18, 19, 20, 21, 23, 22, 26, 28, 25:                                      // Cmd+1...9 picks a tab
            guard command, let number = [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: Int(event.keyCode)),
                  number < tabs.models.count else { return false }
            tabs.index = number
        case 125: model.step(1)
        case 126 where !command: model.step(-1)
        case 120: model.startRename()                                                // F2
        case 117: model.trashSelection()                                             // Delete
        case 51: if command { model.trashSelection() } else { model.goBack() }       // Backspace
        case 8 where command && event.modifierFlags.contains(.shift): model.copyPath()   // Ctrl+Shift+C
        case 8 where command: model.copy(cut: false)                                 // Cmd+C
        case 7 where command: model.copy(cut: true)                                  // Cmd+X
        case 9 where command: model.paste()                                          // Cmd+V
        case 0 where command: model.selectAll()                                      // Cmd+A
        case 45 where command && event.modifierFlags.contains(.shift): model.newFolder()
        case 37 where command: model.pathDraft = model.folder.path; model.editingPath = true   // Cmd+L
        case 96: model.reload()                                                      // F5
        case 3 where command, 14 where command: model.searchRequests += 1             // Cmd+F, Cmd+E
        case 123 where event.modifierFlags.contains(.option): model.goBack()
        case 124 where event.modifierFlags.contains(.option): model.goForward()
        case 126 where command: if let up = model.parent { model.go(up) }
        case 13 where command: if !tabs.close(tabs.index) { close() }                // Cmd+W
        case 17 where command: tabs.add()                                            // Cmd+T
        default: return false
        }
        return true
    }

    /// A menu-less app gets no Cut, Copy or Paste in its text boxes.
    private func addEditMenu() {
        guard NSApp.mainMenu == nil else { return }
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        let item = NSMenuItem()
        item.submenu = edit
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(item)
    }
}
