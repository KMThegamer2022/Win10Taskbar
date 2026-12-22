import AppKit
import SwiftUI

// "Extract Compressed (Zipped) Folders", the Windows wizard. Files already in the destination are never overwritten.

extension Files {
    static let archiveExtensions: Set<String> = ["zip", "tar", "tgz", "gz", "bz2", "xz"]

    static func isArchive(_ url: URL) -> Bool { archiveExtensions.contains(url.pathExtension.lowercased()) }

    /// "photos.zip" -> "photos", "src.tar.gz" -> "src".
    static func archiveBase(_ url: URL) -> String {
        var base = url.deletingPathExtension()
        if base.pathExtension.lowercased() == "tar" { base = base.deletingPathExtension() }
        return base.lastPathComponent
    }

    /// Runs unzip or tar into `destination`, which is created if missing. Throws with the tool's message on failure.
    static func extract(_ archive: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let isZip = archive.pathExtension.lowercased() == "zip"
        let tool = Process(), errors = Pipe()
        if isZip {
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            tool.arguments = ["-q", "-n", archive.path, "-d", destination.path, "-x", "__MACOSX/*"]   // -n: never overwrite
        } else {
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tool.arguments = ["-xf", archive.path, "-C", destination.path, "-k"]                     // -k: keep existing files
        }
        tool.standardError = errors
        tool.standardInput = FileHandle.nullDevice
        try tool.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        tool.waitUntilExit()
        // unzip exits 1 for warnings such as skipped files; anything above is a real failure.
        guard tool.terminationStatus <= (isZip ? 1 : 0) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "The compressed folder is invalid." : message])
        }
    }
}

private final class ExtractWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }   // Escape
}

private final class ExtractState: ObservableObject {
    @Published var path: String
    @Published var show = true
    @Published var busy = false
    @Published var failure: String?
    init(path: String) { self.path = path }
}

final class Extractor {
    static let shared = Extractor()
    private var window: NSWindow?

    /// Asks where to extract, extracts, then calls `done` with the folder when "Show extracted files" is ticked.
    func show(_ archive: URL, done: @escaping (URL) -> Void) {
        window?.close()
        let state = ExtractState(path: archive.deletingLastPathComponent().appendingPathComponent(Files.archiveBase(archive)).path)
        let window = ExtractWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 280), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Extract Compressed (Zipped) Folders"
        window.hasShadow = true
        window.level = .floating
        let close = { [weak self, weak window] in
            window?.close()
            if self?.window === window { self?.window = nil }
        }
        window.contentView = NSHostingView(rootView: ExtractView(state: state, window: window, cancel: close) {
            let destination = URL(fileURLWithPath: (state.path as NSString).expandingTildeInPath)
            state.busy = true
            DispatchQueue.global().async {
                let result = Result { try Files.extract(archive, to: destination) }
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        let show = state.show
                        close()
                        if show { done(destination) }
                    case .failure(let error):
                        state.busy = false
                        state.failure = error.localizedDescription
                    }
                }
            }
        })
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

private struct ExtractView: View {
    @ObservedObject var state: ExtractState
    let window: NSWindow?
    let cancel: () -> Void
    let extract: () -> Void
    private let blue = Color(red: 0, green: 0.2, blue: 0.69)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Extract Compressed (Zipped) Folders").font(Theme.font(12))
                Spacer()
                Button(action: cancel) { Glyph(code: 0xE8BB, fallback: "xmark", size: 10).frame(width: 40, height: 30) }.accessibilityLabel("Close")
            }
            .padding(.leading, 12).frame(height: 30)
            .background(DragHandle())
            VStack(alignment: .leading, spacing: 14) {
                Text("Select a Destination and Extract Files").font(Theme.font(18)).foregroundStyle(blue)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Files will be extracted to this folder:")
                    HStack(spacing: 8) {
                        TextField("", text: $state.path).textFieldStyle(.plain).padding(.horizontal, 6).frame(height: 24).border(Color(white: 0.55))
                        Button("Browse...") { browse() }
                            .padding(.horizontal, 14).frame(height: 24).background(Color(white: 0.88)).border(Color(white: 0.55))
                    }
                }
                Button { state.show.toggle() } label: {
                    HStack(spacing: 8) {
                        Rectangle().stroke(Color(white: 0.3)).frame(width: 14, height: 14)
                            .overlay { if state.show { Glyph(code: 0xE73E, fallback: "checkmark", size: 11) } }
                        Text("Show extracted files when complete")
                    }
                }
                if let failure = state.failure { Text(failure).foregroundStyle(Color(red: 0.75, green: 0.1, blue: 0.1)).lineLimit(3) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.top, 14)
            HStack(spacing: 8) {
                if state.busy { Text("Extracting...").foregroundStyle(Color(white: 0.4)) }
                Spacer()
                Button(action: extract) {
                    Text("Extract").frame(width: 80, height: 26).background(Color(white: 0.88)).border(Theme.accent, width: 2)
                }
                .disabled(state.busy || state.path.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
                Button(action: cancel) { Text("Cancel").frame(width: 80, height: 26).background(Color(white: 0.88)).border(Color(white: 0.55)) }
            }
            .padding(10).background(Color(white: 0.94))
        }
        .buttonStyle(.plain)
        .font(Theme.font(12))
        .foregroundStyle(.black)
        .background(Color.white)
        .border(Theme.accent)
        .environment(\.colorScheme, .light)
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Folder"
        window?.level = .normal
        if panel.runModal() == .OK, let url = panel.url { state.path = url.path }
        window?.level = .floating
    }
}

/// Lets the title bar drag the borderless window.
private struct DragHandle: NSViewRepresentable {
    final class View: NSView { override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) } }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}
