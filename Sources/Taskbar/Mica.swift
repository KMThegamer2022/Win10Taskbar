import AppKit
import CoreImage
import SwiftUI

/// Windows 11's Mica: the wallpaper, blurred until only its colour is left and darkened, held still
/// on the screen while the window moves over it. Unlike Blur it never shows other windows.
/// The darkening is fitted to a Windows recording over the Windows 11 wallpaper.
func micaImage(_ wallpaper: CIImage, screen: CGSize) -> CGImage? {
    let small = CGSize(width: (screen.width / 8).rounded(), height: (screen.height / 8).rounded())
    let extent = wallpaper.extent
    guard extent.width > 0, extent.height > 0, small.width > 0, small.height > 0 else { return nil }
    // Fill the screen, centred, as the desktop does.
    let scale = max(small.width / extent.width, small.height / extent.height)
    let filled = wallpaper.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        .concatenating(CGAffineTransform(translationX: (small.width - extent.width * scale) / 2, y: (small.height - extent.height * scale) / 2)))
    let mica = filled.clampedToExtent().applyingGaussianBlur(sigma: Double(small.width) / 14).applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: 0.2, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.2, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: 0.2, w: 0), "inputBiasVector": CIVector(x: 0, y: 6.0 / 255, z: 18.0 / 255, w: 0)])
    // No colour management, so the numbers above are the on-screen values.
    return CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(mica, from: CGRect(origin: .zero, size: small))
}

private var micaCache: [String: CGImage] = [:]

private func micaImage(for screen: NSScreen) -> CGImage? {
    guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
    let key = "\(url.path) \(screen.frame.size)"
    if let kept = micaCache[key] { return kept }
    let image = CIImage(contentsOf: url).flatMap { micaImage($0, screen: screen.frame.size) }
    micaCache[key] = image
    return image
}

final class MicaView: NSView {
    private let picture = CALayer()
    private var watchers: [NSObjectProtocol] = []

    init(corners: CACornerMask, radius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.125, alpha: 1).cgColor   // if the wallpaper cannot be read
        layer?.masksToBounds = true
        layer?.cornerRadius = radius
        layer?.maskedCorners = corners
        picture.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]   // no lag behind a drag
        layer?.addSublayer(picture)
    }

    required init?(coder: NSCoder) { nil }
    deinit { watchers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = window.map { window in
            [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in self?.place() }
            }
        } ?? []
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    /// Puts the screen-sized picture where the screen is, as seen from this view.
    private func place() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let here = window.convertToScreen(convert(bounds, to: nil))
        picture.contents = micaImage(for: screen)
        picture.frame = CGRect(x: screen.frame.minX - here.minX, y: screen.frame.minY - here.minY,
                               width: screen.frame.width, height: screen.frame.height)
    }
}

struct Mica: NSViewRepresentable {
    var corners: CACornerMask = []
    var radius: CGFloat = 8

    func makeNSView(context: Context) -> MicaView { MicaView(corners: corners, radius: radius) }
    func updateNSView(_ view: MicaView, context: Context) { view.needsLayout = true }
}
