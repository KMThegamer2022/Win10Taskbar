import AppKit
import AudioToolbox
import SwiftUI

/// The volume and brightness keys, replaced so Windows' popup shows instead of the Mac one.
/// Nothing on the system is changed: the key tap ends with the app.
enum MediaKey: Int {
    case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
}

/// `data1` of a system-defined key event. nil for keys we leave alone.
func mediaKey(data1: Int) -> (key: MediaKey, down: Bool)? {
    guard let key = MediaKey(rawValue: (data1 & 0xFFFF0000) >> 16) else { return nil }
    return (key, (data1 & 0xFF00) >> 8 == 0xA)
}

/// One press moves a sixteenth, or a quarter of that with Option-Shift, like macOS.
func stepped(_ value: Float, up: Bool, fine: Bool) -> Float {
    let step: Float = fine ? 1 / 64 : 1 / 16
    return max(0, min(1, ((value / step).rounded() + (up ? 1 : -1)) * step))
}

private func muteProperty() -> (AudioDeviceID, AudioObjectPropertyAddress) {
    (volumeAddress().device, AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                        mScope: kAudioDevicePropertyScopeOutput,
                                                        mElement: kAudioObjectPropertyElementMain))
}

func isMuted() -> Bool {
    var (device, address) = muteProperty()
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
}

func setMuted(_ muted: Bool) {
    var (device, address) = muteProperty()
    var value: UInt32 = muted ? 1 : 0
    AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
}

private func volumeIsSettable() -> Bool {
    var (device, address) = volumeAddress()
    var settable: DarwinBoolean = false
    return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
}

/// Private DisplayServices calls: the only way to read and set the built-in screen's brightness.
enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Put = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    /// The built-in screen, only while the mouse is on it: other screens' keys are left to their own apps.
    static var display: CGDirectDisplayID? {
        guard let id = NSScreen.underMouse?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) != 0 else { return nil }
        return id
    }
    /// The built-in screen wherever the mouse is, for the slider. nil with the lid shut.
    static var builtin: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static func get(_ id: CGDirectDisplayID) -> Float? {
        guard let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        var value: Float = 0
        return unsafeBitCast(symbol, to: Get.self)(id, &value) == 0 ? value : nil
    }
    static func set(_ id: CGDirectDisplayID, _ value: Float) {
        guard let symbol = dlsym(handle, "DisplayServicesSetBrightness") else { return }
        _ = unsafeBitCast(symbol, to: Put.self)(id, value)
    }
}

/// The values to pass through from `start` to `end`, slowing as they arrive.
func ramp(from start: Float, to end: Float, steps: Int) -> [Float] {
    (1...steps).map { i in
        let left = 1 - Float(i) / Float(steps)
        return end - (end - start) * left * left
    }
}

final class HUDModel: ObservableObject {
    @Published var level: Float = 0
    @Published var brightness = false
    var glyph: Int {
        if brightness { return 0xE706 }
        return level == 0 ? 0xE74F : level < 0.34 ? 0xE993 : level < 0.67 ? 0xE994 : 0xE995
    }
}

/// Windows 11: a pill above the middle of the taskbar. Windows 10: a tall box at the top left.
struct HUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        if isWindows11 {
            HStack(spacing: 12) {
                Glyph(code: model.glyph, fallback: model.brightness ? "sun.max" : "speaker.wave.2", size: 16).frame(width: 18)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.4))
                    Capsule().fill(Color(red: 0.3, green: 0.76, blue: 1)).frame(width: 130 * CGFloat(model.level))
                }
                .frame(width: 130, height: 4)
                .animation(.easeOut(duration: 0.2), value: model.level)
            }
            .frame(width: 192, height: 48)
            .background(Color.black.opacity(0.25))
            .modifier(Flyout())
        } else {
            VStack(spacing: 10) {
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color.white.opacity(0.25))
                    Rectangle().fill(Color(red: 0, green: 0.47, blue: 0.84)).frame(height: 84 * CGFloat(model.level))
                    Rectangle().fill(.white).frame(width: 20, height: 8).offset(y: -76 * CGFloat(model.level))
                }
                .frame(width: 8, height: 84)
                .animation(.easeOut(duration: 0.2), value: model.level)
                Text("\(Int((model.level * 100).rounded()))").font(Theme.font(14))
                Glyph(code: model.glyph, fallback: model.brightness ? "sun.max" : "speaker.wave.2", size: 18)
            }
            .frame(width: 65, height: 150)
            .background(Color(white: 0.12))
        }
    }
}

