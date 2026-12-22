import Carbon
import AppKit
import AudioToolbox
import CoreLocation
import CoreWLAN
import IOKit.ps
import Network
import SwiftUI

/// Another app's menu bar item, shown in the tray with the app's icon.
struct MenuExtra: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    let element: AXUIElement
}

/// `shown` with `key` taken out, then put back at `index`; nil index leaves it in the overflow.
func placed(_ shown: [String], _ key: String, at index: Int?) -> [String] {
    var result = shown.filter { $0 != key }
    if let index { result.insert(key, at: max(0, min(index, result.count))) }
    return result
}

/// Segoe MDL2 battery icon in 10% steps, with the plug variants while on power.
func batteryGlyph(percent: Int, pluggedIn: Bool) -> Int {
    let level = min(10, max(0, percent / 10))
    if pluggedIn { return level < 9 ? 0xE85A + level : level == 9 ? 0xE83E : 0xEA93 }
    return level < 10 ? 0xE850 + level : 0xE83F
}

/// Slot for an icon dropped at `x`. The strip ends at the chevron's left edge and holds `others` plus the dropped one.
func traySlot(x: CGFloat, chevronLeft: CGFloat, others: Int) -> Int {
    let stripStart = chevronLeft - CGFloat(others + 1) * 24
    return max(0, min(others, Int(((x - stripStart) / 24).rounded(.down))))
}

/// Control Center puts a Focus item in the menu bar while Do Not Disturb or another Focus is on.
// shortcut: a Focus set to "always show in menu bar" would read as on; the real state needs Full Disk Access.
private func focusIsOn() -> Bool {
    guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return false }
    func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }
    guard let menu = copy(AXUIElementCreateApplication(center.processIdentifier), "AXExtrasMenuBar"),
          let items = copy(menu as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return false }
    return items.contains { (copy($0, "AXIdentifier") as? String)?.contains("focus") == true }
}

private func menuExtras() -> [MenuExtra] {
    func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }
    return NSWorkspace.shared.runningApplications.flatMap { app -> [MenuExtra] in
        // Control Center's items (Wi-Fi, battery, clock) already have their own tray buttons.
        guard app.processIdentifier != getpid(), app.bundleIdentifier != "com.apple.controlcenter",
              let icon = app.icon,
              let bar = copy(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar"),
              let items = copy(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return items.enumerated().map { index, item in
            let name = app.localizedName ?? "Menu bar item"
            return MenuExtra(id: "\(app.bundleIdentifier ?? name)#\(index)", name: name, icon: icon, element: item)
        }
    }
}

func volumeAddress() -> (device: AudioDeviceID, address: AudioObjectPropertyAddress) {
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultOutput, 0, nil, &size, &device)
    return (device, AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                               mScope: kAudioDevicePropertyScopeOutput,
                                               mElement: kAudioObjectPropertyElementMain))
}

func readVolume() -> Float? {
    var (device, address) = volumeAddress()
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
}

func writeVolume(_ value: Float) {
    var (device, address) = volumeAddress()
    var value = value
    AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
}

private func readBattery() -> (percent: Int, charging: Bool)? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
        if let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
           let percent = d[kIOPSCurrentCapacityKey] as? Int {
            return (percent, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
    }
    return nil
}

final class TrayModel: ObservableObject {
    @Published var now = Date()
    @Published var trusted = AXIsProcessTrusted()
    @Published var extras: [MenuExtra] = []
    @Published var doNotDisturb = false
    let store = NotificationStore()
    private let toasts = Toasts()
    private var scanning = false
    /// Icons dragged out onto the taskbar, left to right. Everything else sits behind the chevron.
    @Published var shown: [String] = UserDefaults.standard.stringArray(forKey: "trayShown") ?? [] {
        didSet { UserDefaults.standard.set(shown, forKey: "trayShown") }
    }
    var onBar: [MenuExtra] { shown.compactMap { key in extras.first { $0.id == key } } }
    var overflow: [MenuExtra] { extras.filter { !shown.contains($0.id) } }
    var chevronInset: CGFloat = 0   // from a screen's right edge, the same on every display
    private var ghost: NSPanel?
    private var ticks = 0
    @Published var wifi = false
    @Published var battery = readBattery()
    @Published var volume = readVolume() ?? 0
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var hidden: [NSRunningApplication] = []
    private var timer: Timer?

