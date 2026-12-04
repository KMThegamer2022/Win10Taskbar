import AppKit
import ImageIO

// Private WindowServer calls; there is no public way to change the system cursor.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> UInt32
@_silgen_name("CGSRegisterCursorWithImages")
private func CGSRegisterCursorWithImages(_ connection: UInt32, _ name: UnsafePointer<CChar>, _ global: Bool, _ instantly: Bool,
                                         _ size: CGSize, _ hotSpot: CGPoint, _ frames: Int, _ duration: CGFloat,
                                         _ images: CFArray, _ seed: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("CGSCopyRegisteredCursorImages")
private func CGSCopyRegisteredCursorImages(_ connection: UInt32, _ name: UnsafePointer<CChar>, _ size: UnsafeMutablePointer<CGSize>,
                                           _ hotSpot: UnsafeMutablePointer<CGPoint>, _ frames: UnsafeMutablePointer<Int>,
                                           _ duration: UnsafeMutablePointer<CGFloat>, _ images: UnsafeMutablePointer<Unmanaged<CFArray>?>) -> Int32
@_silgen_name("CoreCursorCopyImages")
private func CoreCursorCopyImages(_ connection: UInt32, _ id: Int32, _ images: UnsafeMutablePointer<Unmanaged<CFArray>?>,
                                  _ size: UnsafeMutablePointer<CGSize>, _ hotSpot: UnsafeMutablePointer<CGPoint>,
                                  _ frames: UnsafeMutablePointer<Int>, _ duration: UnsafeMutablePointer<CGFloat>) -> Int32

/// Windows' "_i" cursors invert what's behind them; macOS can't, so they vanish on dark backgrounds.
/// A white outline keeps them visible on both.
func outlined(_ image: CGImage) -> CGImage {
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    func context() -> CGContext? {
        CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    guard let white = context(), let result = context() else { return image }
    white.draw(image, in: rect)
    white.setBlendMode(.sourceIn)
    white.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    white.fill(rect)
    guard let silhouette = white.makeImage() else { return image }
    let width = CGFloat(max(1, image.width / 32))
    for x in [-width, 0, width] {
        for y in [-width, 0, width] { result.draw(silhouette, in: rect.offsetBy(dx: x, dy: y)) }
    }
    result.draw(image, in: rect)
    return result.makeImage() ?? image
}

private struct CursorImage {
    let size: CGSize
    let hotSpot: CGPoint
    let images: [CGImage]
}

private struct SavedCursor: Codable {
    let width, height, hotX, hotY: Double
    let images: [Data]
}

/// Puts Windows 10 cursors in place of the Mac ones and puts the originals back.
/// Unregistering does not restore on macOS 15, so the originals are saved and registered again.
struct WindowsCursors {
    private let backupURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Win10Taskbar/cursor-backup.json")

    /// Windows cursor file -> the macOS cursor names it stands in for.
    private static let map: [String: [String]] = [
        "aero_arrow": ["com.apple.coregraphics.Arrow"],
        "beam_i": ["com.apple.coregraphics.IBeam"],
        "aero_link": ["com.apple.cursor.13"],
        "aero_unavail": ["com.apple.cursor.3"],
        "cross_i": ["com.apple.cursor.7", "com.apple.cursor.8"],
        "aero_ew": ["17", "18", "19", "28"].map { "com.apple.cursor." + $0 },
        "aero_ns": ["21", "22", "23", "32"].map { "com.apple.cursor." + $0 },
        "aero_nesw": ["29", "30", "37"].map { "com.apple.cursor." + $0 },
        "aero_nwse": ["33", "34", "35"].map { "com.apple.cursor." + $0 },
        "aero_move": ["com.apple.cursor.39"],
    ]

    private func current(_ name: String) -> CursorImage? {
        var size = CGSize.zero, hot = CGPoint.zero, frames = 0, duration: CGFloat = 0
        var array: Unmanaged<CFArray>?
        var error = CGSCopyRegisteredCursorImages(CGSMainConnectionID(), name, &size, &hot, &frames, &duration, &array)
        if error != 0, let id = Int32(name.replacingOccurrences(of: "com.apple.cursor.", with: "")) {
            error = CoreCursorCopyImages(CGSMainConnectionID(), id, &array, &size, &hot, &frames, &duration)
        }
        // Animated cursors are left alone: only one frame would be saved.
        guard error == 0, frames <= 1, let images = array?.takeRetainedValue() as? [CGImage], !images.isEmpty else { return nil }
        return CursorImage(size: size, hotSpot: hot, images: images)
    }

    /// Reads a .cur file: 32pt, with 1x and 2x images; the hot spot is in the file's directory.
    private func windowsCursor(_ file: String) -> CursorImage? {
        guard let url = Bundle.main.url(forResource: file, withExtension: "cur"), let data = try? Data(contentsOf: url), data.count > 22,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let all = (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
        var images = [32, 64].compactMap { width in all.first { $0.width == width } }
        if file.hasSuffix("_i") { images = images.map(outlined) }
        guard images.count == 2 else { return nil }
        // Directory entries are 16 bytes from offset 6: width first, hot x at +4, hot y at +6.
        for entry in 0..<Int(data[4]) where data.count >= 22 + 16 * entry && data[6 + 16 * entry] == 32 {
            let at = 6 + 16 * entry
            let hot = CGPoint(x: Int(data[at + 4]) | Int(data[at + 5]) << 8, y: Int(data[at + 6]) | Int(data[at + 7]) << 8)
            return CursorImage(size: CGSize(width: 32, height: 32), hotSpot: hot, images: images)
        }
        return nil
    }

    private func register(_ name: String, _ cursor: CursorImage) -> Bool {
        var seed: Int32 = 0
        return CGSRegisterCursorWithImages(CGSMainConnectionID(), name, true, true, cursor.size, cursor.hotSpot, 1, 0,
                                           cursor.images as CFArray, &seed) == 0
    }

    private func pixels(_ images: [CGImage]) -> [Data] {
        images.compactMap { NSBitmapImageRep(cgImage: $0).tiffRepresentation }
    }

    private func load() -> [String: SavedCursor]? {
        guard FileManager.default.fileExists(atPath: backupURL.path) else { return [:] }
        return try? JSONDecoder().decode([String: SavedCursor].self, from: Data(contentsOf: backupURL))
    }

    func apply() {
        // An unreadable backup is the only copy of the originals: change nothing.
        guard var saved = load() else { return }
        var pending: [(String, CursorImage)] = []
        for (file, names) in Self.map {
            guard let windows = windowsCursor(file) else { continue }
            for name in names {
                if saved[name] == nil {
                    // Never save our own picture as the original (left over from an unrestored run).
                    guard let original = current(name), pixels(original.images) != pixels(windows.images) else { continue }
                    saved[name] = SavedCursor(width: original.size.width, height: original.size.height,
                                              hotX: original.hotSpot.x, hotY: original.hotSpot.y,
                                              images: original.images.compactMap {
                                                  NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
                                              })
                }
                pending.append((name, windows))
            }
        }
        // Saved before anything is replaced.
        try? FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? JSONEncoder().encode(saved).write(to: backupURL, options: .atomic)) != nil else { return }
        for (name, cursor) in pending where !register(name, cursor) {
            NSLog("Could not replace cursor %@", name)
        }
    }

    func restore() {
        guard let saved = load(), !saved.isEmpty else { return }
        let left = saved.filter { name, original in
            let images = original.images.compactMap { data in
                CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            }
            return images.isEmpty || !register(name, CursorImage(size: CGSize(width: original.width, height: original.height),
                                                                  hotSpot: CGPoint(x: original.hotX, y: original.hotY), images: images))
        }
        if left.isEmpty {
            try? FileManager.default.removeItem(at: backupURL)
        } else {
            NSLog("Could not restore %d cursors, keeping the backup", left.count)
        }
    }
}
