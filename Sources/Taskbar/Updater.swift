import AppKit
import Security

/// Updates from this project's GitHub releases. A download is only installed if it is signed by whoever
/// signed the copy that is running, so a taken-over release page cannot push its own code.
enum Updater {
    static let latest = URL(string: "https://api.github.com/repos/KMThegamer2022/Win10Taskbar/releases/latest")!
    private static var busy = false
    private static var timer: Timer?

    struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let assets: [Asset]
        var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    static func isNewer(_ offered: String, than current: String) -> Bool {
        offered.compare(current, options: .numeric) == .orderedDescending
    }

    static func start() {
        check(asked: false)
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in check(asked: false) }
    }

    /// `asked` is true from the menu, where "nothing new" and failures are worth saying.
    static func check(asked: Bool) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: latest)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("GitHub has no release to offer.") }
                let release = try JSONDecoder().decode(Release.self, from: data)
                guard isNewer(release.version, than: version),
                      let asset = release.assets.first(where: { $0.name.hasSuffix(".zip") }) else {
                    if asked { say("You're up to date", "Version \(version) is the newest.") }
                    return
                }
                guard say("Update available", "Version \(release.version) is ready (you have \(version)).", buttons: ["Update and restart", "Later"]) else { return }
                try await install(asset.browser_download_url, version: release.version)
            } catch {
                if asked { say("Couldn't update", error.localizedDescription) } else { NSLog("Update check: %@", "\(error)") }
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    @discardableResult
    private static func say(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor private static func install(_ url: URL, version offered: String) async throws {
        let files = FileManager.default, app = Bundle.main.bundleURL
        // On the same volume as the app, so the swap is a rename.
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: work) }
        let (download, _) = try await URLSession.shared.download(from: url)
        let unzip = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", download.path, work.path])
        unzip.waitUntilExit()
        let fresh = work.appendingPathComponent("Win10Taskbar.app")
        guard unzip.terminationStatus == 0, files.fileExists(atPath: fresh.path) else { throw Failure("The download is not a copy of the app.") }
        guard signedLikeUs(fresh) else { throw Failure("The download is not signed by the same developer, so it was not installed.") }
        // The signed version, not the release's label, so an old build cannot be passed off as new.
        let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == offered else { throw Failure("The download is a different version from the release.") }
        _ = try files.replaceItemAt(app, withItemAt: fresh)
        // Reopen once this copy has quit and put the Dock back.
        _ = try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments:
            ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 1; done; sleep 3; open \"$1\"", "\(getpid())", app.path])
        NSApp.terminate(nil)
    }

    static func signedLikeUs(_ app: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, requirement: SecRequirement?, theirs: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &theirs) == errSecSuccess, let theirs else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(theirs, flags, requirement) == errSecSuccess
    }
}