    init() {
        monitor.pathUpdateHandler = { path in DispatchQueue.main.async { self.wifi = path.status == .satisfied } }
        monitor.start(queue: .global())
        store.arrived = { [weak self] notice in if self?.doNotDisturb == false { self?.toasts.show(notice) } }
        store.reload()   // what's already there is not news
        scanExtras()
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A new app puts its menu bar item up a moment after it launches.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.scanExtras() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            now = Date()
            trusted = AXIsProcessTrusted()
            ticks += 1
            if ticks % 15 == 0 { scanExtras() }   // asks every process; apps coming and going rescan at once
            DispatchQueue.global(qos: .utility).async {
                let on = focusIsOn()
                DispatchQueue.main.async { if on != self.doNotDisturb { self.doNotDisturb = on } }
            }
            battery = readBattery()
            // Picks up new arrivals for the pop-up and an open panel.
            store.reload()
            volume = readVolume() ?? 0
        }
    }

    /// Asking every process takes a while, so off the main thread.
    func scanExtras() {
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .utility).async {
            let found = menuExtras()
            DispatchQueue.main.async { self.extras = found; self.scanning = false }
        }
    }

    /// The icon that follows the mouse while dragging.
    func dragging(_ extra: MenuExtra) {
        let mouse = NSEvent.mouseLocation
        let frame = NSRect(x: mouse.x - 10, y: mouse.y - 10, width: 20, height: 20)
        if ghost == nil {
            let panel = makePanel(Image(nsImage: extra.icon).resizable(), frame: frame)
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.orderFrontRegardless()
            ghost = panel
        }
        ghost?.setFrame(frame, display: true)
    }

    /// On the bar: keep it there, at that spot. On the chevron or the open overflow: tuck it away.
    func drop(_ extra: MenuExtra, bar: Bar) {
        ghost?.orderOut(nil)
        ghost = nil
        guard let screen = NSScreen.underMouse?.frame else { return }
        let mouse = NSEvent.mouseLocation
        let chevron = screen.maxX - chevronInset
        let overOverflow = bar.popup.id == "overflow" && bar.popup.containsMouse
        let onTaskbar = mouse.y < screen.minY + barHeight
        let wasOpen = bar.popup.id == "overflow"
        if overOverflow || (onTaskbar && abs(mouse.x - chevron) <= 12) {
            shown = placed(shown, extra.id, at: nil)
        } else if onTaskbar {
            let others = onBar.map(\.id).filter { $0 != extra.id }
            // On Windows 11 the strip starts at the chevron's right edge instead of ending at its left.
            let stripEnd = isWindows11 ? chevron + 12 + CGFloat(others.count + 1) * 24 : chevron - 12
            let slot = traySlot(x: mouse.x, chevronLeft: stripEnd, others: others.count)
            // `shown` also remembers apps that aren't running, so translate the visible slot.
            let rest = shown.filter { $0 != extra.id }
            shown = placed(shown, extra.id, at: slot < others.count ? rest.firstIndex(of: others[slot]) : rest.count)
        } else {
            return
        }
        // The overflow's size depends on how many icons are left in it.
        if wasOpen { bar.popup.close(); bar.showOverflow() }
    }

    func setVolume(_ value: Float) {
        // Some outputs stay faintly audible at the lowest level, so 0 also mutes, as on Windows.
        if (value > 0) == isMuted() { setMuted(value <= 0) }
        volume = value
        writeVolume(value)
    }

    func toggleDesktop() {
        if hidden.isEmpty {
            hidden = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden }
            hidden.forEach { $0.hide() }
        } else {
            hidden.forEach { $0.unhide() }
            hidden = []
        }
    }
}

/// The two short codes Windows shows for a keyboard, e.g. ENG over UK.
func keyboardCodes(language: String, layoutID: String, region: String) -> (String, String) {
    let codes = ["en": "ENG", "fr": "FRA", "de": "DEU", "es": "ESP", "it": "ITA", "pt": "POR", "nl": "NLD", "pl": "POL",
                 "ru": "РУС", "uk": "УКР", "sv": "SVE", "da": "DAN", "nb": "NOR", "fi": "FIN", "ja": "日本", "zh": "中文", "ko": "한"]
    let base = String(language.prefix { $0 != "-" })
    let layout = layoutID.split(separator: ".").last.map(String.init) ?? ""
    let place: String
    if base == "en", layout.hasPrefix("British") { place = "UK" }
    else if base == "en", ["US", "ABC", "USExtended", "USInternational-PC"].contains(layout) { place = "US" }
    else { place = region == "GB" ? "UK" : region }
    return (codes[base] ?? base.uppercased(), place)
}

private func currentKeyboardCodes() -> (String, String) {
    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    func property(_ key: CFString) -> AnyObject? {
        TISGetInputSourceProperty(source, key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
    }
    return keyboardCodes(language: (property(kTISPropertyInputSourceLanguages) as? [String])?.first ?? "en",
                         layoutID: property(kTISPropertyInputSourceID) as? String ?? "",
                         region: Locale.current.region?.identifier ?? "")
}

private struct LanguageIndicator: View {
    @State private var codes = currentKeyboardCodes()
    private let changed = DistributedNotificationCenter.default()
        .publisher(for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String))
        .receive(on: RunLoop.main)

    var body: some View {
        Button { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!) } label: {
            VStack(spacing: -1) { Text(codes.0); Text(codes.1) }
                .frame(minWidth: 50).frame(height: barHeight).trayFill()
        }
        .onReceive(changed) { _ in codes = currentKeyboardCodes() }
        .accessibilityLabel("Keyboard: \(codes.0) \(codes.1)")
    }
}

struct TrayView: View {
    let bar: Bar
    @ObservedObject var tray: TrayModel
    @State private var chevronMid: CGFloat = 0
    @State private var trayWidth: CGFloat = 0
    @AppStorage("taskbarShowDesktop") private var showDesktopCorner = true

