import Foundation

/// nil means the key was not set, so restoring deletes it again.
struct DockBackup: Codable, Equatable {
    var orientation: String?
    var autohide: Bool?
    var autohideDelay: Double?
    var menuBarHidden: Bool?
    var minimizeEffect: String?
}

struct DockControl {
    var domain = "com.apple.dock"
    var backupURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Win10Taskbar/dock-backup.json")

    /// "Automatically hide the menu bar" is a global setting; the self-test keeps it in its scratch domain.
    private var menuDomain: CFString { domain == "com.apple.dock" ? kCFPreferencesAnyApplication : domain as CFString }

    func current() -> DockBackup {
        CFPreferencesAppSynchronize(menuDomain)
        CFPreferencesAppSynchronize(domain as CFString)
        // Exact domain only: CFPreferencesCopyAppValue would fall back to the global settings.
        func value(_ key: String, in domain: CFString) -> Any? {
            CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        let dock = domain as CFString
        return DockBackup(orientation: value("orientation", in: dock) as? String,
                          autohide: value("autohide", in: dock) as? Bool,
                          autohideDelay: value("autohide-delay", in: dock) as? Double,
                          menuBarHidden: value("_HIHideMenuBar", in: menuDomain) as? Bool,
                          minimizeEffect: value("mineffect", in: dock) as? String)
    }

    func apply(_ state: DockBackup) {
        func set(_ key: String, _ value: Any?) {
            CFPreferencesSetAppValue(key as CFString, value as CFPropertyList?, domain as CFString)
        }
        set("orientation", state.orientation)
        set("autohide", state.autohide)
        set("autohide-delay", state.autohideDelay)
        set("mineffect", state.minimizeEffect)
        CFPreferencesAppSynchronize(domain as CFString)
        CFPreferencesSetAppValue("_HIHideMenuBar" as CFString, state.menuBarHidden as CFPropertyList?, menuDomain)
        CFPreferencesAppSynchronize(menuDomain)
        guard domain == "com.apple.dock" else { return }   // the self-test uses a scratch domain
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("AppleInterfaceMenuBarHidingChangedNotification"), object: nil, userInfo: nil, deliverImmediately: true)
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        kill.arguments = ["Dock"]
        try? kill.run()
        kill.waitUntilExit()
    }

    /// Throws before touching the Dock if the original settings cannot be saved.
    func hide() throws {
        // An existing backup holds the true originals (we crashed earlier): never overwrite it.
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            try FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(current()).write(to: backupURL, options: .atomic)
        }
        apply(DockBackup(orientation: "bottom", autohide: true, autohideDelay: 1000, menuBarHidden: true, minimizeEffect: "scale"))
    }

    /// No backup means nothing to do. An unreadable backup is kept for the user to inspect.
    func restore() {
        guard let data = try? Data(contentsOf: backupURL) else { return }
        guard let saved = try? JSONDecoder().decode(DockBackup.self, from: data) else {
            NSLog("Dock backup is unreadable, leaving it at %@", backupURL.path)
            return
        }
        apply(saved)
        try? FileManager.default.removeItem(at: backupURL)
    }
}
