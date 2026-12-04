import AppKit
import SwiftUI

let previewCardWidth: CGFloat = 224
let previewHeight: CGFloat = 196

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
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var item: AppItem? { model.items.first { $0.id == itemID } }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if let item {
                    ForEach(item.windows) { card($0, item) }
                }
            }
            .padding(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(red: 0.21, green: 0.27, blue: 0.32))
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
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: item.icon).resizable().frame(width: 18, height: 18)
                Text(window.title).font(Theme.font(14)).lineLimit(1)
                Spacer(minLength: 0)
                CloseButton { model.close(window) }
            }
            .padding(.leading, 6)
            .frame(height: 30)
            Image(nsImage: shots[window.id] ?? item.icon)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
        .frame(width: previewCardWidth, height: previewHeight - 8)
        .hoverFill()
        .onTapGesture { bar.popup.close(); model.focus(window, of: item) }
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
                .background(over ? Color(red: 0.91, green: 0.07, blue: 0.14) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityLabel("Close window")
    }
}