    var body: some View {
        HStack(spacing: 0) {
            if !tray.trusted {
                // Without this permission there are no window previews, minimizing or resizing.
                Button { openSettings("com.apple.preference.security?Privacy_Accessibility") } label: {
                    HStack(spacing: 6) { Glyph(code: 0xE7BA, fallback: "exclamationmark.triangle"); Text("Accessibility is off") }
                        .foregroundStyle(.yellow).padding(.horizontal, 8).frame(height: barHeight).trayFill()
                }
            }
            // Windows 10 (as asked) keeps the chosen icons before the chevron; Windows 11 puts them after it.
            if !isWindows11 { keptIcons }
            if !tray.extras.isEmpty {
                Button { bar.popup.id == "overflow" ? bar.popup.close() : bar.showOverflow() } label: {
                    Glyph(code: 0xE70E, fallback: "chevron.up", size: 12).frame(width: isWindows11 ? 32 : 24, height: barHeight).trayFill()
                }
                .background(GeometryReader { geo in
                    // The tray is flush with the right edge, so measure from its own right side.
                    Color.clear.onAppear { chevronMid = geo.frame(in: .named("tray")).midX }
                        .onChange(of: geo.frame(in: .named("tray"))) { _, frame in chevronMid = frame.midX }
                })
                .accessibilityLabel("Show hidden icons")
            }
            if isWindows11 { keptIcons; LanguageIndicator() }
            // Windows 10 puts the battery before Wi-Fi and sound; Windows 11 after them, lit as one group.
            if isWindows11 {
                HStack(spacing: 0) { wifiButton; volumeButton; batteryButton }.trayFill()
            } else {
                batteryButton; wifiButton; volumeButton
            }
            Button {
                // Windows 11's clock opens notifications and calendar together.
                if isWindows11 { showNotifications() }
                else { flyout("calendar", CGSize(width: 280, height: 330)) { CalendarFlyout(tray: tray) } }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: isWindows11 ? .trailing : .center, spacing: isWindows11 ? 0 : 1) {
                        Text(tray.now, format: .dateTime.hour().minute())
                        Text(tray.now, format: .dateTime.month(.defaultDigits).day().year()).tracking(isWindows11 ? 0.3 : 0)
                    }
                    // Windows 11 keeps the unread count inside the clock's button.
                    // As in Windows, the Do Not Disturb bell takes the unread count's place.
                    if tray.doNotDisturb {
                        Glyph(code: isWindows11 ? 0xF285 : 0xE708, fallback: "bell.slash").accessibilityLabel("Do not disturb is on")
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else if isWindows11 {
                        UnreadCircle(model: bar.model, store: tray.store).transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: tray.doNotDisturb)
                .padding(.leading, isWindows11 ? 12 : 6).padding(.trailing, isWindows11 ? 8 : 6).frame(height: barHeight).trayFill()
            }
            // Windows names the day in the clock's tooltip.
            .winHelp(tray.now.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
            .winMenu {
                [MenuEntry("Adjust date and time") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)
                }]
            }
            // Windows 11 has no separate action center button.
            if !isWindows11 { icon(0xE7E7, "message", "Notifications", action: showNotifications) }
            Button(action: tray.toggleDesktop) {
                HStack(spacing: 0) { Color.white.opacity(isWindows11 ? 0 : 0.25).frame(width: 1); Color.clear.frame(width: 6) }
                    .frame(height: barHeight).hoverFill()
            }
            .disabled(!showDesktopCorner)
            .padding(.leading, 4)
            .accessibilityLabel("Show desktop")
        }
        .fixedSize()
        .coordinateSpace(name: "tray")
        .background(GeometryReader { geo in
            Color.clear.onAppear { trayWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, width in trayWidth = width }
        })
        .onChange(of: trayWidth - chevronMid, initial: true) { _, inset in tray.chevronInset = inset }
    }

    private var wifiButton: some View {
        icon(tray.wifi ? 0xE701 : 0xEB5E, tray.wifi ? "wifi" : "wifi.slash", tray.wifi ? "Wi-Fi connected" : "Wi-Fi not connected") {
            if isWindows11 { showQuickSettings() } else { openSettings("com.apple.wifi-settings-extension") }
        }
    }

    private var volumeButton: some View {
        icon(tray.volume == 0 ? 0xE74F : tray.volume < 0.34 ? 0xE993 : tray.volume < 0.67 ? 0xE994 : 0xE995,
             tray.volume == 0 ? "speaker.slash" : "speaker.wave.2", "Volume \(Int((tray.volume * 100).rounded()))%") {
            if isWindows11 { showQuickSettings() } else { flyout("volume", CGSize(width: 320, height: 60)) { VolumeFlyout(tray: tray) } }
        }
        // As in Windows 11, the wheel over the speaker turns it up and down.
        .overlay(ScrollCatcher { tray.setVolume(wheelVolume(tray.volume, delta: $0)) })
    }

    @ViewBuilder private var batteryButton: some View {
        if let battery = tray.battery {
            let label = "Battery \(battery.percent)%" + (battery.charging ? ", plugged in" : "")
            Button { if isWindows11 { showQuickSettings() } else { openSettings("com.apple.Battery-Settings.extension") } } label: {
                let glyph = Glyph(code: batteryGlyph(percent: battery.percent, pluggedIn: battery.charging),
                                  fallback: battery.charging ? "battery.100percent.bolt" : "battery.50percent",
                                  size: isWindows11 ? 18 : 22)
                // Windows 11 shows only the icon; the percentage is in its tooltip.
                if isWindows11 {
                    glyph.frame(width: 28, height: barHeight)
                } else {
                    HStack(spacing: 4) { glyph; Text("\(battery.percent)%") }
                        .padding(.horizontal, 4).frame(height: barHeight).hoverFill()
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .winHelp(label)
        }
    }

    private var keptIcons: some View {
        ForEach(tray.onBar) { ExtraButton(bar: bar, tray: tray, extra: $0, size: CGSize(width: isWindows11 ? 32 : 24, height: barHeight)) }
    }

    private func icon(_ code: Int, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let glyph = Glyph(code: code, fallback: symbol).frame(width: isWindows11 ? 28 : 24, height: barHeight)
            if isWindows11 { glyph.contentShape(Rectangle()) } else { glyph.hoverFill() }
        }
            .accessibilityLabel(label)
            .winHelp(label)
    }

    private func openSettings(_ pane: String) {
        bar.popup.close()
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    private func showQuickSettings() {
        tray.volume = readVolume() ?? 0
        let height: CGFloat = Brightness.builtin == nil ? 335 : 387
        guard NowPlaying.shared.current != nil else {
            return flyout("quick", CGSize(width: 360, height: height), key: true) { QuickSettings(tray: tray, open: openSettings) }
        }
        // Two cards with a gap, so the window itself is bare.
        if bar.popup.id == "quick" { return bar.popup.close() }
        bar.popup.show("quick", size: CGSize(width: 360, height: height + 190), x: .greatestFiniteMagnitude, key: true, bare: true) {
            VStack(spacing: 12) {
                MediaCard().modifier(Flyout())
                QuickSettings(tray: tray, open: openSettings).frame(height: height).modifier(Flyout())
            }
        }
    }

    private func showNotifications() {
        guard let screen = NSScreen.underMouse?.frame else { return }
        let room = screen.height - barHeight
        tray.store.reload()
        if bar.popup.id == "notifications" { return bar.popup.close() }
        let size = CGSize(width: isWindows11 ? 334 : 360, height: isWindows11 ? room - 64 : room)
        bar.popup.show("notifications", size: size, x: .greatestFiniteMagnitude, from: .right, bare: isWindows11) {
            NotificationPanel(store: tray.store, doNotDisturb: tray.doNotDisturb) { bar.popup.close() }
        }
    }

    private func flyout<Content: View>(_ id: String, _ size: CGSize, key: Bool = false, @ViewBuilder view: () -> Content) {
        if bar.popup.id == id { return bar.popup.close() }
        bar.popup.show(id, size: size, x: .greatestFiniteMagnitude, key: key, view: view)
    }
}

struct WiFiNetwork: Equatable {
    let name: String
    let strength: Int
    let secured: Bool
}

/// One row per name, strongest signal kept; the joined network first, then by signal.
func listed(_ found: [WiFiNetwork], current: String?) -> [WiFiNetwork] {
    Dictionary(grouping: found, by: \.name).values.compactMap { $0.max { $0.strength < $1.strength } }
        .sorted { ($0.name == current ? 1 : 0, $0.strength, $1.name) > ($1.name == current ? 1 : 0, $1.strength, $0.name) }
}

/// Location access, which macOS demands before it will name Wi-Fi networks. The manager has to
/// outlive the menu: if it goes away, so does the request, and the app never appears in Location Services.
final class LocationAccess: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAccess()
    let manager = CLLocationManager()

    func request() {
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            NSApp.activate(ignoringOtherApps: true)   // so the prompt comes to the front
            manager.requestWhenInUseAuthorization()
            manager.startUpdatingLocation()   // using it is what lists the app in Location Services
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Only the state, so it can be checked with `defaults read`.
        UserDefaults.standard.set(Int(manager.authorizationStatus.rawValue), forKey: "locationStatus")
        if manager.authorizationStatus != .notDetermined { manager.stopUpdatingLocation() }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { manager.stopUpdatingLocation() }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// Scanning, joining and switching Wi-Fi. macOS hides network names without Location access.
final class WiFiModel: ObservableObject {
    @Published var networks: [WiFiNetwork] = []
    @Published var current: String?
    @Published var power = false
    @Published var busy = false
    @Published var failed: String?   // the network that needs a (different) password
    private var found: [String: CWNetwork] = [:]
    private var location: CLLocationManager { LocationAccess.shared.manager }
    private var interface: CWInterface? { CWWiFiClient.shared().interface() }
    var allowed: Bool { ![.denied, .restricted, .notDetermined].contains(location.authorizationStatus) }

    func refresh() {
        power = interface?.powerOn() ?? false
        current = interface?.ssid()
    }

    func scan() {
        LocationAccess.shared.request()
        refresh()
        guard !busy, power else { networks = []; return }
        busy = true
        // A scan takes a few seconds.
        DispatchQueue.global().async {
            let results = (try? self.interface?.scanForNetworks(withName: nil)) ?? []
            DispatchQueue.main.async {
                self.busy = false
                self.refresh()
                var strongest: [String: CWNetwork] = [:]
                for network in results {
                    guard let name = network.ssid, (strongest[name]?.rssiValue ?? Int.min) < network.rssiValue else { continue }
                    strongest[name] = network
                }
                self.found = strongest
                self.networks = listed(strongest.map { WiFiNetwork(name: $0.key, strength: $0.value.rssiValue, secured: !$0.value.supportsSecurity(.none)) },
                                       current: self.current)
            }
        }
    }

    func setPower(_ on: Bool) {
        try? interface?.setPower(on)
        refresh()
        if on { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.scan() } } else { networks = [] }
    }

    /// The password goes straight to macOS; the app doesn't keep or log it.
    func join(_ name: String, password: String?) {
        guard !busy, let network = found[name] else { return }
        busy = true
        failed = nil
        DispatchQueue.global().async {
            let ok = (try? self.interface?.associate(to: network, password: password)) != nil
            DispatchQueue.main.async {
                self.busy = false
                self.refresh()
                if !ok { self.failed = name }
            }
        }
    }

    func disconnect() {
        interface?.disassociate()
        refresh()
    }
}

private struct WiFiPage: View {
    @ObservedObject var wifi: WiFiModel
    let back: () -> Void
    let open: (String) -> Void
    @State private var selected: String?
    @State private var password = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                button(0xE72B, "arrow.left", "Back", action: back)
                Text("Wi-Fi").font(Theme.font(15)).fontWeight(.semibold)
                Spacer()
                Toggle("Wi-Fi", isOn: Binding(get: { wifi.power }, set: wifi.setPower)).toggleStyle(.switch).labelsHidden()
            }
            .padding(.horizontal, 12).frame(height: 52)
            if !wifi.allowed {
                VStack(spacing: 10) {
                    Text("Turn on Location Services for Win10Taskbar to see network names.").multilineTextAlignment(.center)
                    Button { open("com.apple.preference.security?Privacy_LocationServices") } label: {
                        Text("Open settings").padding(.horizontal, 14).padding(.vertical, 6).hoverFill(Theme.activeFill)
                    }
                }
                .padding(24).frame(maxHeight: .infinity)
            } else if wifi.networks.isEmpty {
                Text(!wifi.power ? "Wi-Fi is off" : wifi.busy ? "Looking for networks…" : "No networks found")
                    .opacity(0.8).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) { ForEach(wifi.networks, id: \.name, content: row) }.padding(.horizontal, 6)
                }
            }
            HStack {
                Button { open("com.apple.wifi-settings-extension") } label: { Text("More Wi-Fi settings").padding(6).hoverFill() }
                Spacer()
                button(0xE72C, "arrow.clockwise", "Refresh", action: wifi.scan)
            }
            .padding(.horizontal, 12).frame(height: 48).background(Color.black.opacity(0.2))
        }
        .onAppear { wifi.scan() }
    }

    private func row(_ network: WiFiNetwork) -> some View {
        let joined = network.name == wifi.current
        let open = selected == network.name
        return VStack(alignment: .leading, spacing: 8) {
            Button { selected = open ? nil : network.name; password = "" } label: {
                HStack(spacing: 14) {
                    ZStack(alignment: .bottomTrailing) {
                        Glyph(code: 0xE701, fallback: "wifi", size: 20)
                        if network.secured { Glyph(code: 0xE72E, fallback: "lock.fill", size: 9) }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(network.name).font(Theme.font(13)).lineLimit(1)
                        if joined { Text(network.secured ? "Connected, secured" : "Connected, open").opacity(0.7) }
                    }
                    Spacer()
                }
                .frame(minHeight: 36).contentShape(Rectangle())
            }
            if open {
                // Asked for only after joining without one has failed, so remembered networks just connect.
                let needsPassword = !joined && network.secured && wifi.failed == network.name
                if needsPassword {
                    Text("Enter the network password").opacity(0.8)
                    SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                        .onSubmit { wifi.join(network.name, password: password) }
                } else if wifi.failed == network.name {
                    Text("Couldn't connect").opacity(0.8)
                }
                HStack {
                    Spacer()
                    Button {
                        if joined { wifi.disconnect() } else { wifi.join(network.name, password: needsPassword ? password : nil) }
                    } label: {
                        Text(joined ? "Disconnect" : wifi.busy ? "Connecting…" : "Connect")
                            .frame(width: 128, height: 30).hoverFill(Color.white.opacity(0.09))
                    }
                }
            }
        }
        .padding(10)
        .hoverFill(open ? Color.white.opacity(0.07) : .clear)
    }

    private func button(_ code: Int, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Glyph(code: code, fallback: symbol).frame(width: 32, height: 32).hoverFill() }
            .accessibilityLabel(label)
    }
}