final class HUD {
    private let model = HUDModel()
    private let tray: TrayModel
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?
    private var shows = 0   // so a hide that finishes late can't remove a popup shown again
    private var tap: CFMachPort?
    private var glide: Timer?
    private var target: Float?   // where the brightness is heading, so quick presses add up

    init(tray: TrayModel) {
        self.tray = tray
        // Needs Accessibility, like the rest of the app; without it the Mac popups simply stay.
        let callback: CGEventTapCallBack = { _, type, event, info in
            let hud = Unmanaged<HUD>.fromOpaque(info!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = hud.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return hud.handle(event) ? nil : Unmanaged.passUnretained(event)
        }
        // 14 is NSEvent's system-defined type, which carries the media keys.
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: 1 << 14, callback: callback,
                                userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let tap { CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes) }
    }

    /// True when the key was ours, so macOS never sees it.
    private func handle(_ event: CGEvent) -> Bool {
        guard !screenIsLocked, let event = NSEvent(cgEvent: event), event.type == .systemDefined, event.subtype.rawValue == 8,
              let press = mediaKey(data1: event.data1) else { return false }
        let fine = event.modifierFlags.isSuperset(of: [.option, .shift])
        // Option alone with these keys opens System Settings; leave that to macOS.
        if event.modifierFlags.contains(.option) && !fine { return false }
        switch press.key {
        case .brightnessUp, .brightnessDown:
            guard let display = Brightness.display, let value = Brightness.get(display) else { return false }
            if press.down {
                let next = stepped(target ?? value, up: press.key == .brightnessUp, fine: fine)
                fade(display, from: value, to: next)
                show(next, brightness: true)
            }
        case .volumeUp, .volumeDown, .mute:
            guard volumeIsSettable(), let value = readVolume() else { return false }
            if press.down {
                var next = value, muted = isMuted()
                if press.key == .mute {
                    muted.toggle()
                } else {
                    next = stepped(value, up: press.key == .volumeUp, fine: fine)
                    muted = next <= 0
                    writeVolume(next)
                }
                setMuted(muted)
                tray.volume = muted ? 0 : next
                show(muted ? 0 : next, brightness: false)
            }
        }
        return true
    }

    private func fade(_ display: CGDirectDisplayID, from start: Float, to end: Float) {
        glide?.invalidate()
        target = end
        var values = ramp(from: start, to: end, steps: 12)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard !values.isEmpty else {
                timer.invalidate()
                self?.target = nil
                return
            }
            Brightness.set(display, values.removeFirst())
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    private func show(_ level: Float, brightness: Bool) {
        model.level = level
        model.brightness = brightness
        guard let screen = NSScreen.underMouse?.frame else { return }
        let rest = isWindows11
            ? NSRect(x: screen.midX - 96, y: screen.minY + barHeight + 12, width: 192, height: 48)
            : NSRect(x: screen.minX + 50, y: screen.maxY - 210, width: 65, height: 150)
        // Windows 11 slides it up from the taskbar and back down, solid all the way; Windows 10 only fades.
        if let old = panel, old.frame.width != rest.width { old.orderOut(nil); panel = nil }
        let panel = self.panel ?? makePanel(HUDView(model: model), frame: rest)
        self.panel = panel
        panel.ignoresMouseEvents = true
        panel.level = isWindows11 ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1) : .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        if !panel.isVisible {
            panel.setFrame(rest, display: true)
            if isWindows11 { slideSurface(panel, rest: rest, screen: screen, from: .up, entering: true) }
            panel.alphaValue = isWindows11 ? 1 : 0
            panel.orderFrontRegardless()
        }
        shows += 1
        let this = shows
        // Another press while it is up or leaving just brings it back from where it is.
        if isWindows11 { slideSurface(panel, rest: rest, screen: screen, from: .up, entering: true) } else { fadePanel(panel, to: 1) }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            let gone = { if self?.shows == this { panel.orderOut(nil) } }
            if isWindows11 { slideSurface(panel, rest: rest, screen: screen, from: .up, entering: false, done: gone) } else { self?.fadePanel(panel, to: 0, done: gone) }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func fadePanel(_ panel: NSPanel, to alpha: CGFloat, done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = alpha
        }, completionHandler: done)
    }
}
