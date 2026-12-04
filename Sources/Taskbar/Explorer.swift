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

    /// Windows icons where we have them; apps, pictures, films and PDFs keep their own.
    static func icon(_ entry: FileEntry) -> NSImage {
        let kind = entry.isFolder ? "folder" : DesktopIcons.kind(of: entry.url)
        return kind.flatMap(windowsIcon) ?? appIcon(entry.url)
    }
}

final class ExplorerModel: ObservableObject {
    @Published private(set) var folder = FileManager.default.homeDirectoryForCurrentUser
    @Published private(set) var entries: [FileEntry] = []
    @Published var selection: Set<URL> = []
    @Published var renaming: URL?
    @Published var draft = ""
    @Published private(set) var message: String?
    @Published var showHidden = false { didSet { reload() } }
    @Published var sortKey = SortKey.name
    @Published var ascending = true
    @Published private(set) var back: [URL] = []
    @Published private(set) var forward: [URL] = []
    private var anchor: URL?   // where a shift-click range starts

    @Published var query = ""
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
        if entry.isFolder { go(entry.url) } else { NSWorkspace.shared.open(entry.url) }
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

    private func attempt(_ work: () throws -> Void) {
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

private struct ExplorerView: View {
    @ObservedObject var model: ExplorerModel
    @ObservedObject var state: CaptionState
    @FocusState private var editing: Bool
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if isWindows11 {
                tabStrip
                navigation11
                commandBar
            } else {
                titleBar
                ribbon
                addressBar
            }
            line.frame(height: 1)
            HStack(spacing: 0) {
                sidebar
                line.frame(width: 1)
                details.background(isWindows11 ? Color.black.opacity(0.3) : .clear)
            }
            line.frame(height: 1)
            status
        }
        .background(isWindows11 ? Color(white: 0.11).opacity(0.5) : .white)
        .clipShape(RoundedRectangle(cornerRadius: isWindows11 ? 8 : 0))
        .background { if isWindows11 { Blur(radius: 8) } }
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
            HStack(spacing: 8) {
                Image(nsImage: Files.icon(FileEntry(url: model.folder, name: "", modified: nil, type: "", size: nil, isFolder: true)))
                    .resizable().scaledToFit().frame(width: 16, height: 16)
                Text(Files.title(model.folder)).lineLimit(1)
                Spacer(minLength: 8)
                Button { Explorer.shared.close() } label: { Glyph(code: 0xE8BB, fallback: "xmark", size: 9).frame(width: 20, height: 20).modifier(Hover()) }
                    .accessibilityLabel("Close tab")
            }
            .padding(.horizontal, 10)
            .frame(width: 220, height: 32)
            .background(Color.white.opacity(0.07), in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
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
                Glyph(code: 0xE721, fallback: "magnifyingglass", size: 13)
            }
            .padding(.horizontal, 10).frame(width: 200, height: 32)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 10).frame(height: 48)
        .background(Color.white.opacity(0.05))
    }

    private var commandBar: some View {
        HStack(spacing: 4) {
            command(0xECC8, "New folder", "plus.circle") { model.newFolder() }
            line.frame(width: 1, height: 24)
            command(0xE8E5, "Open", "doc") { model.openSelection() }
            command(0xE8AC, "Rename", "pencil") { model.startRename() }
            command(0xE74D, "Delete", "trash") { model.trashSelection() }
            line.frame(width: 1, height: 24)
            command(0xE890, model.showHidden ? "Hide hidden" : "View hidden", "eye") { model.showHidden.toggle() }
            command(0xE8A7, "Open in Finder", "arrow.up.forward.square") {
                if model.folder != Files.thisPC { NSWorkspace.shared.open(model.folder) }
            }
            Spacer()
        }
        .padding(.horizontal, 10).frame(height: 48)
        .background(Color.white.opacity(0.05))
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
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(crumbs, id: \.self) { url in
                    Button { model.go(url) } label: { Text(Files.title(url)).padding(.horizontal, 6).frame(height: 24).modifier(Hover()) }
                    if url != crumbs.last { Glyph(code: 0xE76C, fallback: "chevron.right", size: 8) }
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
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                header("Name", .name, width: nil)
                header("Date modified", .modified, width: 150)
                header("Type", .type, width: 170)
                header("Size", .size, width: 90)
            }
            .foregroundStyle(dimText)
            line.frame(height: 1)
            if let message = model.message {
                Text(message).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.rows) { row($0).id($0.url) }
                        }
                    }
                    .onChange(of: model.selection) { _, chosen in if chosen.count == 1, let url = chosen.first { proxy.scrollTo(url) } }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.selection = []; model.renaming = nil }
                .winMenu(light: true) {
                    [MenuEntry("New folder") { model.newFolder() }, MenuEntry("Refresh") { model.reload() }]
                }
            }
        }
    }

    private func row(_ entry: FileEntry) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: Files.icon(entry)).resizable().scaledToFit().frame(width: 18, height: 18)
                if model.renaming == entry.url {
                    TextField("Name", text: $model.draft)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 3)
                        .border(Color(white: 0.4))
                        .focused($editing)
                        .onAppear { editing = true }
                        .onSubmit { model.commitRename() }
                        .onExitCommand { model.renaming = nil }
                } else {
                    Text(entry.name).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            cell(entry.modified.map { $0.formatted(date: .numeric, time: .shortened) } ?? "", width: 150)
            cell(entry.type, width: 170)
            cell(entry.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "", width: 90)
        }
        .frame(height: 24)
        .modifier(Hover(base: model.selection.contains(entry.url) ? selected : .clear))
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 { model.open(entry) } else { model.click(entry.url, modifiers: NSEvent.modifierFlags) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.selection.contains(entry.url) ? [.isButton, .isSelected] : .isButton)
        .winMenu(light: true) { menu(entry) }
    }

    /// The menu acts on the selection if this row is part of it, otherwise on this row.
    private func menu(_ entry: FileEntry) -> [MenuEntry] {
        let target = { if !model.selection.contains(entry.url) { model.selection = [entry.url] } }
        return [MenuEntry("Open") { target(); model.openSelection() },
                MenuEntry("Rename") { model.selection = [entry.url]; model.startRename() },
                MenuEntry("Delete") { target(); model.trashSelection() },
                .separator,
                MenuEntry("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }]
    }

    private func cell(_ text: String, width: CGFloat) -> some View {
        Text(text).lineLimit(1).foregroundStyle(dimText).padding(.horizontal, 8).frame(width: width, alignment: .leading)
    }

    private var status: some View {
        HStack(spacing: 18) {
            Text("\(model.entries.count) items")
            if !model.selection.isEmpty { Text("\(model.selection.count) selected") }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
    }
}

// MARK: - window

final class ExplorerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// shortcut: one window at a time; keep an array of these if several are wanted.
final class Explorer {
    static let shared = Explorer()
    private let model = ExplorerModel()
    private let state = CaptionState()
    private var window: ExplorerWindow?
    private var restoreFrame: NSRect?
    private var keys: Any?

    var isOpen: Bool { window != nil }
    var isKey: Bool { window?.isKeyWindow == true }

    func show(_ folder: URL? = nil) {
        if let folder { model.go(folder) }
        if window == nil { create() }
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
        let host = NSHostingView(rootView: ExplorerView(model: model, state: state))
        host.sizingOptions = []
        if isWindows11 {
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        window.contentView = host
        self.window = window
        addEditMenu()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in self?.handle(event) == true ? nil : event }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.window === window, model.renaming == nil, !WindowsMenu.shared.isOpen else { return false }
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 36, 76: model.openSelection()
        case 125: model.step(1)
        case 126: model.step(-1)
        case 120: model.startRename()                                                // F2
        case 117: model.trashSelection()                                             // Delete
        case 51: if command { model.trashSelection() } else { model.goBack() }       // Backspace
        case 13 where command: close()                                              // Cmd+W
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