/// Windows 11's quick settings. macOS offers no safe switch for most of these, so a tile
/// opens the matching settings page; it lights up to show what is on.
struct QuickSettings: View {
    @ObservedObject var tray: TrayModel
    let open: (String) -> Void
    @State private var brightness = Brightness.builtin.flatMap(Brightness.get) ?? 0
    @StateObject var wifi = WiFiModel()
    @State var showingNetworks = false
    @State var showingSound = false
    @State private var secondPage = false

    private var tiles: [(code: Int, symbol: String, name: String, on: Bool, pane: String)] {
        [(0xE709, "airplane", "Airplane mode", false, "com.apple.Network-Settings.extension"),
         (0xE776, "figure", "Accessibility", false, "com.apple.Accessibility-Settings.extension"),
         (0xE8BE, "leaf", "Energy saver", ProcessInfo.processInfo.isLowPowerModeEnabled, "com.apple.Battery-Settings.extension"),
         (0xE7F0, "captions.bubble", "Live captions", false, "com.apple.Accessibility-Settings.extension"),
         (0xE706, "sun.max", "Night light", false, "com.apple.Displays-Settings.extension"),
         (0xE702, "wave.3.right", "Bluetooth", false, "com.apple.BluetoothSettings"),
         (0xE708, "moon", "Do not disturb", tray.doNotDisturb, "com.apple.Focus-Settings.extension"),
         (0xE72D, "square.and.arrow.up", "Nearby sharing", false, "com.apple.AirDrop-Handoff-Settings.extension"),
         (0xE765, "keyboard", "Keyboard layout", false, "com.apple.Keyboard-Settings.extension"),
         (0xEBC6, "display.2", "Project", false, "com.apple.Displays-Settings.extension")]
    }

