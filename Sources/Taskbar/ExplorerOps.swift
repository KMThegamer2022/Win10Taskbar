import AppKit
import QuickLookUI
import SwiftUI

// File operations for File Explorer. Nothing here ever overwrites a file: a name that is taken gets "- Copy" added.

extension Files {
    /// "photo.jpg" -> "photo - Copy.jpg", then "photo - Copy (2).jpg", as Windows names a copy.
    static func copyName(_ name: String, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        let ns = name as NSString, ext = ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        func make(_ suffix: String) -> String { ext.isEmpty ? base + suffix : base + suffix + "." + ext }
        var candidate = make(" - Copy"), number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = make(" - Copy (\(number))")
            number += 1
        }
        return candidate
    }

    /// Details view counts in kilobytes, rounded up, with a thousands separator: "1,206 KB".
    static func sizeLabel(_ bytes: Int) -> String {
        let format = NumberFormatter()
        format.numberStyle = .decimal
        format.locale = Locale(identifier: "en_GB")
        return (format.string(from: NSNumber(value: bytes == 0 ? 0 : (bytes + 1023) / 1024)) ?? "0") + " KB"
    }

    private static let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "dd/MM/yyyy HH:mm"
        return format
    }()

    static func dateLabel(_ date: Date) -> String { dateFormat.string(from: date) }

    /// Copies or moves `urls` into `folder`. A name already there is never replaced; the newcomer is renamed.
    @discardableResult
    static func transfer(_ urls: [URL], into folder: URL, move: Bool) throws -> [URL] {
        let files = FileManager.default
        var taken = Set(try files.contentsOfDirectory(atPath: folder.path))
        var made: [URL] = []
        for url in urls {
            let source = url.standardizedFileURL, target = folder.standardizedFileURL
            if move, source.deletingLastPathComponent() == target { made.append(url); continue }   // already there
            if source == target || target.path.hasPrefix(source.path + "/") {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                              userInfo: [NSLocalizedDescriptionKey: "You can't put a folder inside itself."])
            }
            var name = url.lastPathComponent
            if taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { name = copyName(name, existing: taken) }
            let destination = folder.appendingPathComponent(name)
            if move { try files.moveItem(at: url, to: destination) } else { try files.copyItem(at: url, to: destination) }
            taken.insert(name)
            made.append(destination)
        }
        return made
    }

    /// One item gives "name.zip"; several give "Archive.zip". Needs them all in one folder.
    static func zip(_ urls: [URL], in folder: URL) throws -> URL {
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        guard let first = urls.first, parents.count == 1 else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSLocalizedDescriptionKey: "Choose items from one folder."])
        }
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        var name = (urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive") + ".zip"
        if taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { name = copyName(name, existing: taken) }
        let archive = folder.appendingPathComponent(name)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        tool.arguments = ["-r", "-q", archive.path] + urls.map(\.lastPathComponent)
        tool.currentDirectoryURL = first.deletingLastPathComponent()
        try tool.run()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSLocalizedDescriptionKey: "The zipped folder could not be made."])
        }
        return archive
    }

    /// Spotlight's matches for a name under `root`, hiding hidden files and the Library when the search did not start there.
    static func spotlight(_ text: String, in root: URL) -> [URL] {
        let tool = Process(), pipe = Pipe()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        tool.arguments = ["-onlyin", root.path, "-name", text]
        tool.standardOutput = pipe
        tool.standardError = FileHandle.nullDevice
        guard (try? tool.run()) != nil else { return [] }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        let inLibrary = root.path.contains("/Library")
        return String(decoding: output, as: UTF8.self).split(separator: "\n").lazy.map(String.init)
            .filter { !$0.contains("/.") && (inLibrary || !$0.contains("/Library/")) }
            .prefix(300).map { URL(fileURLWithPath: $0) }
    }

    /// What the Properties box says.
    static func properties(_ urls: [URL]) -> (title: String, text: String) {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey]
        func values(_ url: URL) -> URLResourceValues? { try? url.resourceValues(forKeys: keys) }
        guard urls.count == 1, let url = urls.first else {
            let total = urls.compactMap { values($0)?.fileSize }.reduce(0, +)
            return ("Properties", "\(urls.count) items\nSize: \(sizeLabel(total))")
        }
        let info = values(url)
        let folder = info?.isDirectory == true && info?.isPackage != true
        var lines = ["Type: \(typeName(url, isFolder: folder))", "Location: \(url.deletingLastPathComponent().path)"]
        if folder {
            let count = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
            lines.append("Contains: \(count) items")
        } else if let size = info?.fileSize {
            lines.append("Size: \(sizeLabel(size)) (\(size.formatted()) bytes)")
        }
        if let created = info?.creationDate { lines.append("Created: \(dateLabel(created))") }
        if let modified = info?.contentModificationDate { lines.append("Modified: \(dateLabel(modified))") }
        return (url.lastPathComponent + " Properties", lines.joined(separator: "\n"))
    }
}

