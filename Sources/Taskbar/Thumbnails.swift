import AppKit
import SwiftUI

// Windows 11's are measured from a recording: a 177x110 picture under a 40pt title.
var previewCardWidth: CGFloat { isWindows11 ? 193 : 224 }
var previewHeight: CGFloat { isWindows11 ? 158 : 196 }

private typealias MainConnection = @convention(c) () -> UInt32
private typealias Capture = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>, UInt32, UInt32) -> Unmanaged<CFArray>?

private let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)

/// Private window capture. nil if Apple removes it or permission is missing; the preview then shows the icon.
func thumbnail(_ window: CGWindowID, sharp: Bool = false) -> NSImage? {
    guard CGPreflightScreenCaptureAccess(),
          let main = dlsym(skylight, "CGSMainConnectionID"),
          let capture = dlsym(skylight, "CGSHWCaptureWindowList") else { return nil }
    var id = window
    let connection = unsafeBitCast(main, to: MainConnection.self)()
    // 1<<11 ignore clip shape, 1<<9 nominal resolution, 1<<8 best resolution
    let shots = unsafeBitCast(capture, to: Capture.self)(connection, &id, 1, (1 << 11) | (sharp ? 1 << 8 : 1 << 9))?.takeRetainedValue() as? [CGImage]
    return shots?.first.map { NSImage(cgImage: $0, size: .zero) }
}

struct PreviewStrip: View {
    let bar: Bar
    @ObservedObject var model: AppModel
    let itemID: String
    @State private var shots: [CGWindowID: NSImage] = [:]
    @State private var hovered: CGWindowID?
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var item: AppItem? { model.items.first { $0.id == itemID } }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isWindows11 ? 0 : 4) {
                if let item {
                    ForEach(item.windows) { card($0, item) }
                }
            }
            .padding(isWindows11 ? 0 : 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(isWindows11 ? Theme.panel : Color(red: 0.21, green: 0.27, blue: 0.32))
        .onAppear(perform: capture)
        .onReceive(tick) { _ in capture() }
    }

    private func capture() {
        // A failed shot keeps the last good one (minimized windows can come back empty).
        for window in item?.windows ?? [] {
            if let image = thumbnail(window.id) { shots[window.id] = image }
        }
    }

    private func card(_ window: Win, _ item: AppItem) -> some View {
        VStack(spacing: isWindows11 ? 4 : 8) {
            HStack(spacing: isWindows11 ? 8 : 10) {
                Image(nsImage: item.icon).resizable().frame(width: isWindows11 ? 16 : 18, height: isWindows11 ? 16 : 18)
                Text(window.title).font(Theme.font(isWindows11 ? 12 : 14)).lineLimit(1)
                Spacer(minLength: 0)
                // Windows 11 shows the cross only under the mouse.
                CloseButton { model.close(window) }.opacity(!isWindows11 || hovered == window.id ? 1 : 0)
            }
            .padding(.leading, isWindows11 ? 0 : 6)
            .frame(height: 30)
            Image(nsImage: shots[window.id] ?? item.icon)
                .resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: isWindows11 ? 4 : 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 8).padding(.top, isWindows11 ? 6 : 8).padding(.bottom, 8)
        .frame(width: previewCardWidth, height: isWindows11 ? previewHeight : previewHeight - 8)
        .hoverFill()
        .onHover { hovered = $0 ? window.id : hovered == window.id ? nil : hovered }
        .onTapGesture { bar.popup.close(); model.focus(window, of: item) }
        .overlay(MiddleClick { model.close(window) })   // Windows closes a preview with the middle button
        .accessibilityAddTraits(.isButton)
        .buttonStyle(.plain)
    }
}

/// Large X that turns red under the mouse.
private struct CloseButton: View {
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Glyph(code: 0xE8BB, fallback: "xmark", size: 12)
                .frame(width: 30, height: 30)
                .background(over ? Color(red: 0.77, green: 0.17, blue: 0.11) : .clear, in: RoundedRectangle(cornerRadius: isWindows11 ? 4 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityLabel("Close window")
    }
}