    var body: some View {
        Group {
            if showingNetworks { WiFiPage(wifi: wifi, back: { showingNetworks = false }, open: open) }
            else if showingSound { SoundPage(tray: tray, back: { showingSound = false }, open: open) }
            else { tilesPage }
        }
        .buttonStyle(.plain)
        .background(Theme.flyout)
        .onAppear { wifi.refresh() }
    }

    /// Windows marks which screenful of tiles is showing at the right edge.
    private var pageDots: some View {
        VStack(spacing: 7) {
            ForEach([false, true], id: \.self) { page in
                Circle().fill(Color.white.opacity(page == secondPage ? 0.75 : 0.35)).frame(width: 4, height: 4)
            }
        }
        .padding(.top, 76).padding(.trailing, 12)
        .accessibilityHidden(true)
    }

    /// Wi-Fi's tile is split: the left half switches it, the arrow lists networks.
    private var wifiTile: some View {
        VStack(spacing: 9) {
            HStack(spacing: 0) {
                Button { wifi.setPower(!wifi.power) } label: {
                    Glyph(code: 0xE701, fallback: "wifi").frame(width: 47.5, height: 48).hoverFill()
                }
                .accessibilityLabel(wifi.power ? "Turn Wi-Fi off" : "Turn Wi-Fi on")
                Rectangle().fill(Color.black.opacity(0.25)).frame(width: 1, height: 48)
                Button { showingNetworks = true } label: {
                    Glyph(code: 0xE76C, fallback: "chevron.right", size: 12).frame(width: 47.5, height: 48).hoverFill()
                }
                .accessibilityLabel("Show Wi-Fi networks")
            }
            .foregroundStyle(wifi.power ? Color.black : Color.white)
            .background(wifi.power ? Theme.underline : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            Text(wifi.current ?? "Wi-Fi").font(Theme.font(12)).lineLimit(1).frame(height: 16)
        }
    }

    private var tilesPage: some View {
        VStack(spacing: 0) {
            ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 12), count: 3), spacing: 23) {
                wifiTile
                ForEach(tiles, id: \.name) { tile in
                    VStack(spacing: 9) {
                        Button { open(tile.pane) } label: {
                            Glyph(code: tile.code, fallback: tile.symbol)
                                .foregroundStyle(tile.on ? Color.black : Color.white)
                                .frame(width: 96, height: 48)
                                .hoverFill(tile.on ? Theme.underline : Color.white.opacity(0.07))
                        }
                        .accessibilityLabel(tile.name + (tile.on ? ", on" : ""))
                        Text(tile.name).font(Theme.font(12)).lineLimit(1).frame(height: 16)
                    }
                }
            }
            .padding(.bottom, 23)
            .scrollTargetLayout()
            .onGeometryChange(for: Bool.self) { $0.frame(in: .named("tiles")).minY < -96 } action: { secondPage = $0 }
            }
            .coordinateSpace(name: "tiles")
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .frame(height: 190)
            .padding(.top, 23)
            .overlay(alignment: .topTrailing) { pageDots }
            Color.white.opacity(0.09).frame(height: 1)
            Color.clear.frame(height: 11)
            if let display = Brightness.builtin {
                slider(0xE706, "sun.max", "Brightness", Binding(get: { brightness }, set: { brightness = $0; Brightness.set(display, $0) }))
            }
            HStack(spacing: 0) {
                slider(tray.volume == 0 ? 0xE74F : 0xE995, "speaker.wave.2", "Volume", Binding(get: { tray.volume }, set: tray.setVolume), trailing: 11)
                Button { showingSound = true } label: {
                    HStack(spacing: 3) {
                        Glyph(code: 0xE9E9, fallback: "slider.horizontal.3", size: 14)
                        Glyph(code: 0xE76C, fallback: "chevron.right", size: 9)
                    }
                    .frame(width: 36, height: 32).hoverFill()
                }
                .accessibilityLabel("Select a sound output")
                .padding(.trailing, 12)
            }
            Spacer(minLength: 0)
            HStack {
                if let battery = tray.battery {
                    Glyph(code: batteryGlyph(percent: battery.percent, pluggedIn: battery.charging), fallback: "battery.50percent", size: 18)
                    Text("\(battery.percent)%")
                }
                Spacer()
                Button { open("com.apple.systempreferences.GeneralSettings") } label: {
                    Glyph(code: 0xE713, fallback: "gearshape").frame(width: 32, height: 32).hoverFill()
                }
                .accessibilityLabel("Settings")
            }
            .padding(.leading, 20).padding(.trailing, 15).frame(height: 48)
            .background(Color.black.opacity(0.13))
            .overlay(alignment: .top) { Color.black.opacity(0.1).frame(height: 1) }
        }
    }

    private func slider(_ code: Int, _ symbol: String, _ label: String, _ value: Binding<Float>, trailing: CGFloat = 59) -> some View {
        HStack(spacing: 15) {
            Glyph(code: code, fallback: symbol).frame(width: 20)
            WindowsSlider(value: value).accessibilityRepresentation { Slider(value: value, in: 0...1) { Text(label) } }
        }
        .padding(.leading, 22).padding(.trailing, trailing).frame(height: 52)
    }
}