/// Cut, Copy and Paste through the system pasteboard, so files move between this window and Finder.
enum FileClipboard {
    private static var cut: Set<URL> = []
    private static var cutStamp = -1   // a copy made elsewhere afterwards cancels the cut

    static func put(_ urls: [URL], cut isCut: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(urls as [NSURL])
        cut = isCut ? Set(urls) : []
        cutStamp = board.changeCount
    }

    static var urls: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static var hasFiles: Bool { NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) }
    static var isCut: Bool { cutStamp == NSPasteboard.general.changeCount && !cut.isEmpty }
    static func clear() { cut = [] }
}

extension ExplorerModel {
    /// The selected items, in the order shown.
    var chosen: [URL] { rows.filter { selection.contains($0.url) }.map(\.url) }

    func copy(cut: Bool) {
        let urls = chosen
        if !urls.isEmpty { FileClipboard.put(urls, cut: cut) }
    }

    func paste() {
        guard folder != Files.thisPC, FileClipboard.hasFiles else { return }
        let urls = FileClipboard.urls, cut = FileClipboard.isCut
        attempt {
            let made = try Files.transfer(urls, into: folder, move: cut)
            if cut { FileClipboard.clear() }
            reload()
            selection = Set(made)
        }
    }

    /// Items dropped on a folder: moved, or copied with Option held.
    func drop(_ urls: [URL], into target: URL, copy: Bool) {
        guard target != Files.thisPC else { return }
        let others = urls.filter { $0.standardizedFileURL != target.standardizedFileURL }
        guard !others.isEmpty else { return }
        attempt { try Files.transfer(others, into: target, move: !copy) }
    }

    func selectAll() { selection = Set(rows.map(\.url)) }
    func invertSelection() { selection = Set(rows.map(\.url)).subtracting(selection) }

    func compress() {
        let urls = chosen, here = folder
        guard !urls.isEmpty, here != Files.thisPC else { return }
        DispatchQueue.global().async {
            let result = Result { try Files.zip(urls, in: here) }
            DispatchQueue.main.async { [self] in
                switch result {
                case .success(let archive): reload(); selection = [archive]
                case .failure(let error): windowsAlert(title: "File Explorer", message: error.localizedDescription)
                }
            }
        }
    }

    func newTextDocument() {
        guard folder != Files.thisPC else { return }
        attempt {
            let taken = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
            var name = "New Text Document.txt", number = 2
            while taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                name = "New Text Document (\(number)).txt"
                number += 1
            }
            let url = folder.appendingPathComponent(name)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            reload()
            if let made = entries.first(where: { $0.name == name }) {
                selection = [made.url]
                startRename()
            }
        }
    }

    func showProperties() {
        guard folder != Files.thisPC || !selection.isEmpty else { return }
        let info = Files.properties(selection.isEmpty ? [folder] : chosen)
        DispatchQueue.main.async { windowsAlert(title: info.title, message: info.text) }   // after the menu has closed
    }

    func copyPath() {
        let urls = selection.isEmpty ? [folder] : chosen
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    func share() {
        guard !selection.isEmpty, let view = NSApp.keyWindow?.contentView else { return }
        NSSharingServicePicker(items: chosen).show(relativeTo: .zero, of: view, preferredEdge: .minY)
    }

    /// What was typed into the address bar: a folder opens, a file is shown, anything else is said.
    func goToPath(_ text: String) {
        editingPath = false
        let typed = text.trimmingCharacters(in: .whitespaces)
        let path = (typed as NSString).expandingTildeInPath
        var isFolder: ObjCBool = false
        guard !typed.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else {
            if !typed.isEmpty { windowsAlert(title: "File Explorer", message: "Windows can't find '\(typed)'. Check the spelling and try again.") }
            return
        }
        let url = URL(fileURLWithPath: path)
        if isFolder.boolValue && url.pathExtension != "app" { go(url) } else { go(url.deletingLastPathComponent()); selection = [url] }
    }
}

/// Quick Look inside the window, for the preview pane.
struct QuickLook: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> QLPreviewView { QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView() }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url { view.previewItem = url as NSURL? }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

extension Bar {
    /// File Explorer takes Finder's place on the bar, so a Finder window that is already open is used
    /// before an Explorer one is made.
    func openFileExplorer(toggle: Bool = false) {
        popup.close()
        if !Explorer.shared.isOpen, let finder = model.items.first(where: { $0.url.lastPathComponent == "Finder.app" }),
           let window = finder.windows.first {
            model.focus(window, of: finder)
        } else if toggle {
            Explorer.shared.toggle()
        } else {
            Explorer.shared.show()
        }
        model.refresh()
    }
}