struct OutputDevice: Identifiable { let id: AudioDeviceID; let name: String }

private func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

/// Everything that can play sound.
func outputDevices() -> [OutputDevice] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var list = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
        var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput), count: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &count) == noErr, count > 0 else { return nil }
        var named = address(kAudioObjectPropertyName), name: Unmanaged<CFString>?
        var length = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &named, 0, nil, &length, &name) == noErr, let name else { return nil }
        return OutputDevice(id: id, name: name.takeRetainedValue() as String)
    }
}

private func useOutput(_ id: AudioDeviceID) {
    var id = id, chosen = address(kAudioHardwarePropertyDefaultOutputDevice)
    AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &chosen, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
}

/// Windows 11's "Sound output" page of quick settings.
struct SoundPage: View {
    @ObservedObject var tray: TrayModel
    let back: () -> Void
    let open: (String) -> Void
    @State private var devices = outputDevices()
    @State private var current = volumeAddress().device

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) { Glyph(code: 0xE72B, fallback: "arrow.left", size: 14).frame(width: 32, height: 32).hoverFill() }
                    .accessibilityLabel("Back")
                Text("Sound output").font(Theme.font(14))
            }
            .padding(.horizontal, 8).frame(height: 48)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Output device").font(Theme.font(14)).bold().padding(.horizontal, 16).frame(height: 36)
                    ForEach(devices) { device in
                        Button {
                            useOutput(device.id)
                            current = volumeAddress().device
                            tray.volume = readVolume() ?? 0
                        } label: {
                            HStack(spacing: 12) {
                                Glyph(code: 0xE7F5, fallback: "hifispeaker", size: 16)
                                Text(device.name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16).frame(height: 40)
                            .hoverFill(device.id == current ? Theme.hover : .clear)
                            .overlay(alignment: .leading) {
                                if device.id == current { Capsule().fill(Theme.underline).frame(width: 3, height: 16) }
                            }
                        }
                        .accessibilityAddTraits(device.id == current ? .isSelected : [])
                    }
                    Color.white.opacity(0.07).frame(height: 1).padding(.vertical, 8)
                    Text("Volume mixer").font(Theme.font(14)).bold().padding(.horizontal, 16).frame(height: 32)
                    HStack(spacing: 14) {
                        Glyph(code: 0xE7F5, fallback: "hifispeaker", size: 16)
                        WindowsSlider(value: Binding(get: { tray.volume }, set: tray.setVolume))
                            .accessibilityRepresentation { Slider(value: Binding(get: { tray.volume }, set: tray.setVolume), in: 0...1) { Text("Volume") } }
                    }
                    .padding(.horizontal, 16).frame(height: 40)
                }
                .padding(.horizontal, 4)
            }
            Button { open("com.apple.Sound-Settings.extension") } label: {
                Text("More volume settings").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(height: 48).hoverFill()
            }
            .background(Color.black.opacity(0.2))
        }
        .font(Theme.font(12))
        .background(Theme.flyout)
    }
}

/// A Mac slider turns grey in a panel without the keyboard, so this one is drawn like Windows'.
private struct WindowsSlider: View {
    @Binding var value: Float

    var body: some View {
        GeometryReader { geo in
            let travel = geo.size.width - 20
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.4)).frame(height: 4)
                Capsule().fill(Theme.underline).frame(width: 10 + travel * CGFloat(value), height: 4)
                Circle().fill(Color(white: 0.27)).frame(width: 20, height: 20)
                    .overlay(Circle().fill(Theme.underline).frame(width: 10, height: 10))
                    .offset(x: travel * CGFloat(value))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = Float(max(0, min(1, (drag.location.x - 10) / travel)))
            })
        }
        .frame(height: 24)
    }
}

private struct VolumeFlyout: View {
    @ObservedObject var tray: TrayModel
    var body: some View {
        HStack(spacing: 10) {
            Glyph(code: 0xE995, fallback: "speaker.wave.2", size: 20)
            Slider(value: Binding(get: { tray.volume }, set: tray.setVolume), in: 0...1).accessibilityLabel("Volume")
            Text("\(Int((tray.volume * 100).rounded()))").font(Theme.font(20)).frame(width: 40)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
    }
}

/// Windows 11's unread count after the clock. Nothing at all when there is nothing unread.
private struct UnreadCircle: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: NotificationStore

    var body: some View {
        // The count is what the panel lists. Without Full Disk Access there is no list, so use app badges.
        if let count = store.allowed ? badgeText(String(store.notices.count)) : model.unread {
            BadgeNumber(text: count, size: count.count > 1 ? 9 : 11).fill(.black)
                .frame(width: 16, height: 16)
                .background(Color(red: 0.3, green: 0.76, blue: 1), in: Circle())
                .accessibilityLabel("\(count) notifications")
        }
    }
}

struct CalendarFlyout: View {
    @ObservedObject var tray: TrayModel
    var body: some View {
        VStack(alignment: .leading) {
            Text(tray.now, format: .dateTime.hour().minute().second()).font(Theme.font(28))
            Text(tray.now, format: .dateTime.weekday(.wide).month(.wide).day().year()).foregroundStyle(Theme.underline)
            MonthView()
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel)
    }
}

/// A menu bar item: click opens its menu, drag moves it between the taskbar and the overflow.
private struct ExtraButton: View {
    let bar: Bar
    let tray: TrayModel
    let extra: MenuExtra
    let size: CGSize

    var body: some View {
        Button {
            bar.popup.close()
            // Opening a menu blocks the call until it closes, so don't wait on the main thread.
            DispatchQueue.global().async { AXUIElementPerformAction(extra.element, kAXPressAction as CFString) }
        } label: {
            Image(nsImage: extra.icon).resizable().frame(width: 16, height: 16)
                .frame(width: size.width, height: size.height)
                .modifier(HoverFill(inset: isWindows11 && size.height == barHeight ? 4 : 0))
        }
        .buttonStyle(.plain)
        .highPriorityGesture(DragGesture(minimumDistance: 4)
            .onChanged { _ in tray.dragging(extra) }
            .onEnded { _ in tray.drop(extra, bar: bar) })
        .accessibilityLabel(extra.name)
        .winHelp(extra.name)
    }
}

private let overflowCell: CGFloat = 40

struct OverflowGrid: View {
    let bar: Bar
    @ObservedObject var tray: TrayModel
    let columns: Int

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(overflowCell), spacing: 0), count: columns), spacing: 0) {
            ForEach(tray.overflow) { ExtraButton(bar: bar, tray: tray, extra: $0, size: CGSize(width: overflowCell, height: overflowCell)) }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isWindows11 ? Theme.panel : Color(red: 0.23, green: 0.26, blue: 0.31))
    }
}

extension Bar {
    func showOverflow() {
        guard let screen = NSScreen.underMouse?.frame else { return }
        let count = tray.overflow.count
        let columns = isWindows11 ? min(5, max(3, count)) : count <= 9 ? 3 : 5
        let size = CGSize(width: CGFloat(columns) * overflowCell + 8,
                          height: CGFloat(max(1, (count + columns - 1) / columns)) * overflowCell + 8)
        popup.show("overflow", size: size, x: screen.maxX - tray.chevronInset - size.width / 2) {
            OverflowGrid(bar: self, tray: tray, columns: columns)
        }
    }
}

/// Windows moves volume 2% for each notch of the wheel.
func wheelVolume(_ volume: Float, delta: CGFloat) -> Float {
    max(0, min(1, volume + (delta > 0 ? 0.02 : delta < 0 ? -0.02 : 0)))
}

/// Hears only the wheel, so clicks go through to what is underneath.
struct ScrollCatcher: NSViewRepresentable {
    let action: (CGFloat) -> Void
    final class Catcher: NSView {
        var action: ((CGFloat) -> Void)?
        private var travel: CGFloat = 0
        override func hitTest(_ point: NSPoint) -> NSView? { NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil }
        override func scrollWheel(with event: NSEvent) {
            // A wheel notch is one step; a trackpad sends many small moves, so those add up to a step first.
            guard event.hasPreciseScrollingDeltas else { action?(event.scrollingDeltaY); return }
            travel += event.scrollingDeltaY
            guard abs(travel) >= 12 else { return }
            action?(travel)
            travel = 0
        }
    }
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
}
